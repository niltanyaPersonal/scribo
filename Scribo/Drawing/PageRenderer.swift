import PencilKit
import UIKit

/// Estado editable de una página en memoria.
struct PageState: Equatable, @unchecked Sendable {
    var drawing = PKDrawing()
    var elements: [PageElement] = []
}

/// Dibuja una página en cualquier contexto. Pantalla, miniaturas, imágenes y PDF comparten este código,
/// de modo que lo exportado coincide con lo que se ve. Coordenadas de página, origen arriba a la izquierda.
enum PageRenderer {
    static func draw(_ page: PageInfo, _ state: PageState, _ loader: AssetLoader, in ctx: CGContext, inkScale: CGFloat, ink: Bool = true) {
        drawBackground(page, loader, in: ctx)
        for e in state.elements where !e.aboveInk { draw(e, loader, in: ctx, scale: inkScale) }
        if ink { drawInk(state.drawing, clip: CGRect(origin: .zero, size: page.size), in: ctx, scale: inkScale) }
        for e in state.elements where e.aboveInk { draw(e, loader, in: ctx, scale: inkScale) }
    }

    static func image(_ page: PageInfo, _ state: PageState, _ loader: AssetLoader, scale: CGFloat, region: CGRect? = nil, ink: Bool = true) -> UIImage {
        let r = region ?? CGRect(origin: .zero, size: page.size)
        return bitmap(r, scale: scale) { draw(page, state, loader, in: $0, inkScale: scale, ink: ink) }
    }

    static func background(_ page: PageInfo, _ loader: AssetLoader, region: CGRect, scale: CGFloat) -> UIImage {
        bitmap(region, scale: scale) { drawBackground(page, loader, in: $0) }
    }

