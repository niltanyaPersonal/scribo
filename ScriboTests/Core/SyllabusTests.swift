import XCTest
#if canImport(ScriboCore)
@testable import ScriboCore
#else
@testable import Scribo
#endif

final class SyllabusTests: XCTestCase {
    private let doc = UUID()
    private func topics(_ names: [String]) -> [Syllabus.Entry] { names.map { Syllabus.Entry(doc: doc, topic: Topic(name: $0, content: "", page: UUID())) } }

    func testExercisesSpreadAndSuccessiveExamsCoverEverything() {
        let all = topics((0..<40).map { "Asunto \($0)" })
        var seen: Set<String> = []
        for _ in 0..<4 {
            let p = Syllabus.plan(all, exercises: (0..<5).map { _ in ("", 2) }, seen: seen)
            XCTAssertEqual(p.map(\.count), [2, 2, 2, 2, 2])
            let keys = p.joined().map(\.key)
            XCTAssertEqual(Set(keys).count, 10)
            XCTAssertTrue(seen.isDisjoint(with: keys), "Repite temas cuando aún quedan nuevos")
            seen.formUnion(keys)
        }
        XCTAssertEqual(seen.count, 40, "Cuatro exámenes de 10 temas tienen que cubrir los 40")
        XCTAssertEqual(Syllabus.plan(all, exercises: [("", 3)], seen: seen)[0].count, 3)
    }

    func testEachExerciseGetsTheZoneThatFits() {
        let all = topics(["Combinatoria básica", "Permutaciones", "Coloración de grafos", "Número cromático", "Reducción polinómica", "Clase NP completa"])
        let p = Syllabus.plan(all, exercises: [("demostrar una reducción polinómica en NP", 2), ("calcular permutaciones", 2), ("coloración de un mapa", 2)], seen: [])
        XCTAssertEqual(p.map { $0.map(\.topic.name) }, [["Reducción polinómica", "Clase NP completa"], ["Combinatoria básica", "Permutaciones"], ["Coloración de grafos", "Número cromático"]])
    }

    func testFewTopics() {
        XCTAssertEqual(Syllabus.plan([], exercises: [("", 2)], seen: []), [[]])
        let p = Syllabus.plan(topics(["Uno"]), exercises: [("", 2), ("", 4), ("x", 1)], seen: [])
        XCTAssertEqual(p.map(\.count), [1, 1, 1])
    }

    func testPiecesLoseNothing() {
        let s = (0..<900).map { "palabra\($0)" }.joined(separator: " ") + "\n" + String(repeating: "x", count: 2500)
        let p = StudyText.pieces(s, limit: 1000)
        XCTAssertEqual(p.joined(), s)
        XCTAssertTrue(p.allSatisfy { $0.count <= 1000 && !$0.isEmpty })
        XCTAssertEqual(StudyText.pieces("", limit: 10), [])
    }

    func testOutlineSurvivesAndDamageOnlyMeansReadingAgain() throws {
        let store = try LibraryStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)), d = NotebookDocument(title: "x")
        try store.saveDocument(d)
        XCTAssertEqual(store.loadOutline(d.id), Outline())
        let o = Outline(parts: ["a": [Topic(name: "n", content: "c", page: UUID())], "b": []])
        try store.saveOutline(o, doc: d.id)
        XCTAssertEqual(store.loadOutline(d.id), o)
        XCTAssertEqual(try store.loadDocuments().documents.count, 1)
    }
}
