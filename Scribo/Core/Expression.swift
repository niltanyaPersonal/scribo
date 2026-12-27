import Foundation

/// Expresión matemática con una variable `x`. Admite la notación habitual de clase:
/// `2x`, `3(x+1)`, `sen x`, `sin^2(x)`, `√(x)`, `5!`, `|x|` y coma o punto decimal.
struct Expression: Equatable {
    enum Failure: LocalizedError, Equatable {
        case empty, unexpected(String), unfinished, unknown(String), tooLong
        var errorDescription: String? {
            switch self {
            case .empty: return "Escribe una expresión."
            case .unexpected(let s): return "No entiendo «\(s)» en esa posición."
            case .unfinished: return "La expresión está incompleta."
            case .unknown(let s): return "No conozco «\(s)»."
            case .tooLong: return "La expresión es demasiado larga."
            }
        }
    }

    indirect enum Node: Equatable {
        case number(Double), x
        case negate(Node), factorial(Node)
        case binary(Character, Node, Node)
        case call(String, Node)
    }

    let root: Node
    let usesX: Bool

    init(_ source: String) throws {
        var text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        // «y = …» y «f(x) = …» son formas de escribir lo mismo.
        if let eq = text.firstIndex(of: "=") {
            let left = text[..<eq].filter { !$0.isWhitespace }.lowercased()
            guard left == "y" || left == "f(x)" || left == "g(x)" || left == "h(x)" else { throw Failure.unexpected("=") }
            text = String(text[text.index(after: eq)...])
        }
        guard text.count <= 400 else { throw Failure.tooLong }
        var p = Parser(tokens: try Parser.tokenize(text))
        guard !p.tokens.isEmpty else { throw Failure.empty }
        root = try p.sum()
        if let t = p.peek { throw Failure.unexpected(t.text) }
        usesX = p.usesX
    }

    func value(x: Double = 0, degrees: Bool = false) -> Double { Self.eval(root, x, degrees) }

    // MARK: Evaluación

    private static func eval(_ n: Node, _ x: Double, _ deg: Bool) -> Double {
        switch n {
        case .number(let v): return v
        case .x: return x
        case .negate(let a): return -eval(a, x, deg)
        case .factorial(let a):
            let v = eval(a, x, deg)
            guard v >= 0, v <= 170, v == v.rounded() else { return .nan }
            return v < 2 ? 1 : (2...Int(v)).reduce(1.0) { $0 * Double($1) }
        case .binary(let op, let a, let b):
            let l = eval(a, x, deg), r = eval(b, x, deg)
            switch op {
            case "+": return l + r
            case "-": return l - r
            case "*": return l * r
            case "/": return r == 0 ? .nan : l / r
            default: return power(l, r)
            }
        case .call(let f, let a): return call(f, eval(a, x, deg), deg)
        }
    }

    /// Las raíces impares de números negativos existen: (-8)^(1/3) = -2.
    private static func power(_ b: Double, _ e: Double) -> Double {
        let v = pow(b, e)
        guard v.isNaN, b < 0, e != 0 else { return v }
        let n = (1 / e).rounded()
        guard abs(1 / e - n) < 1e-9, abs(n) < 1000, Int(n) % 2 != 0 else { return v }
        return -pow(-b, e)
    }

    static let functions: [String: String] = [
        "sin": "sin", "sen": "sin", "cos": "cos", "tan": "tan", "tg": "tan",
        "asin": "asin", "arcsin": "asin", "arcsen": "asin", "acos": "acos", "arccos": "acos", "atan": "atan", "arctan": "atan", "arctg": "atan",
        "sinh": "sinh", "senh": "sinh", "cosh": "cosh", "tanh": "tanh",
        "ln": "ln", "log": "log", "exp": "exp", "sqrt": "sqrt", "raiz": "sqrt", "raíz": "sqrt", "cbrt": "cbrt", "abs": "abs",
    ]

    private static func call(_ f: String, _ v: Double, _ deg: Bool) -> Double {
        let r = deg ? v * .pi / 180 : v, back = deg ? 180 / Double.pi : 1
        switch f {
        // Sin el redondeo, sen(180°) daría 1e-16 y tan(90°) un número enorme en vez de no existir.
        case "sin": return clean(sin(r))
        case "cos": return clean(cos(r))
        case "tan": return clean(cos(r)) == 0 ? .nan : clean(tan(r))
        case "asin": return asin(v) * back
        case "acos": return acos(v) * back
        case "atan": return atan(v) * back
        case "sinh": return sinh(v)
        case "cosh": return cosh(v)
        case "tanh": return tanh(v)
        case "ln": return v > 0 ? log(v) : .nan
        case "log": return v > 0 ? log10(v) : .nan
        case "exp": return exp(v)
        case "sqrt": return v < 0 ? .nan : v.squareRoot()
        case "cbrt": return cbrt(v)
        case "abs": return abs(v)
        default: return .nan
        }
    }
    private static func clean(_ v: Double) -> Double { abs(v) < 1e-14 ? 0 : v }

