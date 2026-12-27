import PencilKit
import UIKit

struct Selection: Equatable {
    var page: UUID
    /// Posiciones en `drawing.strokes`. Mover, escalar o recolorear no altera el orden.
    var strokes: [Int] = []
    var elements: Set<UUID> = []
    var isEmpty: Bool { strokes.isEmpty && elements.isEmpty }
}

/// Operaciones de selección sobre un `PageState`. Sin vistas, para poder probarlas.
enum SelectionEngine {
    // MARK: Elegir

    static func pick(polygon: [CGPoint], in s: PageState, page: UUID) -> Selection {
        guard let box = CGRect.bounding(polygon) else { return Selection(page: page) }
        var out = Selection(page: page)
        for (i, stroke) in s.drawing.strokes.enumerated() where stroke.renderBounds.intersects(box) {
            let pts = stroke.visiblePoints()
            guard !pts.isEmpty else { continue }
            let inside = pts.lazy.filter { Polygon.contains($0, in: polygon) }.count
            if Double(inside) >= Double(pts.count) * 0.6 { out.strokes.append(i) }
        }
        for e in s.elements where !e.locked && Polygon.contains(e.center, in: polygon) { out.elements.insert(e.id) }
        return out
    }

    /// Un toque selecciona el elemento superior (también si está bloqueado, para poder desbloquearlo) o el trazo más cercano.
    static func pick(at p: CGPoint, in s: PageState, page: UUID, tolerance: CGFloat) -> Selection {
        func element(above: Bool) -> PageElement? {
            s.elements.last { $0.aboveInk == above && $0.contains(p, tolerance: tolerance / 2) }
        }
        if let e = element(above: true) { return Selection(page: page, elements: [e.id]) }
        for i in s.drawing.strokes.indices.reversed() {
            let stroke = s.drawing.strokes[i]
            guard stroke.renderBounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p) else { continue }
            if stroke.visiblePoints(spacing: 3).contains(where: { $0.distance(to: p) < tolerance }) { return Selection(page: page, strokes: [i]) }
        }
        if let e = element(above: false) { return Selection(page: page, elements: [e.id]) }
        return Selection(page: page)
    }

    // MARK: Consultar

    static func strokes(_ sel: Selection, _ s: PageState) -> [PKStroke] {
        let all = s.drawing.strokes
        return sel.strokes.filter { all.indices.contains($0) }.map { all[$0] }
    }
    static func elements(_ sel: Selection, _ s: PageState) -> [PageElement] { s.elements.filter { sel.elements.contains($0.id) } }

    static func bounds(_ sel: Selection, _ s: PageState) -> CGRect {
        var r = CGRect.null
        for k in strokes(sel, s) { r = r.union(k.renderBounds) }
        for e in elements(sel, s) { r = r.union(e.bounds) }
        return r.isNull ? .zero : r
    }

    static func removing(_ sel: Selection, from s: PageState) -> PageState {
        var out = s
        if !sel.strokes.isEmpty {
            let drop = Set(sel.strokes)
            out.drawing = PKDrawing(strokes: s.drawing.strokes.enumerated().filter { !drop.contains($0.offset) }.map(\.element))
        }
        out.elements.removeAll { sel.elements.contains($0.id) }
        return out
    }

    // MARK: Modificar

    static func map(_ sel: Selection, _ s: PageState, stroke: ((PKStroke) -> PKStroke)? = nil, element: ((PageElement) -> PageElement)? = nil) -> PageState {
        var out = s
        if let stroke, !sel.strokes.isEmpty {
            var all = s.drawing.strokes
            for i in sel.strokes where all.indices.contains(i) { all[i] = stroke(all[i]) }
            out.drawing = PKDrawing(strokes: all)
        }
        if let element {
            for i in out.elements.indices where sel.elements.contains(out.elements[i].id) { out.elements[i] = element(out.elements[i]) }
        }
        return out
    }

    static func transform(_ sel: Selection, _ s: PageState, by t: Similarity) -> PageState {
        map(sel, s, stroke: { $0.applying(t) }, element: { $0.applying(t) })
    }

    static func recolor(_ sel: Selection, _ s: PageState, _ c: RGBA) -> PageState {
        map(sel, s, stroke: { $0.recolored(c) }, element: { recolor($0, c) })
    }

    private static func recolor(_ e: PageElement, _ c: RGBA) -> PageElement {
        var e = e
        switch e.kind {
        case .text(var t): t.color = c; e.kind = .text(t)
        case .shape(var k):
            k.stroke = c
            if let f = k.fill { k.fill = c.with(alpha: f.a) }
            e.kind = .shape(k)
        case .group(var g):
            g.children = g.children.map { recolor($0, c) }
            if let d = try? PKDrawing.decode(g.ink) { g.ink = PKDrawing(strokes: d.strokes.map { $0.recolored(c) }).dataRepresentation() }
            e.kind = .group(g)
        case .smart(let k): e.kind = .smart(k.recolored(c))
        case .image: break
        }
        return e
    }

    static func thicken(_ sel: Selection, _ s: PageState, by k: CGFloat) -> PageState {
        map(sel, s, stroke: { $0.thickened(k) }, element: { e in
            guard case .shape(var c) = e.kind else { return e }
            var e = e
            c.lineWidth = max(0.3, min(60, c.lineWidth * k))
            if c.kind.isLinear { e.size.height = ShapePath.linearHeight(c.lineWidth) }
            e.kind = .shape(c)
            return e
        })
    }

    // MARK: Agrupar

    /// Empaqueta la selección en un único elemento. Es también el formato de copiar y de las pegatinas.
    static func pack(_ sel: Selection, _ s: PageState) -> PageElement? {
        let ink = strokes(sel, s), elements = elements(sel, s)
        let box = bounds(sel, s)
        guard !(ink.isEmpty && elements.isEmpty), box.width > 0, box.height > 0 else { return nil }
        let t = Similarity.translation(CGPoint(x: -box.minX, y: -box.minY))
        let data = ink.isEmpty ? Data() : PKDrawing(strokes: ink.map { $0.applying(t) }).dataRepresentation()
        return PageElement(center: box.center, size: box.size,
                           kind: .group(GroupContent(naturalSize: box.size, ink: data, children: elements.map { $0.applying(t) })))
    }

    /// Deshace un nivel de agrupación y devuelve la selección con lo desagrupado.
    static func unpack(_ e: PageElement, into s: PageState, page: UUID) throws -> (PageState, Selection) {
        var out = s, sel = Selection(page: page)
        guard case .group(let g) = e.kind else {
            out.elements.append(e)
            return (out, Selection(page: page, elements: [e.id]))
        }
        let t = e.groupTransform(g)
        let ink = try PKDrawing.decode(g.ink).strokes.map { $0.applying(t) }
        if !ink.isEmpty {
            let start = s.drawing.strokes.count
            out.drawing = PKDrawing(strokes: s.drawing.strokes + ink)
            sel.strokes = Array(start..<(start + ink.count))
        }
        let children = g.children.map { $0.duplicated().applying(t) }
        out.elements += children
        sel.elements = Set(children.map(\.id))
        return (out, sel)
    }
}
