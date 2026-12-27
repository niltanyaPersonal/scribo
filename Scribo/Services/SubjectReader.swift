import CryptoKit
import Foundation

/// Prepara cuadernos enteros para que el PC los lea, y guarda los temas que saca.
@MainActor
enum SubjectReader {
    /// Unas 6 páginas de texto denso: con más, la IA empieza a saltarse cosas.
    private nonisolated static let limit = 10_000

    struct Part { var doc: UUID; var title: String; var key: String; var sources: [StudyModel.Source] }
    struct State { var pages = 0, silent = 0, topics = 0, read = 0, total = 0; var complete: Bool { total > 0 && read == total } }

    /// Todo el texto de los cuadernos en partes. Ninguna página se recorta.
    static func parts(_ docs: [UUID]) async -> [Part] {
        let s = await StudyModel.sources(docs), titles = Dictionary(uniqueKeysWithValues: Set(docs).compactMap { d in LibraryModel.shared.documents[d].map { (d, $0.title) } })
        return await Task.detached(priority: .userInitiated) {
            var out: [Part] = []
            for d in docs {
                let mine = s.filter { $0.page.doc == d }.flatMap { x in StudyText.pieces(x.text, limit: limit).map { t in var y = x; y.text = t; return y } }
                for r in StudyText.chunks(mine.map(\.text.count), limit: limit) {
                    let p = Array(mine[r]), hash = SHA256.hash(data: Data(p.map { $0.page.page.uuidString + $0.text }.joined(separator: "\u{1}").utf8))
                    out.append(Part(doc: d, title: titles[d] ?? "", key: hash.prefix(12).map { String(format: "%02x", $0) }.joined(), sources: p))
                }
            }
            return out
        }.value
    }

    static func state(_ docs: [UUID]) async -> State {
        let library = LibraryModel.shared, store = library.store, p = await parts(docs)
        let outlines = await Task.detached { Dictionary(uniqueKeysWithValues: Set(docs).map { ($0, store.loadOutline($0)) }) }.value
        var s = State()
        s.pages = docs.reduce(0) { $0 + (library.documents[$1]?.pages.count ?? 0) }
        s.silent = s.pages - Set(p.flatMap { $0.sources.map(\.page) }).count
        s.total = p.count
        for x in p { if let t = outlines[x.doc]?.parts[x.key] { s.read += 1; s.topics += t.count } }
        return s
    }

    /// Guarda lo que ha leído el PC. Se descarta lo de versiones anteriores del cuaderno.
    static func save(_ read: [String: [Topic]], _ parts: [Part]) {
        let library = LibraryModel.shared, store = library.store
        for (doc, mine) in Dictionary(grouping: parts, by: \.doc) where library.documents[doc] != nil {
            let valid = Set(mine.map(\.key)), old = store.loadOutline(doc)
            var new = old
            new.parts = old.parts.merging(read) { $1 }.filter { valid.contains($0.key) }
            if new != old { try? store.saveOutline(new, doc: doc) }
        }
    }
}
