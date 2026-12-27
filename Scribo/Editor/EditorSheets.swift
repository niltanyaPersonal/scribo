import SwiftUI

// MARK: - Páginas

struct PageManager: View {
    @ObservedObject var session: DocumentSession
    let current: UUID?
    let go: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var filter = Filter.all
    private enum Filter { case all, bookmarks, deleted }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 20)], spacing: 22) {
                    if filter == .deleted {
                        ForEach(session.document.deletedPages) { d in
                            Button { session.mutate { $0.restorePage(d.id) } } label: { cell(d.info, label: "Restaurar") }.buttonStyle(.plain)
                        }
                    } else {
                        ForEach(Array(session.document.pages.enumerated()), id: \.element.id) { i, p in
                            if filter == .all || p.bookmarked { page(p, i) }
                        }
                    }
                }
                .padding(20)
            }
            .overlay {
                if filter == .deleted, session.document.deletedPages.isEmpty {
                    ContentUnavailableView("No hay páginas eliminadas", systemImage: "trash", description: Text("Se conservan 30 días."))
                } else if filter == .bookmarks, !session.document.pages.contains(where: \.bookmarked) {
                    ContentUnavailableView("Sin marcadores", systemImage: "bookmark")
                }
            }
            .navigationTitle("Páginas").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Mostrar", selection: $filter) {
                        Text("Todas").tag(Filter.all)
                        Text("Marcadores").tag(Filter.bookmarks)
                        Text("Eliminadas").tag(Filter.deleted)
                    }
                    .pickerStyle(.segmented).fixedSize()
                }
                ToolbarItem(placement: .confirmationAction) { Button("Hecho") { dismiss() } }
            }
        }
    }

    private func page(_ p: PageInfo, _ i: Int) -> some View {
        Button { go(p.id) } label: { cell(p, label: "\(i + 1)") }
            .buttonStyle(.plain)
            .draggable(p.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
                guard let id = items.first.flatMap(UUID.init(uuidString:)) else { return false }
                session.mutate { $0.movePage(id, to: p.id) }
                return true
            }
            .contextMenu {
                Button("Duplicar", systemImage: "plus.square.on.square") { session.duplicatePage(p.id); session.flush() }
                Button("Insertar página detrás", systemImage: "doc.badge.plus") {
                    // Misma plantilla que la página elegida; detrás de un PDF, papel en blanco del mismo tamaño.
                    session.mutate { $0.insertPages([PageInfo(size: p.size, template: p.template)], at: i + 1) }
                }
                Button(p.bookmarked ? "Quitar marcador" : "Marcar", systemImage: "bookmark") {
                    session.mutate { d in if let k = d.pages.firstIndex(where: { $0.id == p.id }) { d.pages[k].bookmarked.toggle() } }
                }
                Button("Eliminar", systemImage: "trash", role: .destructive) { session.mutate { $0.deletePage(p.id) } }
                    .disabled(session.document.pages.count < 2)
            }
    }

    private func cell(_ p: PageInfo, label: String) -> some View {
        VStack(spacing: 6) {
            PageThumbnail(page: p, doc: session.document.id, stamp: session.document.revision)
                .aspectRatio(p.size.width / max(1, p.size.height), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(p.id == current ? Color.accentColor : .secondary.opacity(0.3), lineWidth: p.id == current ? 3 : 1))
                .overlay(alignment: .topTrailing) { if p.bookmarked { Image(systemName: "bookmark.fill").foregroundStyle(.red).padding(6) } }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct AddPageView: View {
    @ObservedObject var session: DocumentSession
    let index: Int
    let added: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryModel
    @State private var template = PageTemplate()
    @State private var size = PaperSize.a4
    @State private var landscape = false
    @State private var custom: URL?
    @State private var place = 1
    @State private var count = 1
    @State private var sameSize = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Posición", selection: $place) {
                        Text("Antes de la actual").tag(0)
                        Text("Después de la actual").tag(1)
                        Text("Al final").tag(2)
                    }
                    Stepper("Cantidad: \(count)", value: $count, in: 1...50)
                    Toggle("Mismo tamaño que la página actual", isOn: $sameSize)
                }
                TemplateForm(template: $template, size: $size, landscape: $landscape, showsSize: !sameSize, customURL: $custom)
            }
            .navigationTitle("Añadir páginas").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Añadir", action: add) }
            }
            .onAppear {
                guard session.document.pages.indices.contains(index) else { return }
                let p = session.document.pages[index]
                template = p.pdf == nil ? p.template : PreferencesStore.shared.value.template
            }
        }
    }

    private func add() {
        let d = session.document
        var t = template
        if let custom, t.kind == .custom {
            guard let c = importTemplate(custom, session, library) else { return }
            t.custom = c
        }
        let s = sameSize && d.pages.indices.contains(index) ? d.pages[index].size
            : landscape ? CGSize(width: size.size.height, height: size.size.width) : size.size
        let at = place == 0 ? index : place == 1 ? index + 1 : d.pages.count
        session.mutate { $0.insertPages((0..<count).map { _ in PageInfo(size: s, template: t) }, at: at) }
        dismiss()
        added(at)
    }
}

