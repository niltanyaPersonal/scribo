import PencilKit
import SwiftUI
import XCTest
@testable import Scribo

/// Estudio, enlaces, búsqueda y copias, con el servidor del PC de verdad cuando está arrancado junto al simulador.
@MainActor
final class StudyAppTests: XCTestCase {
    private var window: UIWindow!
    private var library: LibraryModel { .shared }
    private var study: StudyModel { .shared }

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        study.update { $0 = StudyData() }
        Assistant.shared.address = ""
        Assistant.shared.code = ""
    }

    private func wait(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    private func until(_ s: TimeInterval = 30, _ ok: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end { if ok() { return true }; await wait(0.1) }
        return ok()
    }
    private func show<V: View>(_ v: V) {
        window.rootViewController = UIHostingController(rootView: v.environmentObject(library).environmentObject(PreferencesStore.shared))
        window.makeKeyAndVisible()
    }
    private func shot(_ name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let dir = URL(fileURLWithPath: "/tmp/scribo-shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: dir.appendingPathComponent(name + ".png"))
    }

    private func text(_ s: String, y: CGFloat) -> PageElement { PageElement(center: CGPoint(x: 297, y: y), size: CGSize(width: 480, height: 60), kind: .text(TextContent(text: s, size: 22))) }

    /// Cuaderno de tres temas, con su texto ya en el índice.
    private func notebook() throws -> NotebookDocument {
        let id = try XCTUnwrap(library.create(title: "Cálculo II", template: PageTemplate(), size: PaperSize.a4.size, cover: Cover(), flow: .continuous, folder: nil))
        library.mutate(id) { $0.insertPages([PageInfo(), PageInfo()], at: 1) }
        let d = try XCTUnwrap(library.documents[id])
        var index = TextIndex()
        for (p, t) in zip(d.pages, ["Límites y continuidad", "Derivadas parciales: el gradiente", "Integrales dobles"]) {
            try library.store.savePage(PageContent(elements: [text(t, y: 200)]), doc: id, page: p.id)
            index[p.id].typed = t
            index[p.id].stale = false
        }
        try library.store.saveIndex(index, doc: id)
        library.indexDidChange(id, index)
        return d
    }

    private func server() async throws {
        guard let code = try? String(contentsOfFile: "/tmp/scribo-ia/codigo.txt", encoding: .utf8) else { throw XCTSkip("El servidor no está arrancado") }
        Assistant.shared.address = "http://127.0.0.1:11500"
        Assistant.shared.code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = try await Assistant.shared.check()
        XCTAssertFalse(model.isEmpty)
    }

    private func editor(_ id: UUID) async throws -> (EditorModel, EditorViewController) {
        let s = try XCTUnwrap(library.open(id)), m = EditorModel(session: s)
        m.select(.ink(.ballpoint))
        show(NavigationStack { EditorView(model: m, session: s, close: {}) })
        await wait(1.5)
        return (m, try XCTUnwrap(m.controller))
    }

    func testBackupTravelsToThePCAndComesBack() async throws {
        try await server()
        let d = try notebook()
        study.update { $0.cards = [StudyCard(doc: d.id, page: d.pages[0].id, content: .text(front: "a", back: "b"))] }
        await PCBackup.shared.run(manual: true)
        XCTAssertTrue(PCBackup.shared.status?.hasPrefix("Copia comprobada") == true, PCBackup.shared.status ?? "sin estado")
        let copies = try await Assistant.shared.copies()
        let zip = try await Assistant.shared.download(try XCTUnwrap(copies.first))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Backup.restoreLibrary(from: zip, root: root)
        let back = try LibraryStore(root: root)
        XCTAssertEqual(try back.loadDocuments().documents.first { $0.id == d.id }?.pages.count, 3)
        XCTAssertEqual(try back.loadPage(d.id, d.pages[1].id).elements.first?.plainText, "Derivadas parciales: el gradiente")
        XCTAssertEqual(try back.loadStudy().cards.count, 1)
        Assistant.shared.code = "mal"
        do { _ = try await Assistant.shared.copies(); XCTFail("Se ha aceptado un código falso") } catch { XCTAssertEqual(error.localizedDescription, "El código no es correcto.") }
        library.purge([d.id])
    }

    func testExamFromNotesToMark() async throws {
        try await server()
        let d = try notebook()
        let e = Exam(title: "Parcial", date: Date().addingTimeInterval(6 * 86_400), docs: [d.id], minutes: 30)
        study.update { $0.exams = [e] }
        study.prepare(e.id, topics: "", count: 2)
        let prepared = await until { self.study.working[e.id] == nil }
        XCTAssertTrue(prepared)
        XCTAssertNil(study.failures[e.id])
        XCTAssertEqual(study.exam(e.id)?.questions.count, 2)
        XCTAssertEqual(study.exam(e.id)?.questions[1].source, PageRef(doc: d.id, page: d.pages[1].id))
        show(ExamsView()); await wait(1); shot("examenes")
        let nb = try XCTUnwrap(study.start(e.id))
        let (m, _) = try await editor(nb)
        shot("simulacro")
        let first = m.session.document.pages[0].id
        var s = m.session.state(first)
        let ink = (0...30).map { PKStrokePoint(location: CGPoint(x: 100 + CGFloat($0) * 8, y: 300), timeOffset: Double($0) * 0.01, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1) }
        s.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: ink, creationDate: Date()))])
        m.session.update(first, to: s)
        window.rootViewController = nil
        library.close(m.session)
        study.change(e.id) { $0.finished = Date() }
        study.mark(e.id)
        let marked = await until { self.study.working[e.id] == nil }
        XCTAssertTrue(marked)
        let q = try XCTUnwrap(study.exam(e.id)?.questions)
        XCTAssertEqual(q.map(\.score), [7, 0], study.failures[e.id] ?? "")
        XCTAssertEqual(q[0].feedback, "Bien planteado.", "La respuesta manuscrita no ha llegado como imagen")
        XCTAssertEqual(study.exam(e.id)?.grade, 3.5)
        show(NavigationStack { ExamDetail(id: e.id) {} }); await wait(1); shot("examen-resultado")
        library.purge([d.id, nb])
    }

    func testExamWithTheFormatOfAPEC() async throws {
        try await server()
        let theory = try notebook(), pec = try notebook()
        library.mutate(pec.id) { $0.title = "PEC2 enunciado" }
        let e = Exam(title: "Final", docs: [theory.id, pec.id])
        study.update { $0.exams = [e] }
        study.prepare(e.id, topics: "", count: 5)
        let prepared = await until { self.study.working[e.id] == nil }
        XCTAssertTrue(prepared)
        XCTAssertNil(study.failures[e.id])
        var x = try XCTUnwrap(study.exam(e.id))
        XCTAssertEqual(x.questions.map(\.points), [2.5, 7.5], "No sigue el reparto de la PEC")
        XCTAssertEqual(x.minutes, 90)
        XCTAssertEqual(x.questions[0].source?.doc, theory.id, "El contenido tiene que salir de los recursos")
        show(NavigationStack { ExamDetail(id: e.id) {} }); await wait(1); shot("examen-formato")
        let nb = try XCTUnwrap(study.start(e.id))
        x = try XCTUnwrap(study.exam(e.id))
        let pages = try XCTUnwrap(library.documents[nb]?.pages)
        XCTAssertGreaterThan(pages.count, 2, "El enunciado largo no deja sitio para contestar")

        // A medias: al salir se para el reloj y al volver sigue.
        var (m, _) = try await editor(nb)
        shot("examen-barra")
        XCTAssertNil(study.exam(e.id)?.paused)
        window.rootViewController = nil
        let paused = await until(5) { self.study.exam(e.id)?.paused != nil }
        XCTAssertTrue(paused, "Salir del examen no para el reloj")
        library.close(m.session)
        (m, _) = try await editor(nb)
        let resumed = await until(5) { self.study.exam(e.id)?.paused == nil }
        XCTAssertTrue(resumed)

        // Ayuda: sin nada escrito y después con foto de lo escrito.
        try await study.help(e.id, 0, .hint, question: "No sé empezar")
        XCTAssertEqual(study.exam(e.id)?.questions[0].helps?.last?.text, "Sin foto: empieza por derivar.")
        var s = m.session.state(pages[0].id)
        let ink = (0...30).map { PKStrokePoint(location: CGPoint(x: 100 + CGFloat($0) * 8, y: 400), timeOffset: Double($0) * 0.01, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1) }
        s.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: ink, creationDate: Date()))])
        m.session.update(pages[0].id, to: s)
        try await study.help(e.id, 0, .step, question: "")
        XCTAssertEqual(study.exam(e.id)?.questions[0].helps?.last?.text, "Con foto: mira el exponente.")
        try await study.help(e.id, 1, .solution, question: "")
        show(ExamHelpSheet(id: e.id, number: 0)); await wait(1); shot("examen-ayuda")
        window.rootViewController = nil
        library.close(m.session)

        study.finish(e.id)
        let marked = await until { self.study.working[e.id] == nil && self.study.exam(e.id)?.grade != nil }
        XCTAssertTrue(marked, study.failures[e.id] ?? "")
        x = try XCTUnwrap(study.exam(e.id))
        XCTAssertEqual(x.questions.map(\.score), [7, 0])
        XCTAssertEqual(x.weak.count, 1)
        show(NavigationStack { ExamDetail(id: e.id) {} }); await wait(1); shot("examen-corregido")
        window.rootViewController = nil
        library.purge([theory.id, pec.id, nb])
    }

    func testCardsAndQuestionsFromNotes() async throws {
        try await server()
        let d = try notebook()
        study.draftCards(doc: d.id, pages: nil, count: 5)
        let ready = await until { self.study.working[d.id] == nil }
        XCTAssertTrue(ready)
        XCTAssertEqual(study.drafts[d.id]?.first?.page, d.pages[1].id)
        study.acceptDrafts(doc: d.id)
        XCTAssertEqual(study.due().count, 1)
        let a = try await Assistant.shared.ask(.asignatura, text: "[1]\nx", question: "¿?")
        XCTAssertEqual(SubjectSearch.citations(a.texto, count: 1), [1])
        // Un trabajo sigue aunque su ventana se cierre.
        let id = AssistantJobs.shared.start(.explicar, AssistantInput(text: "x", page: d.pages[0].id), doc: d.id, question: "", language: "es", target: "en")
        let finished = await until { AssistantJobs.shared.entries.first { $0.id == id }?.isRunning == false }
        XCTAssertTrue(finished)
        AssistantJobs.shared.cancel(id)
        library.purge([d.id])
    }

    func testFoldersComeFromThePCWithTheirStructure() async throws {
        try await server()
        let folders = try await Assistant.shared.folders(), root = try XCTUnwrap(folders.first)
        XCTAssertEqual(root.nombre, "Grafos y Complejidad ñ")
        XCTAssertEqual(root.omitidos, 1)
        show(PCFoldersView()); await wait(1.5); shot("carpetas-pc")
        let all = FolderImport.items(root, only: Set(root.archivos.map(\.id)))
        XCTAssertEqual(all.count, 4)
        FolderImport.shared.start(all)
        let ended = await until { !FolderImport.shared.running }
        XCTAssertTrue(ended)
        XCTAssertEqual(FolderImport.shared.imported, 4, FolderImport.shared.failed.map { $0.name + ": " + $0.reason }.joined(separator: "\n"))
        let docs = library.documents.values.filter { $0.source != nil }
        let paths = Set(docs.map { d in (library.folders.path(to: d.folderID!).map(\.name) + [d.title]).joined(separator: "/") })
        XCTAssertEqual(paths, ["Grafos y Complejidad ñ/Módulo 1", "Grafos y Complejidad ñ/PEC/PEC1", "Grafos y Complejidad ñ/PEC/foto", "Grafos y Complejidad ñ/código"])
        let code = try XCTUnwrap(docs.first { $0.title == "código" })
        XCTAssertGreaterThan(code.pages.count, 1)
        let texts = library.store.loadIndex(code.id)
        XCTAssertTrue(texts[code.pages[0].id].pdf.contains("línea 1"), texts[code.pages[0].id].pdf)
        XCTAssertTrue(texts[code.pages.last!.id].pdf.contains("línea 200"), "Falta el final del archivo")
        // Repetir no duplica nada.
        FolderImport.shared.start(all)
        let again = await until { !FolderImport.shared.running }
        XCTAssertTrue(again)
        XCTAssertEqual(FolderImport.shared.imported, 0)
        XCTAssertEqual(library.documents.values.filter { $0.source != nil }.count, 4)
        show(PCFoldersView()); await wait(1.5); shot("carpetas-ya-estan")
        let e = Exam(title: "Grafos", date: Date().addingTimeInterval(9 * 86_400), docs: docs.map(\.id))
        XCTAssertEqual(e.practice { library.documents[$0]?.title }, docs.filter { $0.title == "PEC1" }.map(\.id))
        show(ExamForm(exam: e)); await wait(1); shot("examen-modelos")
        window.rootViewController = nil
        library.purge(docs.map(\.id))
        for f in library.folders { library.deleteFolder(f.id) }
    }

    func testFolderFromTheFilesApp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), dir = base.appendingPathComponent("Física"), sub = dir.appendingPathComponent("Tema 1")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("hola".utf8).write(to: sub.appendingPathComponent("notas.txt"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("vídeo.mp4"))
        try Data("no es un PDF".utf8).write(to: dir.appendingPathComponent("roto.pdf"))
        let items = try FolderImport.items(in: dir)
        XCTAssertEqual(Set(items.map { $0.path.joined(separator: "/").precomposedStringWithCanonicalMapping }), ["Física/Tema 1/notas.txt", "Física/roto.pdf"])
        FolderImport.shared.start(items, parent: ["Primero"])
        let ended = await until { !FolderImport.shared.running }
        XCTAssertTrue(ended)
        XCTAssertEqual(FolderImport.shared.imported, 1)
        XCTAssertEqual(FolderImport.shared.failed.map(\.name), ["roto.pdf"])
        let d = try XCTUnwrap(library.documents.values.first { $0.title == "notas" })
        XCTAssertEqual(library.folders.path(to: d.folderID!).map(\.name).map(\.precomposedStringWithCanonicalMapping), ["Primero", "Física", "Tema 1"])
        library.message = nil
        library.purge([d.id])
        for f in library.folders { library.deleteFolder(f.id) }
    }

    func testLongExamCoversTheSubjectInParts() async throws {
        try await server()
        let id = try XCTUnwrap(library.create(title: "Módulo largo", template: PageTemplate(), size: PaperSize.a4.size, cover: Cover(), flow: .continuous, folder: nil))
        library.mutate(id) { $0.insertPages((0..<39).map { _ in PageInfo() }, at: 1) }
        let d = try XCTUnwrap(library.documents[id])
        var index = TextIndex()
        for (n, p) in d.pages.enumerated() { index[p.id].typed = "Tema \(n) " + String(repeating: "texto del tema ", count: 100); index[p.id].stale = false }
        try library.store.saveIndex(index, doc: id)
        let e = Exam(title: "Final", docs: [id])
        study.update { $0.exams = [e] }
        study.prepare(e.id, topics: "", count: 5)
        let prepared = await until { self.study.working[e.id] == nil }
        XCTAssertTrue(prepared)
        let q = try XCTUnwrap(study.exam(e.id)?.questions)
        XCTAssertEqual(q.count, 5, study.failures[e.id] ?? "")
        let pages = q.compactMap { x in d.pages.firstIndex { $0.id == x.source?.page } }
        XCTAssertGreaterThan((pages.max() ?? 0) - (pages.min() ?? 0), 15, "Las preguntas salen todas de la misma zona: \(pages)")

        // Lo ha leído todo: ninguna página se queda sin mirar, y no se vuelve a leer lo que no cambia.
        let topics = library.store.loadOutline(id).parts.values.joined()
        XCTAssertEqual(Set(topics.map(\.page)), Set(d.pages.map(\.id)))
        let state = await SubjectReader.state([id])
        XCTAssertTrue(state.complete)
        XCTAssertEqual(state.pages, 40)
        XCTAssertEqual(study.exam(e.id)?.covered?.count, 10)
        index[d.pages[39].id].typed += " y algo nuevo"
        try library.store.saveIndex(index, doc: id)
        let changed = await SubjectReader.state([id])
        XCTAssertEqual(changed.total - changed.read, 1, "Un cambio en una página obliga a leer de nuevo más de una parte")

        // Si la app se cierra a medias, el encargo sigue en el PC y se recoge al volver.
        study.prepare(e.id, topics: "", count: 3)
        let sent = await until { self.study.exam(e.id)?.job != nil }
        XCTAssertTrue(sent)
        let job = try XCTUnwrap(study.exam(e.id)?.job)
        let collected = await until { self.study.working[e.id] == nil }
        XCTAssertTrue(collected)
        study.change(e.id) { $0.questions = []; $0.job = job }
        let address = Assistant.shared.address
        Assistant.shared.address = "127.0.0.1:9"
        study.resumeExams()
        await wait(4)
        XCTAssertEqual(study.exam(e.id)?.job, job, "Sin conexión no se puede perder el encargo")
        show(NavigationStack { ExamDetail(id: e.id) {} }); await wait(1); shot("examen-en-el-pc")
        Assistant.shared.address = address
        let back = await until { self.study.working[e.id] == nil }
        XCTAssertTrue(back)
        XCTAssertEqual(study.exam(e.id)?.questions.count, 3, study.failures[e.id] ?? "")
        XCTAssertNil(study.exam(e.id)?.job)
        study.change(e.id) { $0.job = String(repeating: "0", count: 32) }
        study.resumeExams()
        let gone = await until { self.study.working[e.id] == nil }
        XCTAssertTrue(gone)
        XCTAssertNil(study.exam(e.id)?.job)
        XCTAssertEqual(study.exam(e.id)?.questions.count, 3, "Un encargo perdido no puede borrar las preguntas que había")
        study.failures[e.id] = nil
        show(NavigationStack { ExamDetail(id: e.id) {} }); await wait(1.5); shot("examen-leido")

        Summaries.shared.start([id])
        let summarized = await until(60) { Summaries.shared.status == nil }
        XCTAssertTrue(summarized)
        XCTAssertEqual(Summaries.shared.failed, [])
        let s = try XCTUnwrap(library.documents[try XCTUnwrap(Summaries.shared.made.first)])
        XCTAssertEqual(s.title, "Resumen: Módulo largo")
        XCTAssertGreaterThan(s.pages.count, 5)
        for p in s.pages {
            let c = try library.store.loadPage(s.id, p.id)
            XCTAssertFalse(c.elements.isEmpty)
            for x in c.elements { XCTAssertLessThanOrEqual(x.center.y + x.size.height / 2, p.size.height - 40) }
        }
        XCTAssertTrue(library.store.loadIndex(s.id)[s.pages[0].id].typed.contains("Límites"))
        show(SummariesView()); await wait(1); shot("resumenes")
        let (m, _) = try await editor(s.id)
        shot("resumen-cuaderno")
        window.rootViewController = nil
        library.close(m.session)
        library.purge([id, s.id])
    }

    func testLinksIndexAndHighlight() async throws {
        let d = try notebook()
        let (m, c) = try await editor(d.id)
        c.insertIndex(d.pages.map { ($0.id, "Tema \($0.id.uuidString.prefix(4))") })
        await wait(1)
        XCTAssertEqual(m.session.document.pages.count, 4)
        let links = m.session.state(m.session.document.pages[0].id).elements.compactMap { e -> LinkContent? in if case .smart(let s) = e.kind, case .link(let l) = s.kind { return l } else { return nil } }
        XCTAssertEqual(links.map(\.page), d.pages.map(\.id))
        shot("indice")
        await c.reveal(["gradiente"], on: d.pages[1].id)
        await wait(0.3)
        XCTAssertEqual(m.pageIndex, 2)
        shot("busqueda-resaltada")
        XCTAssertGreaterThan(c.pageView(d.pages[1].id)?.highlightCount ?? 0, 0, "No se ha encontrado la palabra en la página: \(m.hint ?? "")")
        window.rootViewController = nil
        library.close(m.session)
        library.purge([d.id])
    }

    func testMasksKeepTheirHistoryAndReview() async throws {
        let d = try notebook(), p = d.pages[1].id, a = CGRect(x: 60, y: 170, width: 120, height: 40), b = CGRect(x: 200, y: 170, width: 90, height: 40)
        study.setMasks([a], doc: d.id, page: p)
        study.grade(study.data.cards[0], .easy)
        study.setMasks([a, b], doc: d.id, page: p)
        XCTAssertEqual(study.data.cards.map(\.reps), [1, 0])
        XCTAssertEqual(study.due().count, 1)
        show(ReviewView(queue: study.due())); await wait(1.5); shot("repaso-tapado")
        show(ReviewHome()); await wait(1); shot("repaso-inicio")
        library.mutate(d.id) { $0.deletePage(p) }
        XCTAssertTrue(study.liveCards.isEmpty)
        library.purge([d.id])
    }

    func testNewSheetsRender() async throws {
        let d = try notebook()
        let (m, _) = try await editor(d.id)
        shot("editor-nuevo")
        show(CoverSheet(session: m.session, page: d.pages[1])); await wait(1); shot("hoja-tapar")
        show(CardMaker(session: m.session, page: d.pages[0].id)); await wait(0.8); shot("hoja-tarjetas")
        show(PeriodicTableView(insert: { _ in }, insertBlank: { _ in })); await wait(1); shot("tabla-periodica")
        XCTAssertGreaterThan(PeriodicTableView.blank().size.width, 500)
        show(SmartEditor(kind: .table(TableContent(title: "Caída libre", text: "Tiempo (s);Velocidad (m/s)\n0;0,1\n1;9,7\n2;19,8\n3;29,3")), isNew: true) { _ in }); await wait(1); shot("tabla-datos")
        show(UnitConverter { _ in }); await wait(0.6); shot("unidades")
        study.update { $0.exams = [Exam(title: "Cálculo II", date: Date().addingTimeInterval(4 * 86_400), docs: [d.id])] }
        show(AgendaView()); await wait(1); shot("calendario")
        show(AskView()); await wait(0.8); shot("preguntar")
        show(LibraryView { _ in }); await wait(1.2); shot("biblioteca-estudiar")
        window.rootViewController = nil
        library.close(m.session)
        library.purge([d.id])
    }

    func testRemindersPlan() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000), day = 86_400.0
        let n = Reminders.plan(expiration: now + 6 * day, dues: [now + day, now + 3 * day], exams: [("Parcial", now + 8 * day)], hour: 18, now: now, calendar: c)
        XCTAssertTrue(n.allSatisfy { $0.date > now })
        XCTAssertEqual(n.filter { $0.id.hasPrefix("firma") }.count, 2)
        XCTAssertEqual(n.filter { $0.id.hasPrefix("examen") }.count, 2)
        XCTAssertFalse(n.contains { $0.id == "repaso-0" })
        XCTAssertTrue(Reminders.plan(expiration: now - day, dues: [], exams: [("x", now - day)], hour: 18, now: now, calendar: c).isEmpty)
        let profile = Data([1, 2, 3]) + Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>ExpirationDate</key><date>2027-01-03T10:00:00Z</date></dict></plist>".utf8) + Data([9])
        XCTAssertEqual(Reminders.expiration(in: profile), ISO8601DateFormatter().date(from: "2027-01-03T10:00:00Z"))
        XCTAssertNil(Reminders.expiration(in: Data("nada".utf8)))
        XCTAssertEqual(CalendarModel.subscription("https://campus.uni.es/cal.ics?x=1")?.absoluteString, "webcal://campus.uni.es/cal.ics?x=1")
        XCTAssertNil(CalendarModel.subscription("hola"))
    }
}
