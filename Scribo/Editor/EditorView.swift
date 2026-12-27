import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Abre la sesión del cuaderno, o explica por qué no puede.
struct EditorLoader: View {
    let id: UUID
    /// `nil` en una ventana propia, que se cierra como cualquier otra.
    let close: (() -> Void)?
    @EnvironmentObject private var library: LibraryModel
    @State private var model: EditorModel?
    @State private var busy = false

    var body: some View {
        // Con un Group vacío, SwiftUI no llama a onAppear y el cuaderno no se abriría nunca.
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if let model {
                EditorView(model: model, session: model.session, close: close)
            } else if library.documents[id] == nil {
                ContentUnavailableView("Este cuaderno ya no existe", systemImage: "book.closed")
            } else if busy {
                ContentUnavailableView {
                    Label("Abierto en otra ventana", systemImage: "rectangle.on.rectangle")
                } description: {
                    Text("Para proteger tus apuntes, cada cuaderno se edita en una sola ventana.")
                } actions: { Button("Reintentar", action: load) }
            }
        }
        .toolbar { if model == nil, let close { ToolbarItem(placement: .topBarLeading) { Button("Biblioteca", action: close) } } }
        .onAppear(perform: load)
        .onDisappear {
            model?.controller?.endText()
            if let s = model?.session { Recorder.shared.close(s.document.id); library.close(s) }
            model = nil
        }
    }

    private func load() {
        guard model == nil else { return }
        if let s = library.open(id) { model = EditorModel(session: s); busy = false } else { busy = true }
    }
}

struct EditorRepresentable: UIViewControllerRepresentable {
    let model: EditorModel
    func makeUIViewController(context: Context) -> EditorViewController { EditorViewController(model: model) }
    func updateUIViewController(_ c: EditorViewController, context: Context) {}
}

