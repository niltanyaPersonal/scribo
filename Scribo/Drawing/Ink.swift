import PencilKit
import UIKit

extension RGBA {
    var uiColor: UIColor { UIColor(red: r, green: g, blue: b, alpha: a) }

    init(_ color: UIColor) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        // Los colores de gama amplia pueden salirse de 0…1.
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func clamp(_ v: CGFloat) -> Double { Double(max(0, min(1, v))) }
        self.init(r: clamp(r), g: clamp(g), b: clamp(b), a: clamp(a))
    }
}

enum InkKind: String, Codable, CaseIterable, Identifiable {
    case ballpoint, fountain, felt, pencil, highlighter
    var id: String { rawValue }

    var name: String {
        switch self {
        case .ballpoint: return "Bolígrafo"
        case .fountain: return "Pluma estilográfica"
        case .felt: return "Rotulador fino"
        case .pencil: return "Lápiz"
        case .highlighter: return "Subrayador"
        }
    }

    var symbol: String {
        switch self {
        case .ballpoint: return "pencil.tip"
        case .fountain: return "paintbrush.pointed"
        case .felt: return "pencil.line"
        case .pencil: return "pencil"
        case .highlighter: return "highlighter"
        }
    }

    var type: PKInkingTool.InkType {
        switch self {
        case .ballpoint: return .monoline
        case .fountain: return .fountainPen
        case .felt: return .pen
        case .pencil: return .pencil
        case .highlighter: return .marker
        }
    }

    var widthRange: ClosedRange<CGFloat> {
        switch self {
        // Dentro de lo que admite cada tinta: fuera de ahí el control no tendría efecto.
        case .ballpoint: return 0.5...4
        case .fountain: return 1.5...14
        case .felt: return 0.9...16
        case .pencil: return 2.4...16
        case .highlighter: return 7.5...40
        }
    }

    var defaultStyle: InkStyle {
        switch self {
        case .ballpoint: return InkStyle(color: .ink, width: 1.6)
        case .fountain: return InkStyle(color: RGBA(hex: 0x1F3A6E), width: 3)
        case .felt: return InkStyle(color: .ink, width: 2.4)
        case .pencil: return InkStyle(color: RGBA(hex: 0x3C3F46), width: 2.6)
        case .highlighter: return InkStyle(color: RGBA(hex: 0xFFD84D, a: 0.8), width: 16)
        }
    }
}

/// La opacidad va en el canal alfa del color.
struct InkStyle: Codable, Hashable {
    var color: RGBA
    var width: CGFloat

    func tool(_ kind: InkKind) -> PKInkingTool {
        let valid = kind.type.validWidthRange
        return PKInkingTool(kind.type, color: color.uiColor, width: min(max(width, valid.lowerBound), valid.upperBound))
    }
}

extension CGAffineTransform {
    init(_ s: Similarity) {
        let c = cos(s.rotation) * s.scale, n = sin(s.rotation) * s.scale
        self.init(a: c, b: n, c: -n, d: c, tx: s.tx, ty: s.ty)
    }
}

extension PKStroke {
    func applying(_ s: Similarity) -> PKStroke {
        var copy = self
        copy.transform = transform.concatenating(CGAffineTransform(s))
        return copy
    }

    /// Puntos visibles en coordenadas de página. Un trazo borrado a medias puede tener varios tramos.
    func visiblePoints(spacing: CGFloat = 5) -> [CGPoint] {
        guard path.count > 0 else { return [] }
        let whole: ClosedRange<CGFloat> = 0...CGFloat(max(0, path.count - 1))
        let ranges = mask == nil ? [whole] : maskedPathRanges
        return ranges.flatMap { r in
            path.interpolatedPoints(in: r, by: .distance(spacing)).map { $0.location.applying(transform) }
        }
    }

    func recolored(_ color: RGBA) -> PKStroke {
        var copy = self
        // Conserva la opacidad del trazo: cambiar de color no vuelve opaco un subrayado.
        var a: CGFloat = 1
        ink.color.getRed(nil, green: nil, blue: nil, alpha: &a)
        copy.ink = PKInk(ink.inkType, color: color.with(alpha: Double(a)).uiColor)
        return copy
    }

    /// PencilKit no pinta nada por debajo de este tamaño de punto en las tintas de línea limpia.
    static func invisibleSize(_ type: PKInkingTool.InkType) -> CGFloat {
        switch type {
        case .pen, .monoline, .fountainPen: return 2
        default: return 0
        }
    }

    func thickened(_ k: CGFloat) -> PKStroke {
        // Se escala solo la parte visible: si no, afinar un trazo lo haría desaparecer.
        let base = PKStroke.invisibleSize(ink.inkType)
        let least = base > 0 ? base + 0.2 : 1
        func scaled(_ v: CGFloat) -> CGFloat { max(min(v, least), base + (v - base) * k) }
        let points = path.map { p in
            PKStrokePoint(location: p.location, timeOffset: p.timeOffset,
                          size: CGSize(width: scaled(p.size.width), height: scaled(p.size.height)),
                          opacity: p.opacity, force: p.force, azimuth: p.azimuth, altitude: p.altitude)
        }
        var copy = self
        copy.path = PKStrokePath(controlPoints: points, creationDate: path.creationDate)
        return copy
    }

    /// Trazo regular a partir de un contorno, con la misma tinta y el grosor medio del original.
    static func outline(_ points: [CGPoint], like stroke: PKStroke) -> PKStroke {
        let n = CGFloat(max(1, stroke.path.count))
        let sum = stroke.path.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.size.width, y: $0.y + $1.size.height) }
        let side = max(PKStroke.invisibleSize(stroke.ink.inkType) + 0.3, max(sum.x, sum.y) / n)
        let opacity = stroke.path.reduce(CGFloat(0)) { $0 + $1.opacity } / n
        let controls = points.enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: Double(i) * 0.002, size: CGSize(width: side, height: side),
                          opacity: opacity, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: controls, creationDate: Date()))
    }
}

extension PKDrawing {
    /// Los datos vacíos equivalen a un dibujo vacío; cualquier otro fallo se propaga.
    static func decode(_ data: Data) throws -> PKDrawing { data.isEmpty ? PKDrawing() : try PKDrawing(data: data) }

    /// Los colores se guardan tal como se eligieron: siempre se renderiza en apariencia clara,
    /// porque en oscuro PencilKit invertiría la tinta.
    func render(_ rect: CGRect, scale: CGFloat) -> UIImage {
        var out = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent { out = image(from: rect, scale: scale) }
        return out
    }
}
