import XCTest
#if canImport(ScriboCore)
@testable import ScriboCore
#else
@testable import Scribo
#endif

final class SmartTests: XCTestCase {
    private func v(_ s: String, x: Double = 0, deg: Bool = false) throws -> Double { try Expression(s).value(x: x, degrees: deg) }

    func testArithmeticAndPrecedence() throws {
        for (s, r) in [("2+3*4", 14), ("(2+3)*4", 20), ("-3^2", -9), ("2^3^2", 512), ("2^-1", 0.5), ("10/4", 2.5), ("3,5+1.5", 5), ("5!", 120),
                       ("7−2·3", 1), ("8÷2", 4), ("--4", 4), ("|3-5|", 2), ("|-2||-3|", 6), ("2|-3|", 6), ("√(16)+3²", 13), ("(-8)^(1/3)", -2)] as [(String, Double)] {
            XCTAssertEqual(try v(s), r, accuracy: 1e-9, s)
        }
    }

    func testClassroomNotation() throws {
        for (s, r) in [("2x", 6), ("3(x+1)", 12), ("(x+1)(x-1)", 8), ("x sin(0)", 0), ("y = x^2", 9), ("f(x)=x+1", 4), ("sen^2(x)+cos^2(x)", 1),
                       ("ln(e)", 1), ("log 1000", 3), ("2πx", 6 * Double.pi), ("xsinx", 3 * sin(3)), ("sen 2x", sin(6)), ("raiz(x+1)", 2)] as [(String, Double)] {
            XCTAssertEqual(try v(s, x: 3), r, accuracy: 1e-9, s)
        }
        XCTAssertEqual(try v("sen(30)", deg: true), 0.5, accuracy: 1e-12)
        XCTAssertEqual(try v("sen(180)", deg: true), 0)
        XCTAssertTrue(try v("tan(90)", deg: true).isNaN)
        XCTAssertTrue(try v("1/0").isNaN)
        XCTAssertTrue(try v("ln(-1)").isNaN)
    }

    func testBadInputIsExplainedNotAccepted() {
        for s in ["", "2+", "(3", "3)", "hola", "2 = 3", "|3", "$5", "sin", "1..2"] { XCTAssertThrowsError(try Expression(s), s) }
        XCTAssertThrowsError(try Expression(String(repeating: "(", count: 300) + "1"))
        XCTAssertThrowsError(try Expression(String(repeating: "-(", count: 150) + "1"))
    }

    func testNumberFormat() {
        for (n, s) in [(0.1 + 0.2, "0,3"), (2, "2"), (-1.5, "-1,5"), (100, "100"), (Double.nan, "No existe"), (-1e-13 * 0, "0")] { XCTAssertEqual(Expression.format(n), s) }
        XCTAssertTrue(Expression.format(1e20).contains("e+20"))
    }

    func testCurvesBreakAtAsymptotesButNotOnSteepLines() throws {
        XCTAssertEqual(Plot.curves(try Expression("1/x"), x: -5...5, y: -5...5).count, 2)
        XCTAssertEqual(Plot.curves(try Expression("tan(x)"), x: -4...4, y: -5...5).count, 4 - 1)
        XCTAssertEqual(Plot.curves(try Expression("5000x"), x: -5...5, y: -5...5).count, 1)
        XCTAssertEqual(Plot.curves(try Expression("sqrt(x)"), x: -5...5, y: -5...5).count, 1)
        XCTAssertGreaterThan(try XCTUnwrap(Plot.curves(try Expression("sqrt(x)"), x: -5...5, y: -5...5).first?.first).x, -0.1)
        XCTAssertEqual(Plot.ticks(-5...5), [-5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5])
        let r = Plot.fitY([try Expression("x^2")], x: -3...3)
        XCTAssertTrue(r.contains(9) && r.contains(0))
        XCTAssertLessThan(Plot.fitY([try Expression("1/x^2")], x: -5...5).upperBound, 200)
    }

    func testGraphRepairsRanges() {
        var g = GraphContent()
        g.xMin = 4; g.xMax = -4
        XCTAssertEqual(g.normalized().xMin, -4)
        g.xMin = 2; g.xMax = 2
        XCTAssertLessThan(g.normalized().xMin, g.normalized().xMax)
    }

    private func pieces(_ s: String, _ l: CodeLanguage) -> [String] {
        CodeHighlighter.spans(s, l).map { (s as NSString).substring(with: NSRange(location: $0.start, length: $0.length)) + ":\($0.kind)" }
    }

