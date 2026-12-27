import Foundation

// Geometría pura, sin UIKit: se puede probar en cualquier plataforma.

func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }

extension CGPoint {
    var length: CGFloat { (x * x + y * y).squareRoot() }
    func distance(to other: CGPoint) -> CGFloat { (self - other).length }
}

extension CGSize {
    static func * (a: CGSize, k: CGFloat) -> CGSize { CGSize(width: a.width * k, height: a.height * k) }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
    init(center: CGPoint, size: CGSize) {
        self.init(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }
    init(from a: CGPoint, to b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
    static func bounding(_ points: [CGPoint]) -> CGRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Transformación de semejanza p → scale·R(rotation)·p + (tx, ty).
/// Mover, escalar y girar una selección es siempre una de estas.
struct Similarity: Codable, Equatable {
    var scale: CGFloat = 1
    var rotation: CGFloat = 0
    var tx: CGFloat = 0
    var ty: CGFloat = 0

    static let identity = Similarity()

    static func translation(_ d: CGPoint) -> Similarity { Similarity(scale: 1, rotation: 0, tx: d.x, ty: d.y) }

    /// Escala y gira dejando fijo `pivot`.
    static func about(_ pivot: CGPoint, scale: CGFloat = 1, rotation: CGFloat = 0) -> Similarity {
        let moved = Similarity(scale: scale, rotation: rotation).apply(pivot)
        return Similarity(scale: scale, rotation: rotation, tx: pivot.x - moved.x, ty: pivot.y - moved.y)
    }

    func apply(_ p: CGPoint) -> CGPoint {
        let c = cos(rotation), s = sin(rotation)
        return CGPoint(x: scale * (c * p.x - s * p.y) + tx, y: scale * (s * p.x + c * p.y) + ty)
    }
}

enum Polygon {
    /// Regla par-impar.
    static func contains(_ p: CGPoint, in poly: [CGPoint]) -> Bool {
        guard poly.count > 2 else { return false }
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    static func area(_ poly: [CGPoint]) -> CGFloat {
        guard poly.count > 2 else { return 0 }
        var sum: CGFloat = 0
        for i in 0..<poly.count {
            let a = poly[i], b = poly[(i + 1) % poly.count]
            sum += a.x * b.y - b.x * a.y
        }
        return abs(sum) / 2
    }

    /// Envolvente convexa (cadena monótona de Andrew).
    static func convexHull(_ input: [CGPoint]) -> [CGPoint] {
        let pts = input.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard pts.count > 2 else { return pts }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        func half(_ seq: [CGPoint]) -> [CGPoint] {
            var out: [CGPoint] = []
            for p in seq {
                while out.count >= 2, cross(out[out.count - 2], out[out.count - 1], p) <= 0 { out.removeLast() }
                out.append(p)
            }
            out.removeLast()
            return out
        }
        return half(pts) + half(pts.reversed())
    }

    /// Distancia de un punto al segmento a-b.
    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let d = b - a
        let len2 = d.x * d.x + d.y * d.y
        guard len2 > 0 else { return p.distance(to: a) }
        let t = max(0, min(1, ((p.x - a.x) * d.x + (p.y - a.y) * d.y) / len2))
        return p.distance(to: a + d * t)
    }
}
