import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Observa el trazo sin interferir con PencilKit: nunca se reconoce, así que no cancela ni retrasa toques.
/// Avisa cuando el lápiz se queda quieto al final de un dibujo.
final class HoldObserver: UIGestureRecognizer {
    var onHold: (([CGPoint]) -> Bool)?
    /// El lápiz se ha movido después de detectar la forma: se descarta.
    var onCancel: (() -> Void)?
    var allowsFinger = false

    private var points: [CGPoint] = []
    private var anchor = CGPoint.zero
    private var timer: Timer?
    private var held = false
    private weak var tracked: UITouch?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, let t = touches.first(where: { $0.type == .pencil || allowsFinger }) else { return }
        tracked = t
        held = false
        points = [t.location(in: view)]
        anchor = points[0]
        restart()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        let p = t.location(in: view)
        if held {
            if p.distance(to: anchor) > 14 { held = false; onCancel?() }
            return
        }
        points += (event.coalescedTouches(for: t) ?? [t]).map { $0.location(in: view) }
        // El temblor natural de una mano quieta no reinicia la espera.
        if p.distance(to: anchor) > 4 { anchor = p; restart() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, cancelled: true) }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        guard let t = tracked, touches.contains(t) else { return }
        timer?.invalidate()
        tracked = nil
        if cancelled, held { onCancel?() }
        held = false
        state = .failed
    }

    override func reset() {
        timer?.invalidate()
        tracked = nil
        points = []
    }

    private func restart() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            // El temporizador se programa en el hilo principal y se dispara en él.
            MainActor.assumeIsolated {
                guard let self, self.tracked != nil, self.points.count > 8 else { return }
                self.held = self.onHold?(self.points) ?? false
            }
        }
    }
}

/// Arrastre que empieza con el primer contacto, sin el umbral de `UIPanGestureRecognizer`.
/// Con un segundo dedo se cancela y deja paso al zoom.
final class ImmediateDrag: UIGestureRecognizer {
    private(set) var points: [CGPoint] = []
    private weak var tracked: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if tracked != nil {
            touches.forEach { ignore($0, for: event) }
            if touches.contains(where: { $0.type == .direct }), tracked?.type == .direct { state = .cancelled }
            return
        }
        guard touches.count == 1, let t = touches.first else { state = .failed; return }
        tracked = t
        points = [t.location(in: view)]
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        points += (event.coalescedTouches(for: t) ?? [t]).map { $0.location(in: view) }
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        points.append(t.location(in: view))
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }

    override func reset() { tracked = nil; points = [] }

    var isTap: Bool { (CGRect.bounding(points).map { max($0.width, $0.height) } ?? 0) < 8 }
}
