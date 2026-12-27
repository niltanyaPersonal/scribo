import SwiftUI

/// Carpetas de asignaturas del PC, para traerlas tal como están.
struct PCFoldersView: View {
    @ObservedObject private var ai = Assistant.shared
    @ObservedObject private var importer = FolderImport.shared
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [Assistant.PCFolder]?
    @State private var tree: [TreeNode] = []
    @State private var files: [String: Assistant.PCFile] = [:]
    @State private var chosen: Set<String> = []
    @State private var error: String?

    var body: some View {
        let known = FolderImport.known()
        let new = Set(files.values.filter { !(known[FolderImport.source($0)]?.contains($0.version) ?? false) }.map(\.id)), wanted = chosen.intersection(new)
        NavigationStack {
            List {
                if let p = importer.progress {
                    Section {
                        ProgressView(value: Double(p.done), total: Double(p.total)) { Text("Trayendo \(p.done + 1) de \(p.total)") } currentValueLabel: { Text(p.name) }
                        Button("Parar", role: .destructive) { importer.stop() }
                    } footer: { Text("Puedes cerrar esta ventana y seguir usando Scribo, pero no cambies de app hasta que termine. Los Word tardan unos segundos más.") }
                } else if importer.imported > 0 || !importer.failed.isEmpty {
                    Section {
                        Label(importer.imported == 1 ? "1 archivo importado" : "\(importer.imported) archivos importados", systemImage: "checkmark.circle")
                        ForEach(importer.failed) { f in VStack(alignment: .leading) { Text(f.name); Text(f.reason).font(.footnote).foregroundStyle(.secondary) } }
                    }
                }
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle"); Button("Volver a intentar") { Task { await load() } } } }
                if let folders, !folders.isEmpty {
                    Section {
                        TreePicker(nodes: tree, chosen: $chosen) { id in
                            guard let f = files[id] else { return nil }
                            guard let v = known[FolderImport.source(f)] else { return Int64(f.bytes).formatted(.byteCount(style: .file)) }
                            return v.contains(f.version) ? "Ya está" : "Ha cambiado"
                        }
                    } header: { Text("Marca lo que quieras traer") } footer: {
                        let skipped = folders.reduce(0) { $0 + $1.omitidos }
                        Text("Se crean las mismas carpetas en Scribo. Tus archivos del PC no cambian." + (skipped > 0 ? " No aparecen \(skipped == 1 ? "1 archivo" : "\(skipped) archivos") que Scribo no puede leer, como vídeos, Excel o ZIP." : ""))
                    }
                    ForEach(folders.filter { !$0.existe }, id: \.nombre) { f in Label("No encuentro «\(f.nombre)» en el PC.", systemImage: "questionmark.folder") }
                }
            }
            .overlay {
                if !ai.isConfigured { ContentUnavailableView("Conecta antes tu PC", systemImage: "desktopcomputer", description: Text("Escribe la dirección y el código en Ajustes → IA en tu PC.")) }
                else if folders == nil, error == nil { ProgressView("Mirando tus carpetas…") }
                else if folders?.isEmpty == true { ContentUnavailableView("Elige las carpetas en el PC", systemImage: "folder.badge.plus", description: Text("Abre en el PC «Elegir carpetas de asignaturas», añade las tuyas y desliza aquí hacia abajo para actualizar.")) }
            }
            .refreshable { await load() }
            .task { if ai.isConfigured { await load() } }
            .navigationTitle("Carpetas de tu PC").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(wanted.isEmpty ? "Traer" : "Traer \(wanted.count) (\(wanted.reduce(Int64(0)) { $0 + Int64(files[$1]?.bytes ?? 0) }.formatted(.byteCount(style: .file))))") {
                        importer.start((folders ?? []).flatMap { FolderImport.items($0, only: wanted) })
                        chosen = []
                    }
                    .disabled(wanted.isEmpty || importer.running)
                }
            }
        }
    }

    private func load() async {
        error = nil
        do {
            let f = try await ai.folders()
            folders = f
            files = Dictionary(f.flatMap(\.archivos).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            tree = TreeNode.build(f.flatMap { r in r.archivos.map { ($0.id, [r.nombre] + $0.ruta) } })
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
}

struct SummariesView: View {
    @ObservedObject private var summaries = Summaries.shared
    @ObservedObject private var ai = Assistant.shared
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<UUID> = []

    var body: some View {
        NavigationStack {
            Form {
                if let s = summaries.status {
                    Section { HStack { ProgressView(); Text(s); Spacer(); Button("Parar", role: .destructive) { summaries.stop() } } } footer: { Text("Puedes salir de aquí y seguir con tus apuntes, sin cerrar Scribo.") }
                }
                if !summaries.made.isEmpty || !summaries.failed.isEmpty {
                    Section("Listos") {
                        ForEach(summaries.made.compactMap { library.documents[$0] }) { d in Button(d.title, systemImage: "doc.text") { dismiss(); library.openRequest = d.id } }
                        ForEach(summaries.failed, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
                    }
                }
                if ai.isConfigured {
                    Section { NotebookPicker(chosen: $chosen) } header: { Text("Qué quieres resumir") } footer: { Text("Se crea un cuaderno de resumen por cada uno, en su misma carpeta. Un módulo de 80 páginas puede tardar varios minutos. La IA puede equivocarse: compáralo con el original.") }
                } else { Section { Text("Para crear resúmenes, activa la IA en Ajustes → IA en tu PC.").foregroundStyle(.secondary) } }
            }
            .navigationTitle("Resúmenes").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(chosen.count > 1 ? "Resumir \(chosen.count)" : "Resumir") {
                        summaries.start(chosen.compactMap { library.documents[$0] }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.map(\.id))
                        chosen = []
                    }
                    .disabled(chosen.isEmpty || summaries.status != nil || !ai.isConfigured)
                }
            }
        }
    }
}