    func testHighlighting() {
        XCTAssertEqual(pieces("def f(x): # hola\n  return \"a\\\"b\" + 3.5", .python), ["def:keyword", "f:call", "# hola:comment", "return:keyword", "\"a\\\"b\":string", "3.5:number"])
        XCTAssertEqual(pieces("/* if */ int n = 0; // fin", .c), ["/* if */:comment", "int:keyword", "0:number", "// fin:comment"])
        XCTAssertEqual(pieces("SELECT a FROM t -- x", .sql), ["SELECT:keyword", "FROM:keyword", "-- x:comment"])
        XCTAssertEqual(pieces("s = '😀' + x1", .python), ["'😀':string"])
        XCTAssertEqual(pieces("\"sin cerrar\nif", .java), ["\"sin cerrar:string", "if:keyword"])
        XCTAssertEqual(CodeLanguage(named: " C++ "), .cpp)
        XCTAssertEqual(CodeLanguage(named: "klingon"), .pseudo)
        for l in CodeLanguage.allCases { _ = CodeHighlighter.spans("\\ \" ' ` /* <!-- \"\"\" \\", l) }
    }

    func testTimelineLines() {
        let o = OutlineContent(text: "1936: Empieza la guerra\n- 10:30: Examen: tema 1\n\nSin fecha")
        XCTAssertEqual(o.events, [.init(date: "1936", text: "Empieza la guerra"), .init(date: "10:30", text: "Examen: tema 1"), .init(date: "", text: "Sin fecha")])
    }

    func testMapTreeAndLayout() throws {
        let t = try XCTUnwrap(OutlineContent(text: "Célula\n  Núcleo\n    ADN\n  Membrana").tree)
        XCTAssertEqual(t, .init(text: "Célula", children: [.init(text: "Núcleo", children: [.init(text: "ADN")]), .init(text: "Membrana")]))
        XCTAssertEqual(OutlineContent(title: "Tema", text: "A\nB").tree, .init(text: "Tema", children: [.init(text: "A"), .init(text: "B")]))
        XCTAssertNil(OutlineContent().tree)
        for text in ["Célula\n  Núcleo\n    ADN\n  Membrana", "A\n b\n  c\n  d\n e", "Alto\n x"] {
            let l = MapLayout(try XCTUnwrap(OutlineContent(text: text).tree)) { s, _ in CGSize(width: 60, height: s == "Alto" ? 90 : 20) }
            for (i, a) in l.boxes.enumerated() {
                XCTAssertTrue(CGRect(origin: .zero, size: l.size).insetBy(dx: -0.01, dy: -0.01).contains(a.frame), text)
                for b in l.boxes[(i + 1)...] { XCTAssertFalse(a.frame.insetBy(dx: 0.1, dy: 0.1).intersects(b.frame), "\(a.text)/\(b.text)") }
            }
        }
    }

    func testDiagramAlignsBoxesAndConnectsLines() throws {
        func box(_ x: CGFloat, _ y: CGFloat) -> RecognizedShape { .polygon([CGPoint(x: x, y: y), CGPoint(x: x + 100, y: y), CGPoint(x: x + 100, y: y + 50), CGPoint(x: x, y: y + 50)]) }
        let r = DiagramTidy.tidy([box(100, 100), box(108, 250), .line(CGPoint(x: 155, y: 158), CGPoint(x: 150, y: 240)), box(400, 104)])
        XCTAssertEqual(r[0].center.x, r[1].center.x, accuracy: 0.01)
        XCTAssertEqual(r[0].center.y, r[3].center.y, accuracy: 0.01)
        guard case .line(let a, let b) = r[2] else { return XCTFail("La línea ha dejado de serlo") }
        XCTAssertEqual(a.x, b.x, accuracy: 0.01)
        XCTAssertEqual(b.y - a.y, 98, accuracy: 0.01)
        XCTAssertNil(DiagramTidy.shape([CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0)]), "Un trazo corto es letra, no diagrama")
        XCTAssertEqual(DiagramTidy.tidy([.line(.zero, CGPoint(x: 200, y: 0))]), [.line(.zero, CGPoint(x: 200, y: 0))])
    }

    func testSmartElementsSurviveStorage() throws {
        let kinds: [SmartContent.Kind] = [.graph(GraphContent()), .code(CodeContent(text: "print(1)")), .formula(FormulaContent(latex: "\\frac{1}{2}")),
                                          .timeline(OutlineContent(text: "1: a")), .map(OutlineContent(text: "a\n b")),
                                          .table(TableContent(text: "x;y\n1;2")), .link(LinkContent(page: UUID(), title: "Tema 1"))]
        let page = PageContent(elements: kinds.map { PageElement(center: .zero, size: CGSize(width: 10, height: 10), kind: .smart(SmartContent(kind: $0, natural: CGSize(width: 20, height: 20)))) })
        XCTAssertEqual(try LibraryStore.decodePage(LibraryStore.encodePage(page)), page)
        XCTAssertTrue(page.elements[1].plainText.contains("print"))
    }

    /// Un cuaderno guardado por la primera versión, sin el campo de grabaciones.
    func testOldNotebooksStillOpen() throws {
        let doc = NotebookDocument(title: "Viejo", pages: [PageInfo()])
        let json = try XCTUnwrap(String(data: LibraryStore.encodeJSON(doc), encoding: .utf8))
        XCTAssertFalse(json.contains("recordings"))
        XCTAssertEqual(try LibraryStore.decodeDocument(Data(json.utf8)), doc)
    }
}
