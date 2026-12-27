import XCTest
#if canImport(CuartillaCore)
@testable import CuartillaCore
#else
@testable import Cuartilla
#endif

final class StorageTests: XCTestCase {
    private let fm = FileManager.default

    private func temp() throws -> URL {
        let u = fm.temporaryDirectory.appendingPathComponent("cq-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private func sample(_ store: LibraryStore, title: String = "Física") throws -> (NotebookDocument, PageContent) {
        var d = NotebookDocument(title: title, pages: [PageInfo(), PageInfo()])
        d.tags = ["uni"]
        try store.saveDocument(d)
        let asset = try store.addAsset(Data((0..<5000).map { UInt8($0 % 251) }), ext: "png", doc: d.id)
        let c = PageContent(drawing: Data([1, 2, 3, 250]), elements: [
            PageElement(center: CGPoint(x: 5.5, y: 6), size: CGSize(width: 40, height: 20), kind: .image(ImageContent(asset: asset))),
            PageElement(center: .zero, size: CGSize(width: 9, height: 9), kind: .group(GroupContent(naturalSize: CGSize(width: 9, height: 9), ink: Data([9]), children: [
                PageElement(center: .zero, size: .zero, kind: .text(TextContent(text: "integració · ñ")))]))),
        ])
        try store.savePage(c, doc: d.id, page: d.pages[0].id)
        return (d, c)
    }

    func testRoundTrip() throws {
        let root = try temp().appendingPathComponent("Library")
        let (d, c) = try sample(LibraryStore(root: root))
        let again = try LibraryStore(root: root)
        let (docs, damaged) = try again.loadDocuments()
        XCTAssertEqual(docs, [d]); XCTAssertEqual(damaged, [])
        XCTAssertEqual(try again.loadPage(d.id, d.pages[0].id), c)
        XCTAssertEqual(try again.loadPage(d.id, d.pages[1].id), PageContent())
    }

    /// Corte de luz en cada punto de la escritura segura: siempre se recupera una versión completa.
    func testInterruptedWrites() throws {
        let dir = try temp(), f = dir.appendingPathComponent("x"), new = dir.appendingPathComponent("x.new")
        let decode: (Data) throws -> String = { d in
            guard let s = String(data: d, encoding: .utf8), s.hasSuffix("!") else { throw StoreError.unreadable("x") }
            return s
        }
        XCTAssertNil(try SafeFile.read(f, decode: decode))
        try SafeFile.write(Data("uno!".utf8), to: f)
        // Corte a mitad de `x.new`.
        try Data("do".utf8).write(to: new)
        XCTAssertEqual(try SafeFile.read(f, decode: decode), "uno!")
        // Corte entre los dos renombrados: `x` no existe.
        try SafeFile.write(Data("dos!".utf8), to: f)
        try fm.moveItem(at: f, to: new)
        XCTAssertEqual(try SafeFile.read(f, decode: decode), "dos!")
        // Y se puede seguir guardando.
        try SafeFile.write(Data("tres!".utf8), to: f)
        XCTAssertEqual(try SafeFile.read(f, decode: decode), "tres!")
        // Fichero principal corrupto: vuelve a la versión anterior.
        try SafeFile.write(Data("cuatro!".utf8), to: f)
        try Data("basura".utf8).write(to: f)
        XCTAssertEqual(try SafeFile.read(f, decode: decode), "tres!")
    }

    func testDamagedPageThrowsInsteadOfLookingEmpty() throws {
        let store = try LibraryStore(root: temp().appendingPathComponent("Library"))
        let (d, _) = try sample(store)
        let u = store.pageURL(d.id, d.pages[0].id)
        try Data("roto".utf8).write(to: u)
        XCTAssertThrowsError(try store.loadPage(d.id, d.pages[0].id))
    }

    func testOneDamagedNotebookDoesNotHideOthers() throws {
        let store = try LibraryStore(root: temp().appendingPathComponent("Library"))
        let (a, _) = try sample(store), (b, _) = try sample(store)
        try Data("{".utf8).write(to: store.docURL(a.id).appendingPathComponent("document.json"))
        let r = try store.loadDocuments()
        XCTAssertEqual(r.documents.map(\.id), [b.id])
        XCTAssertEqual(r.damaged, [a.id.uuidString])
    }

    func testNewerSchemaIsRefused() throws {
        var d = NotebookDocument(title: "x"); d.schema = 99
        XCTAssertThrowsError(try LibraryStore.decodeDocument(LibraryStore.encodeJSON(d))) { XCTAssertEqual($0 as? StoreError, .newerVersion) }
    }

    func testDuplicateIsIndependent() throws {
        #if os(WASI)
        throw XCTSkip("WASI no copia carpetas")
        #endif
        let store = try LibraryStore(root: temp().appendingPathComponent("Library"))
        let (d, c) = try sample(store)
        let copy = try store.duplicate(d, title: "Copia")
        try store.savePage(PageContent(), doc: copy.id, page: d.pages[0].id)
        XCTAssertEqual(try store.loadPage(d.id, d.pages[0].id), c)
        XCTAssertEqual(try store.loadDocument(copy.id)?.title, "Copia")
        XCTAssertEqual(try store.loadDocuments().documents.count, 2)
    }

    func testDeletedPagesExpireAfter30Days() throws {
        let store = try LibraryStore(root: temp().appendingPathComponent("Library"))
        var (d, _) = try sample(store)
        let page = d.pages[0].id
        d.deletePage(page, now: Date(timeIntervalSinceNow: -10 * 86_400))
        XCTAssertFalse(store.expireDeletedPages(&d))
        XCTAssertTrue(fm.fileExists(atPath: store.pageURL(d.id, page).path))
        XCTAssertTrue(store.expireDeletedPages(&d, now: Date(timeIntervalSinceNow: 25 * 86_400)))
        XCTAssertFalse(fm.fileExists(atPath: store.pageURL(d.id, page).path))
    }

    // MARK: Copias

    func testBackupRestoreRoundTrip() throws {
        let base = try temp(), root = base.appendingPathComponent("Library"), zip = base.appendingPathComponent("copia.zip")
        let store = try LibraryStore(root: root)
        let (d, c) = try sample(store)
        try store.saveFolders([Folder(name: "Uni")])
        try Backup(store: store).exportLibrary(to: zip)
        // Desastre: se vacía la página y se crea otro cuaderno.
        try store.savePage(PageContent(), doc: d.id, page: d.pages[0].id)
        _ = try sample(store, title: "Otro")
        try Backup.restoreLibrary(from: zip, root: root)
        let back = try LibraryStore(root: root)
        XCTAssertEqual(try back.loadDocuments().documents, [d])
        XCTAssertEqual(try back.loadPage(d.id, d.pages[0].id), c)
        XCTAssertEqual(try back.loadFolders().map(\.name), ["Uni"])
        // La biblioteca sustituida sigue disponible.
        XCTAssertEqual(try LibraryStore(root: Backup.previousURL(root)).loadDocuments().documents.count, 2)
    }

    func testCorruptBackupLeavesLibraryUntouched() throws {
        let base = try temp(), root = base.appendingPathComponent("Library"), zip = base.appendingPathComponent("copia.zip")
        let store = try LibraryStore(root: root)
        let (d, c) = try sample(store)
        try Backup(store: store).exportLibrary(to: zip)
        let good = try Data(contentsOf: zip)
        for (name, bad) in [("truncado", good.prefix(good.count / 2)), ("vacío", Data()), ("alterado", { var x = good; x[good.count / 2] ^= 0xFF; return x }())] {
            try Data(bad).write(to: zip)
            XCTAssertThrowsError(try Backup.restoreLibrary(from: zip, root: root), name)
            XCTAssertEqual(try store.loadPage(d.id, d.pages[0].id), c)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.path).filter { $0.hasPrefix("restore-") }, [])
    }