@MainActor
private func importTemplate(_ url: URL, _ session: DocumentSession, _ library: LibraryModel) -> AssetPage? {
    do {
        return AssetPage(asset: try session.store.addAsset(copying: url, ext: url.pathExtension.lowercased(), doc: session.document.id))
    } catch {
        library.message = error.localizedDescription
        return nil
    }
}

struct ChangeTemplate: View {
    @ObservedObject var session: DocumentSession
    let page: PageInfo
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryModel
    @State private var template = PageTemplate()
    @State private var size = PaperSize.a4
    @State private var landscape = false
    @State private var custom: URL?
    @State private var everywhere = false

    var body: some View {
        NavigationStack {
            Form {
                TemplateForm(template: $template, size: $size, landscape: $landscape, showsSize: false, customURL: $custom)
                Section { Toggle("Aplicar a todas las páginas", isOn: $everywhere) } footer: { Text("Tus apuntes no cambian; las páginas de PDF se conservan como están.") }
            }
            .navigationTitle("Plantilla").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Aplicar") {
                        var t = template
                        if let custom, t.kind == .custom {
                            guard let c = importTemplate(custom, session, library) else { return }
                            t.custom = c
                        }
                        session.mutate { d in
                            for i in d.pages.indices where d.pages[i].pdf == nil && (everywhere || d.pages[i].id == page.id) { d.pages[i].template = t }
                        }
                        dismiss()
                    }
                }
            }
            .onAppear { template = page.template }
        }
    }
}

// MARK: - Buscar y texto reconocido

struct DocumentSearch: View {
    let session: DocumentSession
    /// Página y palabras que resaltar en ella.
    let go: (UUID, [String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var index = TextIndex()

    var body: some View {
        let hits = index.search(query, order: session.document.pages.map(\.id))
        NavigationStack {
            List(hits) { h in
                Button { go(h.page, query.split(whereSeparator: \.isWhitespace).map(String.init)) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Página \((session.document.pages.firstIndex { $0.id == h.page } ?? 0) + 1)").font(.caption).foregroundStyle(.secondary)
                        Text(h.snippet).foregroundStyle(.primary)
                    }
                }
            }
            .overlay {
                if query.isEmpty { ContentUnavailableView("Busca en este cuaderno", systemImage: "magnifyingglass", description: Text("Incluye PDF, texto y escritura reconocida.")) }
                else if hits.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Buscar").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
            .task {
                index = session.index()
                await session.recognizePending()
                session.flush()
                index = session.index()
            }
        }
    }
}

struct RecognizedText: View {
    @ObservedObject var session: DocumentSession
    let page: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var original: PageText?

    var body: some View {
        NavigationStack {
            Group {
                if original == nil { ProgressView("Reconociendo…") } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Corrige lo que haga falta: la búsqueda usará tu versión.").font(.footnote).foregroundStyle(.secondary)
                        TextEditor(text: $text).font(.body)
                            .overlay { if text.isEmpty { Text("No se ha reconocido escritura en esta página.").foregroundStyle(.secondary).allowsHitTesting(false) } }
                    }
                    .padding()
                }
            }
            .navigationTitle("Texto reconocido").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Copiar", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
                    if original?.corrected != nil { Button("Descartar corrección") { session.setCorrection(nil, page: page); dismiss() } }
                    Button("Guardar") { if text != original?.handwriting { session.setCorrection(text, page: page) }; dismiss() }
                }
            }
            .task {
                await session.recognizePending()
                session.flush()
                let t = session.index()[page]
                text = t.handwriting
                original = t
            }
        }
    }
}

// MARK: - Pegatinas

