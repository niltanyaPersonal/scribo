import SwiftUI

/// Copia diaria de toda la biblioteca en el PC del usuario. Si el PC no está a mano, se intenta más tarde.
@MainActor
final class PCBackup: ObservableObject {
    static let shared = PCBackup()

    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "pc.enabled"); if enabled { Task { await run() } } } }
    @Published private(set) var last: Date? { didSet { UserDefaults.standard.set(last, forKey: "pc.last") } }
    @Published private(set) var status: String?
    @Published private(set) var running = false
    private var tried = Date.distantPast

    private init() {
        enabled = UserDefaults.standard.object(forKey: "pc.enabled") as? Bool ?? true
        last = UserDefaults.standard.object(forKey: "pc.last") as? Date
    }

    /// Días sin copia, para avisar.
    var overdue: Bool { enabled && Assistant.shared.isConfigured && last.map { Date().timeIntervalSince($0) > 4 * 86_400 } ?? false }

    /// Una al día. Se llama al abrir la app y cada pocos minutos mientras se usa.
    func runIfDue() async {
        guard enabled, Assistant.shared.isConfigured, !running, !LibraryModel.shared.documents.isEmpty,
              Date().timeIntervalSince(tried) > 600, last.map({ !Calendar.current.isDateInToday($0) }) ?? true else { return }
        await run()
    }

    func run(manual: Bool = false) async {
        guard !running, Assistant.shared.isConfigured, enabled || manual else { return }
        running = true
        tried = Date()
        let app = UIApplication.shared
        var token = UIBackgroundTaskIdentifier.invalid
        token = app.beginBackgroundTask { app.endBackgroundTask(token); token = .invalid }
        defer {
            running = false
            if token != .invalid { app.endBackgroundTask(token) }
        }
        do {
            // Antes de preparar un ZIP grande se comprueba que el PC contesta.
            _ = try await Assistant.shared.copies()
            status = "Preparando la copia…"
            let library = LibraryModel.shared, store = library.store
            library.flushAll()
            let zip = try await Task.detached(priority: .utility) { () throws -> URL in
                let u = try URL.temporary(named: "copia.zip")
                try Backup(store: store).exportLibrary(to: u)
                return u
            }.value
            defer { try? FileManager.default.removeItem(at: zip.deletingLastPathComponent()) }
            status = "Enviando la copia al PC…"
            // La automática no gasta datos móviles.
            let saved = try await Assistant.shared.upload(zip, cellular: manual)
            last = Date()
            status = "Copia comprobada: \(saved.cuadernos) cuadernos."
        } catch { status = "Sin copia: \(error.localizedDescription)" }
    }
}

struct PCBackupSettings: View {
    @ObservedObject private var backup = PCBackup.shared
    @ObservedObject private var ai = Assistant.shared
    @State private var copies: [Assistant.Copy]?
    @State private var error: String?
    @State private var loading: String?
    let restore: (URL) -> Void

    var body: some View {
        Section {
            if ai.isConfigured {
                Toggle("Copia diaria en el PC", isOn: $backup.enabled)
                LabeledContent("Última copia", value: backup.last.map { $0.formatted(.relative(presentation: .named)) } ?? "Ninguna todavía")
                if let s = backup.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
                Button("Copiar ahora", systemImage: "desktopcomputer") { Task { await backup.run(manual: true) } }.disabled(backup.running)
                Button("Recuperar una copia del PC", systemImage: "clock.arrow.circlepath") {
                    error = nil
                    Task { do { copies = try await ai.copies() } catch { self.error = error.localizedDescription } }
                }
                if let copies {
                    if copies.isEmpty { Text("Todavía no hay copias en el PC.").foregroundStyle(.secondary) }
                    ForEach(copies) { c in
                        Button {
                            loading = c.id
                            Task {
                                do { restore(try await ai.download(c)) } catch { self.error = error.localizedDescription }
                                loading = nil
                            }
                        } label: {
                            LabeledContent(c.nombre.replacingOccurrences(of: ".zip", with: "")) {
                                if loading == c.id { ProgressView() } else { Text(Int64(c.bytes).formatted(.byteCount(style: .file))) }
                            }
                        }
                        .disabled(loading != nil)
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            } else { Text("Configura antes la dirección y el código de tu PC, aquí arriba.").font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Copia automática en tu PC") } footer: {
            Text("Una al día, cuando el iPad y el PC estén conectados y la ventana de Scribo esté abierta en el PC. El PC comprueba cada copia y guarda las de las últimas dos semanas y una por mes.")
        }
    }
}
