import PDFKit
import UIKit

/// Importa muchos archivos conservando sus carpetas. Se puede parar y repetir: lo que ya está no se duplica.
@MainActor
final class FolderImport: ObservableObject {
    static let shared = FolderImport()

    struct Item {
        /// Carpetas y nombre del archivo.
        var path: [String]
        var source: String
        var fetch: () async throws -> URL
    }
    struct Failed: Identifiable { let id = UUID(); var name: String; var reason: String }

    @Published private(set) var progress: (done: Int, total: Int, name: String)?
    @Published private(set) var failed: [Failed] = []
    @Published private(set) var imported = 0
    private var task: Task<Void, Never>?
    var running: Bool { progress != nil }

    /// Origen → versión de lo que ya está en la biblioteca.
    static func known() -> [String: Set<String>] {
        LibraryModel.shared.documents.values.reduce(into: [:]) { out, d in
            guard d.trashedAt == nil, let s = d.source, let i = s.lastIndex(of: "@") else { return }
            out[String(s[..<i]), default: []].insert(String(s[s.index(after: i)...]))
        }
    }
    static func source(_ f: Assistant.PCFile) -> String { "pc:" + f.id }

    static func items(_ folder: Assistant.PCFolder, only ids: Set<String>) -> [Item] {
        folder.archivos.filter { ids.contains($0.id) }.map { f in
            Item(path: [folder.nombre] + f.ruta, source: source(f) + "@" + f.version) { try await Assistant.shared.file(f) }
        }
    }

    /// Archivos de una carpeta elegida en la app Archivos.
    static func items(in folder: URL) throws -> [Item] {
        let kinds: Set<String> = ["pdf", "jpg", "jpeg", "png", "heic", "txt", "md"], base = folder.standardizedFileURL.pathComponents.count
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { throw StoreError.unreadable(folder.lastPathComponent) }
        return all.compactMap { $0 as? URL }.filter { kinds.contains($0.pathExtension.lowercased()) }.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { return nil }
            let path = [folder.lastPathComponent] + u.standardizedFileURL.pathComponents.dropFirst(base)
            return Item(path: path, source: "archivos:" + path.joined(separator: "/") + "@\(v.fileSize ?? 0)") {
                try await Task.detached { try u.withAccess { let t = try URL.temporary(named: u.lastPathComponent); try FileManager.default.copyItem(at: $0, to: t); return t } }.value
            }
        }.sorted { $0.source.localizedStandardCompare($1.source) == .orderedAscending }
    }

    /// `parent`: ruta de la carpeta de Scribo en la que se meten.
    func start(_ items: [Item], parent: [String] = []) {
        guard !running, !items.isEmpty else { return }
        failed = []
        imported = 0
        progress = (0, items.count, "")
        task = Task { await run(items, parent) }
    }
    func stop() { task?.cancel() }

    private func run(_ items: [Item], _ parent: [String]) async {
        let library = LibraryModel.shared, store = library.store
        // Con la pantalla apagada iPadOS suspendería la app a medias.
        UIApplication.shared.isIdleTimerDisabled = true
        defer { progress = nil; task = nil; UIApplication.shared.isIdleTimerDisabled = false }
        var known = Set(library.documents.values.filter { $0.trashedAt == nil }.compactMap(\.source)), streak = 0
        for (n, i) in items.enumerated() {
            if Task.isCancelled { return }
            let name = i.path.last ?? ""
            progress = (n, items.count, name)
            guard !known.contains(i.source) else { continue }
            do {
                let file = try await i.fetch()
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                let folder = library.folder(at: parent + i.path.dropLast()), source = i.source
                let (doc, index) = try await Task.detached(priority: .userInitiated) { () throws -> (NotebookDocument, TextIndex) in
                    let pdf = try ImportFile.pdf(file)
                    return try PDFService.importPDF(pdf, folder: folder, source: source, store: store)
                }.value
                library.adopt(doc, index: index)
                IndexService.shared.enqueueScanned(doc, index)
                known.insert(source)
                imported += 1
                streak = 0
            } catch is CancellationError { return } catch {
                failed.append(Failed(name: name, reason: error.localizedDescription))
                streak += 1
                // Tres seguidos: se ha caído el PC o la red, no es culpa de los archivos.
                if streak == 3, n < items.count - 1 {
                    library.message = "La importación se ha parado: \(error.localizedDescription) Lo que ya ha llegado está guardado; al repetirla sigue por donde iba."
                    return
                }
            }
        }
        if !failed.isEmpty { library.message = "Importados \(imported). No se han podido importar \(failed.count):\n" + failed.prefix(6).map { "\($0.name): \($0.reason)" }.joined(separator: "\n") }
    }
}

enum ImportFile {
    /// Devuelve un PDF junto al archivo recibido. Las imágenes y el texto se convierten.
    static func pdf(_ url: URL) throws -> URL {
        let out = url.deletingPathExtension().appendingPathExtension("pdf")
        switch url.pathExtension.lowercased() {
        case "pdf": return url
        case "txt", "md": try text(String(decoding: Data(contentsOf: url), as: UTF8.self), to: out)
        default:
            guard let image = UIImage(contentsOfFile: url.path) else { throw PDFService.Failure.unreadable }
            // Una foto a A4 con unos 200 ppp: se lee bien y no llena el iPad.
            let k = 842 / max(image.size.width, image.size.height, 1), size = CGSize(width: image.size.width * k, height: image.size.height * k)
            let f = UIGraphicsImageRendererFormat()
            f.scale = min(3, 1 / k * image.scale)
            f.opaque = true
            let small = UIGraphicsImageRenderer(size: size, format: f).jpegData(withCompressionQuality: 0.85) { c in
                UIColor.white.setFill()
                c.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            guard let light = UIImage(data: small) else { throw PDFService.Failure.render }
            try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).writePDF(to: out) { c in
                c.beginPage()
                light.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        return out
    }

    /// Texto o código en páginas A4 con letra de ancho fijo.
    private static func text(_ s: String, to out: URL) throws {
        let page = CGRect(origin: .zero, size: PaperSize.a4.size), area = page.insetBy(dx: 36, dy: 40)
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byCharWrapping
        let storage = NSTextStorage(string: s.replacingOccurrences(of: "\t", with: "    "), attributes: [.font: UIFont(name: "Menlo-Regular", size: 9.5) ?? .monospacedSystemFont(ofSize: 9.5, weight: .regular), .foregroundColor: UIColor.black, .paragraphStyle: p])
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: out) { c in
            var last = 0
            repeat {
                let box = NSTextContainer(size: area.size)
                box.lineFragmentPadding = 0
                layout.addTextContainer(box)
                let r = layout.glyphRange(for: box)
                c.beginPage()
                layout.drawGlyphs(forGlyphRange: r, at: area.origin)
                if r.length == 0 { break }
                last = NSMaxRange(r)
            } while last < layout.numberOfGlyphs
        }
    }
}
