import PencilKit
import UIKit

/// Muestra el cuaderno y traduce gestos en cambios de `DocumentSession`.
///
/// Las páginas se colocan en `content` a escala real. Durante el pellizco se transforma `content` (fluido) y al
/// soltar se vuelve a maquetar a la nueva escala (nítido). Solo existen las vistas de las páginas cercanas.
final class EditorViewController: UIViewController {
    let session: DocumentSession
    let model: EditorModel

    private let scroll = UIScrollView()
    private let content = UIView()
    private var views: [UUID: PageView] = [:]
    private var bridges: [UUID: CanvasBridge] = [:]
    private var frames: [CGRect] = []
    /// Puntos de pantalla por punto de página.
    private var scale: CGFloat = 1
    private var fit: CGFloat = 1
    private var lastBounds = CGSize.zero
    private var rebuilding = false
    private var opened = false

    private(set) var selection: Selection?
    private var lifted: (selection: Selection, state: PageState)?
    private var pendingShape: (page: UUID, shape: RecognizedShape)?
    private var editor: (page: UUID, element: UUID, view: UITextView, before: PageElement?)?
    private var magnifier: MagnifierView?
    private let linkTap = UITapGestureRecognizer()
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    private var prefs: Preferences { PreferencesStore.shared.value }
    private var pages: [PageInfo] { session.document.pages }
    private var paged: Bool { session.document.flow == .paged }

