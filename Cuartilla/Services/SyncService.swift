import SwiftUI

/// Sincronización opcional a través de una carpeta elegida por el usuario (normalmente de iCloud Drive).
/// No usa CloudKit: así funciona también con un Apple ID gratuito, que no puede firmar apps con iCloud.
@MainActor
final class SyncService: ObservableObject {
    static let shared = SyncService()

    struct State: Codable {
        var bookmark: Data?
        /// Última revisión que ambos lados tenían en común.
        var base: [String: UUID] = [:]
        var ignored: Set<UUID> = []
        var last: Date?
    }

    @Published private(set) var state: State { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(state), forKey: "sync.v1") } }
    @Published private(set) var running = false
    @Published private(set) var status: String?
    @Published private(set) var folderName: String?

    private init() {
        state = UserDefaults.standard.data(forKey: "sync.v1").flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        folderName = (try? folder())?.lastPathComponent
    }

    var enabled: Bool { state.bookmark != nil }

    func choose(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            state = State(bookmark: try url.bookmarkData())
            folderName = url.lastPathComponent
            Task { await sync() }
        } catch { status = error.localizedDescription }
    }

    func disable() { state = State(); folderName = nil; status = nil }

    func forget(_ id: UUID) { if enabled { state.ignored.insert(id); state.base[id.uuidString] = nil } }

    private func folder() throws -> URL? {
        guard let b = state.bookmark else { return nil }
        var stale = false
        return try URL(resolvingBookmarkData: b, bookmarkDataIsStale: &stale)
    }

    func sync() async {
        guard enabled, !running else { return }
        running = true
        defer { running = false }
        let library = LibraryModel.shared
        library.flushAll()
        do {
            guard let folder = try folder() else { return }
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let remoteFiles = try await Task.detached { try Self.list(folder) }.value
            var remote: [UUID: UUID] = [:]
            // Si quedaron dos versiones del mismo cuaderno, la extra se trata como conflicto y no se borra.
            var extras: [(UUID, UUID)] = []
            for (id, rev) in remoteFiles {
                if let known = remote[id] {
                    let base = state.base[id.uuidString]
                    if known == base { remote[id] = rev } else if rev != base { extras.append((id, rev)) }
                } else { remote[id] = rev }
            }
            let local = library.documents.mapValues(\.revision)
            let base = Dictionary(uniqueKeysWithValues: state.base.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
            var plan = SyncPlanner.plan(local: local, remote: remote, base: base, ignored: state.ignored)
            plan = extras.map { SyncPlanner.Action.conflict($0.0, revision: $0.1) } + plan
            var conflicts = 0, postponed = 0
            for (n, action) in plan.enumerated() {
                status = "Sincronizando \(n + 1) de \(plan.count)…"
                switch action {
                case .upload(let id): try await upload(id, to: folder)
                case .download(let id, let rev):
                    // Nunca se cambia por debajo un cuaderno que se está editando.
                    if library.isOpen(id) { postponed += 1; continue }
                    try await download(id, rev, from: folder, mode: .replace)
                    state.base[id.uuidString] = rev
                case .conflict(let id, let rev):
                    let stamp = Date().formatted(date: .numeric, time: .shortened)
                    try await download(id, rev, from: folder, mode: .copy(title: { "\($0) (otra versión, \(stamp))" }))
                    conflicts += 1
                    if library.documents[id] != nil { try await upload(id, to: folder) }
                    try await Self.remove(folder.appendingPathComponent(SyncPlanner.fileName(id, rev)))
                }
            }
            if !plan.isEmpty { library.reloadAfterSync() }
            state.last = Date()
            status = conflicts > 0 ? "\(conflicts) conflicto(s): se han conservado ambas versiones."
                : postponed > 0 ? "\(postponed) cuaderno(s) se actualizarán al cerrarlos." : "Todo al día"
        } catch {
            status = "No se ha podido sincronizar: \(error.localizedDescription)"
        }
    }

    private func upload(_ id: UUID, to folder: URL) async throws {
        guard let doc = LibraryModel.shared.documents[id] else { return }
        let store = LibraryModel.shared.store
        let old = state.base[id.uuidString]
        let done = try await Task.detached { () throws -> Bool in
            // Se relee del disco para que contenido y revisión sean los mismos aunque se esté escribiendo.
            guard let saved = try store.loadDocument(doc.id), saved.revision == doc.revision else { return false }
            let name = SyncPlanner.fileName(id, doc.revision)
            let temp = try URL.temporary(named: name)
            defer { try? FileManager.default.removeItem(at: temp.deletingLastPathComponent()) }
            try Backup(store: store).exportDocument(saved, to: temp)
            try Self.coordinate(writing: folder.appendingPathComponent(name)) { target in
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.copyItem(at: temp, to: target)
            }
            // Si se guardó algo durante la exportación, el paquete puede mezclar versiones: se retira y se repetirá.
            if try store.loadDocument(doc.id)?.revision == doc.revision { return true }
            try Self.coordinate(writing: folder.appendingPathComponent(name), options: .forDeleting) { try FileManager.default.removeItem(at: $0) }
            return false
        }.value
        guard done else { return }
        // La versión anterior se retira solo cuando la nueva ya está escrita.
        if let old, old != doc.revision { try? await Self.remove(folder.appendingPathComponent(SyncPlanner.fileName(id, old))) }
        state.base[id.uuidString] = doc.revision
    }

    private func download(_ id: UUID, _ rev: UUID, from folder: URL, mode: Backup.ImportMode) async throws {
        let store = LibraryModel.shared.store
        let url = folder.appendingPathComponent(SyncPlanner.fileName(id, rev))
        try await Task.detached { try url.withAccess { _ = try Backup(store: store).importDocument(from: $0, mode: mode) } }.value
    }

    private nonisolated static func list(_ folder: URL) throws -> [(UUID, UUID)] {
        var out: Result<[(UUID, UUID)], Error> = .success([])
        var e: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [], error: &e) { u in
            out = Result { try FileManager.default.contentsOfDirectory(atPath: u.path).compactMap { n in SyncPlanner.parse(n).map { ($0.id, $0.revision) } } }
        }
        if let e { throw e }
        return try out.get()
    }

    private nonisolated static func remove(_ url: URL) async throws {
        try await Task.detached { try coordinate(writing: url, options: .forDeleting) { try FileManager.default.removeItem(at: $0) } }.value
    }

    private nonisolated static func coordinate(writing url: URL, options: NSFileCoordinator.WritingOptions = .forReplacing, _ body: (URL) throws -> Void) throws {
        var out: Result<Void, Error> = .success(())
        var e: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &e) { u in out = Result { try body(u) } }
        if let e { throw e }
        try out.get()
    }
}

extension LibraryModel {
    /// Relee del disco sin tocar los cuadernos abiertos, cuya versión en memoria es la buena.
    func reloadAfterSync() {
        flushAll()
        reload()
    }
}
