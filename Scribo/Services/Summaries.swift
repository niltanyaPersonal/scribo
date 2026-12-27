import SwiftUI

/// Resúmenes de cuadernos enteros. Cada uno se lee por partes y se guarda como un cuaderno nuevo en su misma carpeta.
@MainActor
final class Summaries: ObservableObject {
    static let shared = Summaries()
    @Published private(set) var status: String?
    @Published private(set) var made: [UUID] = []
    @Published private(set) var failed: [String] = []
    private var task: Task<Void, Never>?

    func start(_ docs: [UUID]) {
        guard task == nil, !docs.isEmpty else { return }
        made = []
        failed = []
        status = "Empezando…"
        task = Task {
            for (n, d) in docs.enumerated() where !Task.isCancelled {
                let title = LibraryModel.shared.documents[d]?.title ?? ""
                do { made.append(try await one(d, "\(docs.count > 1 ? "\(n + 1) de \(docs.count): " : "")\(title)")) }
                catch is CancellationError { break } catch { failed.append("\(title): \(error.localizedDescription)") }
            }
            status = nil
            task = nil
        }
    }
    func stop() { task?.cancel(); status = status == nil ? nil : "Parando…" }

    private func one(_ id: UUID, _ label: String) async throws -> UUID {
        let library = LibraryModel.shared, s = await StudyModel.sources([id]).flatMap { x in StudyText.pieces(x.text, limit: 12_000).map { t in var y = x; y.text = t; return y } }
        guard let original = library.documents[id], !s.isEmpty else { throw Assistant.Failure(errorDescription: "no tiene texto que leer todavía.") }
        let parts = StudyText.chunks(s.map(\.text.count), limit: 13_000), language = UserDefaults.standard.string(forKey: "ia.language") ?? "es"
        var sections: [(title: String, body: String)] = []
        for (n, r) in parts.enumerated() {
            status = "\(label)\nParte \(n + 1) de \(parts.count)"
            try Task.checkCancellation()
            let a = try await Assistant.shared.ask(.resumen, text: StudyModel.prompt(Array(s[r]), limit: 13_500), language: language)
            var new = StudyText.sections(a.texto)
            guard !new.isEmpty else { continue }
            let first = s[r.lowerBound].number, last = s[r.upperBound - 1].number
            new[0].body = (first == last ? "(Página \(first) del original)" : "(Páginas \(first) a \(last) del original)") + "\n" + new[0].body
            sections += new
        }
        guard !sections.isEmpty else { throw Assistant.Failure(errorDescription: "la IA no ha preparado nada. Prueba otra vez.") }
        return try Self.notebook("Resumen: " + original.title, folder: original.folderID, sections)
    }

    /// Reparte el texto en páginas A4 editables y lo deja listo para buscar.
    static func notebook(_ title: String, folder: UUID?, _ sections: [(title: String, body: String)]) throws -> UUID {
        let library = LibraryModel.shared, size = PaperSize.a4.size, margin: CGFloat = 44, width = size.width - 2 * margin, bottom = size.height - margin
        var pages: [[PageElement]] = [[]], y = margin
        func put(_ t: TextContent, _ h: CGFloat) {
            pages[pages.count - 1].append(PageElement(center: CGPoint(x: size.width / 2, y: y + h / 2), size: CGSize(width: width, height: h), kind: .text(t)))
            y += h
        }
        func turn() { if !pages[pages.count - 1].isEmpty { pages.append([]) }; y = margin }
        func head(_ s: String, _ points: CGFloat) {
            let t = TextContent(text: s, size: points, bold: true), h = TextStyle.height(t, width: width)
            // Un título no se queda solo al pie de la página.
            if y + h + 60 > bottom { turn() }
            put(t, h)
        }
        head(title, 20)
        for s in sections {
            y += 10
            if !s.title.isEmpty { head(s.title, 15) }
            var block = TextContent(text: "", size: 12)
            for line in s.body.split(separator: "\n").flatMap({ pieces(String($0)) }) {
                var next = block
                next.text += (block.text.isEmpty ? "" : "\n") + line
                if y + TextStyle.height(next, width: width) <= bottom { block = next; continue }
                if !block.text.isEmpty { put(block, TextStyle.height(block, width: width)) }
                turn()
                block.text = line
            }
            if !block.text.isEmpty { put(block, TextStyle.height(block, width: width)) }
        }
        if pages.count > 1, pages[pages.count - 1].isEmpty { pages.removeLast() }

        var doc = NotebookDocument(title: title), index = TextIndex()
        doc.folderID = folder
        doc.pages = pages.map { _ in PageInfo(size: size, template: PageTemplate(kind: .blank)) }
        do {
            try library.store.saveDocument(doc)
            for (p, e) in zip(doc.pages, pages) {
                try library.store.savePage(PageContent(elements: e), doc: doc.id, page: p.id)
                index[p.id].typed = e.map(\.plainText).joined(separator: "\n")
                index[p.id].stale = false
            }
            try library.store.saveIndex(index, doc: doc.id)
        } catch { try? library.store.purge(doc.id); throw error }
        library.adopt(doc, index: index)
        return doc.id
    }

    /// Un párrafo desmesurado no cabría en ninguna página.
    static func pieces(_ s: String) -> [String] {
        guard s.count > 1500 else { return [s] }
        var out: [String] = [], now = ""
        for w in s.split(separator: " ") {
            if now.count + w.count > 1400, !now.isEmpty { out.append(now); now = "" }
            now += (now.isEmpty ? "" : " ") + w.prefix(1400)
        }
        return out + (now.isEmpty ? [] : [now])
    }
}
