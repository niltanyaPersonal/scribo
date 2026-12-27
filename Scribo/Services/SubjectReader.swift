import CryptoKit
import UIKit

/// Lee cuadernos enteros con la IA y guarda sus temas. Se puede parar: sigue por donde iba.
@MainActor
final class SubjectReader: ObservableObject {
    static let shared = SubjectReader()
    @Published private(set) var progress: (done: Int, total: Int, title: String)?
    @Published private(set) var revision = 0
    private var busy = false
    /// Cuántas veces se ha pulsado Parar: también detiene las lecturas que estaban esperando turno.
    private var stops = 0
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

    func stop() { stops += 1 }

    /// Temas de todos los cuadernos, en orden, y cuántas partes no se han podido leer.
    func read(_ docs: [UUID]) async throws -> (topics: [Syllabus.Entry], unread: Int) {
        let start = stops
        while busy {
            try await Task.sleep(nanoseconds: 400_000_000)
            if stops != start { throw CancellationError() }
        }
        busy = true
        Awake.hold()
        defer { busy = false; progress = nil; Awake.release(); revision += 1 }
        // Las páginas escaneadas y las fotos tienen que pasar antes por el reconocimiento de texto.
        while IndexService.shared.remaining > 0 {
            if stops != start { throw CancellationError() }
            progress = (0, 1, "Reconociendo páginas escaneadas")
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        let store = LibraryModel.shared.store, parts = await Self.parts(docs)
        var outlines = Dictionary(uniqueKeysWithValues: Set(docs).map { ($0, store.loadOutline($0)) }), unread = 0
        for (n, p) in parts.enumerated() where outlines[p.doc]?.parts[p.key] == nil {
            if stops != start { throw CancellationError() }
            progress = (n, parts.count, p.title)
            guard let topics = try await topics(p.sources, start: start) else { unread += 1; continue }
            // Se quita lo leído de versiones anteriores del cuaderno.
            let valid = Set(parts.filter { $0.doc == p.doc }.map(\.key))
            var o = outlines[p.doc] ?? Outline()
            o.parts = o.parts.filter { valid.contains($0.key) }
            o.parts[p.key] = topics
            outlines[p.doc] = o
            // El cuaderno puede haberse borrado mientras tanto.
            if LibraryModel.shared.documents[p.doc] != nil { try store.saveOutline(o, doc: p.doc) }
        }
        return (parts.flatMap { p in (outlines[p.doc]?.parts[p.key] ?? []).map { Syllabus.Entry(doc: p.doc, topic: $0) } }, unread)
    }

    /// `nil` si no hay manera de leer esa parte. Si se atasca con ella entera, prueba por mitades.
    private func topics(_ s: [StudyModel.Source], start: Int, depth: Int = 0) async throws -> [Topic]? {
        let text = s.enumerated().map { "[\($0 + 1)]\n\($1.text)" }.joined(separator: "\n\n")
        for _ in 0..<2 {
            if stops != start { throw CancellationError() }
            do {
                let a = try await Assistant.shared.ask(.temario, text: text, language: UserDefaults.standard.string(forKey: "ia.language") ?? "es")
                return (a.datos ?? []).compactMap { x in
                    guard let t = x.tema, let c = x.contenido else { return nil }
                    let n = (x.pagina ?? 0) - 1
                    return Topic(name: t, content: c, page: (s.indices.contains(n) ? s[n] : s[0]).page.page)
                }
            } catch is CancellationError { throw CancellationError() } catch {
                // Si el PC no contesta, no es problema del texto: se para y se dice.
                _ = try await Assistant.shared.check()
            }
        }
        guard depth < 2, s.count > 1 else { return nil }
        guard let a = try await topics(Array(s[..<(s.count / 2)]), start: start, depth: depth + 1), let b = try await topics(Array(s[(s.count / 2)...]), start: start, depth: depth + 1) else { return nil }
        return a + b
    }
}

/// Mantiene la pantalla encendida mientras haya algún trabajo largo: con ella apagada iPadOS pararía la app.
@MainActor
enum Awake {
    private static var holders = 0
    static func hold() { holders += 1; UIApplication.shared.isIdleTimerDisabled = true }
    static func release() { holders -= 1; if holders <= 0 { holders = 0; UIApplication.shared.isIdleTimerDisabled = false } }
}
