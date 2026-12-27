import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    let open: (UUID) -> Void
    @EnvironmentObject private var library: LibraryModel
    @ObservedObject private var sync = SyncService.shared
    @ObservedObject private var indexer = IndexService.shared
    @State private var section: LibraryModel.Section? = .all
    @State private var query = ""
    @State private var found: [LibraryModel.Found] = []
    @State private var sheet: Sheet?
    @State private var importing = false
    @State private var naming: Naming?
    @State private var name = ""
    @State private var confirmEmpty = false
    @State private var tool: StudyTool?
    @ObservedObject private var study = StudyModel.shared
    @ObservedObject private var backup = PCBackup.shared
    @ObservedObject private var importer = FolderImport.shared
    @ObservedObject private var summaries = Summaries.shared
    @ObservedObject private var reader = SubjectReader.shared

    private enum Sheet: Identifiable {
        case new, settings, computer, details(UUID), share(URL)
        var id: String {
            switch self {
            case .new: return "new"
            case .settings: return "settings"
            case .computer: return "computer"
            case .details(let d): return d.uuidString
            case .share(let u): return u.path
            }
        }
    }
    private enum Naming { case newFolder(parent: UUID?), folder(Folder), document(UUID) }

    private var folder: UUID? { if case .folder(let f)? = section { return f } else { return nil } }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            Group {
                if query.isEmpty { grid } else { results }
            }
            .navigationTitle(query.isEmpty ? title : "Resultados")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if section == .trash {
                        Button("Vaciar papelera", role: .destructive) { confirmEmpty = true }.disabled(library.list(.trash).isEmpty)
                    } else {
                        Menu {
                            Button("Cuaderno", systemImage: "book.closed") { sheet = .new }
                            Button("Carpeta", systemImage: "folder.badge.plus") { name = ""; naming = .newFolder(parent: folder) }
                            Button("Traer carpetas de mi PC", systemImage: "desktopcomputer") { sheet = .computer }
                            Button("Importar PDF, cuaderno o carpeta", systemImage: "square.and.arrow.down") { importing = true }
                        } label: { Label("Nuevo", systemImage: "plus") }
                    }
                }
            }
        }
        .fullScreenCover(item: $tool) { $0.view }
        .searchable(text: $query, placement: .sidebar, prompt: "Buscar en títulos y apuntes")
        .task(id: query) {
            // Espera a que se deje de teclear.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            found = await library.search(query)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .scribo, .folder], allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r else { return }
            let target = folder
            Task {
                for u in urls {
                    if u.hasDirectoryPath { await bring(u, into: target); continue }
                    if u.pathExtension.lowercased() == "pdf" { _ = await library.importPDF(u, folder: target) } else { await library.importPackage(u) }
                }
            }
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .new: NewNotebookView(folder: folder) { open($0) }
            case .settings: SettingsView()
            case .computer: PCFoldersView()
            case .details(let id): DocumentDetails(id: id)
            case .share(let url): ShareSheet(items: [url])
            }
        }
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { target in
            TextField("Nombre", text: $name)
            Button("Cancelar", role: .cancel) {}
            Button("Guardar") { applyName(target) }
        }
        .confirmationDialog("¿Eliminar definitivamente los cuadernos de la papelera?", isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Eliminar para siempre", role: .destructive) { library.purge(library.list(.trash).map(\.id)) }
        } message: { Text("Esta acción no se puede deshacer.") }
    }

    private var title: String {
        switch section {
        case .all, nil: return "Cuadernos"
        case .recents?: return "Recientes"
        case .favorites?: return "Favoritos"
        case .trash?: return "Papelera"
        case .tag(let t)?: return "#" + t
        case .folder(let f)?: return library.folders.first { $0.id == f }?.name ?? "Carpeta"
        }
    }

    private var namingTitle: String {
        switch naming {
        case .newFolder?, nil: return "Nueva carpeta"
        case .folder?: return "Renombrar carpeta"
        case .document?: return "Renombrar cuaderno"
        }
    }

    private func applyName(_ naming: Naming) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        switch naming {
        case .newFolder(let p): library.saveFolder(Folder(name: n, parentID: p))
        case .folder(var f): f.name = n; library.saveFolder(f)
        case .document(let id): library.mutate(id) { $0.title = n }
        }
    }

    // MARK: Barra lateral

    private var sidebar: some View {
        List(selection: $section) {
            Label("Cuadernos", systemImage: "books.vertical").tag(LibraryModel.Section.all)
            Label("Recientes", systemImage: "clock").tag(LibraryModel.Section.recents)
            Label("Favoritos", systemImage: "star").tag(LibraryModel.Section.favorites)
            Label("Papelera", systemImage: "trash").tag(LibraryModel.Section.trash)
            Section("Estudiar") {
                ForEach(StudyTool.allCases) { t in
                    Button { tool = t } label: {
                        HStack {
                            Label(t.name, systemImage: t.symbol)
                            Spacer()
                            if t == .review, case let n = study.due().count, n > 0 { Text("\(n)").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3).background(.orange, in: Capsule()).foregroundStyle(.white) }
                        }
                    }
                }
            }
            if !library.folders.isEmpty {
                Section("Carpetas") {
                    OutlineGroup(FolderNode.tree(library.folders), children: \.children) { node in
                        Label(node.folder.name, systemImage: "folder")
                            .tag(LibraryModel.Section.folder(node.folder.id))
                            .contextMenu { folderMenu(node.folder) }
                            .dropDestination(for: String.self) { items, _ in drop(items, into: node.folder.id) }
                    }
                }
            }
            if !library.tags.isEmpty {
                Section("Etiquetas") {
                    ForEach(library.tags, id: \.self) { Label($0, systemImage: "tag").tag(LibraryModel.Section.tag($0)) }
                }
            }
        }
        .navigationTitle("Scribo")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Ajustes", systemImage: "gearshape") { sheet = .settings } }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                if let p = importer.progress { Label("Importando \(p.done + 1) de \(p.total)", systemImage: "square.and.arrow.down") }
                if let p = reader.progress { Label("Leyendo la asignatura: \(p.done + 1) de \(p.total)", systemImage: "book") }
                if summaries.status != nil { Label("Preparando resúmenes", systemImage: "doc.text") }
                if indexer.remaining > 0 { Label("Leyendo \(indexer.remaining) páginas escaneadas", systemImage: "text.viewfinder") }
                if backup.running { Label("Copiando en el PC…", systemImage: "desktopcomputer") }
                else if backup.overdue { Label("Hace días que no hay copia en el PC", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if let e = Reminders.expiration, case let d = Agenda.days(from: Date(), to: e), d <= 2 { Label(d <= 0 ? "Scribo caduca hoy: reinstálala" : "Scribo caduca en \(d == 1 ? "1 día" : "\(d) días")", systemImage: "clock.badge.exclamationmark").foregroundStyle(.orange) }
                if sync.enabled, let s = sync.status { Label(s, systemImage: "icloud") }
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func folderMenu(_ f: Folder) -> some View {
        Button("Nueva subcarpeta", systemImage: "folder.badge.plus") { name = ""; naming = .newFolder(parent: f.id) }
        Button("Renombrar", systemImage: "pencil") { name = f.name; naming = .folder(f) }
        Menu("Mover a") {
            Button("Raíz") { var g = f; g.parentID = nil; library.saveFolder(g) }
            let inside = library.folders.descendants(of: f.id)
            ForEach(library.folders.filter { !inside.contains($0.id) }) { t in
                Button(t.name) { var g = f; g.parentID = t.id; library.saveFolder(g) }
            }
        }
        Button("Eliminar carpeta", systemImage: "trash", role: .destructive) {
            if folder == f.id { section = .all }
            library.deleteFolder(f.id)
        }
    }

    private func drop(_ items: [String], into folder: UUID?) -> Bool {
        let ids = items.compactMap(UUID.init(uuidString:)).filter { library.documents[$0] != nil }
        for id in ids { library.mutate(id) { $0.folderID = folder } }
        return !ids.isEmpty
    }

    /// El permiso sobre la carpeta tiene que durar hasta copiar el último archivo.
    private func bring(_ url: URL, into target: UUID?) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard !importer.running else { library.message = "Espera a que termine la importación en marcha."; return }
        do {
            let items = try FolderImport.items(in: url)
            guard !items.isEmpty else { library.message = "En «\(url.lastPathComponent)» no hay PDF, imágenes ni textos. Los Word y PowerPoint puedes traerlos con «Traer carpetas de mi PC»."; return }
            importer.start(items, parent: target.map { library.folders.path(to: $0).map(\.name) } ?? [])
            while importer.running { try? await Task.sleep(nanoseconds: 300_000_000) }
        } catch { library.message = error.localizedDescription }
    }

    // MARK: Contenido

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 24, alignment: .top)]

    private var subfolders: [Folder] {
        switch section {
        case .all, nil: return library.folders.children(of: nil)
        case .folder(let f)?: return library.folders.children(of: f)
        default: return []
        }
    }

    private var grid: some View {
        let docs = library.list(section ?? .all)
        let recents = section == .all || section == nil ? Array(library.list(.recents).prefix(6)) : []
        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !recents.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Seguir donde lo dejaste").font(.headline)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 18) {
                                ForEach(recents) { d in
                                    Button { open(d.id) } label: { RecentCard(document: d) }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                if !subfolders.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
                        ForEach(subfolders) { f in
                            Button { section = .folder(f.id) } label: {
                                Label(f.name, systemImage: "folder.fill").lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .contextMenu { folderMenu(f) }
                            .dropDestination(for: String.self) { items, _ in drop(items, into: f.id) }
                        }
                    }
                }
                LazyVGrid(columns: columns, spacing: 28) { ForEach(docs) { card($0) } }
            }
            .padding(24)
        }
        .overlay {
            if docs.isEmpty, subfolders.isEmpty { empty }
        }
    }

    @ViewBuilder private var empty: some View {
        switch section {
        case .trash?: ContentUnavailableView("La papelera está vacía", systemImage: "trash")
        case .favorites?: ContentUnavailableView("Sin favoritos", systemImage: "star", description: Text("Mantén pulsado un cuaderno para marcarlo."))
        case .recents?: ContentUnavailableView("Nada reciente", systemImage: "clock")
        default:
            ContentUnavailableView {
                Label("Empieza a escribir", systemImage: "book.closed")
            } description: {
                Text("Crea un cuaderno o importa un PDF para anotarlo.")
            } actions: {
                Button("Crear cuaderno") { sheet = .new }.buttonStyle(.borderedProminent)
                Button("Importar PDF") { importing = true }
            }
        }
    }

    private func card(_ d: NotebookDocument) -> some View {
        Button {
            if d.trashedAt == nil { open(d.id) } else { sheet = .details(d.id) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverView(document: d).frame(height: 210)
                HStack(spacing: 4) {
                    Text(d.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                    if d.favorite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange) }
                }
                Text("\(d.pages.count) pág. · \(d.modified.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .draggable(d.id.uuidString)
        .contextMenu { documentMenu(d) }
    }

    @ViewBuilder private func documentMenu(_ d: NotebookDocument) -> some View {
        if d.trashedAt != nil {
            Button("Restaurar", systemImage: "arrow.uturn.backward") { library.restore(d.id) }
            Button("Eliminar para siempre", systemImage: "trash", role: .destructive) { library.purge([d.id]) }
        } else {
            OpenWindowButton(id: d.id)
            Button("Renombrar", systemImage: "pencil") { name = d.title; naming = .document(d.id) }
            Button("Portada y etiquetas", systemImage: "paintpalette") { sheet = .details(d.id) }
            Button(d.favorite ? "Quitar de favoritos" : "Favorito", systemImage: d.favorite ? "star.slash" : "star") { library.mutate(d.id) { $0.favorite.toggle() } }
            Button("Duplicar", systemImage: "plus.square.on.square") { Task { await library.duplicate(d.id) } }
            Menu("Mover a", systemImage: "folder") {
                Button("Raíz") { library.mutate(d.id) { $0.folderID = nil } }
                ForEach(library.folders) { f in Button(library.folders.path(to: f.id).map(\.name).joined(separator: " / ")) { library.mutate(d.id) { $0.folderID = f.id } } }
            }
            Button("Exportar cuaderno editable", systemImage: "square.and.arrow.up") {
                Task {
                    let store = library.store
                    library.flushAll()
                    if let u = await library.perform("Preparando cuaderno…", { () throws -> URL in
                        let u = try URL.temporary(named: d.title + ".scribo")
                        try Backup(store: store).exportDocument(d, to: u)
                        return u
                    }) { sheet = .share(u) }
                }
            }
            Divider()
            Button("Mover a la papelera", systemImage: "trash", role: .destructive) { library.trash(d.id) }.disabled(library.isOpen(d.id))
        }
    }

    private var results: some View {
        List {
            ForEach(found) { f in
                Section {
                    if f.hits.isEmpty { Button("Abrir cuaderno") { open(f.document.id) } }
                    ForEach(f.hits.prefix(20)) { h in
                        Button {
                            library.jump(to: PageRef(doc: f.document.id, page: h.page), words: query.split(whereSeparator: \.isWhitespace).map(String.init))
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Página \((f.document.pages.firstIndex { $0.id == h.page } ?? 0) + 1)").font(.caption).foregroundStyle(.secondary)
                                Text(h.snippet).foregroundStyle(.primary)
                            }
                        }
                    }
                } header: { Text(f.document.title) }
            }
        }
        .overlay { if found.isEmpty { ContentUnavailableView.search(text: query) } }
    }
}

private struct FolderNode: Identifiable {
    var folder: Folder
    var children: [FolderNode]?
    var id: UUID { folder.id }

    static func tree(_ all: [Folder], parent: UUID? = nil, depth: Int = 0) -> [FolderNode] {
        guard depth < 20 else { return [] }
        return all.children(of: parent).map { f in
            let c = tree(all, parent: f.id, depth: depth + 1)
            return FolderNode(folder: f, children: c.isEmpty ? nil : c)
        }
    }
}

struct OpenWindowButton: View {
    let id: UUID
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supported

    var body: some View {
        if supported { Button("Abrir en otra ventana", systemImage: "rectangle.split.2x1") { openWindow(id: "document", value: id) } }
    }
}

extension UTType {
    static let scribo = UTType(exportedAs: "app.scribo.notebook", conformingTo: .data)
}