    init(model: EditorModel) {
        self.model = model
        session = model.session
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    // MARK: Ciclo de vida

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        scroll.frame = view.bounds
        scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        scroll.delaysContentTouches = false
        scroll.keyboardDismissMode = .none
        // El lápiz nunca desplaza: escribe o usa la herramienta activa.
        scroll.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        scroll.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        view.addSubview(scroll)
        scroll.addSubview(content)

        let pencil = UIPencilInteraction()
        pencil.delegate = self
        view.addInteraction(pencil)

        for (n, action) in [(2, #selector(tapUndo)), (3, #selector(tapRedo))] {
            let tap = UITapGestureRecognizer(target: self, action: action)
            tap.numberOfTouchesRequired = n
            tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            tap.cancelsTouchesInView = false
            tap.delegate = self
            view.addGestureRecognizer(tap)
        }

        // Con la pluma en la mano, el dedo sigue abriendo enlaces.
        linkTap.addTarget(self, action: #selector(tapLink))
        linkTap.cancelsTouchesInView = false
        linkTap.delegate = self
        view.addGestureRecognizer(linkTap)
        // Arrastrar imágenes y texto desde otra app en pantalla dividida.
        view.addInteraction(UIDropInteraction(delegate: self))

        session.onExternalChange = { [weak self] in self?.refresh($0) }
        session.onPagesChange = { [weak self] in self?.pagesChanged() }
        model.controller = self

        NotificationCenter.default.addObserver(self, selector: #selector(keyboard), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.size != lastBounds, view.bounds.width > 40, view.bounds.height > 40 else { return }
        let first = !opened
        let anchor = first ? nil : currentAnchor()
        let zoom = first ? 1 : scale / fit
        lastBounds = view.bounds.size
        opened = true
        layoutMagnifier()
        rebuild(zoom: zoom, anchor: anchor)
        if first {
            let last = LibraryModel.shared.local.lastPage[session.document.id.uuidString]
            go(to: pages.firstIndex { $0.id == last } ?? 0, animated: false)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        endText()
        setSelection(nil)
    }

    override var canBecomeFirstResponder: Bool { true }

    // MARK: Disposición

    private let margin: CGFloat = 14, gap: CGFloat = 14

    private func rebuild(zoom: CGFloat, anchor: (page: Int, point: CGPoint)?) {
        guard !pages.isEmpty else { return }
        rebuilding = true
        defer { rebuilding = false }
        let widest = pages.map(\.size.width).max() ?? 595
        fit = max(0.1, (view.bounds.width - margin * 2) / widest)
        if paged {
            // Paginado: la página cabe entera en pantalla.
            let p = pages[min(model.pageIndex, pages.count - 1)].size
            fit = max(0.1, min((view.bounds.width - margin * 2) / p.width, (view.bounds.height - margin * 2) / p.height))
        }
        scroll.alwaysBounceHorizontal = paged
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 1
        scroll.zoomScale = 1
        scale = fit * zoom
        layoutFrames()
        for (id, v) in views {
            guard let i = pages.firstIndex(where: { $0.id == id }), !frames[i].isEmpty else { drop(id); continue }
            v.layout(frame: frames[i], scale: scale)
        }
        scroll.minimumZoomScale = fit * 0.6 / scale
        scroll.maximumZoomScale = max(1, fit * 7 / scale)
        if let anchor, frames.indices.contains(anchor.page) {
            let f = frames[anchor.page]
            let target = CGPoint(x: f.minX + anchor.point.x * scale - view.bounds.width / 2, y: f.minY + anchor.point.y * scale - view.bounds.height / 2)
            scroll.contentOffset = clamp(target)
        }
        updateVisible(force: true)
    }

    private func layoutFrames() {
        // Márgenes y separaciones también escalan: así el desplazamiento no salta al terminar el pellizco.
        let k = scale / fit
        let widest = (paged ? pages[min(model.pageIndex, pages.count - 1)].size.width : pages.map(\.size.width).max() ?? 0) * scale
        let total = widest + margin * 2 * k
        var y = margin * k
        frames = pages.enumerated().map { i, p in
            if paged, i != model.pageIndex { return .zero }
            let s = p.size * scale
            let f = CGRect(x: (total - s.width) / 2, y: y, width: s.width, height: s.height)
            y += s.height + gap * k
            return f
        }
        let size = CGSize(width: total, height: y + (margin - gap) * k)
        content.transform = .identity
        content.frame = CGRect(origin: .zero, size: size)
        scroll.contentSize = size
        updateInsets()
    }

    private func updateInsets() {
        let s = scroll.contentSize, b = scroll.bounds.size
        let x = max(0, (b.width - s.width) / 2)
        let y = paged ? max(0, (b.height - s.height) / 2) : 0
        scroll.contentInset = UIEdgeInsets(top: max(y, topInset), left: x, bottom: max(y, bottomInset), right: x)
    }

    /// La barra de herramientas no tapa el principio de la página.
    private var topInset: CGFloat { prefs.toolbar == .top && !paged ? 54 : 0 }

    /// Espacio que ocupan el teclado o la ventana ampliada; permite subir la última línea.
    private var bottomInset: CGFloat { max(keyboardHeight, magnifier.map { $0.bounds.height + 16 } ?? 0) }
    private var keyboardHeight: CGFloat = 0 { didSet { updateInsets() } }

    private func clamp(_ p: CGPoint) -> CGPoint {
        let i = scroll.contentInset, s = scroll.contentSize, b = scroll.bounds.size
        return CGPoint(x: max(-i.left, min(p.x, s.width + i.right - b.width)), y: max(-i.top, min(p.y, s.height + i.bottom - b.height)))
    }

    /// Página y punto (en coordenadas de página) situados en el centro de la pantalla.
    private func currentAnchor() -> (page: Int, point: CGPoint)? {
        let c = CGPoint(x: scroll.contentOffset.x + lastBounds.width / 2, y: scroll.contentOffset.y + lastBounds.height / 2)
        guard let i = nearestPage(to: c.y) else { return nil }
        return (i, (c - frames[i].origin) * (1 / scale))
    }

    private func nearestPage(to y: CGFloat) -> Int? {
        if paged { return frames.indices.contains(model.pageIndex) ? model.pageIndex : nil }
        // `frames` está ordenado: búsqueda binaria para cuadernos de cientos de páginas.
        var lo = 0, hi = frames.count - 1
        guard hi >= 0 else { return nil }
        while lo < hi { let m = (lo + hi) / 2; if frames[m].maxY + 7 < y { lo = m + 1 } else { hi = m } }
        return lo
    }

    private var visibleRect: CGRect {
        let z = scroll.zoomScale
        return CGRect(x: scroll.contentOffset.x / z, y: scroll.contentOffset.y / z, width: scroll.bounds.width / z, height: scroll.bounds.height / z)
    }

    private func updateVisible(force: Bool = false) {
        guard !frames.isEmpty, frames.count == pages.count else { return }
        let seen = visibleRect
        let near = seen.insetBy(dx: 0, dy: -seen.height * 0.5)
        let first = nearestPage(to: near.minY) ?? 0
        var keep: Set<UUID> = []
        for i in first..<frames.count {
            if !paged, frames[i].minY > near.maxY { break }
            guard !frames[i].isEmpty else { continue }
            keep.insert(pages[i].id)
            let v = views[pages[i].id] ?? make(pages[i], frame: frames[i])
            // Mientras se escribe no se mueve el lienzo bajo el lápiz.
            guard bridges[pages[i].id]?.drawing != true else { continue }
            v.show(visible: seen.offsetBy(dx: -frames[i].minX, dy: -frames[i].minY), displayScale: traitCollection.displayScale, force: force)
        }
        for id in views.keys where !keep.contains(id) && editor?.page != id && bridges[id]?.drawing != true { drop(id) }
        session.trim(keeping: keep)

        if !paged, let i = nearestPage(to: seen.minY + seen.height * 0.4), i != model.pageIndex { setPageIndex(i) }
    }

    private func setPageIndex(_ i: Int) {
        guard pages.indices.contains(i) else { return }
        // Fuera del ciclo de maquetación: publicar cambios dentro de él haría que SwiftUI protestase.
        let id = pages[i].id
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.model.pageIndex != i { self.model.pageIndex = i }
            LibraryModel.shared.updateLocal { $0.lastPage[self.session.document.id.uuidString] = id }
        }
    }

    private func make(_ info: PageInfo, frame: CGRect) -> PageView {
        let v = PageView(info: info, loader: session.loader)
        let state = session.state(info.id)
        v.canvas.drawing = state.drawing
        let b = CanvasBridge(page: info.id, owner: self)
        v.canvas.delegate = b
        v.overlay.delegate = self
        v.hold.delegate = self
        v.hold.onHold = { [weak self, weak v] pts in
            guard let self, let v else { return false }
            return self.held(pts.map { $0 * (1 / v.scale) }, on: v)
        }
        v.hold.onCancel = { [weak self, weak v] in self?.pendingShape = nil; v?.previewShape(nil) }
        views[info.id] = v
        bridges[info.id] = b
        content.addSubview(v)
        v.layout(frame: frame, scale: scale)
        v.setElements(state.elements)
        applyTool(to: v)
        if selection?.page == info.id { showSelection() }
        magnifier?.refreshMarker()
        return v
    }

    private func drop(_ id: UUID) {
        views[id]?.canvas.delegate = nil
        views[id]?.removeFromSuperview()
        views[id] = nil
        bridges[id] = nil
    }

    private func pagesChanged() {
        endText()
        setSelection(nil)
        for p in pages { views[p.id]?.update(info: p) }
        for id in views.keys where !pages.contains(where: { $0.id == id }) { drop(id) }
        if model.pageIndex >= pages.count { model.pageIndex = max(0, pages.count - 1) }
        guard opened else { return }
        rebuild(zoom: scale / fit, anchor: nil)
        scroll.contentOffset = clamp(scroll.contentOffset)
        updateVisible()
        magnifier?.reload()
    }

    /// Cambio llegado de fuera del lienzo: deshacer, selección, pegado…
    private func refresh(_ id: UUID) {
        let s = session.state(id)
        if let v = views[id] {
            if v.canvas.drawing != s.drawing { v.canvas.drawing = s.drawing }
            v.setElements(s.elements)
        }
        magnifier?.contentChanged(id)
    }

    // MARK: Navegación

    func go(to index: Int, animated: Bool = true) {
        guard pages.indices.contains(index) else { return }
        endText()
        setSelection(nil)
        if paged {
            let zoom = scale / fit, forward = index >= model.pageIndex
            let changed = index != model.pageIndex
            model.pageIndex = index
            for id in Array(views.keys) { drop(id) }
            rebuild(zoom: animated ? 1 : zoom, anchor: nil)
            scroll.contentOffset = CGPoint(x: -scroll.contentInset.left, y: -scroll.contentInset.top)
            updateVisible()
            if animated, changed {
                let t = CATransition()
                t.type = .push
                t.subtype = forward ? .fromRight : .fromLeft
                t.duration = 0.22
                scroll.layer.add(t, forKey: "page")
            }
        } else if frames.indices.contains(index) {
            let target = clamp(CGPoint(x: scroll.contentOffset.x, y: frames[index].minY - margin - topInset))
            // Los saltos largos animados obligarían a cargar todas las páginas intermedias.
            scroll.setContentOffset(target, animated: animated && abs(target.y - scroll.contentOffset.y) < view.bounds.height * 3)
            updateVisible()
        }
        setPageIndex(index)
        magnifier?.move(to: pages[index].id)
    }

    /// Vuelve a colocar todo tras cambiar entre desplazamiento continuo y paginado.
    func flowChanged() {
        let i = model.pageIndex
        for id in Array(views.keys) { drop(id) }
        rebuild(zoom: 1, anchor: nil)
        go(to: i, animated: false)
    }

    func fitWidth() { rebuild(zoom: 1, anchor: currentAnchor()) }

    // MARK: Enlaces y palabras encontradas

    /// Página y punto de página bajo un punto de la pantalla.
    private func locate(_ p: CGPoint) -> (page: PageInfo, point: CGPoint)? {
        for v in views.values {
            let q = v.convert(p, from: view)
            if v.bounds.contains(q) { return (v.info, q * (1 / v.scale)) }
        }
        return nil
    }

    @objc private func tapLink(_ g: UITapGestureRecognizer) {
        // Si el dedo dibuja o selecciona, el enlace se abre desde la barra de selección.
        guard model.readOnly || (model.tool.usesCanvas && !prefs.fingerDraws), editor == nil, let (page, p) = locate(g.location(in: view)) else { return }
        for e in session.state(page.id).elements.reversed() where e.contains(p, tolerance: 6) {
            if case .smart(let c) = e.kind, case .link(let l) = c.kind { follow(l); return }
        }
    }

    func followSelectedLink() { if case .link(let l)? = selectedSmart?.content.kind { follow(l) } }

    private func follow(_ l: LinkContent) {
        haptic.impactOccurred()
        if l.doc == nil || l.doc == session.document.id {
            if let i = pages.firstIndex(where: { $0.id == l.page }) { go(to: i, animated: false) } else { model.hint = "La página enlazada ya no está en el cuaderno." }
        } else if let d = l.doc { LibraryModel.shared.jump(to: PageRef(doc: d, page: l.page)) }
    }

    /// Va a la página y resalta las palabras buscadas.
    func reveal(_ words: [String], on page: UUID) async {
        guard let i = pages.firstIndex(where: { $0.id == page }) else { return }
        go(to: i, animated: false)
        guard !words.isEmpty, let info = info(of: page) else { return }
        let found = await WordFinder.find(words, on: info, session.state(page), session.loader, languages: prefs.languages)
        guard let k = pages.firstIndex(where: { $0.id == page }) else { return }
        guard let top = found.map(\.minY).min() else { model.hint = "Está en esta página, pero no puedo señalar el sitio exacto."; return }
        // En una página ampliada la palabra puede quedar fuera de la vista.
        if !paged, frames.indices.contains(k) {
            let y = frames[k].minY + top * scale
            if y > scroll.contentOffset.y + view.bounds.height * 0.8 || y < scroll.contentOffset.y {
                scroll.contentOffset = clamp(CGPoint(x: scroll.contentOffset.x, y: y - view.bounds.height * 0.3))
                updateVisible()
            }
        }
        views[page]?.highlight(found)
    }

    /// Índice con enlaces, en páginas nuevas al principio del cuaderno.
    func insertIndex(_ entries: [(page: UUID, title: String)]) {
        guard let size = pages.first?.size, !entries.isEmpty else { return }
        endText()
        let step: CGFloat = 34, top: CGFloat = 92, perPage = max(1, Int((size.height - top - 40) / step))
        let chunks = stride(from: 0, to: entries.count, by: perPage).map { Array(entries[$0..<min($0 + perPage, entries.count)]) }
        var new: [PageInfo] = []
        for (n, chunk) in chunks.enumerated() {
            let info = PageInfo(size: size, template: PageTemplate(kind: .blank))
            let title = TextContent(text: n == 0 ? "Índice" : "Índice (\(n + 1))", size: 24, bold: true)
            var elements = [PageElement(center: CGPoint(x: size.width / 2, y: 52), size: CGSize(width: size.width - 96, height: TextStyle.height(title, width: size.width - 96)), kind: .text(title))]
            for (i, e) in chunk.enumerated() {
                let c = SmartRenderer.make(.link(LinkContent(page: e.page, title: e.title)))
                let k = min(1, (step - 6) / c.natural.height, (size.width - 96) / c.natural.width), s = c.natural * k
                elements.append(PageElement(center: CGPoint(x: 48 + s.width / 2, y: top + step * (CGFloat(i) + 0.5)), size: s, kind: .smart(c)))
            }
            session.update(info.id, to: PageState(elements: elements), undoable: false)
            new.append(info)
        }
        session.mutate { $0.insertPages(new, at: 0) }
        DispatchQueue.main.async { self.go(to: 0) }
    }

    // MARK: Herramientas

    func toolChanged() {
        endText()
        if model.tool != .lasso || model.readOnly { setSelection(nil) }
        for v in views.values { applyTool(to: v) }
        // En solo lectura también sirve el lápiz; al escribir, solo el dedo.
        linkTap.allowedTouchTypes = ([.direct, .indirectPointer] + (model.readOnly ? [.pencil] : [])).map { (t: UITouch.TouchType) in NSNumber(value: t.rawValue) }
        // Si se dibuja con el dedo, desplazarse requiere dos.
        scroll.panGestureRecognizer.minimumNumberOfTouches = prefs.fingerDraws && !model.readOnly ? 2 : 1
        magnifier?.apply(tool: pkTool, policy: policy, enabled: !model.readOnly && model.tool.usesCanvas)
    }

    private var policy: PKCanvasViewDrawingPolicy { prefs.fingerDraws ? .anyInput : .pencilOnly }

    private var pkTool: PKTool {
        switch model.tool {
        case .ink(let k): return prefs.style(k).tool(k)
        case .eraser: return prefs.eraserPartial ? PKEraserTool(.bitmap, width: prefs.eraserWidth) : PKEraserTool(.vector)
        case .lasso, .shape, .text: return PKInkingTool(.pen, color: .black, width: 1)
        }
    }

    private func applyTool(to v: PageView) {
        let editable = !model.readOnly && !session.damaged.contains(v.info.id)
        v.canvas.tool = pkTool
        v.canvas.drawingPolicy = policy
        v.canvas.isUserInteractionEnabled = editable && model.tool.usesCanvas
        v.canvas.drawingGestureRecognizer.isEnabled = editable && model.tool.usesCanvas
        v.canvas.isRulerActive = editable && model.ruler && model.tool.usesCanvas && v.info.id == model.currentPage?.id
        v.overlay.isUserInteractionEnabled = editable && !model.tool.usesCanvas
        var types = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        if prefs.fingerDraws { types += [NSNumber(value: UITouch.TouchType.direct.rawValue)] }
        types.append(NSNumber(value: UITouch.TouchType.indirectPointer.rawValue))
        v.overlay.drag.allowedTouchTypes = types
        // Aunque el dedo no dibuje, un toque sirve para elegir un elemento o colocar texto.
        v.overlay.fingerTap.isEnabled = !prefs.fingerDraws
        v.hold.allowsFinger = prefs.fingerDraws
        v.hold.isEnabled = editable && prefs.holdForShape && model.tool.usesCanvas && model.tool != .eraser
        if session.damaged.contains(v.info.id) {
            DispatchQueue.main.async { [weak self] in
                self?.model.notice = "Esta página no se puede leer y está protegida contra cambios. Recupérala desde una copia de seguridad."
            }
        }
    }

    // MARK: Tinta

    fileprivate func began(_ page: UUID) {
        // Se empieza a escribir: la página activa es esta, aunque se vea otra a la vez.
        if let i = pages.firstIndex(where: { $0.id == page }), i != model.pageIndex { setPageIndex(i) }
    }

    fileprivate func drawingChanged(_ page: UUID) {
        // Mientras se arrastra una selección, al lienzo le faltan trazos a propósito: no es un cambio.
        guard let v = views[page], lifted == nil else { return }
        var drawing = v.canvas.drawing
        guard drawing != session.state(page).drawing else { return }
        var replaced = false
        if let p = pendingShape, p.page == page, let last = drawing.strokes.last {
            pendingShape = nil
            v.previewShape(nil)
            var strokes = drawing.strokes
            strokes[strokes.count - 1] = .outline(p.shape.outline(), like: last)
            drawing = PKDrawing(strokes: strokes)
            replaced = true
        } else if model.diagram, case .ink = model.tool, drawing.strokes.count == session.state(page).drawing.strokes.count + 1, let last = drawing.strokes.last,
                  let shape = DiagramTidy.shape(last.visiblePoints(spacing: 3)) {
            // Modo diagrama: cada figura se endereza al soltar el lápiz y las líneas buscan la caja más cercana.
            var strokes = drawing.strokes
            var final = shape
            if case .line(let a, let b) = shape {
                final = DiagramTidy.attach(a, b, to: strokes.dropLast().suffix(80).compactMap { DiagramTidy.shape($0.visiblePoints(spacing: 6)) }.filter(\.isClosed))
            }
            strokes[strokes.count - 1] = .outline(final.outline(), like: last)
            drawing = PKDrawing(strokes: strokes)
            replaced = true
        }
        var s = session.state(page)
        s.drawing = drawing
        session.update(page, to: s, fromCanvas: !replaced)
        if !replaced { magnifier?.contentChanged(page) }
    }

    fileprivate func finished(_ page: UUID, inking: Bool) {
        if inking, case .ink(let k) = model.tool, prefs.recents.first != Preferences.RecentTool(kind: k, style: prefs.style(k)) {
            PreferencesStore.shared.value.remember(k)
        }
        updateVisible()
    }

    /// Dibujo hecho en la ventana ampliada.
    func magnifierChanged(_ page: UUID, _ drawing: PKDrawing) {
        var s = session.state(page)
        s.drawing = drawing
        session.update(page, to: s, fromCanvas: true)
        views[page]?.canvas.drawing = drawing
    }

    private func held(_ points: [CGPoint], on v: PageView) -> Bool {
        guard case .ink(let k) = model.tool, !model.ruler, let shape = ShapeRecognizer.recognize(points) else { return false }
        pendingShape = (v.info.id, shape)
        let style = prefs.style(k)
        v.previewShape(shape.outline(), color: style.color.uiColor, width: style.width)
        haptic.impactOccurred()
        return true
    }

    func undo() { endText(); setSelection(nil); reveal(session.undo()) }
    func redo() { endText(); setSelection(nil); reveal(session.redo()) }

    /// Si lo deshecho está en otra página, se lleva al usuario hasta ella: nada cambia a escondidas.
    private func reveal(_ page: UUID?) {
        guard let page, let i = pages.firstIndex(where: { $0.id == page }) else { return }
        if frames.indices.contains(i), !frames[i].isEmpty, frames[i].intersects(visibleRect) { return }
        go(to: i)
    }

    @objc private func tapUndo() { if prefs.tapToUndo, !model.readOnly { undo() } }
    @objc private func tapRedo() { if prefs.tapToUndo, !model.readOnly { redo() } }

    // MARK: Selección

    func setSelection(_ s: Selection?) {
        let next = s.flatMap { $0.isEmpty ? nil : $0 }
        if let old = selection { views[old.page]?.overlay.showBox(nil) }
        selection = next
        showSelection()
        guard let next else { if model.selection != nil { model.selection = nil }; return }
        let state = session.state(next.page), items = SelectionEngine.elements(next, state)
        var info = EditorModel.SelectionInfo(count: next.strokes.count + items.count, hasInk: !next.strokes.isEmpty, hasElements: !items.isEmpty)
        info.locked = items.contains(where: \.locked)
        if items.count == 1, next.strokes.isEmpty {
            switch items[0].kind {
            case .group: info.group = true
            case .image: info.image = true
            case .text: info.text = true
            case .smart(let c):
                info.smart = true
                if case .link = c.kind { info.link = true }
            case .shape: break
            }
        }
        model.selection = info
    }

    private func showSelection() {
        guard let sel = selection, let v = views[sel.page] else { return }
        let state = session.state(sel.page), items = SelectionEngine.elements(sel, state)
        var f: SelectionFrame
        if items.count == 1, sel.strokes.isEmpty {
            let e = items[0]
            f = SelectionFrame(center: e.center, size: e.size, rotation: e.rotation, locked: e.locked)
            switch e.kind {
            case .text: f.stretchX = true
            case .image: f.stretchX = true; f.stretchY = true
            case .shape(let c): f.stretchX = true; f.stretchY = !c.kind.isLinear
            case .group, .smart: break
            }
        } else {
            let b = SelectionEngine.bounds(sel, state)
            f = SelectionFrame(center: b.center, size: b.size, rotation: 0, locked: items.contains(where: \.locked))
        }
        v.overlay.showBox(f)
    }

    /// Aplica un cambio a la selección y la mantiene activa.
    func editSelection(_ body: (Selection, PageState) -> PageState) {
        guard let sel = selection else { return }
        session.update(sel.page, to: body(sel, session.state(sel.page)))
        setSelection(sel)
    }

    func recolorSelection(_ c: RGBA) { editSelection { SelectionEngine.recolor($0, $1, c) } }
    func thickenSelection(_ k: CGFloat) { editSelection { SelectionEngine.thicken($0, $1, by: k) } }
    func reorderSelection(_ z: ZOrder) { editSelection { sel, s in var s = s; s.elements.reorder(sel.elements, z); return s } }

    func deleteSelection() {
        guard let sel = selection else { return }
        setSelection(nil)
        session.update(sel.page, to: SelectionEngine.removing(sel, from: session.state(sel.page)))
    }

    func groupSelection() {
        guard let sel = selection else { return }
        let s = session.state(sel.page)
        guard let g = SelectionEngine.pack(sel, s) else { return }
        var out = SelectionEngine.removing(sel, from: s)
        out.elements.append(g)
        session.update(sel.page, to: out)
        setSelection(Selection(page: sel.page, elements: [g.id]))
    }

    func ungroupSelection() {
        guard let sel = selection else { return }
        var s = session.state(sel.page)
        guard let g = SelectionEngine.elements(sel, s).first else { return }
        s.elements.removeAll { $0.id == g.id }
        // Si la tinta del grupo no se puede leer, el grupo se queda como está.
        guard let (out, next) = try? SelectionEngine.unpack(g, into: s, page: sel.page) else {
            model.notice = "Este grupo no se puede desagrupar."
            return
        }
        session.update(sel.page, to: out)
        setSelection(next)
    }

    func toggleLock() {
        guard let sel = selection else { return }
        let locked = model.selection?.locked == true
        // La tinta suelta no se puede bloquear: se agrupa primero.
        if !locked, !sel.strokes.isEmpty { groupSelection() }
        editSelection { SelectionEngine.map($0, $1, element: { var e = $0; e.locked = !locked; return e }) }
    }

    func duplicateSelection() {
        guard let sel = selection, let g = SelectionEngine.pack(sel, session.state(sel.page)) else { return }
        insert(g.applying(.translation(CGPoint(x: 18, y: 18))), on: sel.page)
    }

    func copySelection(cut: Bool = false) {
        guard let sel = selection else { return }
        let s = session.state(sel.page)
        guard let g = SelectionEngine.pack(sel, s) else { return }
        Clipboard.copy(g, from: session.document.id, preview: picture(of: sel, s))
        if cut { deleteSelection() }
    }

    private func picture(of sel: Selection, _ s: PageState) -> UIImage {
        let b = SelectionEngine.bounds(sel, s)
        let only = PageState(drawing: PKDrawing(strokes: SelectionEngine.strokes(sel, s)), elements: SelectionEngine.elements(sel, s))
        let format = UIGraphicsImageRendererFormat()
        // Límite de tamaño para selecciones muy ampliadas.
        format.scale = min(scale * traitCollection.displayScale, 3000 / max(b.width, b.height, 1))
        format.opaque = false
        return UIGraphicsImageRenderer(size: b.size, format: format).image { r in
            r.cgContext.translateBy(x: -b.minX, y: -b.minY)
            for e in only.elements where !e.aboveInk { PageRenderer.draw(e, session.loader, in: r.cgContext, scale: format.scale) }
            only.drawing.render(b, scale: format.scale).draw(in: b)
            for e in only.elements where e.aboveInk { PageRenderer.draw(e, session.loader, in: r.cgContext, scale: format.scale) }
        }
    }

    func paste() {
        guard let page = model.currentPage else { return }
        if let c = Clipboard.clip {
            do {
                try session.store.copyAssets(c.element.assets, from: c.doc, to: session.document.id)
                insert(c.element, on: page.id, centered: true)
            } catch { model.notice = "No se han podido copiar las imágenes de la selección." }
        } else if let image = UIPasteboard.general.image {
            insertImage(image)
        } else if let text = UIPasteboard.general.string, !text.isEmpty {
            var t = prefs.text
            t.text = text
            let w = page.size.width * 0.7
            insert(PageElement(center: .zero, size: CGSize(width: w, height: TextStyle.height(t, width: w)), kind: .text(t)), on: page.id, centered: true)
        } else {
            model.notice = "No hay nada que pegar."
        }
    }

    /// Centro de lo que se ve de una página, en coordenadas de página.
    private func visibleCenter(of id: UUID) -> CGPoint {
        guard let i = pages.firstIndex(where: { $0.id == id }), frames.indices.contains(i) else { return .zero }
        let r = visibleRect.intersection(frames[i])
        guard !r.isNull else { return CGPoint(x: pages[i].size.width / 2, y: pages[i].size.height / 2) }
        return (r.center - frames[i].origin) * (1 / scale)
    }

    /// Inserta un elemento; si es un grupo creado al copiar, se deshace para poder editar las partes.
    func insert(_ e: PageElement, on page: UUID, centered: Bool = false, keepGroup: Bool = false) {
        var e = e.duplicated()
        if centered { e.center = visibleCenter(of: page) }
        var s = session.state(page)
        let sel: Selection
        if keepGroup {
            s.elements.append(e)
            sel = Selection(page: page, elements: [e.id])
        } else {
            guard let (out, next) = try? SelectionEngine.unpack(e, into: s, page: page) else {
                model.notice = "No se ha podido leer el contenido."
                return
            }
            s = out
            sel = next
        }
        session.update(page, to: s)
        model.select(.lasso)
        setSelection(sel)
    }

    func insertImage(_ image: UIImage) {
        // Las fotos sin transparencia se guardan en JPEG de alta calidad; el resto, en PNG.
        let transparent: [CGImageAlphaInfo] = [.first, .last, .premultipliedFirst, .premultipliedLast]
        let alpha = image.cgImage.map { transparent.contains($0.alphaInfo) } ?? true
        guard let data = alpha ? image.pngData() : image.jpegData(compressionQuality: 0.92) else { return }
        insertImage(data: data, ext: alpha ? "png" : "jpg", size: image.size)
    }

    func insertImage(data: Data, ext: String, size: CGSize) {
        guard let page = model.currentPage, size.width > 0, size.height > 0 else { return }
        do {
            let name = try session.store.addAsset(data, ext: ext, doc: session.document.id)
            let k = min(page.size.width * 0.6 / size.width, page.size.height * 0.5 / size.height)
            insert(PageElement(center: .zero, size: size * k, kind: .image(ImageContent(asset: name))), on: page.id, centered: true)
        } catch { model.notice = error.localizedDescription }
    }

    // MARK: Objetos inteligentes

    /// Coloca un elemento debajo de lo seleccionado, o en el centro de lo que se ve, sin salirse de la página.
    private func place(_ e: PageElement, on page: UUID, below area: CGRect?) {
        guard let p = info(of: page) else { return }
        var e = e
        if let area {
            let x = min(max(area.minX + e.size.width / 2, e.size.width / 2 + 8), max(p.size.width - e.size.width / 2 - 8, p.size.width / 2))
            let y = min(area.maxY + 14 + e.size.height / 2, max(p.size.height - e.size.height / 2 - 8, p.size.height / 2))
            e.center = CGPoint(x: x, y: y)
        } else { e.center = visibleCenter(of: page) }
        insert(e, on: page)
    }

    func insertSmart(_ c: SmartContent, on page: UUID? = nil, below area: CGRect? = nil) {
        guard let id = page ?? model.currentPage?.id, let p = info(of: id) else { return }
        // Lo que no cabe se reduce; nada se amplía.
        let k = min(1, p.size.width * 0.9 / c.natural.width, p.size.height * 0.9 / c.natural.height)
        place(PageElement(center: .zero, size: c.natural * k, kind: .smart(c)), on: id, below: area)
    }

    func insertText(_ text: String, on page: UUID? = nil, below area: CGRect? = nil) {
        guard let id = page ?? model.currentPage?.id, let p = info(of: id) else { return }
        var t = prefs.text
        t.text = text
        t.align = .left
        let w = p.size.width * (text.count < 40 ? 0.45 : 0.8)
        // Un texto muy largo se reduce hasta caber en la página.
        while t.size > 8, TextStyle.height(t, width: w) > p.size.height * 0.92 { t.size -= 1 }
        guard TextStyle.height(t, width: w) <= p.size.height * 0.95 else { insertPages(text: text); return }
        place(PageElement(center: .zero, size: CGSize(width: w, height: TextStyle.height(t, width: w)), kind: .text(t)), on: id, below: area)
    }

    /// Reparte un texto largo en páginas nuevas, detrás de la actual.
    func insertPages(text: String) {
        guard let current = model.currentPage else { return }
        endText()
        let size = current.size, w = size.width - 96, room = size.height - 96
        var new: [PageInfo] = [], rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        while !rest.isEmpty, new.count < 300 {
            // Cuántas letras caben: búsqueda binaria y corte por espacio.
            var lo = 1, hi = min(rest.count, 6000)
            while lo < hi {
                let m = (lo + hi + 1) / 2
                if TextStyle.height(TextContent(text: String(rest.prefix(m)), size: 13), width: w) <= room { lo = m } else { hi = m - 1 }
            }
            var piece = rest.prefix(lo)
            if lo < rest.count, let cut = piece.lastIndex(where: \.isWhitespace), cut > piece.startIndex { piece = piece[..<cut] }
            let t = TextContent(text: String(piece), size: 13), h = TextStyle.height(t, width: w)
            let info = PageInfo(size: size, template: PageTemplate(kind: .blank))
            session.update(info.id, to: PageState(elements: [PageElement(center: CGPoint(x: size.width / 2, y: 48 + h / 2), size: CGSize(width: w, height: h), kind: .text(t))]), undoable: false)
            new.append(info)
            rest = rest[piece.endIndex...].drop(while: \.isWhitespace)
        }
        let at = model.pageIndex + 1
        session.mutate { $0.insertPages(new, at: at) }
        if !new.isEmpty { DispatchQueue.main.async { self.go(to: at) } }
    }

    var selectedSmart: (id: UUID, content: SmartContent)? {
        guard let sel = selection, let e = SelectionEngine.elements(sel, session.state(sel.page)).first, case .smart(let c) = e.kind else { return nil }
        return (e.id, c)
    }

    /// Conserva la escala y la esquina superior izquierda del objeto editado.
    func updateSmart(_ id: UUID, _ c: SmartContent) {
        editSelection { _, s in
            var s = s
            guard let i = s.elements.firstIndex(where: { $0.id == id }), case .smart(let old) = s.elements[i].kind, old.natural.width > 0 else { return s }
            var e = s.elements[i]
            let size = c.natural * (e.size.width / old.natural.width)
            e.center = e.center + Similarity(rotation: e.rotation).apply(CGPoint(x: (size.width - e.size.width) / 2, y: (size.height - e.size.height) / 2))
            e.size = size
            e.kind = .smart(c)
            s.elements[i] = e
            return s
        }
    }

    /// Lo seleccionado, o la página entera, para el asistente.
    func assistantInput() async -> AssistantInput? {
        endText()
        guard let page = selection?.page ?? model.currentPage?.id, let info = info(of: page) else { return nil }
        let s = session.state(page), sel = selection
        let ink = sel.map { PKDrawing(strokes: SelectionEngine.strokes($0, s)) } ?? s.drawing
        let typed = (sel.map { SelectionEngine.elements($0, s) } ?? s.elements).map(\.plainText).filter { !$0.isEmpty }
        let read = await RecognitionService.shared.recognize(ink, languages: prefs.languages)?.text ?? ""
        let image = sel.map { picture(of: $0, s) } ?? PageRenderer.image(info, s, session.loader, scale: 2)
        return AssistantInput(text: ([read] + typed).filter { !$0.isEmpty }.joined(separator: "\n"), image: image, page: page, area: sel.map { SelectionEngine.bounds($0, s) })
    }

    /// Convierte en figuras limpias los trazos seleccionados. Lo escrito dentro de una caja se mueve con ella.
    func tidyDiagram() {
        guard let sel = selection else { return }
        let before = session.state(sel.page)
        var strokes = before.drawing.strokes, found: [(index: Int, shape: RecognizedShape)] = []
        for i in sel.strokes where strokes.indices.contains(i) {
            if let s = DiagramTidy.shape(strokes[i].visiblePoints(spacing: 3)) { found.append((i, s)) }
        }
        guard !found.isEmpty else { model.notice = "No he encontrado cajas, círculos ni líneas en la selección."; return }
        let clean = DiagramTidy.tidy(found.map(\.shape)), shapes = Set(found.map(\.index))
        for (f, new) in zip(found, clean) {
            if f.shape.isClosed, let box = CGRect.bounding(f.shape.outline()) {
                let d = new.center - f.shape.center
                for i in sel.strokes where !shapes.contains(i) && strokes.indices.contains(i) && box.contains(strokes[i].renderBounds.center) {
                    strokes[i] = strokes[i].applying(.translation(d))
                }
            }
            strokes[f.index] = .outline(new.outline(), like: strokes[f.index])
        }
        editSelection { _, s in var s = s; s.drawing = PKDrawing(strokes: strokes); return s }
    }

    var selectedImage: (element: PageElement, content: ImageContent)? {
        guard let sel = selection, let e = SelectionEngine.elements(sel, session.state(sel.page)).first, case .image(let c) = e.kind else { return nil }
        return (e, c)
    }

    /// Recorta sin deformar: lo que queda visible conserva su escala y posición.
    func crop(_ id: UUID, to r: CGRect) {
        editSelection { _, s in
            var s = s
            guard let i = s.elements.firstIndex(where: { $0.id == id }), case .image(var c) = s.elements[i].kind else { return s }
            var e = s.elements[i]
            let whole = CGSize(width: e.size.width / c.crop.width, height: e.size.height / c.crop.height)
            let shift = CGPoint(x: (r.midX - c.crop.midX) * whole.width, y: (r.midY - c.crop.midY) * whole.height)
            e.center = e.center + Similarity(rotation: e.rotation).apply(shift)
            e.size = CGSize(width: whole.width * r.width, height: whole.height * r.height)
            c.crop = r
            e.kind = .image(c)
            s.elements[i] = e
            return s
        }
    }

    var selectionAsSticker: PageElement? {
        guard let sel = selection else { return nil }
        return SelectionEngine.pack(sel, session.state(sel.page))
    }

    /// Sustituye la escritura seleccionada por un cuadro de texto y lo abre para revisarlo.
    func convertSelectionToText() async {
        guard let sel = selection, !sel.strokes.isEmpty else { return }
        let before = session.state(sel.page)
        let ink = PKDrawing(strokes: SelectionEngine.strokes(sel, before))
        let r = await RecognitionService.shared.recognize(ink, languages: prefs.languages)
        guard let text = r?.text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            model.notice = "No se ha reconocido ningún texto en la selección."
            return
        }
        // Mientras se reconocía se ha podido seguir editando.
        guard selection == sel, session.state(sel.page) == before else { return }
        var t = prefs.text
        t.text = text
        t.color = ink.strokes.first.map { RGBA($0.ink.color).with(alpha: 1) } ?? t.color
        let width = max(120, ink.bounds.width + 24), height = TextStyle.height(t, width: width)
        let e = PageElement(center: CGPoint(x: ink.bounds.minX + width / 2 - TextStyle.inset, y: ink.bounds.minY + height / 2), size: CGSize(width: width, height: height), kind: .text(t))
        var s = SelectionEngine.removing(Selection(page: sel.page, strokes: sel.strokes), from: before)
        s.elements.append(e)
        setSelection(nil)
        session.update(sel.page, to: s)
        model.select(.text)
        beginText(e, on: sel.page, isNew: false)
    }

    // MARK: Texto

    private func beginText(_ e: PageElement, on page: UUID, isNew: Bool) {
        endText()
        guard let v = views[page], case .text(let t) = e.kind else { return }
        let tv = UITextView()
        tv.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.05)
        tv.layer.borderColor = UIColor.systemBlue.cgColor
        tv.layer.borderWidth = 1
        tv.overrideUserInterfaceStyle = .light
        tv.isScrollEnabled = false
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainerInset = UIEdgeInsets(top: TextStyle.inset * scale, left: TextStyle.inset * scale, bottom: TextStyle.inset * scale, right: TextStyle.inset * scale)
        tv.text = t.text
        tv.delegate = self
        tv.bounds = CGRect(origin: .zero, size: e.size * scale)
        tv.center = e.center * scale
        tv.transform = CGAffineTransform(rotationAngle: e.rotation)
        v.addSubview(tv)
        v.hiddenElements.insert(e.id)
        editor = (page, e.id, tv, isNew ? nil : e)
        model.editingText = t
        textStyleChanged(t)
        tv.becomeFirstResponder()
    }

    func textStyleChanged(_ t: TextContent) {
        guard let tv = editor?.view else { return }
        tv.font = TextStyle.font(t, scale: scale)
        tv.textColor = t.color.uiColor
        tv.textAlignment = TextStyle.alignment(t.align)
        growText()
    }

    private func growText() {
        guard let e = editor, var t = model.editingText else { return }
        t.text = e.view.text
        let h = TextStyle.height(t, width: e.view.bounds.width / scale) * scale
        let dy = h - e.view.bounds.height
        guard abs(dy) > 0.5 else { return }
        // Crece hacia abajo, con el borde superior fijo aunque el cuadro esté girado.
        let r = atan2(e.view.transform.b, e.view.transform.a)
        e.view.bounds.size.height = h
        e.view.center = e.view.center + Similarity(rotation: r).apply(CGPoint(x: 0, y: dy / 2))
    }

    /// Estado de la página con el texto tal como está ahora en pantalla.
    private func stateWithText() -> PageState? {
        guard let e = editor, var t = model.editingText else { return nil }
        var s = session.state(e.page)
        guard let i = s.elements.firstIndex(where: { $0.id == e.element }) else { return nil }
        t.text = e.view.text
        s.elements[i].kind = .text(t)
        s.elements[i].size = e.view.bounds.size * (1 / scale)
        s.elements[i].center = e.view.center * (1 / scale)
        return s
    }

    func endText() {
        guard let e = editor else { return }
        growText()
        let final = stateWithText()
        editor = nil
        e.view.delegate = nil
        e.view.resignFirstResponder()
        e.view.removeFromSuperview()
        views[e.page]?.hiddenElements.remove(e.element)
        model.editingText = nil
        guard var s = final else { return }
        // Toda la edición cuenta como una sola acción: se vuelve al punto de partida sin registrarlo
        // y desde ahí se aplica el resultado.
        var start = s
        if let i = start.elements.firstIndex(where: { $0.id == e.element }) {
            if let before = e.before { start.elements[i] = before } else { start.elements.remove(at: i) }
        }
        if let el = s.elements.first(where: { $0.id == e.element }), el.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            s.elements.removeAll { $0.id == e.element }
        }
        session.update(e.page, to: start, undoable: false)
        session.update(e.page, to: s)
    }

