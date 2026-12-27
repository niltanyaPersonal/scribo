import Foundation

/// Copias completas y cuadernos sueltos (`.cuartilla`), ambos en ZIP.
struct Backup {
    struct Manifest: Codable { var format = 1; var kind: String; var date = Date(); var folders: [Folder] = [] }
    static let manifestName = "cuartilla.json"

    let store: LibraryStore

    // MARK: Biblioteca completa

    func exportLibrary(to url: URL) throws {
        let manifest = try LibraryStore.encodeJSON(Manifest(kind: "library"))
        try ZipArchive.create(at: url, files: try Self.files(in: store.root, prefix: "library"), extra: [(Self.manifestName, manifest)])
    }

    /// Sustituye la biblioteca. Primero se extrae y valida entera; la anterior queda apartada
    /// en `previousURL` hasta la siguiente restauración, por si hay que volver atrás.
    static func restoreLibrary(from url: URL, root: URL) throws {
        let fm = FileManager.default
        let staging = root.deletingLastPathComponent().appendingPathComponent("restore-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        try unpack(url, kind: "library", to: staging)
        let incoming = staging.appendingPathComponent("library")
        guard fm.fileExists(atPath: incoming.path) else { throw StoreError.badArchive("no contiene ninguna biblioteca") }
        let check = try LibraryStore(root: incoming)
        let (docs, damaged) = try check.loadDocuments()
        guard !docs.isEmpty || damaged.isEmpty else { throw StoreError.badArchive("no se puede leer ningún cuaderno") }

        let previous = previousURL(root)
        try? fm.removeItem(at: previous)
        if fm.fileExists(atPath: root.path) { try fm.moveItem(at: root, to: previous) }
        do {
            try fm.moveItem(at: incoming, to: root)
        } catch {
            try? fm.moveItem(at: previous, to: root)
            throw error
        }
    }

    static func previousURL(_ root: URL) -> URL {
        root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + ".previous")
    }

    // MARK: Un cuaderno

    func exportDocument(_ doc: NotebookDocument, to url: URL) throws {
        let folders = ((try? store.loadFolders()) ?? []).path(to: doc.folderID)
        let manifest = try LibraryStore.encodeJSON(Manifest(kind: "document", folders: folders))
        try ZipArchive.create(at: url, files: try Self.files(in: store.docURL(doc.id), prefix: "document"), extra: [(Self.manifestName, manifest)])
    }

    enum ImportMode { case replace, copy(title: (String) -> String) }

    /// Importa un `.cuartilla`. `.replace` conserva la identidad (sincronización); `.copy` crea uno nuevo.
    @discardableResult
    func importDocument(from url: URL, mode: ImportMode) throws -> NotebookDocument {
        let fm = FileManager.default
        let staging = store.root.deletingLastPathComponent().appendingPathComponent("import-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        let manifest = try Self.unpack(url, kind: "document", to: staging)
        let dir = staging.appendingPathComponent("document")
        guard var doc = try SafeFile.read(dir.appendingPathComponent("document.json"), decode: LibraryStore.decodeDocument) else {
            throw StoreError.badArchive("falta el cuaderno")
        }
        var folders = try store.loadFolders()
        let missing = manifest.folders.filter { f in !folders.contains { $0.id == f.id } }
        if !missing.isEmpty { folders += missing; try store.saveFolders(folders) }

        if case .copy(let title) = mode {
            doc.id = UUID()
            doc.title = title(doc.title)
            doc.touch()
            SafeFile.remove(dir.appendingPathComponent("document.json"))
            try SafeFile.write(LibraryStore.encodeJSON(doc), to: dir.appendingPathComponent("document.json"))
        }
        let target = store.docURL(doc.id)
        let aside = staging.appendingPathComponent("old")
        if fm.fileExists(atPath: target.path) { try fm.moveItem(at: target, to: aside) }
        do {
            try fm.moveItem(at: dir, to: target)
        } catch {
            try? fm.moveItem(at: aside, to: target)
            throw error
        }
        return doc
    }

    // MARK: Utilidades

    @discardableResult
    private static func unpack(_ url: URL, kind: String, to staging: URL) throws -> Manifest {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try ZipArchive.extract(url, to: staging)
        guard let data = try? Data(contentsOf: staging.appendingPathComponent(manifestName)),
              let m = try? JSONDecoder().decode(Manifest.self, from: data) else {
            throw StoreError.badArchive("no se creó con Cuartilla")
        }
        guard m.format == 1 else { throw StoreError.newerVersion }
        guard m.kind == kind else {
            throw StoreError.badArchive(kind == "library" ? "es un cuaderno suelto, no una copia completa" : "es una copia completa, no un cuaderno")
        }
        return m
    }

    /// Ficheros de una carpeta (lanza si algo no se puede listar: mejor sin copia que a medias), sin los auxiliares de escritura segura salvo que falte el principal.
    static func files(in dir: URL, prefix: String) throws -> [(path: String, url: URL)] {
        let fm = FileManager.default
        var out: [(String, URL)] = []
        func walk(_ url: URL, _ path: String) throws {
            for name in try fm.contentsOfDirectory(atPath: url.path).sorted() {
                let child = url.appendingPathComponent(name)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: child.path, isDirectory: &isDir) else { continue }
                if isDir.boolValue { try walk(child, "\(path)/\(name)"); continue }
                if ["new", "bak"].contains(child.pathExtension),
                   fm.fileExists(atPath: child.deletingPathExtension().path) { continue }
                out.append(("\(path)/\(name)", child))
            }
        }
        try walk(dir, prefix)
        return out
    }
}
