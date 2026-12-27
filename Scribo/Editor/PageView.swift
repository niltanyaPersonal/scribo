import PencilKit
import UIKit

/// Lienzo sin deshacer propio: el historial es único para tinta y elementos (`DocumentSession`).
final class InkCanvas: PKCanvasView {
    override var undoManager: UndoManager? { nil }
}

/// Página visible. De abajo arriba: papel, elementos bajo la tinta, tinta, elementos sobre la tinta, interacción.
///
/// Nitidez: la vista se maqueta a tamaño real para el zoom actual y el lienzo usa su propio `zoomScale`,
/// de modo que PencilKit rasteriza a la resolución de la pantalla. Con mucho zoom, papel y lienzo cubren solo
/// una ventana alrededor de lo visible; así la memoria no depende del nivel de ampliación.
final class PageView: UIView {
    private(set) var info: PageInfo
    let loader: AssetLoader
    let canvas = InkCanvas()
    let overlay = PageOverlay()
    let hold = HoldObserver(target: nil, action: nil)
    private let paper: PaperView
    private let below = UIView(), above = UIView()
    private var elementViews: [UUID: ElementView] = [:]
    private let shapePreview = CAShapeLayer()
    private let marks = UIView()
    private var marked: [CGRect] = []
    private(set) var scale: CGFloat = 1
    private var pane = CGRect.null
    /// Elementos ocultos mientras se arrastra su instantánea.
    var hiddenElements: Set<UUID> = [] { didSet { for (id, v) in elementViews { v.isHidden = hiddenElements.contains(id) } } }

    init(info: PageInfo, loader: AssetLoader) {
        self.info = info
        self.loader = loader
        paper = PaperView(info: info, loader: loader)
        super.init(frame: .zero)
        clipsToBounds = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.14
        layer.shadowRadius = 5
        layer.shadowOffset = CGSize(width: 0, height: 1)

        // La tinta conserva su color real también en modo oscuro.
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.bounces = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.pinchGestureRecognizer?.isEnabled = false

        for v in [paper, below, canvas, above, marks, overlay] as [UIView] { addSubview(v) }
        for v in [paper, below, above, marks] as [UIView] { v.isUserInteractionEnabled = false }
        for v in [below, above] { v.clipsToBounds = true }
        shapePreview.fillColor = nil
        shapePreview.lineCap = .round
        shapePreview.lineJoin = .round
        layer.addSublayer(shapePreview)
        addGestureRecognizer(hold)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    /// Los tiradores de una selección pueden quedar fuera de la página.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event)
            || (overlay.isUserInteractionEnabled && overlay.point(inside: convert(point, to: overlay), with: event))
    }

    // MARK: Contenido

    func update(info: PageInfo) {
        guard info != self.info else { return }
        self.info = info
        paper.update(info: info)
    }

    func setElements(_ list: [PageElement]) {
        let ids = Set(list.map(\.id))
        for (id, v) in elementViews where !ids.contains(id) { v.removeFromSuperview(); elementViews[id] = nil }
        for e in list {
            let v = elementViews[e.id] ?? ElementView(loader: loader)
            elementViews[e.id] = v
            let parent = e.aboveInk ? above : below
            // Añadir de nuevo coloca la vista al final: el orden de vistas sigue al de la lista.
            parent.addSubview(v)
            v.isHidden = hiddenElements.contains(e.id)
            v.show(e, scale: scale)
        }
    }

    // MARK: Escala y ventana visible

    func layout(frame: CGRect, scale: CGFloat) {
        self.frame = frame
        let changed = scale != self.scale || below.bounds.size != frame.size
        self.scale = scale
        layer.shadowPath = CGPath(rect: bounds, transform: nil)
        guard changed else { return }
        for v in [below, above, marks, overlay] as [UIView] { v.frame = bounds }
        placeMarks()
        for v in elementViews.values { v.rescale(scale) }
        overlay.scale = scale
        canvas.minimumZoomScale = min(scale, canvas.minimumZoomScale)
        canvas.maximumZoomScale = max(scale, canvas.maximumZoomScale)
        canvas.zoomScale = scale
        canvas.minimumZoomScale = scale
        canvas.maximumZoomScale = scale
        pane = .null
    }

    /// - Parameter visible: parte visible, en coordenadas de esta vista.
    func show(visible: CGRect, displayScale: CGFloat, force: Bool = false) {
        let seen = visible.intersection(bounds)
        guard !seen.isNull, seen.width > 0, seen.height > 0 else { return }
        var next = bounds
        // Hasta 2,2 pantallas se cubre la página entera y desplazarse no cuesta nada.
        if bounds.width * bounds.height > visible.width * visible.height * 2.2 {
            if !force, !pane.isNull, pane.contains(seen) { return }
            next = visible.insetBy(dx: -visible.width * 0.2, dy: -visible.height * 0.2).intersection(bounds).integral.intersection(bounds)
        }
        guard next != pane else { return }
        pane = next
        canvas.contentSize = bounds.size
        canvas.frame = next
        canvas.contentOffset = next.origin
        paper.show(window: next, pageSize: bounds.size, scale: scale, displayScale: displayScale)
    }

    // MARK: Palabras encontradas