    /// Edita el cuadro de texto seleccionado con el lazo.
    func editSelectedText() {
        guard let sel = selection, let e = SelectionEngine.elements(sel, session.state(sel.page)).first else { return }
        setSelection(nil)
        model.select(.text)
        beginText(e, on: sel.page, isNew: false)
    }

    @objc private func keyboard(_ n: Notification) {
        guard let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let r = view.convert(end, from: nil).intersection(view.bounds)
        keyboardHeight = r.isNull ? 0 : r.height
        guard keyboardHeight > 0, let tv = editor?.view else { return }
        let box = tv.convert(tv.bounds, to: view), limit = view.bounds.height - keyboardHeight - 60
        if box.maxY > limit { scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + box.maxY - limit), animated: true) }
    }

    // MARK: Ventana ampliada

    func setMagnifier(_ on: Bool) {
        magnifier?.removeFromSuperview()
        magnifier = nil
        if on, let page = model.currentPage {
            if !model.tool.usesCanvas { model.select(.ink(.ballpoint)) }
            let m = MagnifierView(owner: self, leftHanded: prefs.leftHanded)
            magnifier = m
            view.addSubview(m)
            layoutMagnifier()
            m.move(to: page.id, at: (visibleRect.origin - (frames.indices.contains(model.pageIndex) ? frames[model.pageIndex].origin : .zero)) * (1 / scale))
            m.apply(tool: pkTool, policy: policy, enabled: !model.readOnly)
        }
        updateInsets()
    }

    private func layoutMagnifier() {
        let h = min(300, view.bounds.height * 0.38)
        magnifier?.frame = CGRect(x: 8, y: view.bounds.height - h - 8, width: view.bounds.width - 16, height: h)
    }

    func info(of page: UUID) -> PageInfo? { pages.first { $0.id == page } }
    func pageView(_ page: UUID) -> PageView? { views[page] }

    /// Mantiene a la vista la línea que se está escribiendo en la ventana ampliada.
    func keepVisible(_ region: CGRect, on page: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == page }), frames.indices.contains(i), !frames[i].isEmpty else { return }
        let r = CGRect(origin: frames[i].origin + region.origin * scale, size: region.size * scale)
        let bottom = scroll.contentOffset.y + view.bounds.height - bottomInset
        if r.maxY > bottom - 10 || r.minY < scroll.contentOffset.y {
            scroll.setContentOffset(clamp(CGPoint(x: scroll.contentOffset.x, y: r.midY - (view.bounds.height - bottomInset) / 2)), animated: true)
        }
    }
}

