import XCTest
#if canImport(ScriboCore)
@testable import ScriboCore
#else
@testable import Scribo
#endif

final class FoldersTests: XCTestCase {
    func testTreeKeepsFoldersAndCountsLeaves() {
        let t = TreeNode.build([("1", ["Grafos", "M10.pdf"]), ("2", ["Grafos", "M2.pdf"]), ("3", ["Grafos", "PEC", "PEC1.pdf"]), ("4", ["suelto.pdf"])])
        XCTAssertEqual(t.map(\.name), ["Grafos", "suelto.pdf"])
        XCTAssertEqual(t[0].children?.map(\.name), ["PEC", "M2.pdf", "M10.pdf"])
        XCTAssertEqual(Set(t[0].leaves), ["1", "2", "3"])
        XCTAssertNil(t[1].children)
    }

    func testFoldersAreReused() {
        let a = Folder(name: "Cálculo"), b = Folder(name: "PEC", parentID: a.id), other = Folder(name: "PEC")
        XCTAssertEqual([other, a, b].resolving(["calculo", "pec"]).target, b.id)
        XCTAssertTrue([a, b].resolving(["Cálculo", "PEC"]).missing.isEmpty)
        let r = [a, other].resolving(["Cálculo", "PEC", "Uno"])
        XCTAssertEqual(r.missing.map(\.name), ["PEC", "Uno"])
        XCTAssertEqual(r.missing.map(\.parentID), [a.id, r.missing[0].id])
        XCTAssertNil([a].resolving([]).target)
    }

    func testExamZonesCoverTheWholeSubject() {
        let n = (0..<200).map { 400 + $0 % 7 * 300 }, z = StudyText.stretches(n, parts: 6)
        XCTAssertEqual(z.count, 6)
        XCTAssertEqual(z.flatMap(Array.init), Array(0..<200))
        for r in z { for at in [0, 0.5, 1] {
            let w = StudyText.window(n, in: r, limit: 5500, at: at)
            XCTAssertTrue(r.contains(w.lowerBound) && w.upperBound <= r.upperBound)
            XCTAssertGreaterThanOrEqual(n[w].reduce(0, +), 5500)
            XCTAssertLessThan(n[w].reduce(0, +), 5500 + 2300)
        } }
        XCTAssertEqual(StudyText.stretches([10, 9000, 10], parts: 5).flatMap(Array.init), [0, 1, 2])
        XCTAssertTrue(StudyText.stretches([], parts: 3).isEmpty)
        XCTAssertEqual(StudyText.window([10, 10], in: 0..<2, limit: 100, at: 1), 0..<2)
    }

    func testChunksLoseNothing() {
        let n = [5, 5, 5, 40, 1, 1], c = StudyText.chunks(n, limit: 12)
        XCTAssertEqual(c, [0..<2, 2..<3, 3..<4, 4..<6])
        XCTAssertTrue(StudyText.chunks([], limit: 5).isEmpty)
    }

    func testPracticeIsToldFromTheory() {
        for t in ["PEC3_TanaMateuNil", "Pec3EnunciadoPruebaV1", "TanaMateuPRA2", "Examen25-01-2025", "PR1_Enun-ES", "TanaMateuNilPR2GP_Ejercicio1", "PAC 2", "Solución junio"] { XCTAssertTrue(StudyText.isPractice(t), t) }
        for t in ["PID_00284285", "Grafos y complejidadM1", "Modulo 2. El sistema operativo una maquina virtual (2)", "Introducción a la programación de Unix cast (1)", "Aspectos de la comprensión"] { XCTAssertFalse(StudyText.isPractice(t), t) }
        let a = UUID(), b = UUID(), title: (UUID) -> String? = { $0 == a ? "PID_1" : "PEC1" }
        var e = Exam(title: "x", docs: [a, b])
        XCTAssertEqual(e.theory(title: title), [a]); XCTAssertEqual(e.practice(title: title), [b])
        e.models = []
        XCTAssertEqual(e.theory(title: title), [a, b])
        e = Exam(title: "x", docs: [b])
        XCTAssertEqual(e.theory(title: title), [b])
    }

    func testExamFormat() {
        func p(_ t: String, _ v: Double) -> ExamPart { ExamPart(title: t, type: "", points: v, parts: 0, description: "", topics: "") }
        XCTAssertEqual(ExamPart.points([p("1", 25), p("2", 75)]), [2.5, 7.5])
        XCTAssertEqual(ExamPart.points([p("1", 3), p("2", 0)]), [5, 5])
        XCTAssertEqual(ExamPart.merge([[p("Pregunta 1", 1), p("Pregunta 2.", 1)], [p("2", 1), p("Formato y fecha de entrega", 1), p("3", 1)]]).map(\.title), ["Pregunta 1", "Pregunta 2.", "3"])
        let ids = (0..<4).map { _ in UUID() }, names = ["PID_1", "PEC3_NilTana", "Pec3Enunciado", "Examen25-01-2025"], title: (UUID) -> String? = { names[ids.firstIndex(of: $0)!] }
        var e = Exam(title: "x", docs: ids)
        XCTAssertEqual(e.formatDoc(title: title), ids[3])
        e.docs.removeLast()
        XCTAssertEqual(e.formatDoc(title: title), ids[2])
        e.format = ids[1]
        XCTAssertEqual(e.formatDoc(title: title), ids[1])
        e.free = true
        XCTAssertNil(e.formatDoc(title: title))
        XCTAssertNil(Exam(title: "x", docs: [ids[0]]).formatDoc(title: title))
    }

    func testOldExamsStillOpen() throws {
        let old = #"{"cards":[],"exams":[{"id":"9C61CE18-0000-4000-8000-000000000001","title":"x","docs":[],"minutes":60,"questions":[]}]}"#
        XCTAssertNil(try JSONDecoder().decode(StudyData.self, from: Data(old.utf8)).exams[0].models)
    }

    func testSummarySections() {
        let s = StudyText.sections("Antes\n# Uno\n- **a**: b\n  - c\n## Dos\n\ntexto")
        XCTAssertEqual(s.map(\.title), ["", "Uno", "Dos"])
        XCTAssertEqual(s.map(\.body), ["Antes", "• a: b\n  • c", "texto"])
    }
}
