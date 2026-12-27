import Foundation

/// Objetos que se editan como datos y se dibujan solos: gráficas, código, fórmulas, cronologías y mapas.
struct SmartContent: Codable, Equatable {
    enum Kind: Codable, Equatable {
        case graph(GraphContent)
        case code(CodeContent)
        case formula(FormulaContent)
        case timeline(OutlineContent)
        case map(OutlineContent)
        case table(TableContent)
        case link(LinkContent)
    }
    var kind: Kind
    /// Tamaño a escala 1. El elemento se dibuja ampliado o reducido respecto a él.
    var natural: CGSize

    var plainText: String {
        switch kind {
        case .graph(let g): return g.functions.map(\.text).joined(separator: "\n")
        case .code(let c): return c.text
        case .formula(let f): return f.latex
        case .table(let t): return [t.title, t.text].filter { !$0.isEmpty }.joined(separator: "\n")
        case .link(let l): return l.title
        case .timeline(let o), .map(let o): return [o.title, o.text].filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    func recolored(_ c: RGBA) -> SmartContent {
        var s = self
        switch kind {
        case .graph(var g): if !g.functions.isEmpty { g.functions[0].color = c }; s.kind = .graph(g)
        case .code, .link: break
        case .table(var t): t.color = c; s.kind = .table(t)
        case .formula(var f): f.color = c; s.kind = .formula(f)
        case .timeline(var o): o.color = c; s.kind = .timeline(o)
        case .map(var o): o.color = c; s.kind = .map(o)
        }
        return s
    }
}

struct GraphContent: Codable, Equatable {
    struct Function: Codable, Equatable { var text: String; var color: RGBA }
    var functions: [Function] = [Function(text: "x^2", color: GraphContent.palette[0])]
    var xMin = -5.0, xMax = 5.0, yMin = -2.0, yMax = 10.0
    /// La altura se calcula sola a partir de las curvas.
    var fitsY = true

    static let palette = [RGBA(hex: 0x1F4FA8), RGBA(hex: 0xC2362F), RGBA(hex: 0x2E7D4F), RGBA(hex: 0x7A4FB5), RGBA(hex: 0xE08A1E)]
    var expressions: [(Expression, RGBA)] { functions.compactMap { f in (try? Expression(f.text)).map { ($0, f.color) } } }

    /// Rangos válidos aunque se escriban al revés o iguales.
    func normalized() -> GraphContent {
        var g = self
        func fix(_ a: inout Double, _ b: inout Double) {
            if !a.isFinite || !b.isFinite || abs(a) > 1e9 || abs(b) > 1e9 { a = -5; b = 5 }
            if a > b { swap(&a, &b) }
            if b - a < 1e-6 { a -= 1; b += 1 }
        }
        fix(&g.xMin, &g.xMax)
        if g.fitsY { let r = Plot.fitY(g.expressions.map(\.0), x: g.xMin...g.xMax); g.yMin = r.lowerBound; g.yMax = r.upperBound }
        fix(&g.yMin, &g.yMax)
        return g
    }
}

struct CodeContent: Codable, Equatable {
    var language = CodeLanguage.python
    var text = ""
    var dark = false
    var numbers = true
}

/// Enlace a otra página. Sin cuaderno, apunta al mismo en el que está: así sigue valiendo en una copia.
struct LinkContent: Codable, Equatable {
    var doc: UUID?
    var page: UUID
    var title: String
}

struct FormulaContent: Codable, Equatable {
    var latex = ""
    var color = RGBA.ink
}

/// Cronologías («1936: Empieza la guerra») y mapas (líneas con sangría) se escriben como texto.
struct OutlineContent: Codable, Equatable {
    var title = ""
    var text = ""
    var color = RGBA(hex: 0x2F5D62)

    struct Event: Equatable { var date: String; var text: String }

    var events: [Event] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let l = Self.stripBullet(String(raw))
            guard !l.isEmpty else { return nil }
            // Los dos puntos de una hora (10:30) no separan fecha y texto.
            var i = l.startIndex
            while let c = l[i...].firstIndex(of: ":") {
                let after = l.index(after: c)
                let clock = c > l.startIndex && l[l.index(before: c)].isNumber && after < l.endIndex && l[after].isNumber
                if !clock {
                    let d = l[..<c].trimmingCharacters(in: .whitespaces), t = l[after...].trimmingCharacters(in: .whitespaces)
                    return d.count <= 40 ? Event(date: d, text: t) : Event(date: "", text: l)
                }
                i = after
            }
            return Event(date: "", text: l)
        }
    }