// MARK: - Desplazamiento y zoom

extension EditorViewController: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
    func scrollViewDidScroll(_ s: UIScrollView) { if !rebuilding, !s.isZooming, !s.isZoomBouncing { updateVisible() } }
    func scrollViewDidZoom(_ s: UIScrollView) { if !rebuilding { updateInsets() } }
    func scrollViewWillBeginZooming(_ s: UIScrollView, with view: UIView?) { endText() }

    func scrollViewDidEndZooming(_ s: UIScrollView, with view: UIView?, atScale k: CGFloat) {
        guard !rebuilding, abs(k - 1) > 0.001 else { return }
        let offset = s.contentOffset
        rebuild(zoom: scale * k / fit, anchor: nil)
        s.contentOffset = clamp(offset)
        updateVisible(force: true)
    }

    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate decelerate: Bool) {
        guard paged else { return }
        // En modo paginado, estirar más allá del borde pasa de página.
        let left = -s.contentInset.left - s.contentOffset.x
        let right = s.contentOffset.x + s.bounds.width - s.contentSize.width - s.contentInset.right
        if right > 60, model.pageIndex < pages.count - 1 { go(to: model.pageIndex + 1) }
        else if left > 60, model.pageIndex > 0 { go(to: model.pageIndex - 1) }
    }
}

