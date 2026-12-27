import PencilKit
import SwiftUI

/// Un cuaderno abierto. Única vía para modificarlo mientras lo está: concentra páginas en memoria,
/// deshacer y autoguardado. El disco se toca siempre en `io`, fuera del hilo principal.
@MainActor
final class DocumentSession: ObservableObject {
    @Published private(set) var document: NotebookDocument
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var saveError: String?

    let loader: AssetLoader
    let store: LibraryStore
    private unowned let library: LibraryModel

    private var states: [UUID: PageState] = [:]
    /// Páginas ilegibles: se muestran con aviso y no se pueden editar, para no pisar lo que quede en disco.
    private(set) var damaged: Set<UUID> = []
    private var history = History<PageState>()
    private var dirtyPages: Set<UUID> = []
    private var dirtyDocument = false
    private var saveTask: Task<Void, Never>?
    private var recognizeTask: Task<Void, Never>?
    private var toRecognize: Set<UUID> = []
    private let io: DispatchQueue

    /// Avisa al editor de que una página ha cambiado por algo ajeno a su lienzo.
    var onExternalChange: ((UUID) -> Void)?
    /// Avisa al editor de que ha cambiado la lista de páginas.
    var onPagesChange: (() -> Void)?

    init(document: NotebookDocument, library: LibraryModel) {
        self.document = document
        self.library = library
        store = library.store
        loader = AssetLoader(doc: document.id, store: library.store)
        // Con prioridad baja, el sistema puede aplazar el guardado cuando el iPad está ocupado.
        io = DispatchQueue(label: "scribo.io.\(document.id.uuidString)", qos: .userInitiated)
    }

    // MARK: Páginas en memoria

    func state(_ page: UUID) -> PageState {
        if let s = states[page] { return s }
        do {
            let c = try store.loadPage(document.id, page)
            let s = PageState(drawing: try PKDrawing.decode(c.drawing), elements: c.elements)
            states[page] = s
            return s
        } catch {
            damaged.insert(page)
            return PageState()
        }
    }

    /// Descarga de memoria lo que no se ve y ya está guardado.
    func trim(keeping visible: Set<UUID>) {
        guard states.count > visible.count + 12 else { return }
        states = states.filter { visible.contains($0.key) || dirtyPages.contains($0.key) }
    }

    /// - Parameter fromCanvas: el lienzo ya muestra el cambio y no hay que devolvérselo.
    func update(_ page: UUID, to new: PageState, undoable: Bool = true, fromCanvas: Bool = false) {
        let old = state(page)
        guard new != old, !damaged.contains(page) else { return }
        states[page] = new
        if undoable { history.record(page: page, before: old, after: new) }
        changed(page)
        if !fromCanvas { onExternalChange?(page) }
    }

    private func changed(_ page: UUID) {
        dirtyPages.insert(page)
        toRecognize.insert(page)
        refreshHistoryFlags()
        scheduleSave()
        scheduleRecognition()
    }

    private func refreshHistoryFlags() {
        if canUndo != history.canUndo { canUndo = history.canUndo }
        if canRedo != history.canRedo { canRedo = history.canRedo }
    }

    /// Devuelve la página afectada para poder llevar al usuario hasta ella.
    @discardableResult func undo() -> UUID? { step(history.undo()) }
    @discardableResult func redo() -> UUID? { step(history.redo()) }

    private func step(_ s: (page: UUID, state: PageState)?) -> UUID? {
        guard let s else { return nil }
        states[s.page] = s.state
        changed(s.page)
        onExternalChange?(s.page)
        return s.page
    }

    // MARK: Metadatos

    func mutate(_ body: (inout NotebookDocument) -> Void) {
        var d = document
        body(&d)
        guard d != document else { return }
        let pagesChanged = d.pages != document.pages
        let kept = Set(d.pages.map(\.id))
        for p in document.pages where !kept.contains(p.id) { history.forget(page: p.id) }
        refreshHistoryFlags()
        document = d
        dirtyDocument = true
        library.sessionDidChange(d)
        scheduleSave()
        if pagesChanged { onPagesChange?() }
    }

