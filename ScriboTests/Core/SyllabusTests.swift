import XCTest
#if canImport(ScriboCore)
@testable import ScriboCore
#else
@testable import Scribo
#endif

final class SyllabusTests: XCTestCase {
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