extension EditorViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

// MARK: - Arrastrar desde otras apps

extension EditorViewController: UIDropInteractionDelegate {
    func dropInteraction(_ i: UIDropInteraction, canHandle s: UIDropSession) -> Bool {
        !model.readOnly && s.localDragSession == nil && (s.canLoadObjects(ofClass: UIImage.self) || s.canLoadObjects(ofClass: NSString.self))
    }

    func dropInteraction(_ i: UIDropInteraction, sessionDidUpdate s: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: locate(s.location(in: view)) == nil ? .cancel : .copy)
    }

    func dropInteraction(_ i: UIDropInteraction, performDrop s: UIDropSession) {
        guard let (page, _) = locate(s.location(in: view)), let k = pages.firstIndex(where: { $0.id == page.id }) else { return }
        model.pageIndex = k
        // Una imagen de una web trae también su dirección como texto: gana la imagen.
        if s.canLoadObjects(ofClass: UIImage.self) {
            _ = s.loadObjects(ofClass: UIImage.self) { [weak self] items in for case let image as UIImage in items { self?.insertImage(image) } }
        } else {
            _ = s.loadObjects(ofClass: NSString.self) { [weak self] items in
                let text = items.compactMap { $0 as? String }.joined(separator: "\n")
                if !text.isEmpty { self?.insertText(text, on: page.id) }
            }
        }
    }
}

