import XCTest
#if canImport(ScriboCore)
@testable import ScriboCore
#else
@testable import Scribo
#endif

final class StudyTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let day = 86_400.0
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func card() -> StudyCard { StudyCard(doc: UUID(), page: UUID(), content: .text(front: "a", back: "b"), created: t0, due: t0) }

    func testIntervalsGrowAndFailuresReset() {
        var c = card(), now = t0, last = 0.0
        for _ in 0..<6 {
            c = c.graded(.good, now: now, calendar: cal)
            XCTAssertGreaterThan(c.interval, last)
            XCTAssertEqual(c.due, cal.startOfDay(for: c.due))
            last = c.interval
            now = c.due.addingTimeInterval(3600)
        }
        XCTAssertGreaterThan(last, 20)
        let failed = c.graded(.again, now: now, calendar: cal)
        XCTAssertEqual(failed.due.timeIntervalSince(now), 600)
        XCTAssertEqual(failed.graded(.good, now: now, calendar: cal).interval, 1)
        XCTAssertLessThan(failed.ease, c.ease)
    }

    func testGradesAreOrderedAndBounded() {
        var c = card()
        for _ in 0..<3 { c = c.graded(.good, now: c.due.addingTimeInterval(60), calendar: cal) }
        let now = c.due.addingTimeInterval(60)
        let r = [StudyCard.Grade.hard, .good, .easy].map { c.graded($0, now: now, calendar: cal).interval }
        XCTAssertTrue(r[0] < r[1] && r[1] < r[2], "\(r)")
        for _ in 0..<40 { c = c.graded(.easy, now: c.due, calendar: cal) }
        XCTAssertLessThanOrEqual(c.interval, 365)
        for _ in 0..<40 { c = c.graded(.again, now: c.due, calendar: cal) }
        XCTAssertGreaterThanOrEqual(c.ease, 1.3)
    }

    func testReviewLandsBeforeTheExam() {
        var c = card()
        for _ in 0..<5 { c = c.graded(.good, now: c.due, calendar: cal) }
        let now = c.due, exam = now.addingTimeInterval(5 * day)
        XCTAssertLessThan(c.graded(.easy, now: now, exam: exam, calendar: cal).due, exam)
        XCTAssertGreaterThan(c.graded(.easy, now: now, exam: now.addingTimeInterval(-day), calendar: cal).interval, 5)
    }

    func testDueOnlyFromLiveNotebooks() {
        var a = card(), b = card()
        a.due = t0.addingTimeInterval(-5); b.due = t0.addingTimeInterval(5)
        let s = StudyData(cards: [b, a, card()])
        XCTAssertEqual(s.due(t0, docs: [a.doc, b.doc]).map(\.id), [a.id])
    }

    func testExamGrade() {
        var e = Exam(title: "x", docs: [], minutes: 30, questions: [ExamQuestion(prompt: "1", solution: "", topic: "A", points: 3, score: 10), ExamQuestion(prompt: "2", solution: "", topic: "B", points: 1, score: 2)])
        XCTAssertEqual(try XCTUnwrap(e.grade), 8, accuracy: 1e-9)
        XCTAssertEqual(e.weak.map(\.topic), ["B"])
        e.questions[0].score = nil
        XCTAssertNil(e.grade)
        e.started = t0
        XCTAssertEqual(e.remaining(t0.addingTimeInterval(600)), 1200)
        // Dejarlo a medias diez días no gasta tiempo.
        e.pause(t0.addingTimeInterval(600))
        e.pause(t0.addingTimeInterval(900))
        XCTAssertEqual(e.remaining(t0.addingTimeInterval(864_000)), 1200)
        e.resume(t0.addingTimeInterval(864_000))
        XCTAssertEqual(e.remaining(t0.addingTimeInterval(864_060)), 1140)
        e.questions[0].helps = [ExamHelp(kind: .solution, text: "x")]
        XCTAssertEqual(Set(e.weak.map(\.topic)), ["A", "B"])
    }

    func testStudySurvivesAndDamageIsNotSilentlyReplaced() throws {
        let store = try LibraryStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        XCTAssertEqual(try store.loadStudy(), StudyData())
        let d = StudyData(cards: [card(), StudyCard(doc: UUID(), page: UUID(), content: .mask(CGRect(x: 1, y: 2, width: 3, height: 4), others: [.zero]))], exams: [Exam(title: "Parcial", docs: [UUID()])])
        try store.saveStudy(d)
        XCTAssertEqual(try store.loadStudy(), d)
        XCTAssertTrue(try Backup.files(in: store.root, prefix: "library").contains { $0.path == "library/study.json" }, "Las tarjetas no entran en la copia")
    }

    func testAgenda() {
        let night = cal.startOfDay(for: t0).addingTimeInterval(23 * 3600)
        XCTAssertEqual(Agenda.countdown(night.addingTimeInterval(2 * 3600), now: night, calendar: cal), "Mañana")
        XCTAssertEqual(Agenda.countdown(night, now: night, calendar: cal), "Hoy")
        XCTAssertEqual(Agenda.countdown(night.addingTimeInterval(9 * day), now: night, calendar: cal), "Faltan 9 días")
        for s in ["EXAMEN Física", "Parcial de Càlcul", "Lliurament pràctica 2", "Final exam"] { XCTAssertTrue(Agenda.isImportant(s), s) }
        for s in ["Clase de Física", "Finalidad del curso", "Contest"] { XCTAssertFalse(Agenda.isImportant(s), s) }
    }

    func testSubjectSearch() {
        let doc = UUID(), p = (0..<4).map { _ in PageRef(doc: doc, page: UUID()) }
        let pages = [("Límites y continuidad de funciones", 0), ("Derivada parcial: se deriva respecto a una variable", 1), ("Integrales por partes. La derivada aparece una vez", 2), ("", 3)].map { SubjectSearch.Entry(ref: p[$0.1], text: $0.0) }
        XCTAssertEqual(SubjectSearch.rank("¿Dónde explicamos las derivadas parciales?", in: pages).map(\.ref), [p[1], p[2]])
        XCTAssertEqual(SubjectSearch.rank("límite", in: pages).first?.ref, p[0])
        XCTAssertTrue(SubjectSearch.rank("de la que", in: pages).isEmpty)
        XCTAssertEqual(SubjectSearch.citations("Sale en [2] y [1, 3], no en [9] ni [x2] [2]", count: 3), [2, 1, 3])
    }

    func testSampleKeepsEveryPage() {
        let s = StudyText.sample(["corta", String(repeating: "A", count: 5000), String(repeating: "B", count: 5000)], limit: 1000)
        XCTAssertLessThanOrEqual(s.count, 1004)
        XCTAssertTrue(s.contains("corta") && s.contains("AAAA") && s.contains("BBBB"))
    }

    func testHeadings() {
        XCTAssertEqual(Headings.title(PageText(typed: "", recognized: "12\n· \nTema 3: Ondas\nresto")), "Tema 3: Ondas")
        XCTAssertNil(Headings.title(PageText()))
        XCTAssertLessThanOrEqual(try XCTUnwrap(Headings.title(PageText(pdf: String(repeating: "larga ", count: 40)))).count, 60)
    }

    func testTableAndRegression() throws {
        let t = TableContent(text: "Tiempo (s); Espacio (m)\n0; 1\n1; 3,0\n2; 5\nx; 9")
        XCTAssertEqual(t.series, [.init(name: "Espacio (m)", points: [CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 3), CGPoint(x: 2, y: 5)])])
        let l = try XCTUnwrap(TableContent.regression(t.series[0].points))
        XCTAssertEqual(l.slope, 2, accuracy: 1e-9); XCTAssertEqual(l.intercept, 1, accuracy: 1e-9); XCTAssertEqual(l.r2, 1, accuracy: 1e-9)
        XCTAssertNil(TableContent.regression([CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 2)]))
        XCTAssertEqual(TableContent.unit("Espacio (m)"), "m")
        XCTAssertEqual(TableContent(text: "| a | b |\n|---|---|\n| 1 | 2 |").rows, [["a", "b"], ["1", "2"]])
        XCTAssertEqual(TableContent.number("1.234,5"), 1234.5)
        XCTAssertTrue(TableContent().rows.isEmpty && TableContent(text: "solo").series.isEmpty)
    }

    func testUnits() throws {
        func c(_ v: Double, _ a: String, _ b: String) throws -> Double {
            let k = try XCTUnwrap(UnitKind.all.first { k in k.units.contains { $0.symbol == a } && k.units.contains { $0.symbol == b } })
            return UnitKind.convert(v, k.units.first { $0.symbol == a }!, k.units.first { $0.symbol == b }!)
        }
        for (v, a, b, r) in [(100, "°C", "°F", 212), (-40, "°F", "°C", -40), (0, "K", "°C", -273.15), (36, "km/h", "m/s", 10), (1, "atm", "mmHg", 760), (180, "°", "rad", Double.pi), (1, "kWh", "J", 3.6e6)] as [(Double, String, String, Double)] {
            XCTAssertEqual(try c(v, a, b), r, accuracy: max(1e-9, abs(r) * 1e-6), "\(v) \(a)→\(b)")
        }
    }

    func testPeriodicTable() throws {
        let e = Element.all
        XCTAssertEqual(e.count, 118)
        XCTAssertEqual(Set(e.map(\.symbol)).count, 118)
        XCTAssertEqual(Set(e.map { "\($0.row)-\($0.column)" }).count, 118, "Dos elementos en la misma casilla")
        XCTAssertTrue(e.allSatisfy { $0.mass > 0 && (1...18).contains($0.column) })
        for (s, r, c) in [("Fe", 4, 8), ("Au", 6, 11), ("Cl", 3, 17), ("Hf", 6, 4), ("U", 10, 6), ("Og", 7, 18), ("La", 9, 3)] {
            let x = try XCTUnwrap(e.first { $0.symbol == s }); XCTAssertEqual([x.row, x.column], [r, c], s)
        }
        for (f, m) in [("H2O", 18.015), ("Ca(OH)2", 74.092), ("CuSO4·5H2O", 249.68), ("C₆H₁₂O₆", 180.156)] { XCTAssertEqual(try XCTUnwrap(Element.molarMass(f), f), m, accuracy: 0.02, f) }
        for f in ["", "Xx", "H2(", "()", "h2o", "2", "H0", "NaCl)"] { XCTAssertNil(Element.molarMass(f), f) }
    }
}