    /// Resultado legible, con coma decimal.
    static func format(_ v: Double) -> String {
        guard v.isFinite else { return "No existe" }
        if v == 0 { return "0" }
        if abs(v) >= 1e12 || abs(v) < 1e-6 { return String(format: "%.6e", v).replacingOccurrences(of: ".", with: ",") }
        var s = String(format: "%.10f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return (s == "-0" ? "0" : s).replacingOccurrences(of: ".", with: ",")
    }

    // MARK: Análisis

    private struct Token { enum Kind { case number(Double), name, symbol }; var kind: Kind; var text: String }

    private struct Parser {
        let tokens: [Token]
        var i = 0, usesX = false, depth = 0
        init(tokens: [Token]) { self.tokens = tokens }
        var peek: Token? { i < tokens.count ? tokens[i] : nil }

        static func tokenize(_ s: String) throws -> [Token] {
            let map: [Character: String] = ["×": "*", "·": "*", "∙": "*", "÷": "/", ":": "/", "−": "-", "–": "-", "[": "(", "]": ")", "{": "(", "}": ")"]
            let c = Array(s)
            var out: [Token] = [], i = 0
            while i < c.count {
                let ch = c[i]
                if ch.isWhitespace { i += 1; continue }
                if ch.isASCII, ch.isNumber {
                    var t = ""
                    while i < c.count, c[i].isASCII, c[i].isNumber || ((c[i] == "." || c[i] == ",") && !t.contains(".")) { t.append(c[i] == "," ? "." : c[i]); i += 1 }
                    guard let v = Double(t.hasSuffix(".") ? String(t.dropLast()) : t) else { throw Failure.unexpected(t) }
                    out.append(Token(kind: .number(v), text: t))
                    continue
                }
                if ch == "²" || ch == "³" {
                    out.append(Token(kind: .symbol, text: "^"))
                    out.append(Token(kind: .number(ch == "²" ? 2 : 3), text: String(ch)))
                } else if ch == "√" { out.append(Token(kind: .name, text: "sqrt")) }
                else if ch == "π" { out.append(Token(kind: .name, text: "pi")) }
                else if ch.isLetter {
                    var w = ""
                    while i < c.count, c[i].isLetter, c[i] != "π" { w.append(Character(c[i].lowercased())); i += 1 }
                    out += try split(w)
                    continue
                } else {
                    let t = map[ch] ?? String(ch)
                    guard "+-*/^()!|".contains(t) else { throw Failure.unexpected(String(ch)) }
                    out.append(Token(kind: .symbol, text: t))
                }
                i += 1
            }
            return out
        }

        /// «xsinx» son tres cosas: se corta por el nombre conocido más largo.
        private static func split(_ word: String) throws -> [Token] {
            var rest = Substring(word), out: [Token] = []
            while !rest.isEmpty {
                let names = Array(Expression.functions.keys) + ["pi", "e", "x"]
                guard let n = names.filter({ rest.hasPrefix($0) }).max(by: { $0.count < $1.count }) else { throw Failure.unknown(word) }
                out.append(Token(kind: .name, text: n))
                rest = rest.dropFirst(n.count)
            }
            return out
        }

        private mutating func take(_ s: String) -> Bool {
            guard let t = peek, case .symbol = t.kind, t.text == s else { return false }
            i += 1
            return true
        }

        mutating func sum() throws -> Node {
            depth += 1
            defer { depth -= 1 }
            guard depth < 60 else { throw Failure.tooLong }
            var n = try product()
            while true {
                if take("+") { n = .binary("+", n, try product()) } else if take("-") { n = .binary("-", n, try product()) } else { return n }
            }
        }

        private var bars = 0
        private mutating func product() throws -> Node {
            var n = try unary()
            while let t = peek {
                if take("*") { n = .binary("*", n, try unary()) } else if take("/") { n = .binary("/", n, try unary()) }
                else if startsFactor(t) { n = .binary("*", n, try power()) } else { break }
            }
            return n
        }

        private func startsFactor(_ t: Token) -> Bool {
            switch t.kind {
            case .number, .name: return true
            // Dentro de un valor absoluto, la siguiente barra lo cierra.
            case .symbol: return t.text == "(" || (t.text == "|" && bars == 0)
            }
        }

        private mutating func unary() throws -> Node {
            var negative = false
            while true { if take("-") { negative.toggle() } else if !take("+") { break } }
            let n = try power()
            return negative ? .negate(n) : n
        }

        private mutating func power() throws -> Node {
            depth += 1
            defer { depth -= 1 }
            guard depth < 60 else { throw Failure.tooLong }
            var base = try primary()
            while take("!") { base = .factorial(base) }
            return take("^") ? .binary("^", base, try unary()) : base
        }

        private mutating func primary() throws -> Node {
            guard let t = peek else { throw Failure.unfinished }
            i += 1
            switch t.kind {
            case .number(let v): return .number(v)
            case .name:
                switch t.text {
                case "x": usesX = true; return .x
                case "pi": return .number(.pi)
                case "e": return .number(M_E)
                default: return try function(Expression.functions[t.text] ?? t.text)
                }
            case .symbol:
                if t.text == "(" {
                    let saved = bars
                    bars = 0
                    let n = try sum()
                    bars = saved
                    guard take(")") else { throw peek.map { Failure.unexpected($0.text) } ?? Failure.unfinished }
                    return n
                }
                if t.text == "|" {
                    bars += 1
                    let n = try sum()
                    bars -= 1
                    guard take("|") else { throw Failure.unfinished }
                    return .call("abs", n)
                }
                throw Failure.unexpected(t.text)
            }
        }

        private mutating func function(_ name: String) throws -> Node {
            // sin^2(x) = (sin x)^2
            let exponent: Node? = take("^") ? try primary() : nil
            let arg: Node
            if let t = peek, case .symbol = t.kind, t.text == "(" { arg = try primary() } else {
                // Sin paréntesis abarca el producto pegado: sen 2x = sen(2x).
                var a = try unary()
                while let t = peek, startsFactor(t), t.text != "(", Expression.functions[t.text] == nil { a = .binary("*", a, try power()) }
                arg = a
            }
            let n = Node.call(name, arg)
            return exponent.map { .binary("^", n, $0) } ?? n
        }
    }
}

// MARK: - Curvas

enum Plot {
    /// Tramos continuos de la curva. Se corta donde la función no existe o salta (asíntotas).
    static func curves(_ e: Expression, x: ClosedRange<Double>, y: ClosedRange<Double>, samples: Int = 600) -> [[CGPoint]] {
        let w = x.upperBound - x.lowerBound, h = y.upperBound - y.lowerBound
        guard w > 0, h > 0 else { return [] }
        var out: [[CGPoint]] = [], run: [CGPoint] = []
        func close() { if run.count > 1 { out.append(run) }; run = [] }
        for i in 0...samples {
            let px = x.lowerBound + w * Double(i) / Double(samples), v = e.value(x: px)
            guard v.isFinite else { close(); continue }
            if let last = run.last {
                let a = Double(last.y), above = max(a, v) > y.upperBound, below = min(a, v) < y.lowerBound
                if above, below, abs(v - a) > h {
                    // Cruza toda la vista de un punto al siguiente: asíntota, salvo que por el medio pase de verdad.
                    let mid = e.value(x: (Double(last.x) + px) / 2)
                    if !mid.isFinite || mid > max(a, v) || mid < min(a, v) || abs(mid - (a + v) / 2) > abs(v - a) * 0.4 { close() }
                }
            }
            // Muy fuera de la vista no aporta nada y desborda al dibujar.
            run.append(CGPoint(x: px, y: min(max(v, y.lowerBound - h * 20), y.upperBound + h * 20)))
        }
        close()
        return out
    }

