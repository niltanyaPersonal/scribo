import Foundation

enum CodeLanguage: String, Codable, CaseIterable, Identifiable {
    case python, java, c, cpp, csharp, javascript, swift, sql, bash, html, pseudo
    var id: String { rawValue }
    var name: String {
        switch self {
        case .python: return "Python"
        case .java: return "Java"
        case .c: return "C"
        case .cpp: return "C++"
        case .csharp: return "C#"
        case .javascript: return "JavaScript"
        case .swift: return "Swift"
        case .sql: return "SQL"
        case .bash: return "Bash"
        case .html: return "HTML"
        case .pseudo: return "Pseudocódigo"
        }
    }

    /// Nombre escrito por una persona o una IA.
    init(named s: String) {
        let k = s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let alias: [String: CodeLanguage] = ["py": .python, "c++": .cpp, "c#": .csharp, "cs": .csharp, "js": .javascript, "typescript": .javascript, "ts": .javascript,
                                             "sh": .bash, "shell": .bash, "xml": .html, "mysql": .sql]
        self = CodeLanguage(rawValue: k) ?? alias[k] ?? .pseudo
    }

    fileprivate var keywords: Set<String> {
        let cLike = "if else for while do switch case default break continue return void int long short char float double unsigned signed const static struct enum union typedef sizeof extern goto NULL"
        let words: String
        switch self {
        case .python: words = "and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield True False None self match case"
        case .java: words = cLike + " abstract boolean byte catch class extends final finally implements import instanceof interface new null package private protected public super synchronized this throw throws try true false var record String"
        case .c: words = cLike
        case .cpp: words = cLike + " auto bool catch class constexpr delete explicit false friend inline namespace new nullptr operator override private protected public template this throw true try typename using virtual"
        case .csharp: words = cLike + " abstract as async await base bool byte catch class decimal delegate finally foreach get in interface internal is namespace new null object out override private protected public readonly ref sealed set string this throw true false try using var virtual"
        case .javascript: words = "async await break case catch class const continue default delete do else export extends false finally for from function if import in instanceof interface let new null of return super switch this throw true try type typeof undefined var void while yield"
        case .swift: words = "as async await break case catch class continue default defer do else enum extension false for func guard if import in init inout internal is let nil override private protocol public return self Self static struct super switch throw throws true try var where while"
        case .sql: words = "select from where and or not null insert into values update set delete create table drop alter add primary key foreign references join left right inner outer full on group by order having limit offset distinct as union all in is like between exists case when then else end count sum avg min max int integer varchar char text date boolean default unique index view constraint asc desc"
        case .bash: words = "if then else elif fi for while do done case esac in function return exit echo export local read cd set shift"
        case .html: words = ""
        case .pseudo: words = "si sino entonces fin finsi mientras hacer para hasta desde repetir funcion función procedimiento devolver leer escribir algoritmo inicio y o no cierto falso verdadero per fins mentre fer llavors fi funció retorna if else then while for do end return function begin and or not true false"
        }
        return Set(words.split(separator: " ").map(String.init))
    }
    fileprivate var ignoresCase: Bool { self == .sql || self == .pseudo }
    fileprivate var lineComment: [String] {
        switch self {
        case .python, .bash: return ["#"]
        case .sql: return ["--"]
        case .html: return []
        case .pseudo: return ["//", "#"]
        default: return ["//"]
        }
    }
    fileprivate var blockComment: (String, String)? {
        switch self {
        case .python, .bash, .pseudo: return nil
        case .html: return ("<!--", "-->")
        default: return ("/*", "*/")
        }
    }
    fileprivate var quotes: Set<Character> { self == .javascript ? ["\"", "'", "`"] : ["\"", "'"] }
}

enum CodeHighlighter {
    enum Kind: Equatable { case keyword, string, comment, number, call }
    /// Posiciones en UTF-16, listas para `NSRange`.
    struct Span: Equatable { var start: Int; var length: Int; var kind: Kind }

    static func spans(_ text: String, _ lang: CodeLanguage) -> [Span] {
        let c = Array(text), words = lang.keywords
        var offset = [0]
        offset.reserveCapacity(c.count + 1)
        for ch in c { offset.append(offset[offset.count - 1] + ch.utf16.count) }
        var out: [Span] = [], i = 0
        func add(_ a: Int, _ b: Int, _ k: Kind) { out.append(Span(start: offset[a], length: offset[b] - offset[a], kind: k)) }
        func at(_ s: String, _ p: Int) -> Bool {
            var q = p
            for ch in s { guard q < c.count, c[q] == ch else { return false }; q += 1 }
            return true
        }
        func isWord(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber || ch == "_" }

        while i < c.count {
            let start = i
            if let b = lang.blockComment, at(b.0, i) {
                i += b.0.count
                while i < c.count, !at(b.1, i) { i += 1 }
                i = min(c.count, i + b.1.count)
                add(start, i, .comment)
            } else if lang.lineComment.contains(where: { at($0, i) }) {
                while i < c.count, !c[i].isNewline { i += 1 }
                add(start, i, .comment)
            } else if lang == .python, at("\"\"\"", i) || at("'''", i) {
                let q = String(repeating: String(c[i]), count: 3)
                i += 3
                while i < c.count, !at(q, i) { i += 1 }
                i = min(c.count, i + 3)
                add(start, i, .string)
            } else if lang.quotes.contains(c[i]) {
                let q = c[i]
                i += 1
                // Una comilla sin cerrar no pinta más allá de su línea.
                while i < c.count, c[i] != q, q == "`" || !c[i].isNewline { i += c[i] == "\\" && i + 1 < c.count && !c[i + 1].isNewline ? 2 : 1 }
                if i < c.count, c[i] == q { i += 1 }
                add(start, i, .string)
            } else if c[i].isNumber {
                while i < c.count, isWord(c[i]) || (c[i] == "." && i + 1 < c.count && c[i + 1].isNumber) { i += 1 }
                add(start, i, .number)
            } else if c[i].isLetter || c[i] == "_" {
                while i < c.count, isWord(c[i]) { i += 1 }
                let w = String(c[start..<i])
                if lang == .html {
                    if start > 0, c[start - 1] == "<" || c[start - 1] == "/" { add(start, i, .keyword) } else if i < c.count, c[i] == "=" { add(start, i, .call) }
                } else if words.contains(lang.ignoresCase ? w.lowercased() : w) { add(start, i, .keyword) }
                else if i < c.count, c[i] == "(" { add(start, i, .call) }
            } else { i += 1 }
        }
        return out
    }
}