    func testZipRejectsPathTraversal() throws {
        let base = try temp(), zip = base.appendingPathComponent("z.zip"), out = base.appendingPathComponent("out")
        for path in ["../fuera", "a/../../fuera", "/abs", "a\\b"] {
            try ZipArchive.create(at: zip, files: [], extra: [(path, Data([1]))])
            XCTAssertThrowsError(try ZipArchive.extract(zip, to: out), path)
        }
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("fuera").path))
    }

    func testCRC() { XCTAssertEqual(ZipArchive.crc(Data("123456789".utf8)), 0xCBF4_3926) }

    func testDocumentPackage() throws {
        let base = try temp(), pkg = base.appendingPathComponent("d.cuartilla")
        let a = try LibraryStore(root: base.appendingPathComponent("A/Library")), b = try LibraryStore(root: base.appendingPathComponent("B/Library"))
        let parent = Folder(name: "Uni"), child = Folder(name: "Física", parentID: parent.id)
        try a.saveFolders([parent, child, Folder(name: "Ajena")])
        var (d, c) = try sample(a)
        d.folderID = child.id
        try a.saveDocument(d)
        try Backup(store: a).exportDocument(d, to: pkg)
        XCTAssertEqual(try Backup(store: b).importDocument(from: pkg, mode: .replace), d)
        XCTAssertEqual(try b.loadPage(d.id, d.pages[0].id), c)
        XCTAssertEqual(try b.loadFolders(), [parent, child])
        let copy = try Backup(store: b).importDocument(from: pkg, mode: .copy(title: { $0 + " (copia)" }))
        XCTAssertNotEqual(copy.id, d.id)
        XCTAssertEqual(try b.loadDocuments().documents.count, 2)
        XCTAssertThrowsError(try Backup.restoreLibrary(from: pkg, root: b.root))
        XCTAssertEqual(try b.loadDocuments().documents.count, 2)
    }

    // MARK: Búsqueda y sincronización

    func testSearchIgnoresAccentsAndCase() {
        var i = TextIndex()
        let a = UUID(), b = UUID(), c = UUID()
        i[a].pdf = "La Integració per parts és útil"
        i[b].recognized = "acelerasion"; i[b].corrected = "Aceleración media"
        i[c].typed = "nada"
        XCTAssertEqual(i.search("integracio", order: [a, b, c]).map(\.page), [a])
        XCTAssertEqual(i.search("MEDIA aceleracion", order: [a, b, c]).map(\.page), [b])
        XCTAssertEqual(i.search("acelerasion", order: [a, b, c]), [])
        XCTAssertEqual(i.search("  ", order: [a]), [])
    }

    func testSnippet() {
        let s = TextIndex.snippet(String(repeating: "relleno ", count: 30) + "Ecuación" + String(repeating: " final", count: 30), around: "ecuacion")
        XCTAssertTrue(s.hasPrefix("…") && s.hasSuffix("…") && s.contains("Ecuación"))
    }

    func testSyncPlan() {
        let d = UUID(), r1 = UUID(), r2 = UUID(), r3 = UUID()
        func p(_ l: UUID?, _ r: UUID?, _ b: UUID?, ignored: Bool = false) -> [SyncPlanner.Action] {
            SyncPlanner.plan(local: l.map { [d: $0] } ?? [:], remote: r.map { [d: $0] } ?? [:], base: b.map { [d: $0] } ?? [:], ignored: ignored ? [d] : [])
        }
        XCTAssertEqual(p(r1, r1, nil), [])
        XCTAssertEqual(p(r2, r1, r1), [.upload(d)])
        XCTAssertEqual(p(r1, r2, r1), [.download(d, revision: r2)])
        XCTAssertEqual(p(r2, r3, r1), [.conflict(d, revision: r3)])
        XCTAssertEqual(p(r2, r3, nil), [.conflict(d, revision: r3)])
        XCTAssertEqual(p(nil, r1, nil), [.download(d, revision: r1)])
        XCTAssertEqual(p(nil, r1, r1, ignored: true), [])
        XCTAssertEqual(p(r1, nil, r1), [.upload(d)])
    }

    func testSyncFileNames() {
        let a = UUID(), b = UUID(), n = SyncPlanner.fileName(a, b)
        XCTAssertEqual(SyncPlanner.parse(n)?.revision, b)
        XCTAssertEqual(SyncPlanner.parse(".\(n).icloud")?.id, a)
        XCTAssertNil(SyncPlanner.parse("notas.pdf"))
    }
}
