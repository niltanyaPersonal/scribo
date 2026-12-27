import Foundation

struct PageText: Codable, Equatable {
    /// Texto seleccionable del PDF original.
    var pdf = ""
    /// Cuadros de texto escritos con teclado.
    var typed = ""
    /// Escritura y texto de imágenes reconocidos automáticamente.
    var recognized = ""
    /// Corrección manual; si existe, sustituye a `recognized` y no se pisa al volver a reconocer.
    var corrected: String?
    /// Versión del motor que produjo `recognized`.
    var engine = ""
    /// Hay cambios posteriores al último reconocimiento.
    var stale = true

    var handwriting: String { corrected ?? recognized }
    var all: String { [pdf, typed, handwriting].filter { !$0.isEmpty }.joined(separator: "\n") }
}

struct SearchHit: Equatable, Identifiable {
    var page: UUID
    var snippet: String
    var id: UUID { page }
}

struct TextIndex: Codable, Equatable {
    var pages: [String: PageText] = [:]

    subscript(page: UUID) -> PageText {
        get { pages[page.uuidString] ?? PageText() }
        set { pages[page.uuidString] = newValue }
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Páginas que contienen todas las palabras, en el orden del cuaderno.
    func search(_ query: String, order: [UUID]) -> [SearchHit] {
        let words = Self.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        return order.compactMap { id in
            let text = self[id].all
            let folded = Self.fold(text)
            guard words.allSatisfy(folded.contains) else { return nil }
            return SearchHit(page: id, snippet: Self.snippet(text, around: words[0]))
        }
    }

    static func snippet(_ text: String, around word: String, radius: Int = 40) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let r = flat.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return String(flat.prefix(radius * 2))
        }
        let start = flat.index(r.lowerBound, offsetBy: -radius, limitedBy: flat.startIndex) ?? flat.startIndex
        let end = flat.index(r.upperBound, offsetBy: radius, limitedBy: flat.endIndex) ?? flat.endIndex
        return (start > flat.startIndex ? "…" : "") + flat[start..<end] + (end < flat.endIndex ? "…" : "")
    }
}
