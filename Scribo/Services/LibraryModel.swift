import PDFKit
import SwiftUI

/// Biblioteca completa: metadatos, carpetas y sesiones abiertas.
@MainActor
final class LibraryModel: ObservableObject {
    static let shared = LibraryModel()

    @Published private(set) var documents: [UUID: NotebookDocument] = [:]
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var stickers: [PageElement] = []
    @Published private(set) var damaged: [String] = []
    @Published private(set) var local = LocalState()
    @Published var message: String?
    @Published private(set) var busy: String?
    /// Un cuaderno recién importado que la ventana activa debe abrir.
    @Published var openRequest: UUID?
    /// Página a la que ir dentro del cuaderno, y palabras que resaltar en ella.
    @Published var jumpRequest: Jump?
    struct Jump: Equatable { var ref: PageRef; var words: [String] }

    private(set) var store: LibraryStore
    private var sessions: [UUID: WeakSession] = [:]
    private var indexes: [UUID: TextIndex] = [:]
    private struct WeakSession { weak var session: DocumentSession? }

    /// Estado propio de este iPad. No se sincroniza ni altera la revisión del cuaderno.
    struct LocalState: Codable, Equatable {
        var opened: [String: Date] = [:]
        var lastPage: [String: UUID] = [:]
    }

    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Scribo/Library")
    }

    private init() {
        do {
            store = try LibraryStore(root: Self.root)
        } catch {
            // Sin acceso al almacenamiento no hay nada seguro que hacer: mejor parar que aparentar que se guarda.
            fatalError("No se puede abrir el almacenamiento: \(error)")
        }
        if let d = UserDefaults.standard.data(forKey: "local.v1"), let l = try? JSONDecoder().decode(LocalState.self, from: d) { local = l }
        reload()
    }

    func reload() {
        attempt {
            let r = try store.loadDocuments()
            documents = Dictionary(uniqueKeysWithValues: r.documents.map { ($0.id, $0) })
            damaged = r.damaged
            folders = try store.loadFolders()
            stickers = try store.loadStickers()
            indexes.removeAll()
        }
        if !damaged.isEmpty {
            message = "Hay \(damaged.count) cuaderno(s) que no se pueden leer. No se han borrado: siguen en el iPad y en tus copias de seguridad."
        }
    }

    func attempt(_ body: () throws -> Void) {
        do { try body() } catch { message = error.localizedDescription }
    }

    /// Trabajo largo de disco fuera del hilo principal, con indicador.
    func perform<T: Sendable>(_ label: String, _ work: @escaping @Sendable () throws -> T) async -> T? {
        busy = label
        defer { busy = nil }
        do {
            return try await Task.detached(priority: .userInitiated, operation: work).value
        } catch {
            message = error.localizedDescription
            return nil
        }
    }

    // MARK: Consultas

    enum Section: Hashable { case all, recents, favorites, trash, folder(UUID), tag(String) }

    func list(_ s: Section) -> [NotebookDocument] {
        let live = documents.values.filter { $0.trashedAt == nil }
        let byName: (NotebookDocument, NotebookDocument) -> Bool = { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        switch s {
        case .all:
            // Un cuaderno cuya carpeta ya no existe aparece en la raíz, no se pierde de vista.
            return live.filter { d in d.folderID == nil || !folders.contains { $0.id == d.folderID } }.sorted(by: byName)
        case .recents:
            return live.filter { local.opened[$0.id.uuidString] != nil }
                .sorted { local.opened[$0.id.uuidString]! > local.opened[$1.id.uuidString]! }.prefix(30).map { $0 }
        case .favorites: return live.filter(\.favorite).sorted(by: byName)
        case .folder(let f): return live.filter { $0.folderID == f }.sorted(by: byName)
        case .tag(let t): return live.filter { $0.tags.contains(t) }.sorted(by: byName)
        case .trash: return documents.values.filter { $0.trashedAt != nil }.sorted { $0.trashedAt! > $1.trashedAt! }
        }
    }

    var tags: [String] { Set(documents.values.filter { $0.trashedAt == nil }.flatMap(\.tags)).sorted() }

    struct Found: Identifiable { var document: NotebookDocument; var hits: [SearchHit]; var id: UUID { document.id } }

    /// Busca en títulos, etiquetas y contenido. Los índices se leen fuera del hilo principal la primera vez.
    func search(_ query: String) async -> [Found] {
        let live = documents.values.filter { $0.trashedAt == nil }
        let missing = live.map(\.id).filter { indexes[$0] == nil }
        if !missing.isEmpty {
            let store = store
            let loaded = await Task.detached { missing.map { ($0, store.loadIndex($0)) } }.value
            for (id, i) in loaded where indexes[id] == nil { indexes[id] = i }
        }
        let q = TextIndex.fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        return live.compactMap { d in
            let hits = indexes[d.id]?.search(query, order: d.pages.map(\.id)) ?? []
            let named = TextIndex.fold(d.title).contains(q) || d.tags.contains { TextIndex.fold($0).contains(q) }
            return named || !hits.isEmpty ? Found(document: d, hits: hits) : nil
        }.sorted { $0.document.modified > $1.document.modified }
    }

    func indexDidChange(_ id: UUID, _ i: TextIndex) { indexes[id] = i }

    // MARK: Sesiones

    func isOpen(_ id: UUID) -> Bool { sessions[id]?.session != nil }

    /// `nil` si ya está abierto en otra ventana: dos editores sobre las mismas páginas se pisarían.
    func open(_ id: UUID) -> DocumentSession? {
        guard !isOpen(id), var doc = documents[id] else { return nil }
        if store.expireDeletedPages(&doc) { attempt { try store.saveDocument(doc) }; documents[id] = doc }
        let s = DocumentSession(document: doc, library: self)
        sessions[id] = WeakSession(session: s)
        updateLocal { $0.opened[id.uuidString] = Date() }
        return s
    }

    func close(_ s: DocumentSession) {
        s.flush()
        sessions[s.document.id] = nil
    }

    func flushAll() { for w in sessions.values { w.session?.flush() } }

    func sessionDidChange(_ d: NotebookDocument) { documents[d.id] = d }

    func updateLocal(_ body: (inout LocalState) -> Void) {
        var l = local
        body(&l)
        guard l != local else { return }
        local = l
        if let d = try? JSONEncoder().encode(l) { UserDefaults.standard.set(d, forKey: "local.v1") }
    }

    // MARK: Cuadernos

    /// Modifica metadatos pasando por la sesión si el cuaderno está abierto.
    func mutate(_ id: UUID, _ body: (inout NotebookDocument) -> Void) {
        if let s = sessions[id]?.session { s.mutate(body); return }
        guard var d = documents[id] else { return }
        body(&d)
        d.touch()
        attempt { try store.saveDocument(d); documents[id] = d }
    }

    @discardableResult
    func create(title: String, template: PageTemplate, size: CGSize, cover: Cover, flow: PageFlow, folder: UUID?, customAsset: URL? = nil) -> UUID? {
        var d = NotebookDocument(title: title.isEmpty ? "Cuaderno sin título" : title)
        d.folderID = folder
        d.cover = cover
        d.flow = flow
        var t = template
        do {
            if let customAsset {
                t.custom = AssetPage(asset: try store.addAsset(copying: customAsset, ext: customAsset.pathExtension.lowercased(), doc: d.id))
            }
            d.pages = [PageInfo(size: size, template: t)]
            try store.saveDocument(d)
        } catch {
            message = error.localizedDescription
            return nil
        }
        documents[d.id] = d
        return d.id
    }

    func duplicate(_ id: UUID) async {
        sessions[id]?.session?.flush()
        guard let d = documents[id] else { return }
        let store = store
        if let copy = await perform("Duplicando…", { try store.duplicate(d, title: d.title + " (copia)") }) { documents[copy.id] = copy }
    }

    /// Incorpora un cuaderno ya guardado en disco.
    func adopt(_ d: NotebookDocument, index: TextIndex? = nil) {
        documents[d.id] = d
        if let index { indexes[d.id] = index }
    }

    func trash(_ id: UUID) { mutate(id) { $0.trashedAt = Date() } }
    func restore(_ id: UUID) { mutate(id) { $0.trashedAt = nil } }

    func purge(_ ids: [UUID]) {
        for id in ids where !isOpen(id) {
            attempt {
                try store.purge(id)
                documents[id] = nil
                indexes[id] = nil
                SyncService.shared.forget(id)
            }
        }
    }

    // MARK: Carpetas y pegatinas

    func saveFolder(_ f: Folder) {
        // Una carpeta no puede acabar dentro de sí misma.
        if let p = f.parentID, folders.descendants(of: f.id).contains(p) { return }
        var all = folders
        if let i = all.firstIndex(where: { $0.id == f.id }) { all[i] = f } else { all.append(f) }
        attempt { try store.saveFolders(all); folders = all }
    }

    /// Carpeta de una ruta, creando las que falten.
    func folder(at path: [String]) -> UUID? {
        let r = folders.resolving(path)
        guard !r.missing.isEmpty else { return r.target }
        let all = folders + r.missing
        var saved = false
        attempt { try store.saveFolders(all); folders = all; saved = true }
        return saved ? r.target : nil
    }

    /// El contenido sube a la carpeta superior; borrar una carpeta nunca borra cuadernos.
    func deleteFolder(_ id: UUID) {
        guard let f = folders.first(where: { $0.id == id }) else { return }
        for d in documents.values where d.folderID == id { mutate(d.id) { $0.folderID = f.parentID } }
        let all = folders.filter { $0.id != id }.map { c -> Folder in
            var c = c
            if c.parentID == id { c.parentID = f.parentID }
            return c
        }
        attempt { try store.saveFolders(all); folders = all }
    }

    func setStickers(_ s: [PageElement]) { attempt { try store.saveStickers(s); stickers = s } }

    // MARK: Importar

    func handleIncoming(_ url: URL) async {
        // iOS deja en Inbox una copia de lo compartido; una vez importado, sobra.
        defer { if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) } }
        if url.pathExtension.lowercased() == "scribo" {
            await importPackage(url)
        } else if url.pathExtension.lowercased() == "pdf" {
            if let id = await importPDF(url, folder: nil) { openRequest = id }
        } else {
            message = "Scribo abre archivos PDF y cuadernos .scribo. Las imágenes se insertan desde el editor."
        }
    }

    func importPackage(_ url: URL) async {
        let store = store
        let doc = await perform("Importando cuaderno…") {
            try url.withAccess { try Backup(store: store).importDocument(from: $0, mode: .copy(title: { $0 })) }
        }
        guard let doc else { return }
        reload()
        openRequest = doc.id
    }

    func importPDF(_ url: URL, folder: UUID?) async -> UUID? {
        let store = store
        let result = await perform("Importando PDF…") { () throws -> (NotebookDocument, TextIndex) in
            try url.withAccess { try PDFService.importPDF($0, folder: folder, store: store) }
        }
        guard let (doc, index) = result else { return nil }
        documents[doc.id] = doc
        indexes[doc.id] = index
        IndexService.shared.enqueueScanned(doc, index)
        return doc.id
    }

    /// Añade todas las páginas de un PDF a un cuaderno abierto.
    func insertPDF(_ url: URL, into s: DocumentSession, at index: Int) async {
        let store = store, id = s.document.id
        let r = await perform("Importando PDF…") { () throws -> ([PageInfo], OriginalFile, TextIndex) in
            try url.withAccess { try PDFService.copyPages(of: $0, into: id, store: store) }
        }
        guard let (pages, original, texts) = r else { return }
        s.mutate { $0.insertPages(pages, at: index); $0.originals.append(original) }
        s.flush()
        attempt {
            var i = store.loadIndex(id)
            for p in pages { i[p.id] = texts[p.id] }
            try store.saveIndex(i, doc: id)
            indexes[id] = i
        }
    }

    // MARK: Copia completa

    func restoreBackup(_ url: URL) async {
        guard !sessions.values.contains(where: { $0.session != nil }) else {
            message = "Cierra antes los cuadernos abiertos en otras ventanas."
            return
        }
        let root = Self.root
        let done: Bool? = await perform("Restaurando copia…") {
            try url.withAccess { try Backup.restoreLibrary(from: $0, root: root) }
            return true
        }
        guard done == true else { return }
        attempt { store = try LibraryStore(root: root) }
        reload()
        StudyModel.shared.reload()
        if message == nil { message = "Copia restaurada: \(documents.count) cuadernos." }
    }
}

extension URL {
    /// Acceso a ficheros elegidos fuera del contenedor de la app.
    func withAccess<T>(_ body: (URL) throws -> T) throws -> T {
        let scoped = startAccessingSecurityScopedResource()
        defer { if scoped { stopAccessingSecurityScopedResource() } }
        var result: Result<T, Error>?
        var coordination: NSError?
        // La coordinación descarga el fichero si solo está en iCloud.
        NSFileCoordinator().coordinate(readingItemAt: self, options: [], error: &coordination) { u in result = Result { try body(u) } }
        if let coordination { throw coordination }
        guard let result else { throw StoreError.unreadable(lastPathComponent) }
        return try result.get()
    }

    /// Ruta temporal en carpeta propia, para que el nombre que ve el usuario quede limpio.
    static func temporary(named name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n")).joined(separator: "-")
        return dir.appendingPathComponent(safe)
    }
}
