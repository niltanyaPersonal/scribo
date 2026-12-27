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

enum Syllabus {
    struct Entry: Equatable {
        var doc: UUID
        var topic: Topic
        /// Identifica el tema para no volver a preguntarlo.
        var key: String { topic.page.uuidString + "/" + TextIndex.fold(topic.name) }
        var text: String { topic.name + ": " + topic.content }
    }

    /// Elige los temas de cada ejercicio: una zona distinta del temario para cada uno, la que mejor encaje con lo que pide,
    /// y dentro de ella temas seguidos, que suelen estar relacionados. Primero los que no se han preguntado nunca.
    static func plan(_ all: [Entry], exercises: [(about: String, size: Int)], seen: Set<String>, random: () -> Double = { .random(in: 0..<1) }) -> [[Entry]] {
        guard !all.isEmpty, !exercises.isEmpty else { return exercises.map { _ in [] } }
        var pool = all.filter { !seen.contains($0.key) }
        if pool.count < exercises.reduce(0, { $0 + $1.size }) { pool = all }
        let n = exercises.count
        var zones = (0..<n).map { i in Array(pool[pool.count * i / n..<pool.count * (i + 1) / n]) }
        // Con menos temas que ejercicios hay que repetir alguno.
        for i in zones.indices where zones[i].isEmpty { zones[i] = [pool[i % pool.count]] }

        // BM25 de lo que pide cada ejercicio contra los temas de cada zona.
        let refs = zones.map { _ in PageRef(doc: UUID(), page: UUID()) }, entries = zone(zones, refs)
        var pairs: [(score: Double, exercise: Int, zone: Int)] = []
        for (e, x) in exercises.enumerated() {
            for r in SubjectSearch.rank(x.about, in: entries, limit: n) { pairs.append((r.score, e, refs.firstIndex(of: r.ref)!)) }
        }
        var assigned = [Int?](repeating: nil, count: n), used: Set<Int> = []
        for p in pairs.sorted(by: { $0.score == $1.score ? ($0.exercise, $0.zone) < ($1.exercise, $1.zone) : $0.score > $1.score }) where assigned[p.exercise] == nil && !used.contains(p.zone) {
            assigned[p.exercise] = p.zone
            used.insert(p.zone)
        }
        var free = (0..<n).filter { !used.contains($0) }
        return exercises.indices.map { e in
            let z = zones[assigned[e] ?? free.removeFirst()], k = min(z.count, max(1, exercises[e].size))
            let start = min(z.count - k, Int(random() * Double(z.count - k + 1)))
            return Array(z[start..<start + k])
        }
    }
    private static func zone(_ z: [[Entry]], _ refs: [PageRef]) -> [SubjectSearch.Entry] { zip(z, refs).map { .init(ref: $1, text: $0.map(\.text).joined(separator: " ")) } }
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