    /// Altura que enseña lo importante sin dejar que una asíntota aplaste la curva.
    static func fitY(_ es: [Expression], x: ClosedRange<Double>) -> ClosedRange<Double> {
        let w = x.upperBound - x.lowerBound
        var v = es.flatMap { e in (0...240).map { e.value(x: x.lowerBound + w * Double($0) / 240) } }.filter(\.isFinite).sorted()
        guard !v.isEmpty else { return -5...5 }
        if v[v.count - 1] - v[0] > 6 * max(1e-9, v[v.count * 9 / 10] - v[v.count / 10]) { v = Array(v[(v.count / 20)...(v.count * 19 / 20)]) }
        var lo = min(v[0], 0), hi = max(v[v.count - 1], 0)
        if hi - lo < 1e-9 { lo -= 1; hi += 1 }
        let pad = (hi - lo) * 0.08
        lo -= pad; hi += pad
        return lo...hi
    }

    /// Marcas en 1, 2 o 5 por potencias de diez.
    static func ticks(_ r: ClosedRange<Double>, target: Int = 8) -> [Double] {
        let span = r.upperBound - r.lowerBound
        guard span > 0, span.isFinite else { return [] }
        let raw = span / Double(target), mag = pow(10, floor(log10(raw))), f = raw / mag
        let step = (f < 1.5 ? 1 : f < 3.5 ? 2 : f < 7.5 ? 5 : 10) * mag
        let first = (r.lowerBound / step).rounded(.up), last = (r.upperBound / step).rounded(.down)
        guard last >= first, last - first < 100 else { return [] }
        return stride(from: first, through: last, by: 1).map { $0 * step }
    }
}
