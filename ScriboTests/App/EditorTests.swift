import PencilKit
import SwiftUI
import XCTest
@testable import Scribo

/// Monta el editor real en una ventana del simulador y lo maneja como lo haría la interfaz.
@MainActor
final class EditorTests: XCTestCase {
    private var window: UIWindow!
    private var library: LibraryModel { .shared }

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
    }

    // MARK: Utilidades

    private func wait(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    /// Trazos escritos en disco, esperando a que llegue el autoguardado. Anota cuánto ha tardado.
    private func strokesOnDisk(_ id: UUID, _ page: UUID) async throws -> Int {
        let start = Date()
        while Date().timeIntervalSince(start) < 10 {
            let n = try PKDrawing.decode(library.store.loadPage(id, page).drawing).strokes.count
            if n > 0 {
                print("DIAG autoguardado visto a los \(Date().timeIntervalSince(start)) s de empezar a mirar")
                return n
            }
            await wait(0.05)
        }
        return 0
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
        let a = XCTAttachment(image: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func wave(_ y: CGFloat, _ kind: InkKind, x: ClosedRange<CGFloat> = 90...480) -> PKStroke {
        let style = kind.defaultStyle
        let pts = (0...80).map { i -> PKStrokePoint in
            let t = CGFloat(i) / 80, w = PKStroke.invisibleSize(kind.type) + style.width * (0.7 + 0.5 * abs(sin(t * 12)))
            return PKStrokePoint(location: CGPoint(x: x.lowerBound + (x.upperBound - x.lowerBound) * t, y: y + sin(t * 25) * 8), timeOffset: Double(i) * 0.01,
                                 size: CGSize(width: w, height: w), opacity: 1, force: 1, azimuth: 0.5, altitude: 1)
        }
        return PKStroke(ink: PKInk(kind.type, color: style.color.uiColor), path: PKStrokePath(controlPoints: pts, creationDate: Date()))
    }

    private func open(pages: Int = 3) async throws -> (EditorModel, EditorViewController, UUID) {
        let id = try XCTUnwrap(library.create(title: "Física · Ondas", template: PageTemplate(), size: PaperSize.a4.size, cover: Cover(style: 2), flow: .continuous, folder: nil))
        library.mutate(id) { d in d.insertPages((1..<pages).map { i in PageInfo(template: PageTemplate(kind: PaperKind.allCases[i % 9])) }, at: 1) }
        let session = try XCTUnwrap(library.open(id))
        let model = EditorModel(session: session)
        model.select(.ink(.ballpoint))
        show(NavigationStack { EditorView(model: model, session: session, close: {}) })
        await wait(1.5)
        let c = try XCTUnwrap(model.controller, "El editor no se ha montado")
        return (model, c, id)
    }

    private func finish(_ m: EditorModel, _ id: UUID) {
        window.rootViewController = nil
        library.close(m.session)
        library.purge([id])
    }

    // MARK: Pruebas

    func testWritingReachesDiskAndUndoes() async throws {
        let (m, c, id) = try await open()
        let page = m.session.document.pages[0].id
        let v = try XCTUnwrap(c.pageView(page), "La primera página no está visible")
        v.canvas.drawing = PKDrawing(strokes: InkKind.allCases.enumerated().map { i, k in wave(CGFloat(120 + i * 48), k) })
        let saved = try await strokesOnDisk(id, page)
        XCTAssertEqual(saved, 5, "El autoguardado no ha escrito la página")
        shot("editor-tinta")
        c.undo()
        await wait(0.3)
        XCTAssertEqual(v.canvas.drawing.strokes.count, 0)
        c.redo()
        await wait(0.3)
        XCTAssertEqual(v.canvas.drawing.strokes.count, 5)
        finish(m, id)
    }

    func testZoomKeepsCanvasSharpAndAligned() async throws {
        let (m, c, id) = try await open()
        let v = try XCTUnwrap(c.pageView(m.session.document.pages[0].id))
        v.canvas.drawing = PKDrawing(strokes: [wave(140, .fountain), wave(190, .ballpoint)])
        await wait(0.3)
        let scroll = try XCTUnwrap(c.view.subviews.compactMap { $0 as? UIScrollView }.first)
        let before = v.scale
        scroll.setZoomScale(3, animated: false)
        c.scrollViewDidEndZooming(scroll, with: nil, atScale: scroll.zoomScale)
        await wait(1)
        XCTAssertEqual(v.scale, before * 3, accuracy: 0.02)
        XCTAssertEqual(scroll.zoomScale, 1, accuracy: 0.001)
        XCTAssertEqual(v.canvas.zoomScale, v.scale, accuracy: 0.01, "PencilKit no rasteriza a la escala real")
        // El punto (0,0) del dibujo cae en la esquina de la página.
        XCTAssertEqual(v.canvas.frame.minX - v.canvas.contentOffset.x, 0, accuracy: 0.5)
        XCTAssertEqual(v.canvas.frame.minY - v.canvas.contentOffset.y, 0, accuracy: 0.5)
        XCTAssertLessThan(v.canvas.frame.width, v.bounds.width, "Con mucho zoom el lienzo debe cubrir solo lo visible")
        shot("editor-zoom")
        finish(m, id)
    }

    /// Mientras se arrastra, al lienzo le faltan trazos: eso no puede llegar a guardarse.
    func testDraggingASelectionNeverLosesInk() async throws {
        let (m, c, id) = try await open()
        let page = m.session.document.pages[0].id
        let v = try XCTUnwrap(c.pageView(page))
        v.canvas.drawing = PKDrawing(strokes: [wave(140, .ballpoint), wave(300, .ballpoint)])
        await wait(0.3)
        m.select(.lasso)
        c.setSelection(Selection(page: page, strokes: [0]))
        await wait(0.3)
        shot("editor-seleccion")
        c.overlayWillTransform(v.overlay)
        XCTAssertEqual(v.canvas.drawing.strokes.count, 1)
        await wait(1.5)
        XCTAssertEqual(m.session.state(page).drawing.strokes.count, 2)
        let saved = try await strokesOnDisk(id, page)
        XCTAssertEqual(saved, 2)
        c.overlay(v.overlay, transformed: .translation(CGPoint(x: 0, y: 60)))
        await wait(0.3)
        XCTAssertEqual(v.canvas.drawing.strokes.count, 2)
        XCTAssertEqual(try XCTUnwrap(v.canvas.drawing.strokes[0].visiblePoints().first).y, 200, accuracy: 3)
        c.undo()
        XCTAssertEqual(try XCTUnwrap(m.session.state(page).drawing.strokes[0].visiblePoints().first).y, 140, accuracy: 3)
        finish(m, id)
    }

    func testElementsAndMagnifier() async throws {
        let (m, c, id) = try await open()
        let page = m.session.document.pages[0].id
        let v = try XCTUnwrap(c.pageView(page))
        var s = m.session.state(page)
        s.drawing = PKDrawing(strokes: [wave(130, .fountain), wave(178, .highlighter)])
        s.elements = [
            ShapePath.element(ShapeContent(kind: .arrow, stroke: RGBA(hex: 0xC2362F)), from: CGPoint(x: 120, y: 420), to: CGPoint(x: 280, y: 340)),
            ShapePath.element(ShapeContent(kind: .ellipse, fill: RGBA(hex: 0x2E7D4F, a: 0.2)), from: CGPoint(x: 300, y: 330), to: CGPoint(x: 460, y: 440)),
            PageElement(center: CGPoint(x: 260, y: 270), size: CGSize(width: 340, height: 60), kind: .text(TextContent(text: "Interferencia constructiva: Δx = n·λ", size: 18, bold: true))),
        ]
        m.session.update(page, to: s)
        await wait(0.5)
        XCTAssertEqual(v.canvas.drawing.strokes.count, 2, "Un cambio externo no ha llegado al lienzo")
        shot("editor-elementos")
        m.magnifier = true
        await wait(1)
        shot("editor-ampliada")
        m.magnifier = false
        c.go(to: 2, animated: false)
        await wait(0.6)
        XCTAssertEqual(m.pageIndex, 2)
        shot("editor-plantilla")
        m.session.mutate { $0.flow = .paged }
        c.flowChanged()
        await wait(0.6)
        XCTAssertNotNil(c.pageView(m.session.document.pages[2].id))
        c.go(to: 1, animated: false)
        await wait(0.6)
        XCTAssertEqual(m.pageIndex, 1)
        shot("editor-paginado")
        finish(m, id)
    }

    func testHundredsOfPagesStayOutOfMemory() async throws {
        let (m, c, id) = try await open(pages: 400)
        c.go(to: 350, animated: false)
        await wait(0.8)
        XCTAssertEqual(m.pageIndex, 350)
        let alive = m.session.document.pages.filter { c.pageView($0.id) != nil }.count
        XCTAssertLessThanOrEqual(alive, 6)
        finish(m, id)
    }

    func testLibraryLooksRight() async throws {
        var ids: [UUID] = []
        for (i, t) in ["Cálculo II", "Història", "English notes", "Química"].enumerated() {
            ids.append(try XCTUnwrap(library.create(title: t, template: PageTemplate(), size: PaperSize.a4.size, cover: Cover(style: i + 1, color: CoverView.colors[i]), flow: .continuous, folder: nil)))
        }
        let folder = Folder(name: "Universidad")
        library.saveFolder(folder)
        library.updateLocal { $0.opened[ids[0].uuidString] = Date() }
        show(LibraryView { _ in })
        await wait(1.5)
        shot("biblioteca")
        window.overrideUserInterfaceStyle = .dark
        await wait(0.5)
        shot("biblioteca-oscuro")
        library.deleteFolder(folder.id)
        library.purge(ids)
    }
}
