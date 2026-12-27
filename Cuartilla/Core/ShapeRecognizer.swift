import Foundation

enum RecognizedShape: Equatable {
    case line(CGPoint, CGPoint)
    case ellipse(center: CGPoint, size: CGSize, rotation: CGFloat)
    /// Triángulos y rectángulos: vértices en orden.
    case polygon([CGPoint])

    /// Contorno muestreado cada `step` puntos, listo para convertirlo en trazo.
    func outline(step: CGFloat = 3) -> [CGPoint] {
        switch self {
        case .line(let a, let b):
            return Self.sample([a, b], step: step)
        case .polygon(let v):
            return Self.sample(v + [v[0]], step: step)
        case .ellipse(let c, let size, let rot):
            let n = max(48, Int((size.width + size.height) * 1.6 / step))
            let t = Similarity(scale: 1, rotation: rot, tx: c.x, ty: c.y)
            return (0...n).map { i in
                let a = CGFloat(i) / CGFloat(n) * 2 * .pi
                return t.apply(CGPoint(x: cos(a) * size.width / 2, y: sin(a) * size.height / 2))
            }
        }
    }

    /// Los vértices se repiten tres veces: un B-spline cúbico pasa exactamente por un punto
    /// triple, de modo que las esquinas quedan vivas en lugar de redondeadas.
    private static func sample(_ vertices: [CGPoint], step: CGFloat) -> [CGPoint] {
        var out: [CGPoint] = []
        for i in 0..<(vertices.count - 1) {
            let a = vertices[i], b = vertices[i + 1]
            out += [a, a, a]
            let n = max(1, Int(a.distance(to: b) / step))
            for k in 1..<max(2, n) where n > 1 { out.append(a + (b - a) * (CGFloat(k) / CGFloat(n))) }
        }
        if let last = vertices.last { out += [last, last, last] }
        return out
    }
}

/// Clasifica un trazo por la proporción entre áreas (envolvente, rectángulo mínimo y triángulo
/// inscrito máximo). Es invariante a tamaño y giro y tolera el pulso de la mano.
enum ShapeRecognizer {
    static func recognize(_ raw: [CGPoint]) -> RecognizedShape? {
        let pts = decimate(raw)
        guard pts.count >= 2, let box = CGRect.bounding(pts) else { return nil }
        let diagonal = CGPoint(x: box.width, y: box.height).length
        guard diagonal > 18 else { return nil }
        let a = pts[0], b = pts[pts.count - 1]

        let span = a.distance(to: b)
        if span > diagonal * 0.85 {
            let deviation = pts.map { Polygon.distance($0, toSegment: a, b) }.max() ?? 0
            if deviation < span * 0.06 { return .line(snap(a, b).0, snap(a, b).1) }
        }

        // Figura cerrada: el final vuelve cerca del principio.
        guard span < diagonal * 0.28 else { return nil }
        let hull = Polygon.convexHull(pts)
        let hullArea = Polygon.area(hull)
        guard hullArea > 0, Polygon.area(pts) / hullArea > 0.8 else { return nil }

        let (triangle, triangleArea) = largestTriangle(hull)
        if triangleArea / hullArea > 0.76 { return .polygon(triangle) }

        let rect = minimumRectangle(hull)
        guard rect.size.width > 0, rect.size.height > 0 else { return nil }
        let fill = hullArea / (rect.size.width * rect.size.height)
        if fill > 0.885 {
            let t = Similarity(scale: 1, rotation: level(rect.angle), tx: rect.center.x, ty: rect.center.y)
            let w = rect.size.width / 2, h = rect.size.height / 2
            return .polygon([CGPoint(x: -w, y: -h), CGPoint(x: w, y: -h), CGPoint(x: w, y: h), CGPoint(x: -w, y: h)].map(t.apply))
        }
        guard fill > 0.68 else { return nil }
        let ratio = min(rect.size.width, rect.size.height) / max(rect.size.width, rect.size.height)
        if ratio > 0.86 {
            // Un círculo dibujado a mano: el tamaño sale del área, menos sensible a picos.
            let d = 2 * (hullArea / .pi).squareRoot()
            return .ellipse(center: rect.center, size: CGSize(width: d, height: d), rotation: 0)
        }
        return .ellipse(center: rect.center, size: rect.size, rotation: level(rect.angle))
    }

    /// Endereza líneas casi horizontales o verticales (±4°).
    private static func snap(_ a: CGPoint, _ b: CGPoint) -> (CGPoint, CGPoint) {
        let angle = atan2(b.y - a.y, b.x - a.x)
        let quarter = (angle / (.pi / 2)).rounded() * (.pi / 2)
        guard abs(angle - quarter) < 4 * .pi / 180 else { return (a, b) }
        let len = a.distance(to: b)
        return (a, CGPoint(x: a.x + len * cos(quarter), y: a.y + len * sin(quarter)))
    }

    private static func level(_ angle: CGFloat) -> CGFloat {
        let quarter = (angle / (.pi / 2)).rounded() * (.pi / 2)
        return abs(angle - quarter) < 8 * .pi / 180 ? quarter : angle
    }

    private static func decimate(_ raw: [CGPoint]) -> [CGPoint] {
        var out: [CGPoint] = []
        for p in raw where out.last.map({ $0.distance(to: p) >= 1.5 }) ?? true { out.append(p) }
        guard out.count > 160 else { return out }
        let k = Double(out.count - 1) / 159
        return (0..<160).map { out[Int((Double($0) * k).rounded())] }
    }

    private static func largestTriangle(_ hull: [CGPoint]) -> ([CGPoint], CGFloat) {
        // La envolvente se reduce a 48 vértices como mucho: 48³/6 ≈ 17 000 triángulos.
        let h = hull.count <= 48 ? hull : (0..<48).map { hull[$0 * hull.count / 48] }
        var best: [CGPoint] = [], bestArea: CGFloat = 0
        guard h.count > 2 else { return (h, 0) }
        for i in 0..<(h.count - 2) {
            for j in (i + 1)..<(h.count - 1) {
                for k in (j + 1)..<h.count {
                    let area = abs((h[j].x - h[i].x) * (h[k].y - h[i].y) - (h[k].x - h[i].x) * (h[j].y - h[i].y)) / 2
                    if area > bestArea { bestArea = area; best = [h[i], h[j], h[k]] }
                }
            }
        }
        return (best, bestArea)
    }

    private static func minimumRectangle(_ hull: [CGPoint]) -> (center: CGPoint, size: CGSize, angle: CGFloat) {
        var best = (center: CGPoint.zero, size: CGSize.zero, angle: CGFloat(0))
        var bestArea = CGFloat.greatestFiniteMagnitude
        for i in 0..<hull.count {
            let a = hull[i], b = hull[(i + 1) % hull.count]
            var angle = atan2(b.y - a.y, b.x - a.x)
            // Normaliza a (-45°, 45°] para que ancho y alto no se intercambien.
            while angle > .pi / 4 { angle -= .pi / 2 }
            while angle <= -.pi / 4 { angle += .pi / 2 }
            let back = Similarity(scale: 1, rotation: -angle)
            guard let box = CGRect.bounding(hull.map(back.apply)) else { continue }
            if box.width * box.height < bestArea {
                bestArea = box.width * box.height
                best = (Similarity(scale: 1, rotation: angle).apply(box.center), box.size, angle)
            }
        }
        return best
    }
}