struct StickerPicker: View {
    let model: EditorModel
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    static let emoji = ["⭐️", "❗️", "❓", "✅", "❌", "💡", "📌", "⚠️", "🔥", "🎯", "⏰", "📅", "🧪", "🧮", "📐", "🔬", "🌍", "🏛️", "❤️", "👍"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 54))], spacing: 12) {
                        ForEach(Self.emoji, id: \.self) { e in
                            Button { insertEmoji(e) } label: { Text(e).font(.system(size: 36)) }.buttonStyle(.plain)
                        }
                    }
                    Text("Mis pegatinas").font(.headline)
                    if library.stickers.isEmpty { Text("Selecciona algo con el lazo y elige «Guardar como pegatina».").font(.footnote).foregroundStyle(.secondary) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110))], spacing: 16) {
                        ForEach(library.stickers) { s in
                            Button { insert(s) } label: { StickerThumb(element: s, store: library.store).frame(height: 90) }
                                .buttonStyle(.plain)
                                .contextMenu { Button("Eliminar", systemImage: "trash", role: .destructive) { library.setStickers(library.stickers.filter { $0.id != s.id }) } }
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle("Pegatinas").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
        }
    }

    private func insertEmoji(_ e: String) {
        guard let p = model.currentPage else { return }
        let t = TextContent(text: e, size: 48)
        model.controller?.insert(PageElement(center: .zero, size: CGSize(width: 72, height: TextStyle.height(t, width: 72)), kind: .text(t)), on: p.id, centered: true)
        dismiss()
    }

    private func insert(_ s: PageElement) {
        guard let p = model.currentPage else { return }
        library.attempt {
            try model.session.store.copyAssets(s.assets, from: LibraryStore.stickersID, to: model.session.document.id)
            model.controller?.insert(s, on: p.id, centered: true, keepGroup: true)
        }
        dismiss()
    }
}

private struct StickerThumb: View {
    let element: PageElement
    let store: LibraryStore
    @State private var image: UIImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 10).fill(.white)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFit().padding(8) } }
            .task(id: element.id) {
                let e = element, loader = AssetLoader(doc: LibraryStore.stickersID, store: store)
                image = await Task.detached {
                    var c = e
                    c.center = CGPoint(x: e.size.width / 2, y: e.size.height / 2)
                    let page = PageInfo(size: e.size, template: PageTemplate(kind: .blank))
                    return PageRenderer.image(page, PageState(elements: [c]), loader, scale: min(3, 300 / max(e.size.width, e.size.height, 1)))
                }.value
            }
    }
}

// MARK: - Recorte

struct CropView: View {
    let image: UIImage
    @State var crop: CGRect
    let done: (CGRect) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: CGRect?

    var body: some View {
        NavigationStack {
            GeometryReader { g in
                let k = min((g.size.width - 40) / image.size.width, (g.size.height - 40) / image.size.height)
                let size = CGSize(width: image.size.width * k, height: image.size.height * k)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image).resizable().frame(width: size.width, height: size.height)
                    Path { p in
                        p.addRect(CGRect(origin: .zero, size: size))
                        p.addRect(pixels(size))
                    }
                    .fill(.black.opacity(0.5), style: FillStyle(eoFill: true))
                    Rectangle().stroke(.white, lineWidth: 2).contentShape(Rectangle())
                        .frame(width: crop.width * size.width, height: crop.height * size.height)
                        .offset(x: crop.minX * size.width, y: crop.minY * size.height)
                        .gesture(drag(size) { r, d in r.offsetBy(dx: min(max(d.width, -r.minX), 1 - r.maxX), dy: min(max(d.height, -r.minY), 1 - r.maxY)) })
                    ForEach(0..<4, id: \.self) { i in
                        let right = i % 2 == 1, low = i > 1
                        Circle().fill(.white).frame(width: 18, height: 18).shadow(radius: 2).padding(13).contentShape(Rectangle())
                            .offset(x: (right ? crop.maxX : crop.minX) * size.width - 22, y: (low ? crop.maxY : crop.minY) * size.height - 22)
                            .gesture(drag(size) { r, d in corner(r, d, right, low) })
                    }
                }
                .frame(width: size.width, height: size.height)
                .position(x: g.size.width / 2, y: g.size.height / 2)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Recortar").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("Restablecer") { crop = CGRect(x: 0, y: 0, width: 1, height: 1) } }
                ToolbarItem(placement: .confirmationAction) { Button("Aplicar") { done(crop); dismiss() } }
            }
        }
    }

    private func pixels(_ s: CGSize) -> CGRect { CGRect(x: crop.minX * s.width, y: crop.minY * s.height, width: crop.width * s.width, height: crop.height * s.height) }

    private func drag(_ size: CGSize, _ body: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(coordinateSpace: .global)
            .onChanged { v in
                let r = start ?? crop
                start = r
                crop = body(r, CGSize(width: v.translation.width / size.width, height: v.translation.height / size.height))
            }
            .onEnded { _ in start = nil }
    }

    private func corner(_ r: CGRect, _ d: CGSize, _ right: Bool, _ low: Bool) -> CGRect {
        let least: CGFloat = 0.05
        var x0 = r.minX, x1 = r.maxX, y0 = r.minY, y1 = r.maxY
        if right { x1 = min(1, max(x0 + least, x1 + d.width)) } else { x0 = max(0, min(x1 - least, x0 + d.width)) }
        if low { y1 = min(1, max(y0 + least, y1 + d.height)) } else { y0 = max(0, min(y1 - least, y0 + d.height)) }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