    /// Resalta unas zonas durante unos segundos. No forma parte de los apuntes.
    func highlight(_ rects: [CGRect]) {
        marked = rects
        marks.layer.removeAllAnimations()
        marks.alpha = 1
        placeMarks()
        UIView.animate(withDuration: 1.2, delay: 6, options: [.allowUserInteraction]) { self.marks.alpha = 0 } completion: { [weak self] ended in
            guard ended else { return }
            self?.marked = []
            self?.placeMarks()
        }
    }

    private func placeMarks() {
        marks.subviews.forEach { $0.removeFromSuperview() }
        for r in marked {
            let v = UIView(frame: CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale).insetBy(dx: -3, dy: -2))
            v.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.4)
            v.layer.borderColor = UIColor.systemOrange.cgColor
            v.layer.borderWidth = 2
            v.layer.cornerRadius = 5
            marks.addSubview(v)
        }
    }
    var highlightCount: Int { marked.count }

    // MARK: Vista previa de formas reconocidas

    func previewShape(_ points: [CGPoint]?, color: UIColor = .black, width: CGFloat = 1) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let points, let first = points.first {
            let p = CGMutablePath()
            p.move(to: first * scale)
            for q in points.dropFirst() { p.addLine(to: q * scale) }
            shapePreview.path = p
            shapePreview.strokeColor = color.cgColor
            shapePreview.lineWidth = max(1, width * scale)
        } else {
            shapePreview.path = nil
        }
        CATransaction.commit()
    }
}

/// Papel: una imagen de la página entera a baja resolución y, encima, el detalle de la ventana visible.
/// Se genera en segundo plano, de modo que un PDF pesado no bloquea la escritura.
private final class PaperView: UIView {
    private var info: PageInfo
    private let loader: AssetLoader
    private let base = UIImageView(), detail = UIImageView()
    private let ticket = Ticket()
    private var baseReady = false
    private var last: (window: CGRect, size: CGSize, scale: CGFloat, display: CGFloat)?
    private static let queue = DispatchQueue(label: "scribo.paper", qos: .userInitiated)

    init(info: PageInfo, loader: AssetLoader) {
        self.info = info
        self.loader = loader
        super.init(frame: .zero)
        backgroundColor = (info.pdf == nil ? info.template.paper : .white).uiColor
        addSubview(base)
        addSubview(detail)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    func update(info: PageInfo) {
        self.info = info
        backgroundColor = (info.pdf == nil ? info.template.paper : .white).uiColor
        baseReady = false
        if let l = last { show(window: l.window, pageSize: l.size, scale: l.scale, displayScale: l.display) }
    }

    func show(window: CGRect, pageSize: CGSize, scale: CGFloat, displayScale: CGFloat) {
        last = (window, pageSize, scale, displayScale)
        frame = CGRect(origin: .zero, size: pageSize)
        base.frame = bounds
        let ticket = self.ticket
        let g = ticket.next(), info = info, loader = loader
        let region = CGRect(x: window.minX / scale, y: window.minY / scale, width: window.width / scale, height: window.height / scale)
        // Si el detalle anterior no corresponde a esta escala, se ve el fondo mientras llega el nuevo.
        if detail.frame.size != window.size { detail.image = nil }
        let needsBase = !baseReady
        Self.queue.async { [weak self] in
            if needsBase {
                let k = min(1.5, 1400 / max(info.size.width, info.size.height))
                let image = PageRenderer.background(info, loader, region: CGRect(origin: .zero, size: info.size), scale: k)
                DispatchQueue.main.async {
                    guard let self, self.info == info else { return }
                    self.base.image = image
                    self.baseReady = true
                }
            }
            // Si se ha seguido desplazando, esta petición ya no hace falta.
            guard ticket.isCurrent(g) else { return }
            let image = PageRenderer.background(info, loader, region: region, scale: scale * displayScale)
            DispatchQueue.main.async {
                guard let self, ticket.isCurrent(g) else { return }
                self.detail.frame = window
                self.detail.image = image
            }
        }
    }
}

/// Número de la última petición; las anteriores se descartan desde cualquier hilo.
private final class Ticket: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    func isCurrent(_ n: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return n == value }
}

/// Un elemento (texto, imagen, forma o grupo) en pantalla.
final class ElementView: UIView {
    private let loader: AssetLoader
    private var element: PageElement?
    private var scale: CGFloat = 1

    init(loader: AssetLoader) {
        self.loader = loader
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    func show(_ e: PageElement, scale: CGFloat) {
        guard e != element || scale != self.scale else { return }
        element = e
        self.scale = scale
        place()
    }

    func rescale(_ s: CGFloat) { scale = s; place() }

    private func place() {
        guard let e = element else { return }
        transform = .identity
        bounds = CGRect(origin: .zero, size: e.size * scale)
        center = e.center * scale
        transform = CGAffineTransform(rotationAngle: e.rotation)
        // Con mucho zoom un elemento grande no debe reservar un mapa de bits gigantesco.
        let longest = max(bounds.width, bounds.height, 1)
        contentScaleFactor = min(max(1, traitCollection.displayScale), 3000 / longest)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let e = element, let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.scaleBy(x: scale, y: scale)
        PageRenderer.drawLocal(e, loader, in: ctx, scale: scale * contentScaleFactor)
    }
}