// MARK: - Apple Pencil

extension EditorViewController: UIPencilInteractionDelegate {
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        model.perform(prefs.doubleTap, system: UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        model.perform(prefs.squeeze, system: UIPencilInteraction.preferredSqueezeAction)
    }
}

// MARK: - Texto

extension EditorViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        growText()
        // Lo tecleado entra en el autoguardado sin esperar a cerrar el cuadro.
        if let e = editor, let s = stateWithText() { session.update(e.page, to: s, undoable: false, fromCanvas: true) }
    }
}

// MARK: - Lazo, formas y texto

extension EditorViewController: PageOverlayDelegate {
    private func page(of o: PageOverlay) -> PageView? { views.values.first { $0.overlay === o } }

    func overlay(_ o: PageOverlay, dragging points: [CGPoint]) {
        guard let a = points.first, let b = points.last else { return }
        switch model.tool {
        case .lasso:
            if points.count == 1 { setSelection(nil) }
            if prefs.lassoRectangle { o.showGuide(CGPath(rect: CGRect(from: a, to: b), transform: nil)); return }
            let p = CGMutablePath()
            p.addLines(between: points)
            o.showGuide(p)
        case .shape:
            let e = ShapePath.element(prefs.shape, from: a, to: b)
            guard case .shape(let c) = e.kind else { return }
            var t = CGAffineTransform(translationX: e.center.x, y: e.center.y).rotated(by: e.rotation).translatedBy(x: -e.size.width / 2, y: -e.size.height / 2)
            o.showGuide(ShapePath.path(c, size: e.size).copy(using: &t))
        default: break
        }
    }