    private static func bitmap(_ region: CGRect, scale: CGFloat, _ body: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: region.size, format: format).image { r in
            r.cgContext.translateBy(x: -region.minX, y: -region.minY)
            body(r.cgContext)
        }
    }

    // MARK: Fondo

    static func drawBackground(_ page: PageInfo, _ loader: AssetLoader, in ctx: CGContext) {
        let t = page.template, full = CGRect(origin: .zero, size: page.size)
        ctx.setFillColor((page.pdf == nil ? t.paper : .white).uiColor.cgColor)
        ctx.fill(full)
        if let pdf = page.pdf { drawAsset(pdf, loader, in: ctx, size: page.size); return }
        if t.kind == .custom {
            if let c = t.custom { drawAsset(c, loader, in: ctx, size: page.size) }
            return
        }
        let layout = TemplateLayout(t, size: page.size)
        for l in layout.lines {
            ctx.setStrokeColor(t.rule.with(alpha: t.rule.a * l.strength).uiColor.cgColor)
            ctx.setLineWidth(l.width)
            ctx.strokeLineSegments(between: [l.from, l.to])
        }
        ctx.setFillColor(t.rule.uiColor.cgColor)
        for d in layout.dots { ctx.fillEllipse(in: CGRect(x: d.x - 0.9, y: d.y - 0.9, width: 1.8, height: 1.8)) }
        guard !layout.labels.isEmpty else { return }
        let dark = t.paper.luminance < 0.4
        UIGraphicsPushContext(ctx)
        for l in layout.labels {
            NSAttributedString(string: l.text, attributes: [
                .font: UIFont.systemFont(ofSize: l.size, weight: .medium),
                .foregroundColor: UIColor(white: dark ? 0.75 : 0.45, alpha: 1),
            ]).draw(at: l.origin)
        }
        UIGraphicsPopContext()
    }

    private static func drawAsset(_ a: AssetPage, _ loader: AssetLoader, in ctx: CGContext, size: CGSize) {
        guard a.asset.lowercased().hasSuffix(".pdf") else {
            guard let image = loader.image(a.asset, maxPixel: 2048), image.size.width > 0, image.size.height > 0 else { return }
            let k = min(size.width / image.size.width, size.height / image.size.height)
            UIGraphicsPushContext(ctx)
            image.draw(in: CGRect(center: CGPoint(x: size.width / 2, y: size.height / 2), size: image.size * k))
            UIGraphicsPopContext()
            return
        }
        loader.pdfLock.lock()
        defer { loader.pdfLock.unlock() }
        guard let page = loader.pdf(a.asset)?.page(at: a.index + 1) else { return }
        let natural = displaySize(page)
        guard natural.width > 0, natural.height > 0 else { return }
        let k = min(size.width / natural.width, size.height / natural.height)
        ctx.saveGState()
        ctx.translateBy(x: (size.width - natural.width * k) / 2, y: (size.height + natural.height * k) / 2)
        ctx.scaleBy(x: k, y: -k)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: natural), rotate: 0, preserveAspectRatio: true))
        ctx.clip(to: page.getBoxRect(.cropBox))
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }

    /// Tamaño visible teniendo en cuenta la rotación declarada en el PDF.
    static func displaySize(_ page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox).size
        return page.rotationAngle % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
    }

    // MARK: Tinta y elementos

    private static func drawInk(_ d: PKDrawing, clip: CGRect, in ctx: CGContext, scale: CGFloat) {
        // Solo se rasteriza la zona con tinta, alineada a píxel para no emborronar.
        let area = d.bounds.insetBy(dx: -8, dy: -8).intersection(clip)
        guard !d.strokes.isEmpty, !area.isNull, area.width > 0, area.height > 0 else { return }
        let x0 = floor(area.minX * scale) / scale, y0 = floor(area.minY * scale) / scale
        let r = CGRect(x: x0, y: y0, width: ceil((area.maxX - x0) * scale) / scale, height: ceil((area.maxY - y0) * scale) / scale)
        UIGraphicsPushContext(ctx)
        d.render(r, scale: scale).draw(in: r)
        UIGraphicsPopContext()
    }

    static func draw(_ e: PageElement, _ loader: AssetLoader, in ctx: CGContext, scale: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: e.center.x, y: e.center.y)
        ctx.rotate(by: e.rotation)
        ctx.translateBy(x: -e.size.width / 2, y: -e.size.height / 2)
        drawLocal(e, loader, in: ctx, scale: scale)
        ctx.restoreGState()
    }

    /// Dibuja el elemento sin posición ni giro, con el origen en su esquina.
    static func drawLocal(_ e: PageElement, _ loader: AssetLoader, in ctx: CGContext, scale: CGFloat) {
        let box = CGRect(origin: .zero, size: e.size)
        switch e.kind {
        case .text(let t):
            UIGraphicsPushContext(ctx)
            TextStyle.attributed(t).draw(with: box.insetBy(dx: TextStyle.inset, dy: TextStyle.inset), options: [.usesLineFragmentOrigin], context: nil)
            UIGraphicsPopContext()
        case .image(let c):
            // Con recorte hace falta más resolución para que la parte visible no pierda detalle.
            let zoom = 1 / max(0.05, min(c.crop.width, c.crop.height))
            guard let image = loader.image(c.asset, maxPixel: max(e.size.width, e.size.height) * scale * zoom), let cg = image.cgImage else {
                drawMissing(box, in: ctx)
                return
            }
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            let part = cg.cropping(to: CGRect(x: c.crop.minX * w, y: c.crop.minY * h, width: c.crop.width * w, height: c.crop.height * h)) ?? cg
            UIGraphicsPushContext(ctx)
            UIImage(cgImage: part).draw(in: box)
            UIGraphicsPopContext()
        case .shape(let s):
            let path = ShapePath.path(s, size: e.size)
            if let fill = s.fill, !s.kind.isLinear {
                ctx.addPath(path); ctx.setFillColor(fill.uiColor.cgColor); ctx.fillPath()
            }
            ctx.addPath(path)
            ctx.setStrokeColor(s.stroke.uiColor.cgColor)
            ctx.setLineWidth(s.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        case .smart(let s):
            guard s.natural.width > 0, s.natural.height > 0 else { return }
            let k = e.size.width / s.natural.width
            ctx.scaleBy(x: k, y: k)
            SmartRenderer.draw(s, in: ctx, scale: scale * k)
        case .group(let g):
            guard g.naturalSize.width > 0, g.naturalSize.height > 0 else { return }
            let k = e.size.width / g.naturalSize.width
            ctx.scaleBy(x: k, y: k)
            for c in g.children where !c.aboveInk { draw(c, loader, in: ctx, scale: scale * k) }
            if let d = try? PKDrawing.decode(g.ink) {
                drawInk(d, clip: CGRect(origin: .zero, size: g.naturalSize).insetBy(dx: -20, dy: -20), in: ctx, scale: scale * k)
            }
            for c in g.children where c.aboveInk { draw(c, loader, in: ctx, scale: scale * k) }
        }
    }

    private static func drawMissing(_ box: CGRect, in ctx: CGContext) {
        ctx.setStrokeColor(UIColor.systemRed.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(box.insetBy(dx: 1, dy: 1))
        ctx.strokeLineSegments(between: [box.origin, CGPoint(x: box.maxX, y: box.maxY)])
    }
}

enum ShapePath {
    static func linearHeight(_ lineWidth: CGFloat) -> CGFloat { max(16, lineWidth * 6) }

    static func path(_ s: ShapeContent, size: CGSize) -> CGPath {
        let r = CGRect(origin: .zero, size: size).insetBy(dx: min(s.lineWidth / 2, size.width / 2.1), dy: min(s.lineWidth / 2, size.height / 2.1))
        let p = CGMutablePath()
        switch s.kind {
        case .line, .arrow:
            let tip = CGPoint(x: r.maxX, y: r.midY)
            p.move(to: CGPoint(x: r.minX, y: r.midY))
            p.addLine(to: tip)
            if s.kind == .arrow {
                let head = min(max(9, s.lineWidth * 3.6), size.width * 0.5)
                p.move(to: CGPoint(x: tip.x - head, y: tip.y - head * 0.6))
                p.addLine(to: tip)
                p.addLine(to: CGPoint(x: tip.x - head, y: tip.y + head * 0.6))
            }
        case .rectangle: p.addRect(r)
        case .ellipse, .circle: p.addEllipse(in: r)
        case .triangle:
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
        return p
    }

    /// Elemento resultante de arrastrar desde `a` hasta `b`.
    static func element(_ content: ShapeContent, from a: CGPoint, to b: CGPoint) -> PageElement {
        let mid = (a + b) * 0.5
        if content.kind.isLinear {
            var angle = atan2(b.y - a.y, b.x - a.x)
            let step = CGFloat.pi / 12, near = (angle / step).rounded() * step
            if abs(near - angle) < 0.035 { angle = near }
            return PageElement(center: mid, size: CGSize(width: max(4, a.distance(to: b)), height: linearHeight(content.lineWidth)),
                               rotation: angle, kind: .shape(content))
        }
        var box = CGRect(from: a, to: b)
        if content.kind == .circle {
            let d = max(box.width, box.height)
            box = CGRect(from: a, to: CGPoint(x: a.x + (b.x < a.x ? -d : d), y: a.y + (b.y < a.y ? -d : d)))
        }
        return PageElement(center: box.center, size: CGSize(width: max(4, box.width), height: max(4, box.height)), kind: .shape(content))
    }
}

enum TextStyle {
    static let inset: CGFloat = 4
    static let fonts = ["", "Georgia", "AvenirNext-Regular", "HelveticaNeue", "TimesNewRomanPSMT", "Menlo-Regular", "Noteworthy-Light", "Bradley Hand"]

    static func font(_ t: TextContent, scale: CGFloat = 1) -> UIFont {
        let size = max(1, t.size * scale)
        let base = t.font.isEmpty ? UIFont.systemFont(ofSize: size) : UIFont(name: t.font, size: size) ?? UIFont.systemFont(ofSize: size)
        var traits: UIFontDescriptor.SymbolicTraits = []
        if t.bold { traits.insert(.traitBold) }
        if t.italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty, let d = base.fontDescriptor.withSymbolicTraits(traits) else { return base }
        return UIFont(descriptor: d, size: size)
    }

    static func alignment(_ a: TextContent.Align) -> NSTextAlignment {
        switch a {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }

    static func attributed(_ t: TextContent, scale: CGFloat = 1) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.alignment = alignment(t.align)
        return NSAttributedString(string: t.text, attributes: [.font: font(t, scale: scale), .foregroundColor: t.color.uiColor, .paragraphStyle: p])
    }

    static func height(_ t: TextContent, width: CGFloat) -> CGFloat {
        let text = t.text.isEmpty ? TextContent(text: " ", font: t.font, size: t.size) : t
        let r = attributed(text).boundingRect(with: CGSize(width: max(10, width - inset * 2), height: .greatestFiniteMagnitude),
                                              options: [.usesLineFragmentOrigin], context: nil)
        return ceil(r.height) + inset * 2 + 2
    }
}
