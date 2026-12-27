import PencilKit
import UIKit

/// Ventana de escritura ampliada: se escribe grande y queda pequeño en la página. Al llegar al borde
/// avanza sola y, al acabar la línea, salta a la siguiente según la separación de la plantilla.
final class MagnifierView: UIView, PKCanvasViewDelegate {
    private unowned let owner: EditorViewController
    private let paper = UIImageView()
    private let canvas = InkCanvas()
    private let bar = UIStackView()
    private let marker = UIView()
    private var page: UUID?
    private var region = CGRect.zero
    private let zoom: CGFloat = 3
    private let leftHanded: Bool
    private var touching = false
    private var advance: DispatchWorkItem?

    init(owner: EditorViewController, leftHanded: Bool) {
        self.owner = owner
        self.leftHanded = leftHanded
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        layer.cornerRadius = 14
        layer.shadowOpacity = 0.2
        layer.shadowRadius = 10
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.pinchGestureRecognizer?.isEnabled = false
        canvas.delegate = self
        for v in [paper, canvas] as [UIView] {
            v.layer.cornerRadius = 10
            v.clipsToBounds = true
            addSubview(v)
        }
        bar.axis = .horizontal
        bar.distribution = .fillEqually
        let items: [(String, String, Selector)] = [
            ("chevron.left", "Retroceder", #selector(back)), ("chevron.right", "Avanzar", #selector(forward)),
            ("return.left", "Línea siguiente", #selector(newLine)), ("xmark", "Cerrar ventana ampliada", #selector(close)),
        ]
        for (symbol, label, action) in items {
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: symbol), for: .normal)
            b.accessibilityLabel = label
            b.addTarget(self, action: action, for: .touchUpInside)
            bar.addArrangedSubview(b)
        }
        addSubview(bar)
        marker.layer.borderColor = UIColor.systemBlue.cgColor
        marker.layer.borderWidth = 1.5
        marker.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.05)
        marker.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragMarker)))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    override func removeFromSuperview() {
        advance?.cancel()
        marker.removeFromSuperview()
        super.removeFromSuperview()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w: CGFloat = 200
        // Los botones quedan en el lado contrario a la mano que escribe.
        bar.frame = CGRect(x: leftHanded ? bounds.width - w - 8 : 8, y: 4, width: w, height: 36)
        let area = CGRect(x: 8, y: 44, width: bounds.width - 16, height: bounds.height - 52)
        guard paper.frame != area else { return }
        paper.frame = area
        canvas.frame = area
        region.size = area.size * (1 / zoom)
        reload()
    }

    private var info: PageInfo? { page.flatMap { owner.info(of: $0) } }

    func apply(tool: PKTool, policy: PKCanvasViewDrawingPolicy, enabled: Bool) {
        canvas.tool = tool
        canvas.drawingPolicy = policy
        canvas.isUserInteractionEnabled = enabled
    }

    func move(to id: UUID, at origin: CGPoint? = nil) {
        guard page != id || origin != nil else { return }
        page = id
        region.origin = origin.map { CGPoint(x: max(lineStart, $0.x), y: max(0, $0.y) + 20) } ?? CGPoint(x: lineStart, y: 40)
        reload()
    }

    func reload() {
        guard let page, let info, region.width > 0 else { return }
        region.origin.x = max(0, min(region.minX, info.size.width - min(region.width, info.size.width)))
        region.origin.y = max(0, min(region.minY, info.size.height - min(region.height, info.size.height)))
        let s = owner.session.state(page)
        if canvas.drawing != s.drawing { canvas.drawing = s.drawing }
        canvas.minimumZoomScale = min(1, zoom)
        canvas.maximumZoomScale = zoom
        canvas.zoomScale = zoom
        canvas.minimumZoomScale = zoom
        canvas.contentSize = info.size * zoom
        canvas.contentOffset = region.origin * zoom
        paper.image = PageRenderer.image(info, s, owner.session.loader, scale: zoom * max(1, traitCollection.displayScale), region: region, ink: false)
        refreshMarker()
    }

    /// Cambio hecho en la página grande.
    func contentChanged(_ id: UUID) { if id == page, !touching { reload() } }

    func refreshMarker() {
        guard let page, let v = owner.pageView(page) else { return }
        if marker.superview !== v { v.addSubview(marker) }
        marker.frame = CGRect(origin: region.origin * v.scale, size: region.size * v.scale)
    }

    // MARK: Avance

    private var lineStart: CGFloat {
        guard let info else { return 0 }
        switch info.template.kind {
        case .lines where info.pdf == nil: return info.template.margin
        case .cornell where info.pdf == nil: return info.size.width * 0.3
        default: return 12
        }
    }

    private var lineHeight: CGFloat {
        guard let info, info.pdf == nil else { return 24 }
        switch info.template.kind {
        case .lines, .grid, .dots, .cornell: return max(14, info.template.spacing)
        default: return 24
        }
    }

    @objc private func back() { shift(-region.width * 0.6) }
    @objc private func forward() { shift(region.width * 0.6) }

    private func shift(_ dx: CGFloat) {
        guard let info, let page else { return }
        if dx > 0, region.maxX >= info.size.width - 4 { newLine(); return }
        region.origin.x += dx
        reload()
        owner.keepVisible(region, on: page)
    }

    @objc private func newLine() {
        guard let page else { return }
        region.origin = CGPoint(x: max(0, lineStart - 6), y: region.minY + lineHeight)
        reload()
        owner.keepVisible(region, on: page)
    }

    @objc private func close() { owner.model.magnifier = false }

    @objc private func dragMarker(_ g: UIPanGestureRecognizer) {
        guard let page, let v = owner.pageView(page) else { return }
        region.origin = region.origin + g.translation(in: v) * (1 / v.scale)
        g.setTranslation(.zero, in: v)
        marker.frame.origin = region.origin * v.scale
        if g.state == .ended || g.state == .cancelled { reload() }
    }

    // MARK: PKCanvasViewDelegate

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        advance?.cancel()
        touching = true
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        touching = false
        guard canvas.tool is PKInkingTool else { return }
        // Una pausa breve evita que la ventana se mueva entre la letra y su tilde.
        let work = DispatchWorkItem { [weak self] in self?.advanceIfNeeded() }
        advance = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard let page, canvas.drawing != owner.session.state(page).drawing else { return }
        owner.magnifierChanged(page, canvas.drawing)
    }

    private func advanceIfNeeded() {
        guard !touching, let last = canvas.drawing.strokes.last?.renderBounds, last.intersects(region) else { return }
        if last.maxX > region.minX + region.width * 0.78 { shift(region.width * 0.6) }
    }
}