    func overlay(_ o: PageOverlay, finished points: [CGPoint], tap: Bool) {
        o.showGuide(nil)
        guard let v = page(of: o), let a = points.first, let b = points.last else { return }
        let id = v.info.id
        var s = session.state(id)
        switch model.tool {
        case .lasso:
            if tap {
                setSelection(SelectionEngine.pick(at: b, in: s, page: id, tolerance: 14 / scale))
            } else {
                let r = CGRect(from: a, to: b)
                let shape = prefs.lassoRectangle
                    ? [r.origin, CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)] : points
                setSelection(SelectionEngine.pick(polygon: shape, in: s, page: id))
            }
        case .shape where !tap:
            s.elements.append(ShapePath.element(prefs.shape, from: a, to: b))
            session.update(id, to: s)
        case .text where tap:
            if editor != nil { endText(); return }
            if let e = s.elements.last(where: { if case .text = $0.kind { return !$0.locked && $0.contains(b) } else { return false } }) {
                beginText(e, on: id, isNew: false)
                return
            }
            var t = prefs.text
            t.text = ""
            let w = max(80, min(280, v.info.size.width - b.x - 16)), h = TextStyle.height(t, width: w)
            let e = PageElement(center: CGPoint(x: b.x + w / 2, y: b.y + h / 2 - t.size / 2), size: CGSize(width: w, height: h), kind: .text(t))
            // El cuadro vacío no entra en el historial: solo cuenta si se escribe algo.
            s.elements.append(e)
            session.update(id, to: s, undoable: false)
            beginText(e, on: id, isNew: true)
        default: break
        }
    }

    func overlayWillTransform(_ o: PageOverlay) {
        guard let sel = selection, let v = page(of: o), lifted == nil else { return }
        let s = session.state(sel.page)
        lifted = (sel, s)
        // Se oculta el original y se arrastra su imagen: fluido aunque haya miles de trazos.
        // El marco puede estar girado, así que la imagen se coloca sin girar dentro de él.
        let b = SelectionEngine.bounds(sel, s)
        if let box = o.box {
            let items = SelectionEngine.elements(sel, s)
            if items.count == 1, sel.strokes.isEmpty {
                var flat = items[0]
                flat.rotation = 0
                let only = PageState(elements: [flat])
                box.snapshot.image = picture(of: Selection(page: sel.page, elements: [flat.id]), only)
            } else if b.width > 0 {
                box.snapshot.image = picture(of: sel, s)
            }
        }
        v.hiddenElements.formUnion(sel.elements)
        if !sel.strokes.isEmpty { v.canvas.drawing = SelectionEngine.removing(Selection(page: sel.page, strokes: sel.strokes), from: s).drawing }
    }

    func overlay(_ o: PageOverlay, transformed t: Similarity) {
        land { t == .identity ? $1 : SelectionEngine.transform($0, $1, by: t) }
    }

    func overlay(_ o: PageOverlay, stretched size: CGSize) {
        land { sel, s in
            SelectionEngine.map(sel, s, element: { e in
                var e = e, size = size
                if case .text(let t) = e.kind { size.height = TextStyle.height(t, width: size.width) }
                let d = CGPoint(x: (size.width - e.size.width) / 2, y: (size.height - e.size.height) / 2)
                e.center = e.center + Similarity(rotation: e.rotation).apply(d)
                e.size = size
                return e
            })
        }
    }

    /// Termina una manipulación: restaura lo oculto y aplica el cambio de una sola vez en el historial.
    private func land(_ body: (Selection, PageState) -> PageState) {
        guard let l = lifted else { return }
        lifted = nil
        let id = l.selection.page
        views[id]?.hiddenElements.subtract(l.selection.elements)
        session.update(id, to: body(l.selection, l.state))
        refresh(id)
        setSelection(l.selection)
    }
}

/// Delegado de cada lienzo. Va aparte porque `PKCanvasViewDelegate` hereda de `UIScrollViewDelegate`
/// y el controlador ya es delegado del desplazamiento exterior.
final class CanvasBridge: NSObject, PKCanvasViewDelegate {
    private let page: UUID
    private weak var owner: EditorViewController?
    private(set) var drawing = false
    private var dirty = false
    private var inking = false

    init(page: UUID, owner: EditorViewController) { self.page = page; self.owner = owner }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        drawing = true
        inking = canvasView.tool is PKInkingTool
        owner?.began(page)
    }

    /// También llega al asignar `drawing` por código, a veces más tarde; el controlador lo descarta
    /// comparando con la sesión, sin depender del orden de los avisos.
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        // El borrador avisa a cada movimiento: se agrupa en un único paso de deshacer.
        if drawing, !inking { dirty = true } else { owner?.drawingChanged(page) }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        drawing = false
        if dirty { dirty = false; owner?.drawingChanged(page) }
        owner?.finished(page, inking: inking)
    }
}
