import XCTest
#if canImport(CuartillaCore)
@testable import CuartillaCore
#else
@testable import Cuartilla
#endif

final class ModelTests: XCTestCase {
    func testDeleteAndRestorePageKeepsOrder() {
        var d = NotebookDocument(title: "A", pages: [PageInfo(), PageInfo(), PageInfo()])
        let order = d.pages.map(\.id)
        XCTAssertTrue(d.deletePage(order[1]))
        XCTAssertEqual(d.pages.map(\.id), [order[0], order[2]])
        d.restorePage(order[1])
        XCTAssertEqual(d.pages.map(\.id), order)
        XCTAssertTrue(d.deletedPages.isEmpty)
    }

    func testLastPageCannotBeDeleted() {
        var d = NotebookDocument(title: "A", pages: [PageInfo()])
        XCTAssertFalse(d.deletePage(d.pages[0].id))
        XCTAssertEqual(d.pages.count, 1)
    }

    func testMovePageBothDirections() {
        var d = NotebookDocument(title: "A", pages: (0..<4).map { _ in PageInfo() })
        let p = d.pages.map(\.id)
        d.movePage(p[0], to: p[2])
        XCTAssertEqual(d.pages.map(\.id), [p[1], p[2], p[0], p[3]])
        d.movePage(p[3], to: p[1])
        XCTAssertEqual(d.pages.map(\.id), [p[3], p[1], p[2], p[0]])
    }

    func testFolderTreeToleratesCycles() {
        let a = Folder(name: "A"), b = Folder(name: "B", parentID: a.id), c = Folder(name: "C", parentID: b.id)
        let all = [a, b, c]
        XCTAssertEqual(all.descendants(of: a.id), [a.id, b.id, c.id])
        XCTAssertEqual(all.path(to: c.id).map(\.name), ["A", "B", "C"])
        var x = a; x.parentID = c.id
        XCTAssertEqual([x, b, c].descendants(of: a.id).count, 3)
        XCTAssertEqual([x, b, c].path(to: c.id).count, 3)
    }

    func testHistory() {
        var h = History<Int>()
        let p = UUID()
        h.record(page: p, before: 0, after: 1)
        h.record(page: p, before: 1, after: 2)
        XCTAssertEqual(h.undo()?.state, 1)
        XCTAssertEqual(h.undo()?.state, 0)
        XCTAssertNil(h.undo())
        XCTAssertEqual(h.redo()?.state, 1)
        h.record(page: p, before: 1, after: 9)
        XCTAssertFalse(h.canRedo)
        XCTAssertEqual(h.undo()?.state, 1)
        h.forget(page: p)
        XCTAssertFalse(h.canUndo || h.canRedo)
    }

    func testHistoryLimit() {
        var h = History<Int>(); h.limit = 3
        for i in 0..<10 { h.record(page: UUID(), before: i, after: i + 1) }
        XCTAssertEqual(h.undoStack.count, 3)
        XCTAssertEqual(h.undo()?.state, 9)
    }

    func testSimilarityAboutPivot() {
        let pivot = CGPoint(x: 10, y: 20)
        let t = Similarity.about(pivot, scale: 2, rotation: .pi / 2)
        XCTAssertLessThan(t.apply(pivot).distance(to: pivot), 1e-4)
        XCTAssertLessThan(t.apply(CGPoint(x: 11, y: 20)).distance(to: CGPoint(x: 10, y: 22)), 1e-4)
    }

    func testRotatedElementHitTest() {
        let e = PageElement(center: CGPoint(x: 100, y: 100), size: CGSize(width: 100, height: 10), rotation: .pi / 2,
                            kind: .shape(ShapeContent(kind: .line)))
        XCTAssertTrue(e.contains(CGPoint(x: 100, y: 140)))
        XCTAssertFalse(e.contains(CGPoint(x: 140, y: 100)))
        XCTAssertEqual(e.bounds.height, 100, accuracy: 1e-3)
    }

    /// Mover, escalar y girar un grupo y después desagruparlo debe equivaler a transformar los hijos.
    func testGroupTransformMatchesChildren() {
        let natural = CGSize(width: 100, height: 50)
        let child = PageElement(center: CGPoint(x: 20, y: 10), size: CGSize(width: 10, height: 10), kind: .text(TextContent(text: "x", size: 10)))
        let g = GroupContent(naturalSize: natural, ink: Data(), children: [child])
        let group = PageElement(center: CGPoint(x: 250, y: 125), size: natural, kind: .group(g))
        let t = Similarity.about(CGPoint(x: 7, y: 9), scale: 1.5, rotation: 0.4)
        let viaGroup = child.applying(group.applying(t).groupTransform(g))
        let direct = child.applying(group.groupTransform(g)).applying(t)
        XCTAssertLessThan(viaGroup.center.distance(to: direct.center), 1e-3)
        XCTAssertEqual(viaGroup.size.width, direct.size.width, accuracy: 1e-3)
        XCTAssertEqual(viaGroup.rotation, direct.rotation, accuracy: 1e-5)
        guard case .text(let c) = viaGroup.kind else { return XCTFail() }
        XCTAssertEqual(c.size, 15, accuracy: 1e-4)
    }

    func testReorder() {
        func el() -> PageElement { PageElement(center: .zero, size: .zero, kind: .shape(ShapeContent(kind: .circle))) }
        var a = [el(), el(), el()]
        let ids = a.map(\.id)
        a.reorder([ids[0]], .front)
        XCTAssertEqual(a.map(\.id), [ids[1], ids[2], ids[0]])
        a.reorder([ids[2]], .aboveInk)
        XCTAssertTrue(a.first { $0.id == ids[2] }!.aboveInk)
    }

    func testEveryTemplateStaysInsideThePage() {
        for kind in PaperKind.allCases {
            for size in PaperSize.allCases.map(\.size) {
                for spacing: CGFloat in [1, 14, 24, 60] {
                    let l = TemplateLayout(PageTemplate(kind: kind, spacing: spacing), size: size)
                    let box = CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01)
                    for p in l.lines.flatMap({ [$0.from, $0.to] }) + l.dots + l.labels.map(\.origin) {
                        XCTAssertTrue(box.contains(p), "\(kind) \(p)")
                    }
                    XCTAssertLessThan(l.lines.count + l.dots.count, 20_000)
                    if kind != .blank && kind != .custom { XCTAssertFalse(l.lines.isEmpty && l.dots.isEmpty) }
                }
            }
        }
    }
}
