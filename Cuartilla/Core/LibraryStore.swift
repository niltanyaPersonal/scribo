import Foundation

/// Acceso a disco. Estructura:
///
///     Library/
///       folders.json
///       stickers.json
///       docs/<uuid>/document.json     metadatos y orden de páginas
///       docs/<uuid>/pages/<uuid>.page tinta + elementos (plist binario)
///       docs/<uuid>/assets/…          PDF e imágenes originales, nunca se reescriben
///       docs/<uuid>/index.json        texto reconocido y correcciones
///
/// Cada cuaderno es autónomo: si uno se daña, los demás no se ven afectados.
final class LibraryStore: @unchecked Sendable {
    let root: URL
    private let fm = FileManager.default

    init(root: URL) throws {
        self.root = root
        try fm.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
    }

    /// Carpeta reservada para las imágenes de las pegatinas; no es un cuaderno.
    static let stickersID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    // MARK: Rutas

    var docsURL: URL { root.appendingPathComponent("docs") }
    func docURL(_ id: UUID) -> URL { docsURL.appendingPathComponent(id.uuidString) }
    func pageURL(_ doc: UUID, _ page: UUID) -> URL { docURL(doc).appendingPathComponent("pages/\(page.uuidString).page") }
    func assetURL(_ doc: UUID, _ name: String) -> URL { docURL(doc).appendingPathComponent("assets/\(name)") }

    // MARK: Codificación

    static func encodeJSON<T: Encodable>(_ v: T) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(v)
    }
    static func decodeDocument(_ data: Data) throws -> NotebookDocument {
        struct Probe: Decodable { var schema: Int }
        if let p = try? JSONDecoder().decode(Probe.self, from: data), p.schema > NotebookDocument.currentSchema {
            throw StoreError.newerVersion
        }
        return try JSONDecoder().decode(NotebookDocument.self, from: data)
    }
    static func encodePage(_ c: PageContent) throws -> Data {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        return try e.encode(c)
    }
    static func decodePage(_ data: Data) throws -> PageContent { try PropertyListDecoder().decode(PageContent.self, from: data) }

    // MARK: Cuadernos

    /// Carga todos los metadatos. Los cuadernos ilegibles se devuelven aparte; nunca se borran.
    /// Si no se puede listar la carpeta, lanza: una biblioteca ilegible no es una biblioteca vacía.
    func loadDocuments() throws -> (documents: [NotebookDocument], damaged: [String]) {
        var docs: [NotebookDocument] = [], damaged: [String] = []
        for name in try fm.contentsOfDirectory(atPath: docsURL.path) {
            guard let id = UUID(uuidString: name), id != Self.stickersID else { continue }
            do {
                if let d = try loadDocument(id) { docs.append(d) } else { damaged.append(name) }
            } catch { damaged.append(name) }
        }
        return (docs, damaged)
    }

    func loadDocument(_ id: UUID) throws -> NotebookDocument? {
        try SafeFile.read(docURL(id).appendingPathComponent("document.json"), decode: Self.decodeDocument)
    }

    func saveDocument(_ doc: NotebookDocument) throws {
        let dir = docURL(doc.id)
        for sub in ["pages", "assets"] {
            try fm.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try SafeFile.write(Self.encodeJSON(doc), to: dir.appendingPathComponent("document.json"))
    }

    /// Copia completa con identidad nueva. Los identificadores de página se conservan.
    func duplicate(_ doc: NotebookDocument, title: String) throws -> NotebookDocument {
        var copy = doc
        copy.id = UUID()
        copy.title = title
        copy.created = Date()
        copy.touch()
        let target = docURL(copy.id)
        do {
            try fm.copyItem(at: docURL(doc.id), to: target)
            SafeFile.remove(target.appendingPathComponent("document.json"))
            try saveDocument(copy)
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
        return copy
    }

    /// Borrado definitivo; solo se llama al vaciar la papelera.
    func purge(_ id: UUID) throws { try fm.removeItem(at: docURL(id)) }

    // MARK: Páginas

    func loadPage(_ doc: UUID, _ page: UUID) throws -> PageContent {
        try SafeFile.read(pageURL(doc, page), decode: Self.decodePage) ?? PageContent()
    }

    func savePage(_ content: PageContent, doc: UUID, page: UUID) throws {
        try SafeFile.write(Self.encodePage(content), to: pageURL(doc, page))
    }

    /// Elimina páginas que llevan más de 30 días en la papelera de páginas del cuaderno.
    func expireDeletedPages(_ doc: inout NotebookDocument, now: Date = Date()) -> Bool {
        let old = doc.deletedPages.filter { now.timeIntervalSince($0.date) > 30 * 86_400 }
        guard !old.isEmpty else { return false }
        doc.deletedPages.removeAll { p in old.contains { $0.id == p.id } }
        for p in old where !doc.pages.contains(where: { $0.id == p.id }) { SafeFile.remove(pageURL(doc.id, p.id)) }
        return true
    }

    // MARK: Recursos

    func addAsset(_ data: Data, ext: String, doc: UUID) throws -> String {
        let name = "\(UUID().uuidString).\(ext)"
        try prepareAssets(doc)
        try SafeFile.write(data, to: assetURL(doc, name))
        return name
    }

    func addAsset(copying source: URL, ext: String, doc: UUID) throws -> String {
        let name = "\(UUID().uuidString).\(ext)"
        try prepareAssets(doc)
        do { try fm.copyItem(at: source, to: assetURL(doc, name)) } catch { throw StoreError.write(name) }
        return name
    }

    /// Copia entre cuadernos los recursos que necesitan unos elementos pegados.
    func copyAssets(_ names: Set<String>, from: UUID, to: UUID) throws {
        guard from != to else { return }
        try prepareAssets(to)
        for n in names where !fm.fileExists(atPath: assetURL(to, n).path) {
            try fm.copyItem(at: assetURL(from, n), to: assetURL(to, n))
        }
    }

    private func prepareAssets(_ doc: UUID) throws {
        try fm.createDirectory(at: docURL(doc).appendingPathComponent("assets"), withIntermediateDirectories: true)
    }

    // MARK: Carpetas, pegatinas e índice

    func loadFolders() throws -> [Folder] {
        try SafeFile.read(root.appendingPathComponent("folders.json")) { try JSONDecoder().decode([Folder].self, from: $0) } ?? []
    }
    func saveFolders(_ f: [Folder]) throws { try SafeFile.write(Self.encodeJSON(f), to: root.appendingPathComponent("folders.json")) }

    func loadStickers() throws -> [PageElement] {
        try SafeFile.read(root.appendingPathComponent("stickers.json")) { try JSONDecoder().decode([PageElement].self, from: $0) } ?? []
    }
    func saveStickers(_ s: [PageElement]) throws { try SafeFile.write(Self.encodeJSON(s), to: root.appendingPathComponent("stickers.json")) }

    func loadIndex(_ doc: UUID) -> TextIndex {
        // El índice se puede regenerar; un fallo aquí no debe impedir abrir el cuaderno.
        let url = docURL(doc).appendingPathComponent("index.json")
        return (try? SafeFile.read(url) { try JSONDecoder().decode(TextIndex.self, from: $0) }) ?? TextIndex()
    }
    func saveIndex(_ index: TextIndex, doc: UUID) throws {
        try SafeFile.write(Self.encodeJSON(index), to: docURL(doc).appendingPathComponent("index.json"))
    }
}
