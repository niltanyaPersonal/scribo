import Foundation

/// Endereza un diagrama dibujado a mano: alinea las cajas que casi lo estaban y lleva las líneas hasta ellas.
enum DiagramTidy {
    static let minimumSize: CGFloat = 40

    /// `nil` si el trazo no es una figura o es tan pequeño que probablemente sea letra.
    static func shape(_ points: [CGPoint]) -> RecognizedShape? {
        guard let b = CGRect.bounding(points), CGPoint(x: b.width, y: b.height).length >= minimumSize else { return nil }
        return ShapeRecognizer.recognize(points)
    }

    /// Mismo orden que la entrada. Las figuras solo se desplazan; nunca cambian de tamaño.
    static func tidy(_ shapes: [RecognizedShape], align: CGFloat = 14, reach: CGFloat = 30) -> [RecognizedShape] {
        var out = shapes
        let closed = out.indices.filter { out[$0].isClosed }
        func snapAxis(_ get: (CGPoint) -> CGFloat, _ move: (CGFloat) -> CGPoint) {
            var done: Set<Int> = []
            for i in closed where !done.contains(i) {
                let c = get(out[i].center)
                let row = closed.filter { !done.contains($0) && abs(get(out[$0].center) - c) <= align }
                guard row.count > 1 else { continue }
                let mean = row.map { get(out[$0].center) }.reduce(0, +) / CGFloat(row.count)
                for k in row { out[k] = out[k].moved(by: move(mean - get(out[k].center))); done.insert(k) }
            }
        }
        snapAxis({ $0.x }) { CGPoint(x: $0, y: 0) }
        snapAxis({ $0.y }) { CGPoint(x: 0, y: $0) }
        let boxes = closed.map { out[$0] }
        for i in out.indices { if case .line(let a, let b) = out[i] { out[i] = attach(a, b, to: boxes, reach: reach) } }
        return out
    }

    /// Lleva los extremos hasta el borde de la figura cercana, preferiblemente al centro de un lado.
    static func attach(_ a: CGPoint, _ b: CGPoint, to boxes: [RecognizedShape], reach: CGFloat = 30) -> RecognizedShape {
        func end(_ p: CGPoint) -> CGPoint {
            let near = boxes.map { $0.anchor(near: p, reach: reach) }.min { $0.distance(to: p) < $1.distance(to: p) }
            return near.flatMap { $0.distance(to: p) <= reach ? $0 : nil } ?? p
        }
        let p = end(a), q = end(b)
        // Si los dos extremos caen en el mismo punto, la línea desaparecería.
        return p.distance(to: q) < 8 ? .line(a, b) : .line(p, q)
    }
}

extension RecognizedShape {
    var isClosed: Bool { if case .line = self { return false } else { return true } }

    var center: CGPoint {
        switch self {
        case .line(let a, let b): return (a + b) * 0.5
        case .ellipse(let c, _, _): return c
        case .polygon(let v): return CGRect.bounding(v)?.center ?? .zero
        }
    }

    func moved(by d: CGPoint) -> RecognizedShape {
        switch self {
        case .line(let a, let b): return .line(a + d, b + d)
        case .ellipse(let c, let s, let r): return .ellipse(center: c + d, size: s, rotation: r)
        case .polygon(let v): return .polygon(v.map { $0 + d })
        }
    }

    /// Punto del borde al que debería ir una línea que acaba en `p`.
    fileprivate func anchor(near p: CGPoint, reach: CGFloat) -> CGPoint {
        func closest(_ v: [CGPoint]) -> CGPoint { v.min { $0.distance(to: p) < $1.distance(to: p) } ?? p }
        switch self {
        case .line: return CGPoint(x: CGFloat.infinity, y: CGFloat.infinity)
        case .polygon(let v):
            let mid = closest(v.indices.map { (v[$0] + v[($0 + 1) % v.count]) * 0.5 })
            return mid.distance(to: p) <= reach ? mid : closest(outline(step: 2))
        case .ellipse(let c, let s, let r):
            let t = Similarity(scale: 1, rotation: r, tx: c.x, ty: c.y)
            let mid = closest([CGPoint(x: s.width / 2, y: 0), CGPoint(x: -s.width / 2, y: 0), CGPoint(x: 0, y: s.height / 2), CGPoint(x: 0, y: -s.height / 2)].map(t.apply))
            return mid.distance(to: p) <= reach ? mid : closest(outline(step: 2))
        }
    }
}
