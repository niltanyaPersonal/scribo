import Foundation

/// Árbol de carpetas para elegir archivos o cuadernos.
struct TreeNode: Identifiable, Equatable {
    var id: String
    var name: String
    /// `nil` en las hojas.
    var children: [TreeNode]?
    /// Identificadores de todas las hojas que contiene; en una hoja, el suyo.
    var leaves: [String]

    /// Carpetas delante y, dentro de cada grupo, por nombre.
    static func build(_ items: [(leaf: String, path: [String])], prefix: String = "") -> [TreeNode] {
        var folders: [String: [(leaf: String, path: [String])]] = [:], files: [TreeNode] = []
        for i in items {
            if i.path.count > 1 { folders[i.path[0], default: []].append((i.leaf, Array(i.path.dropFirst()))) }
            else { files.append(TreeNode(id: i.leaf, name: i.path.first ?? "", children: nil, leaves: [i.leaf])) }
        }
        let byName: (TreeNode, TreeNode) -> Bool = { a, b in
            let c = a.name.localizedStandardCompare(b.name)
            return c == .orderedSame ? a.id < b.id : c == .orderedAscending
        }
        return folders.map { name, inside in
            let id = prefix + "/" + name, c = build(inside, prefix: id)
            return TreeNode(id: id, name: name, children: c, leaves: c.flatMap(\.leaves))
        }.sorted(by: byName) + files.sorted(by: byName)
    }
}

extension Array where Element == Folder {
    /// Carpetas que faltan para llegar a una ruta, y la última de ellas. Reutiliza las que ya existen con ese nombre.
    func resolving(_ path: [String]) -> (missing: [Folder], target: UUID?) {
        var parent: UUID?, missing: [Folder] = []
        for name in path {
            if missing.isEmpty, let f = first(where: { $0.parentID == parent && TextIndex.fold($0.name) == TextIndex.fold(name) }) { parent = f.id } else {
                let f = Folder(name: name, parentID: parent)
                missing.append(f)
                parent = f.id
            }
        }
        return (missing, parent)
    }
}

extension StudyText {
    /// Divide las páginas en tramos seguidos con una cantidad parecida de texto.
    static func stretches(_ lengths: [Int], parts: Int) -> [Range<Int>] {
        let total = lengths.reduce(0, +)
        guard total > 0, parts > 0 else { return [] }
        var out: [Range<Int>] = [], start = 0, sum = 0
        for i in lengths.indices {
            sum += lengths[i]
            // Se cierra al alcanzar la parte proporcional; una página enorme puede ocupar varios tramos.
            if sum * parts >= total * (out.count + 1) || i == lengths.count - 1 {
                out.append(start..<i + 1)
                start = i + 1
                if out.count == parts { break }
            }
        }
        return out
    }

    /// Páginas seguidas dentro de un tramo que suman más o menos `limit`. `at` va de 0 a 1 y decide dónde empiezan.
    static func window(_ lengths: [Int], in r: Range<Int>, limit: Int, at: Double) -> Range<Int> {
        guard !r.isEmpty else { return r }
        // El último comienzo desde el que todavía se llena el límite.
        var last = r.upperBound - 1, sum = lengths[last]
        while last > r.lowerBound, sum < limit { last -= 1; sum += lengths[last] }
        let start = min(last, r.lowerBound + Int(Double(last - r.lowerBound + 1) * max(0, min(1, at))))
        var end = start, n = 0
        while end < r.upperBound, n < limit { n += lengths[end]; end += 1 }
        return start..<end
    }

    /// Trozos seguidos que no pasan de `limit`; una página más larga va sola.
    static func chunks(_ lengths: [Int], limit: Int) -> [Range<Int>] {
        var out: [Range<Int>] = [], start = 0, sum = 0
        for (i, n) in lengths.enumerated() {
            if i > start, sum + n > limit { out.append(start..<i); start = i; sum = 0 }
            sum += n
        }
        if start < lengths.count { out.append(start..<lengths.count) }
        return out
    }

    /// Si el título parece de una PEC, una práctica o un examen y no de teoría (castellano, catalán e inglés).
    static func isPractice(_ title: String) -> Bool {
        TextIndex.fold(title).range(of: #"(pec|pac|pr|pra)[ _-]?\d|(^|[^a-z])(pec|pac|pra|test|quiz)([^a-z]|$)|examen|exam([^a-z]|s|$)|enunciad|enunciat|enun([^a-z]|$)|ejercicio|exercici|soluci|parcial|practica|declaraci"#, options: .regularExpression) != nil
    }

    /// Apartados «# Título» y su texto. Lo que haya antes del primer título va sin él.
    static func sections(_ s: String) -> [(title: String, body: String)] {
        var out: [(title: String, body: String)] = []
        for l in s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if l.hasPrefix("#") { out.append((plain(l.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces), "")) } else {
                if out.isEmpty { out.append(("", "")) }
                out[out.count - 1].body += plain(l[...]) + "\n"
            }
        }
        return out.map { ($0.title, $0.body.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$0.title.isEmpty || !$0.body.isEmpty }
    }
    private static func plain(_ s: Substring) -> String {
        let t = s.replacingOccurrences(of: "**", with: "")
        let lead = t.prefix { $0 == " " }, rest = t.dropFirst(lead.count)
        return lead + (rest.hasPrefix("- ") || rest.hasPrefix("* ") ? "• " + rest.dropFirst(2) : String(rest)).trimmingCharacters(in: .whitespaces)
    }
}
