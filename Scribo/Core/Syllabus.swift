import Foundation

/// Algo que se puede preguntar de una asignatura, y la página donde se explica.
struct Topic: Codable, Equatable {
    var name: String
    var content: String
    var page: UUID
}

/// Lo que la IA ha sacado al leer un cuaderno entero. Va por partes: si cambia una página, solo se vuelve a leer la suya.
struct Outline: Codable, Equatable {
    /// Huella del texto de cada parte y sus temas. Una parte sin temas también cuenta como leída.
    var parts: [String: [Topic]] = [:]
}

extension LibraryStore {
    private func outlineURL(_ doc: UUID) -> URL { docURL(doc).appendingPathComponent("outline.json") }
    /// Se puede regenerar: si no se lee, se empieza de cero.
    func loadOutline(_ doc: UUID) -> Outline { (try? SafeFile.read(outlineURL(doc)) { try JSONDecoder().decode(Outline.self, from: $0) }) ?? Outline() }
    func saveOutline(_ o: Outline, doc: UUID) throws { try SafeFile.write(Self.encodeJSON(o), to: outlineURL(doc)) }
}

extension StudyText {
    /// Parte un texto largo sin perder nada, por un salto de línea o un espacio si lo hay cerca.
    static func pieces(_ s: String, limit: Int) -> [String] {
        var out: [String] = [], rest = Substring(s)
        while rest.count > limit {
            let end = rest.index(rest.startIndex, offsetBy: limit), near = rest.index(end, offsetBy: -limit / 5)
            let cut = rest[near..<end].lastIndex(of: "\n") ?? rest[near..<end].lastIndex(of: " ") ?? end
            out.append(String(rest[..<cut]))
            rest = rest[cut...]
        }
        return out + (rest.isEmpty ? [] : [String(rest)])
    }
}
