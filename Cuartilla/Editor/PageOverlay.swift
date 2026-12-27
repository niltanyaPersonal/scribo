import UIKit

@MainActor
protocol PageOverlayDelegate: AnyObject {
    /// Trazo terminado con lazo, formas o texto, en coordenadas de página.
    func overlay(_ o: PageOverlay, finished points: [CGPoint], tap: Bool)
    func overlay(_ o: PageOverlay, dragging points: [CGPoint])
    func overlayWillTransform(_ o: PageOverlay)
    func overlay(_ o: PageOverlay, transformed t: Similarity)
    func overlay(_ o: PageOverlay, stretched size: CGSize)
}

/// Capa de interacción de lazo, formas, texto y selección. Desactivada mientras se escribe.
final class PageOverlay: UIView, UIGestureRecognizerDelegate {
    weak var delegate: PageOverlayDelegate?
    let drag = ImmediateDrag()
    let fingerTap = UITapGestureRecognizer()
    private let guide = CAShapeLayer()
    private(set) var box: SelectionBox?
    var scale: CGFloat = 1 { didSet { box?.scale = scale } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        guide.fillColor = UIColor.systemBlue.withAlphaComponent(0.06).cgColor
        guide.strokeColor = UIColor.systemBlue.cgColor
        guide.lineWidth = 1.5
        guide.lineDashPattern = [6, 4]
        layer.addSublayer(guide)
        drag.addTarget(self, action: #selector(dragged))
        drag.delegate = self
        addGestureRecognizer(drag)
        fingerTap.addTarget(self, action: #selector(tapped))
        fingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        fingerTap.delegate = self
        addGestureRecognizer(fingerTap)
    }

    @objc private func tapped() { delegate?.overlay(self, finished: [fingerTap.location(in: self) * (1 / scale)], tap: true) }

    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    /// Los tiradores sobresalen de la página cuando la selección toca el borde.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || (box.map { $0.point(inside: convert(point, to: $0), with: event) } ?? false)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let box else { return true }
        return !box.point(inside: touch.location(in: box), with: nil)
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func dragged() {
        let pts = drag.points.map { $0 * (1 / scale) }
        switch drag.state {
        case .began, .changed: delegate?.overlay(self, dragging: pts)
        case .ended: delegate?.overlay(self, finished: pts, tap: drag.isTap)
        default: showGuide(nil)
        }
    }

    /// Contorno punteado del lazo o de la forma en curso, en coordenadas de página.
    func showGuide(_ path: CGPath?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var t = CGAffineTransform(scaleX: scale, y: scale)
        guide.path = path?.copy(using: &t)
        CATransaction.commit()
    }

    func showBox(_ frame: SelectionFrame?) {
        box?.removeFromSuperview()
        box = nil
        guard let frame else { return }
        let b = SelectionBox(frame: frame, scale: scale)
        b.owner = self
        addSubview(b)
        box = b
    }
}

/// Marco de una selección en coordenadas de página.
struct SelectionFrame: Equatable {
    var center: CGPoint
    var size: CGSize
    var rotation: CGFloat
    var locked = false
    /// Un solo cuadro de texto, imagen o forma se puede estirar por los lados.
    var stretchX = false, stretchY = false
}

/// Recuadro con tiradores: mover, escalar, girar y estirar.
final class SelectionBox: UIView {
    weak var owner: PageOverlay?
    private var model: SelectionFrame
    var scale: CGFloat { didSet { layoutBox() } }
    /// Imagen de lo seleccionado, visible solo mientras se manipula.
    let snapshot = UIImageView()
    private let border = CAShapeLayer()
    private var handles: [Handle: UIView] = [:]
    private var live = Similarity.identity
    private var liveSize: CGSize?
    private var startAngle: CGFloat = 0, startDistance: CGFloat = 1

    private enum Handle: CaseIterable { case scale, rotate, width, height }

    init(frame model: SelectionFrame, scale: CGFloat) {
        self.model = model
        self.scale = scale
        super.init(frame: .zero)
        snapshot.contentMode = .scaleToFill
        addSubview(snapshot)
        border.fillColor = nil
        border.strokeColor = (model.locked ? UIColor.systemOrange : .systemBlue).cgColor
        border.lineWidth = 1.2
        layer.addSublayer(border)
        if !model.locked {
            var kinds: [Handle] = [.scale, .rotate]
            if model.stretchX { kinds.append(.width) }
            if model.stretchY { kinds.append(.height) }
            for k in kinds {
                let v = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 14))
                v.backgroundColor = k == .rotate ? .systemBlue : .white
                v.layer.cornerRadius = k == .width || k == .height ? 3 : 7
                v.layer.borderWidth = 1.5
                v.layer.borderColor = UIColor.systemBlue.cgColor
                v.isUserInteractionEnabled = false
                addSubview(v)
                handles[k] = v
            }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
            pan.maximumNumberOfTouches = 1
            addGestureRecognizer(pan)
        }
        layoutBox()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -10, dy: -10).contains(point) || handle(at: point) != nil
    }

    private func handle(at p: CGPoint) -> Handle? {
        handles.min { $0.value.center.distance(to: p) < $1.value.center.distance(to: p) }
            .flatMap { $0.value.center.distance(to: p) < 24 ? $0.key : nil }
    }

    private func layoutBox() {
        let size = (liveSize ?? model.size) * live.scale
        // Al estirar, la esquina superior izquierda queda fija.
        var middle = live.apply(model.center)
        if let s = liveSize {
            let d = Similarity(rotation: model.rotation).apply(CGPoint(x: (s.width - model.size.width) / 2, y: (s.height - model.size.height) / 2))
            middle = middle + d
        }
        transform = .identity
        bounds = CGRect(origin: .zero, size: size * scale)
        center = middle * scale
        transform = CGAffineTransform(rotationAngle: model.rotation + live.rotation)
        snapshot.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.path = CGPath(rect: bounds.insetBy(dx: -4, dy: -4), transform: nil)
        CATransaction.commit()
        let b = bounds.insetBy(dx: -4, dy: -4)
        handles[.scale]?.center = CGPoint(x: b.maxX, y: b.maxY)
        handles[.rotate]?.center = CGPoint(x: b.midX, y: b.minY - 26)
        handles[.width]?.center = CGPoint(x: b.maxX, y: b.midY)
        handles[.height]?.center = CGPoint(x: b.midX, y: b.maxY)
    }

    private var active: Handle?

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard let owner else { return }
        let pivot = model.center * scale
        let p = g.location(in: owner)
        switch g.state {
        case .began:
            // El gesto se reconoce tras unos puntos de recorrido: cuenta dónde empezó.
            let moved = g.translation(in: owner)
            let start = p - moved
            active = handle(at: convert(start, from: owner))
            startAngle = atan2(start.y - pivot.y, start.x - pivot.x)
            startDistance = max(8, start.distance(to: pivot))
            owner.delegate?.overlayWillTransform(owner)
        case .changed:
            let d = g.translation(in: owner) * (1 / scale)
            switch active {
            case nil: live = .translation(d)
            case .scale?: live = .about(model.center, scale: max(0.05, min(20, p.distance(to: pivot) / startDistance)))
            case .rotate?:
                var a = atan2(p.y - pivot.y, p.x - pivot.x) - startAngle
                // Se ajusta a múltiplos de 45° del giro total.
                let total = model.rotation + a, near = (total / (.pi / 4)).rounded() * (.pi / 4)
                if abs(total - near) < 0.05 { a = near - model.rotation }
                live = .about(model.center, rotation: a)
            case .width?, .height?:
                let local = Similarity(rotation: -model.rotation).apply(d)
                liveSize = CGSize(width: max(20, model.size.width + (active == .width ? local.x : 0)),
                                  height: max(12, model.size.height + (active == .height ? local.y : 0)))
            }
            layoutBox()
        case .ended:
            if let s = liveSize { owner.delegate?.overlay(owner, stretched: s) } else { owner.delegate?.overlay(owner, transformed: live) }
        default:
            live = .identity
            liveSize = nil
            owner.delegate?.overlay(owner, transformed: .identity)
        }
    }
}