    func duplicatePage(_ id: UUID) {
        guard let i = document.pages.firstIndex(where: { $0.id == id }), !damaged.contains(id) else { return }
        var copy = document.pages[i]
        copy.id = UUID()
        copy.bookmarked = false
        states[copy.id] = state(id)
        dirtyPages.insert(copy.id)
        toRecognize.insert(copy.id)
        mutate { $0.insertPages([copy], at: i + 1) }
        scheduleRecognition()
    }

    // MARK: Guardado

    /// Como mucho un segundo después del primer cambio pendiente. No se reinicia con cada trazo:
    /// escribir sin parar no puede retrasar el guardado indefinidamente.
    private func scheduleSave(after seconds: Double = 1) {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private func save() {
        saveTask?.cancel()
        saveTask = nil
        guard dirtyDocument || !dirtyPages.isEmpty else { return }
        document.touch()
        library.sessionDidChange(document)
        let doc = document, store = store
        let pages = dirtyPages.compactMap { id in states[id].map { (id, $0) } }
        dirtyPages.removeAll()
        dirtyDocument = false
        io.async { [weak self] in
            var failure: Error?
            do {
                for (id, s) in pages {
                    try store.savePage(PageContent(drawing: s.drawing.dataRepresentation(), elements: s.elements), doc: doc.id, page: id)
                }
                try store.saveDocument(doc)
            } catch { failure = error }
            let ids = pages.map(\.0), outcome = failure
            DispatchQueue.main.async { self?.finishSave(ids, outcome) }
        }
    }

    private func finishSave(_ pages: [UUID], _ failure: Error?) {
        guard let failure else {
            if saveError != nil { saveError = nil }
            return
        }
        // Lo que no se ha podido escribir sigue pendiente y en memoria; se reintenta.
        dirtyPages.formUnion(pages)
        dirtyDocument = true
        saveError = failure.localizedDescription
        scheduleSave(after: 5)
    }

    /// Guarda y espera a que termine. Se usa al cerrar, exportar o pasar a segundo plano.
    func flush() {
        save()
        io.sync {}
    }

    // MARK: Texto e índice

    func index() -> TextIndex { store.loadIndex(document.id) }

    func setCorrection(_ text: String?, page: UUID) {
        updateIndex { $0[page].corrected = text }
    }

    private func updateIndex(_ body: @escaping (inout TextIndex) -> Void) {
        let store = store, id = document.id
        io.async {
            var i = store.loadIndex(id)
            body(&i)
            try? store.saveIndex(i, doc: id)
            DispatchQueue.main.async { LibraryModel.shared.indexDidChange(id, i) }
        }
    }

    /// El reconocimiento espera a una pausa de 4 s: nunca compite con la escritura.
    private func scheduleRecognition() {
        recognizeTask?.cancel()
        recognizeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.recognizePending()
        }
    }

    func recognizePending() async {
        let prefs = PreferencesStore.shared.value
        for page in toRecognize {
            guard !Task.isCancelled else { return }
            guard let info = document.pages.first(where: { $0.id == page }) else { toRecognize.remove(page); continue }
            let s = state(page)
            let typed = s.elements.map(\.plainText).filter { !$0.isEmpty }.joined(separator: "\n")
            guard prefs.recognize else {
                updateIndex { $0[page].typed = typed; $0[page].stale = true }
                toRecognize.remove(page)
                continue
            }
            let result = await RecognitionService.shared.recognize(info, s, loader, languages: prefs.languages)
            guard !Task.isCancelled else { return }
            updateIndex {
                $0[page].typed = typed
                $0[page].recognized = result.text
                $0[page].engine = result.engine
                $0[page].stale = false
            }
            // Si se ha escrito mientras tanto, `changed` ha cancelado esta tarea y la página sigue pendiente.
            toRecognize.remove(page)
        }
    }
}