struct EditorView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var session: DocumentSession
    let close: (() -> Void)?
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var prefs: PreferencesStore
    @State private var sheet: Sheet?
    @State private var photo: PhotosPickerItem?
    @State private var choosingPhoto = false
    @State private var choosingFile = false
    @ObservedObject private var recorder = Recorder.shared
    @ObservedObject private var work = AssistantJobs.shared
    @ObservedObject private var study = StudyModel.shared
    @Environment(\.scenePhase) private var phase
    @State private var autoPaused = false

    private enum Sheet: Identifiable {
        case pages, search, text, stickers, settings, addPage, template
        case crop(UUID), share(URL)
        case smart(UUID?, SmartContent.Kind), assistant(AssistantInput, UUID?), calculator, recordings
        case cover, cards, index, link, elements
        case help(UUID, Int), exam(UUID)
        var id: String {
            switch self {
            case .pages: return "pages"
            case .search: return "search"
            case .text: return "text"
            case .stickers: return "stickers"
            case .settings: return "settings"
            case .addPage: return "add"
            case .template: return "template"
            case .crop(let e): return e.uuidString
            case .share(let u): return u.path
            case .smart(let e, _): return "smart" + (e?.uuidString ?? "")
            case .assistant(let i, _): return i.id.uuidString
            case .cover: return "cover"
            case .cards: return "cards"
            case .index: return "index"
            case .link: return "link"
            case .elements: return "elements"
            case .calculator: return "calculator"
            case .help(let e, let n): return "help\(n)" + e.uuidString
            case .exam(let e): return "exam" + e.uuidString
            case .recordings: return "recordings"
            }
        }
    }

    var body: some View {
        EditorRepresentable(model: model)
            .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
            // El controlador ya gestiona el teclado.
            .ignoresSafeArea(.keyboard)
            .overlay(alignment: toolbarAlignment) {
                if !model.readOnly, !model.chromeHidden { ToolStrip(model: model, insert: insertMenu).padding(10) }
            }
            .overlay(alignment: .bottom) { contextBar.padding(.bottom, model.magnifier ? 320 : prefs.value.toolbar == .bottom ? 78 : 14) }
            .overlay(alignment: .top) {
                Group {
                    if let h = model.hint {
                        Text(h).font(.footnote).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule())
                            .task(id: h) { try? await Task.sleep(nanoseconds: 3_500_000_000); if !Task.isCancelled { model.hint = nil } }
                    }
                }
                .padding(.top, prefs.value.toolbar == .top && !model.chromeHidden && !model.readOnly ? 74 : 14)
            }
            .overlay(alignment: prefs.value.leftHanded ? .bottomLeading : .bottomTrailing) { pageBadge }
            // En la esquina libre: arriba taparía el enunciado.
            .overlay(alignment: prefs.value.leftHanded ? .bottomTrailing : .bottomLeading) {
                if let e = running {
                    ExamBar(exam: e, blank: { blank(e) }, help: { model.controller?.endText(); sheet = .help(e.id, question(e)) }) { finish(e) }.padding(14).padding(.bottom, model.magnifier ? 306 : 0)
                }
            }
            .navigationTitle(session.document.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { topBar }
            .toolbar(model.chromeHidden ? .hidden : .visible, for: .navigationBar)
            .statusBarHidden(model.chromeHidden)
            .background { shortcuts }
            .sheet(item: $sheet) { sheetContent($0) }
            .onAppear(perform: jump)
            // Salir del cuaderno o de la app deja el examen a medias: el reloj solo cuenta mientras se está en él.
            .onAppear { if let e = running { study.change(e.id) { $0.resume() } } }
            .onDisappear { if let e = running { study.change(e.id) { $0.pause() } } }
            .onChange(of: phase) { _, p in
                guard let e = running else { return }
                if p == .background, e.paused == nil { autoPaused = true; study.change(e.id) { $0.pause() } }
                if p == .active, autoPaused { autoPaused = false; study.change(e.id) { $0.resume() } }
            }
            .onChange(of: library.jumpRequest) { jump() }
            .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task {
                    guard let d = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: d) else {
                        model.notice = "No se ha podido leer la foto."
                        return
                    }
                    model.controller?.insertImage(image)
                }
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image, .pdf]) { r in
                guard case .success(let url) = r else { return }
                insertFile(url)
            }
            .alert("Aviso", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
                Button("Entendido", role: .cancel) {}
            } message: { Text(model.notice ?? "") }
    }

    private var toolbarAlignment: Alignment {
        switch prefs.value.toolbar {
        case .top: return .top
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }

    // MARK: Barra superior

    @ToolbarContentBuilder private var topBar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            if let close {
                Button("Biblioteca", systemImage: "chevron.left") { model.controller?.endText(); close() }
            }
            Button("Páginas", systemImage: "square.grid.2x2") { session.flush(); sheet = .pages }
            Button("Buscar", systemImage: "magnifyingglass") { sheet = .search }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if recorder.recording?.doc == session.document.id {
                Button("Grabando", systemImage: "record.circle.fill") { sheet = .recordings }.tint(.red)
            }
            assistantStatus
            if session.saveError != nil {
                Button("Sin guardar", systemImage: "exclamationmark.triangle.fill") { model.notice = session.saveError }.tint(.red)
            }
            Button("Deshacer", systemImage: "arrow.uturn.backward") { model.controller?.undo() }.disabled(!session.canUndo || model.readOnly)
            Button("Rehacer", systemImage: "arrow.uturn.forward") { model.controller?.redo() }.disabled(!session.canRedo || model.readOnly)
            Button(model.readOnly ? "Editar" : "Solo lectura", systemImage: model.readOnly ? "pencil.slash" : "eye") { model.readOnly.toggle() }
            Button("Marcador", systemImage: model.currentPage?.bookmarked == true ? "bookmark.fill" : "bookmark") {
                guard let id = model.currentPage?.id else { return }
                session.mutate { d in if let i = d.pages.firstIndex(where: { $0.id == id }) { d.pages[i].bookmarked.toggle() } }
            }
            Button("Añadir página", systemImage: "doc.badge.plus") { sheet = .addPage }.disabled(model.readOnly)
            moreMenu
        }
    }

    /// Respuestas del asistente en marcha o por leer.
    @ViewBuilder private var assistantStatus: some View {
        let mine = work.entries.filter { $0.doc == session.document.id }
        if !mine.isEmpty {
            Menu {
                ForEach(mine.reversed()) { e in
                    Button(e.job.name + (e.isRunning ? "…" : e.seen ? "" : " (nueva)"), systemImage: e.job.symbol) { sheet = .assistant(e.input, e.id) }
                }
            } label: {
                if mine.contains(where: \.isRunning) { ProgressView().accessibilityLabel("El asistente está trabajando") }
                else { Label("Respuestas del asistente", systemImage: "sparkles").symbolVariant(mine.contains { !$0.seen } ? .fill : .none).foregroundStyle(mine.contains { !$0.seen } ? Color.orange : .accentColor) }
            }
        }
    }

    private func finish(_ e: Exam) {
        model.controller?.endText()
        session.flush()
        study.finish(e.id)
        sheet = .exam(e.id)
    }

    private var running: Exam? { study.data.exams.first { $0.isRunning && $0.notebook == session.document.id } }

    /// Ejercicio al que pertenece la página que se está viendo.
    private func question(_ e: Exam) -> Int {
        let starts = e.questions.map { q in session.document.pages.firstIndex { $0.id == q.sheet } ?? .max }
        return starts.lastIndex { $0 <= model.pageIndex } ?? 0
    }
    private func blank(_ e: Exam) -> Int {
        model.controller?.endText()
        let sheets = Set(e.questions.compactMap(\.sheet))
        return e.questions.filter { q in
            guard let i = session.document.pages.firstIndex(where: { $0.id == q.sheet }) else { return true }
            return ([session.document.pages[i]] + session.document.pages[(i + 1)...].prefix { !sheets.contains($0.id) }).allSatisfy { p in
                let s = session.state(p.id)
                return s.drawing.strokes.isEmpty && s.elements.allSatisfy(\.locked)
            }
        }.count
    }

    private func jump() {
        guard let j = library.jumpRequest, j.ref.doc == session.document.id else { return }
        library.jumpRequest = nil
        sheet = nil
        Task {
            // El lienzo necesita estar colocado antes de moverse.
            try? await Task.sleep(nanoseconds: 350_000_000)
            await model.controller?.reveal(j.words, on: j.ref.page)
        }
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button("Compartir cuaderno en PDF", systemImage: "square.and.arrow.up") { export(session.document.pages) }
                Button("Compartir esta página en PDF", systemImage: "doc") { export(model.currentPage.map { [$0] } ?? []) }
                Button("Compartir esta página como imagen", systemImage: "photo") { exportImage() }
            }
            Section {
                Toggle("Ventana ampliada", systemImage: "plus.magnifyingglass", isOn: $model.magnifier).disabled(model.readOnly)
                Toggle("Regla", systemImage: "ruler", isOn: $model.ruler).disabled(model.readOnly)
                Toggle("Modo diagrama", systemImage: "flowchart", isOn: $model.diagram).disabled(model.readOnly)
                Button("Ajustar al ancho", systemImage: "arrow.left.and.right") { model.controller?.fitWidth() }
                Button("Ocultar barras", systemImage: "rectangle.expand.vertical") { model.chromeHidden = true }
            }
            Section {
                Button("Tapar para repasar", systemImage: "rectangle.dashed") { sheet = .cover }
                Button("Tarjetas de repaso", systemImage: "rectangle.on.rectangle.angled") { sheet = .cards }
                Button("Índice", systemImage: "list.bullet.indent") { sheet = .index }
            }
            Section {
                Button("Asistente de la página", systemImage: "sparkles") { assist() }.disabled(model.readOnly)
                Button("Grabaciones", systemImage: "waveform") { sheet = .recordings }
                Button("Texto reconocido", systemImage: "text.viewfinder") { sheet = .text }
                Button("Cambiar plantilla", systemImage: "squareshape.split.3x3") { sheet = .template }.disabled(model.readOnly || model.currentPage?.pdf != nil)
                FlowPicker(flow: Binding(get: { session.document.flow }, set: { f in session.mutate { $0.flow = f }; model.controller?.flowChanged() }))
            }
            OpenWindowMenu(current: session.document.id)
            Button("Ajustes", systemImage: "gearshape") { sheet = .settings }
        } label: { Label("Más", systemImage: "ellipsis.circle") }
    }

    private var insertMenu: AnyView {
        AnyView(Menu {
            Button("Foto", systemImage: "photo.on.rectangle") { choosingPhoto = true }
            Button("Archivo (imagen o PDF)", systemImage: "folder") { choosingFile = true }
            Button("Pegatinas", systemImage: "face.smiling") { sheet = .stickers }
            Button("Pegar", systemImage: "doc.on.clipboard") { model.controller?.paste() }
            Section("Estudio") {
                Button("Gráfica", systemImage: "chart.xyaxis.line") { sheet = .smart(nil, .graph(GraphContent())) }
                Button("Tabla de datos", systemImage: "tablecells") { sheet = .smart(nil, .table(TableContent(text: "x;y\n0;0\n1;2\n2;4"))) }
                Button("Tabla periódica", systemImage: "atom") { sheet = .elements }
                Button("Enlace a otra página", systemImage: "link") { sheet = .link }
                Button("Fórmula", systemImage: "x.squareroot") { sheet = .smart(nil, .formula(FormulaContent())) }
                Button("Calculadora", systemImage: "plus.forwardslash.minus") { sheet = .calculator }
                Button("Bloque de código", systemImage: "chevron.left.forwardslash.chevron.right") { sheet = .smart(nil, .code(CodeContent())) }
                Button("Línea de tiempo", systemImage: "calendar.day.timeline.left") { sheet = .smart(nil, .timeline(OutlineContent())) }
                Button("Mapa conceptual", systemImage: "point.3.connected.trianglepath.dotted") { sheet = .smart(nil, .map(OutlineContent())) }
                Button("Grabar la clase", systemImage: "waveform") { sheet = .recordings }
            }
        } label: { Image(systemName: "plus.circle").frame(width: 36, height: 36) }.accessibilityLabel("Insertar"))
    }

    // MARK: Contexto

    @ViewBuilder private var contextBar: some View {
        if model.editingText != nil {
            TextBar(model: model)
        } else if let s = model.selection {
            SelectionBar(model: model, info: s, crop: { sheet = .crop($0) }, edit: { sheet = .smart($0, $1.kind) }, assist: assist)
        } else if model.chromeHidden {
            Button("Mostrar barras", systemImage: "rectangle.compress.vertical") { model.chromeHidden = false }
                .buttonStyle(.bordered).labelStyle(.iconOnly).background(.regularMaterial, in: Capsule())
        }
    }

    @ViewBuilder private var pageBadge: some View {
        if !model.magnifier, !model.chromeHidden {
            HStack(spacing: 2) {
                if session.document.flow == .paged {
                    Button { model.controller?.go(to: model.pageIndex - 1) } label: { Image(systemName: "chevron.left").frame(width: 32, height: 32) }
                        .disabled(model.pageIndex == 0).accessibilityLabel("Página anterior")
                }
                Text("\(model.pageIndex + 1) / \(session.document.pages.count)").font(.footnote.monospacedDigit()).padding(.horizontal, 6)
                if session.document.flow == .paged {
                    Button { model.controller?.go(to: model.pageIndex + 1) } label: { Image(systemName: "chevron.right").frame(width: 32, height: 32) }
                        .disabled(model.pageIndex >= session.document.pages.count - 1).accessibilityLabel("Página siguiente")
                }
            }
            .padding(6).background(.regularMaterial, in: Capsule()).padding(14)
        }
    }

    /// Atajos de teclado físico.
    private var shortcuts: some View {
        Group {
            Button("") { model.controller?.undo() }.keyboardShortcut("z")
            Button("") { model.controller?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            if model.selection != nil {
                Button("") { model.controller?.copySelection() }.keyboardShortcut("c")
                Button("") { model.controller?.copySelection(cut: true) }.keyboardShortcut("x")
                Button("") { model.controller?.deleteSelection() }.keyboardShortcut(.delete, modifiers: [])
            }
            Button("") { model.controller?.paste() }.keyboardShortcut("v")
        }
        .disabled(model.readOnly || model.editingText != nil)
        .opacity(0).accessibilityHidden(true)
    }

    // MARK: Hojas

    @ViewBuilder private func sheetContent(_ s: Sheet) -> some View {
        switch s {
        case .pages: PageManager(session: session, current: model.currentPage?.id) { go($0) }
        case .search: DocumentSearch(session: session) { page, words in
            sheet = nil
            Task { await model.controller?.reveal(words, on: page) }
        }
        case .cover: if let p = model.currentPage { CoverSheet(session: session, page: p) }
        case .cards: if let p = model.currentPage { CardMaker(session: session, page: p.id) }
        case .index: IndexSheet(session: session, go: go) { list in sheet = nil; model.controller?.insertIndex(list) }
        case .link: LinkPicker(current: session.document.id) { model.controller?.insertSmart(SmartRenderer.make(.link($0))) }
        case .elements: PeriodicTableView(insert: { model.controller?.insertText($0) }, insertBlank: { model.controller?.insertImage($0) })
        case .text: if let p = model.currentPage { RecognizedText(session: session, page: p.id) }
        case .stickers: StickerPicker(model: model)
        case .settings: SettingsView()
        case .addPage:
            AddPageView(session: session, index: model.pageIndex) { i in DispatchQueue.main.async { model.controller?.go(to: i) } }
        case .template: if let p = model.currentPage { ChangeTemplate(session: session, page: p) }
        case .crop(let id):
            if let i = model.controller?.selectedImage, i.element.id == id, let image = session.loader.image(i.content.asset, maxPixel: 2048) {
                CropView(image: image, crop: i.content.crop) { model.controller?.crop(id, to: $0) }
            }
        case .share(let url): ShareSheet(items: [url])
        case .smart(let id, let kind):
            SmartEditor(kind: kind, isNew: id == nil) { c in
                if let id { model.controller?.updateSmart(id, c) } else { model.controller?.insertSmart(c) }
            }
        case .assistant(let input, let job): AssistantSheet(model: model, input: input, current: job)
        case .calculator:
            CalculatorView(insert: { model.controller?.insertText($0) }, graph: { f in
                var g = GraphContent()
                g.functions[0].text = f
                sheet = .smart(nil, .graph(g))
            })
        case .help(let e, let n): ExamHelpSheet(id: e, number: n)
        case .exam(let e): NavigationStack { ExamDetail(id: e) { sheet = nil }.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { sheet = nil } } } }
        case .recordings: RecordingsView(model: model, session: session) { sheet = .assistant($0, nil) }
        }
    }

    private func assist() { Task { if let i = await model.controller?.assistantInput() { sheet = .assistant(i, nil) } } }

    private func go(_ page: UUID) {
        sheet = nil
        if let i = session.document.pages.firstIndex(where: { $0.id == page }) { model.controller?.go(to: i, animated: false) }
    }

    private func export(_ pages: [PageInfo]) {
        model.controller?.endText()
        session.flush()
        let doc = session.document, loader = session.loader
        Task {
            if let u = await library.perform("Generando PDF…", { try PDFService.exportPDF(doc, pages: pages, loader: loader) }) { sheet = .share(u) }
        }
    }

    private func exportImage() {
        guard let page = model.currentPage else { return }
        model.controller?.endText()
        session.flush()
        let doc = session.document, loader = session.loader
        Task {
            if let u = await library.perform("Generando imagen…", { try PDFService.exportImage(doc, page: page, loader: loader) }) { sheet = .share(u) }
        }
    }

    private func insertFile(_ url: URL) {
        if url.pathExtension.lowercased() == "pdf" {
            Task { await library.insertPDF(url, into: session, at: model.pageIndex + 1) }
            return
        }
        guard let data = try? url.withAccess({ try Data(contentsOf: $0) }), let image = UIImage(data: data) else {
            model.notice = "No se ha podido leer la imagen."
            return
        }
        model.controller?.insertImage(image)
    }
}

private struct OpenWindowMenu: View {
    let current: UUID
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supported

    var body: some View {
        if supported {
            Menu("Abrir otro cuaderno al lado", systemImage: "rectangle.split.2x1") {
                ForEach(library.list(.recents).filter { $0.id != current }.prefix(12)) { d in
                    Button(d.title) { openWindow(id: "document", value: d.id) }
                }
            }
        }
    }
}
