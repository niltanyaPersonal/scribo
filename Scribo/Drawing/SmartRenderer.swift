import SwiftMath
import UIKit

/// Dibuja los objetos inteligentes con el origen en su esquina y a su tamaño natural.
enum SmartRenderer {
    static func make(_ kind: SmartContent.Kind) -> SmartContent { SmartContent(kind: kind, natural: naturalSize(kind)) }

    static func naturalSize(_ kind: SmartContent.Kind) -> CGSize {
        switch kind {
        case .graph: return CGSize(width: 360, height: 270)
        case .code(let c): return codeLayout(c).size
        case .formula(let f): return (formula(f, zoom: 1)?.size ?? text(f.latex, .systemFont(ofSize: 16), f.color).size()).padded(6)
        case .timeline(let o): return timeline(o, in: nil)
        case .map(let o): return mapLayout(o)?.size.padded(4) ?? CGSize(width: 120, height: 40)
        }
    }

    /// - Parameter scale: píxeles por punto natural; solo afecta a la nitidez de las fórmulas.
    static func draw(_ s: SmartContent, in ctx: CGContext, scale: CGFloat) {
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }
        switch s.kind {
        case .graph(let g): graph(g, CGRect(origin: .zero, size: s.natural), ctx)
        case .code(let c): code(c, ctx)
        case .formula(let f):
            if let i = formula(f, zoom: scale / 2) { i.image.draw(in: CGRect(origin: CGPoint(x: 6, y: 6), size: i.size)) }
            else { text(f.latex, .systemFont(ofSize: 16), RGBA(hex: 0xC2362F)).draw(at: CGPoint(x: 6, y: 6)) }
        case .timeline(let o): _ = timeline(o, in: ctx)
        case .map(let o): map(o, ctx)
        }
    }

    static func image(_ s: SmartContent, scale: CGFloat = 2) -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = min(scale, 3000 / max(s.natural.width, s.natural.height, 1))
        f.opaque = false
        return UIGraphicsImageRenderer(size: s.natural, format: f).image { draw(s, in: $0.cgContext, scale: f.scale) }
    }

    private static func text(_ s: String, _ font: UIFont, _ c: RGBA) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: c.uiColor])
    }

    // MARK: Fórmulas

    private static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 80; return c }()

    static func isValid(latex: String) -> Bool { formula(FormulaContent(latex: latex), zoom: 1) != nil }

    private static func formula(_ f: FormulaContent, zoom: CGFloat) -> (image: UIImage, size: CGSize)? {
        guard !f.latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, f.latex.count <= 4000 else { return nil }
        // Se compone más grande y se reduce: así sigue nítida con zoom y al exportar.
        let k = max(1, min(4, zoom.rounded(.up)))
        let key = "\(k)|\(f.color.hashValue)|\(f.latex)" as NSString
        let image: UIImage
        if let hit = cache.object(forKey: key) { image = hit } else {
            var m = MathImage(latex: f.latex, fontSize: 22 * k, textColor: f.color.uiColor, labelMode: .display, textAlignment: .left)
            guard let made = m.asImage().1, made.size.width > 0, made.size.height > 0 else { return nil }
            image = made
            cache.setObject(made, forKey: key)
        }
        return (image, image.size * (1 / k))
    }

    // MARK: Gráficas

    private static func graph(_ g: GraphContent, _ box: CGRect, _ ctx: CGContext) {
        let r = box.insetBy(dx: 1, dy: 1), es = g.expressions
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil)); ctx.fillPath()
        guard g.xMax > g.xMin, g.yMax > g.yMin else { return }
        let kx = r.width / CGFloat(g.xMax - g.xMin), ky = r.height / CGFloat(g.yMax - g.yMin)
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + CGFloat(x - g.xMin) * kx, y: r.maxY - CGFloat(y - g.yMin) * ky) }
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil)); ctx.clip()
        let xs = Plot.ticks(g.xMin...g.xMax), ys = Plot.ticks(g.yMin...g.yMax, target: 6)
        ctx.setLineWidth(0.5)
        ctx.setStrokeColor(UIColor(white: 0.88, alpha: 1).cgColor)
        for x in xs { ctx.strokeLineSegments(between: [at(x, g.yMin), at(x, g.yMax)]) }
        for y in ys { ctx.strokeLineSegments(between: [at(g.xMin, y), at(g.xMax, y)]) }
        // Los ejes se quedan en el borde cuando el cero no está a la vista.
        let ax = min(max(0, g.xMin), g.xMax), ay = min(max(0, g.yMin), g.yMax)
        ctx.setLineWidth(1)
        ctx.setStrokeColor(UIColor(white: 0.35, alpha: 1).cgColor)
        ctx.strokeLineSegments(between: [at(g.xMin, ay), at(g.xMax, ay), at(ax, g.yMin), at(ax, g.yMax)])
        let font = UIFont.systemFont(ofSize: 9), grey = RGBA(r: 0.35, g: 0.35, b: 0.35)
        for x in xs where abs(x) > 1e-12 {
            let t = text(tick(x), font, grey), s = t.size(), p = at(x, ay)
            if p.x > r.minX + s.width / 2, p.x < r.maxX - s.width / 2 { t.draw(at: CGPoint(x: p.x - s.width / 2, y: min(p.y + 2, r.maxY - s.height - 1))) }
        }
        for y in ys where abs(y) > 1e-12 {
            let t = text(tick(y), font, grey), s = t.size(), p = at(ax, y)
            if p.y > r.minY + s.height / 2, p.y < r.maxY - s.height / 2 { t.draw(at: CGPoint(x: max(p.x - s.width - 3, r.minX + 2), y: p.y - s.height / 2)) }
        }
        ctx.setLineWidth(2); ctx.setLineJoin(.round); ctx.setLineCap(.round)
        for (e, c) in es {
            ctx.setStrokeColor(c.uiColor.cgColor)
            for run in Plot.curves(e, x: g.xMin...g.xMax, y: g.yMin...g.yMax) {
                ctx.addLines(between: run.map { at(Double($0.x), Double($0.y)) }); ctx.strokePath()
            }
        }
        // Leyenda, sobre fondo claro para leerse encima de una curva.
        var y = r.minY + 6
        for f in g.functions where (try? Expression(f.text)) != nil {
            let name = f.text.contains("=") ? f.text : "y = " + f.text
            let t = text(name.count > 34 ? String(name.prefix(33)) + "…" : name, .systemFont(ofSize: 11, weight: .semibold), f.color), s = t.size()
            ctx.setFillColor(UIColor(white: 1, alpha: 0.85).cgColor)
            ctx.fill(CGRect(x: r.maxX - s.width - 10, y: y - 1, width: s.width + 6, height: s.height + 2))
            t.draw(at: CGPoint(x: r.maxX - s.width - 7, y: y))
            y += s.height + 3
        }
        ctx.restoreGState()
        ctx.setLineWidth(1)
        ctx.setStrokeColor(UIColor(white: 0.75, alpha: 1).cgColor)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil)); ctx.strokePath()
    }

    private static func tick(_ v: Double) -> String { Expression.format((v * 1e9).rounded() / 1e9) }

    // MARK: Código

    private static func codeLayout(_ c: CodeContent) -> (size: CGSize, body: NSAttributedString, gutter: NSAttributedString?, gutterWidth: CGFloat) {
        let font = UIFont(name: "Menlo-Regular", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        let source = c.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "    ")
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        let plain: RGBA = c.dark ? RGBA(hex: 0xE6E8EC) : RGBA(hex: 0x24292F)
        let body = NSMutableAttributedString(string: source.isEmpty ? " " : source, attributes: [.font: font, .foregroundColor: plain.uiColor, .paragraphStyle: p])
        for s in CodeHighlighter.spans(source, c.language) {
            body.addAttribute(.foregroundColor, value: color(s.kind, c.dark).uiColor, range: NSRange(location: s.start, length: s.length))
        }
        var gutter: NSAttributedString?, gw: CGFloat = 0
        if c.numbers {
            let n = source.components(separatedBy: "\n").count, right = NSMutableParagraphStyle()
            right.lineSpacing = 2
            right.alignment = .right
            let g = NSAttributedString(string: (1...n).map(String.init).joined(separator: "\n"),
                                       attributes: [.font: font, .foregroundColor: UIColor(white: c.dark ? 0.5 : 0.65, alpha: 1), .paragraphStyle: right])
            gw = ceil(measure(g).width) + 1
            gutter = g
        }
        let b = measure(body)
        return (CGSize(width: max(120, 12 + (gw > 0 ? gw + 10 : 0) + ceil(b.width) + 14), height: 26 + ceil(b.height) + 12), body, gutter, gw)
    }

    private static func measure(_ s: NSAttributedString, width: CGFloat = .greatestFiniteMagnitude) -> CGSize {
        s.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil).size
    }

    private static func color(_ k: CodeHighlighter.Kind, _ dark: Bool) -> RGBA {
        switch k {
        case .keyword: return RGBA(hex: dark ? 0xFF7B9C : 0xB3265E)
        case .string: return RGBA(hex: dark ? 0xA5D6A7 : 0x1E7B34)
        case .comment: return RGBA(hex: dark ? 0x8B949E : 0x6E7781)
        case .number: return RGBA(hex: dark ? 0xF2B36B : 0x9A5B00)
        case .call: return RGBA(hex: dark ? 0x82B7FF : 0x1F4FA8)
        }
    }

    private static func code(_ c: CodeContent, _ ctx: CGContext) {
        let l = codeLayout(c), box = CGRect(origin: .zero, size: l.size).insetBy(dx: 0.5, dy: 0.5)
        let shape = CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(shape); ctx.setFillColor(RGBA(hex: c.dark ? 0x1E2228 : 0xF6F8FA).uiColor.cgColor); ctx.fillPath()
        ctx.addPath(shape); ctx.setStrokeColor(RGBA(hex: c.dark ? 0x3A404A : 0xD0D7DE).uiColor.cgColor); ctx.setLineWidth(1); ctx.strokePath()
        text(c.language.name, .systemFont(ofSize: 10, weight: .semibold), RGBA(hex: 0x7A828C)).draw(at: CGPoint(x: 12, y: 7))
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin], h = l.size.height
        l.gutter?.draw(with: CGRect(x: 12, y: 26, width: l.gutterWidth, height: h), options: options, context: nil)
        l.body.draw(with: CGRect(x: 12 + (l.gutterWidth > 0 ? l.gutterWidth + 10 : 0), y: 26, width: l.size.width, height: h), options: options, context: nil)
    }

    // MARK: Cronología

    /// Mide y, si hay contexto, también dibuja: así las dos cosas no pueden discrepar.
    private static func timeline(_ o: OutlineContent, in ctx: CGContext?) -> CGSize {
        let events = o.events, dateFont = UIFont.systemFont(ofSize: 13, weight: .bold), font = UIFont.systemFont(ofSize: 13)
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin]
        let dates = events.map { text($0.date, dateFont, o.color) }
        let left = min(110, ceil(dates.map { measure($0).width }.max() ?? 0)), axis = left + 14, tx = axis + 16, width: CGFloat = 250
        var y: CGFloat = 4
        if !o.title.isEmpty {
            let t = text(o.title, .systemFont(ofSize: 16, weight: .bold), .ink), h = ceil(measure(t, width: tx + width).height)
            if ctx != nil { t.draw(with: CGRect(x: 0, y: y, width: tx + width, height: h), options: options, context: nil) }
            y += h + 10
        }
        var dots: [CGFloat] = []
        for (e, d) in zip(events, dates) {
            let t = text(e.text, font, .ink), dh = ceil(measure(d, width: left).height), h = max(dh, ceil(measure(t, width: width).height), 16)
            if ctx != nil {
                d.draw(with: CGRect(x: 0, y: y, width: left + 1, height: dh + 1), options: options, context: nil)
                t.draw(with: CGRect(x: tx, y: y, width: width, height: h + 1), options: options, context: nil)
            }
            dots.append(y + 8)
            y += h + 14
        }
        if let ctx, let a = dots.first, let b = dots.last {
            ctx.setStrokeColor(o.color.with(alpha: 0.45).uiColor.cgColor)
            ctx.setLineWidth(2)
            ctx.strokeLineSegments(between: [CGPoint(x: axis, y: a), CGPoint(x: axis, y: b)])
            ctx.setFillColor(o.color.uiColor.cgColor)
            for d in dots { ctx.fillEllipse(in: CGRect(x: axis - 5, y: d - 5, width: 10, height: 10)) }
        }
        return CGSize(width: tx + width, height: max(30, y - 6))
    }

    // MARK: Mapa

    private static func node(_ s: String, _ depth: Int) -> NSAttributedString {
        text(s, .systemFont(ofSize: depth == 0 ? 15 : 12, weight: depth == 0 ? .bold : depth == 1 ? .semibold : .regular), depth == 0 ? .white : .ink)
    }

    private static func mapLayout(_ o: OutlineContent) -> MapLayout? {
        o.tree.map { MapLayout($0) { s, d in
            let m = measure(node(s, d), width: 150)
            return CGSize(width: ceil(m.width) + 20, height: ceil(m.height) + 12)
        } }
    }

    private static func map(_ o: OutlineContent, _ ctx: CGContext) {
        guard let l = mapLayout(o) else { return }
        ctx.saveGState()
        ctx.translateBy(x: 4, y: 4)
        ctx.setLineWidth(1.6)
        ctx.setStrokeColor(o.color.with(alpha: 0.6).uiColor.cgColor)
        for b in l.boxes {
            guard let p = b.parent.map({ l.boxes[$0].frame }) else { continue }
            let a = CGPoint(x: p.maxX, y: p.midY), z = CGPoint(x: b.frame.minX, y: b.frame.midY), m = (a.x + z.x) / 2
            ctx.move(to: a)
            ctx.addCurve(to: z, control1: CGPoint(x: m, y: a.y), control2: CGPoint(x: m, y: z.y))
            ctx.strokePath()
        }
        for b in l.boxes {
            let shape = CGPath(roundedRect: b.frame, cornerWidth: 8, cornerHeight: 8, transform: nil)
            ctx.addPath(shape); ctx.setFillColor(UIColor.white.cgColor); ctx.fillPath()
            ctx.addPath(shape); ctx.setFillColor(o.color.with(alpha: b.depth == 0 ? 1 : b.depth == 1 ? 0.22 : 0.08).uiColor.cgColor); ctx.fillPath()
            node(b.text, b.depth).draw(with: b.frame.insetBy(dx: 10, dy: 6), options: [.usesLineFragmentOrigin], context: nil)
        }
        ctx.restoreGState()
    }
}

private extension CGSize {
    func padded(_ p: CGFloat) -> CGSize { CGSize(width: ceil(width) + p * 2, height: ceil(height) + p * 2) }
}