    struct Node: Equatable { var text: String; var children: [Node] = [] }

    var tree: Node? {
        var lines: [(indent: Int, text: String)] = text.split(whereSeparator: \.isNewline).compactMap { raw in
            let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let t = Self.stripBullet(String(raw))
            return t.isEmpty ? nil : (indent, t)
        }
        guard let first = lines.first else { return title.isEmpty ? nil : Node(text: title) }
        // Con título o con varias ideas principales, todo cuelga de una raíz común.
        let base = lines.map(\.indent).min() ?? 0
        let rooted = lines.filter { $0.indent == base }.count == 1 && first.indent == base
        if !title.isEmpty, !(rooted && first.text == title) { lines = [(base - 1, title)] + lines } else if !rooted { lines = [(base - 1, first.text)] + lines.dropFirst() }
        var i = 0
        func build(_ depth: Int) -> Node {
            var n = Node(text: lines[i].text)
            let mine = lines[i].indent
            i += 1
            while i < lines.count, lines[i].indent > mine {
                // Los niveles disparatados se cuelgan del último nivel permitido.
                if depth >= 7 { n.children.append(Node(text: lines[i].text)); i += 1 } else { n.children.append(build(depth + 1)) }
            }
            return n
        }
        return build(0)
    }

    private static func stripBullet(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        for b in ["- ", "* ", "• ", "– "] where t.hasPrefix(b) { t = String(t.dropFirst(b.count)).trimmingCharacters(in: .whitespaces); break }
        return t
    }
}

/// Coloca los nodos de un mapa de izquierda a derecha: cada padre queda centrado respecto a sus hijos.
struct MapLayout {
    struct Box: Equatable { var text: String; var depth: Int; var frame: CGRect; var parent: Int? }
    private(set) var boxes: [Box] = []
    private(set) var size = CGSize.zero

    init(_ root: OutlineContent.Node, gap: CGSize = CGSize(width: 36, height: 12), measure: (String, Int) -> CGSize) {
        var widths: [CGFloat] = []
        func widest(_ n: OutlineContent.Node, _ d: Int) {
            if widths.count <= d { widths.append(0) }
            widths[d] = max(widths[d], measure(n.text, d).width)
            n.children.forEach { widest($0, d + 1) }
        }
        widest(root, 0)
        var xs: [CGFloat] = [0]
        for w in widths { xs.append(xs[xs.count - 1] + w + gap.width) }

        /// Devuelve el índice de la caja y el borde inferior ocupado por el subárbol.
        func place(_ n: OutlineContent.Node, _ d: Int, _ parent: Int?, top: CGFloat) -> (Int, CGFloat) {
            let s = measure(n.text, d), me = boxes.count
            boxes.append(Box(text: n.text, depth: d, frame: CGRect(x: xs[d], y: top, width: s.width, height: s.height), parent: parent))
            guard !n.children.isEmpty else { return (me, top + s.height) }
            var y = top, kids: [Int] = []
            for c in n.children { let r = place(c, d + 1, me, top: y); kids.append(r.0); y = r.1 + gap.height }
            let mid = (boxes[kids[0]].frame.midY + boxes[kids[kids.count - 1]].frame.midY) / 2
            boxes[me].frame.origin.y = mid - s.height / 2
            // Un padre más alto que sus hijos empuja el subárbol hacia abajo.
            let shift = top - boxes[me].frame.minY
            if shift > 0 { for k in me..<boxes.count { boxes[k].frame.origin.y += shift } }
            return (me, max(y - gap.height + max(0, shift), boxes[me].frame.maxY))
        }
        let bottom = place(root, 0, nil, top: 0).1
        size = CGSize(width: xs[xs.count - 1] - gap.width, height: bottom)
    }
}
