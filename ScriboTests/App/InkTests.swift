import AVFoundation
import PDFKit
import PencilKit
import XCTest
@testable import Scribo

/// Necesitan PencilKit y PDFKit: se ejecutan en el simulador o en el iPad.
@MainActor
final class InkTests: XCTestCase {
    private func stroke(_ a: CGPoint, _ b: CGPoint, _ kind: InkKind = .ballpoint, color: RGBA = .ink) -> PKStroke {
        let pts = (0...20).map { i -> PKStrokePoint in
            let p = a + (b - a) * (CGFloat(i) / 20)
            return PKStrokePoint(location: p, timeOffset: Double(i) * 0.01, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(kind.type, color: color.uiColor), path: PKStrokePath(controlPoints: pts, creationDate: Date()))
    }

    private func store() throws -> LibraryStore {
        try LibraryStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Library"))
    }

    // MARK: Escritura y persistencia

    func testEveryInkSurvivesSaving() throws {
        let s = try store()
        let doc = NotebookDocument(title: "Tinta", pages: [PageInfo()])
        try s.saveDocument(doc)
        let drawing = PKDrawing(strokes: InkKind.allCases.enumerated().map { i, k -> PKStroke in
            let y = CGFloat(30 + i * 40)
            return stroke(CGPoint(x: 20, y: y), CGPoint(x: 300, y: y), k)
        })
        try s.savePage(PageContent(drawing: drawing.dataRepresentation()), doc: doc.id, page: doc.pages[0].id)
        let back = try PKDrawing.decode(s.loadPage(doc.id, doc.pages[0].id).drawing)
        XCTAssertEqual(back.strokes.count, drawing.strokes.count)
        // PencilKit guarda la línea uniforme como .pen; lo que importa es que se vea igual.
        for (a, b) in zip(drawing.strokes, back.strokes) {
            let area = CGRect(x: 100, y: a.renderBounds.midY - 10, width: 20, height: 20)
            let was = darkness(PKDrawing(strokes: [a]).render(area, scale: 2))
            XCTAssertGreaterThan(was, 0)
            XCTAssertEqual(darkness(PKDrawing(strokes: [b]).render(area, scale: 2)), was, accuracy: 0.05, a.ink.inkType.rawValue)
        }
        XCTAssertEqual(back.bounds.width, drawing.bounds.width, accuracy: 0.5)
    }

    /// Afinar muchas veces nunca borra la tinta de la vista.
    func testThinningNeverHidesInk() {
        for k in InkKind.allCases {
            var line = stroke(CGPoint(x: 10, y: 20), CGPoint(x: 90, y: 20), k)
            let area = CGRect(x: 40, y: 10, width: 20, height: 20)
            let before = darkness(PKDrawing(strokes: [line]).render(area, scale: 2))
            for _ in 0..<8 { line = line.thickened(0.8) }
            let after = darkness(PKDrawing(strokes: [line]).render(area, scale: 2))
            XCTAssertGreaterThan(after, 0, "\(k.name) desaparece al afinarlo")
            XCTAssertLessThan(after, before, k.name)
        }
    }

    /// Suma de opacidad por columna, en puntos: equivale al grosor que se percibe.
    private func darkness(_ image: UIImage) -> CGFloat {
        guard let cg = image.cgImage else { return -1 }
        var px = [UInt8](repeating: 0, count: 40 * 40 * 4)
        let ctx = CGContext(data: &px, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 40, height: 40))
        var sum: CGFloat = 0
        for i in stride(from: 3, to: px.count, by: 4) { sum += CGFloat(px[i]) / 255 }
        return (sum / 40 / 2 * 100).rounded() / 100
    }

    /// Mismo formato que las grabaciones de clase. El fichero se guarda para probarlo con el servidor.
    func testRecordingFormat() async throws {
        let url = URL(fileURLWithPath: "/tmp/scribo-shots/voz.caf")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try? AVAudioSession.sharedInstance().setActive(true)
        let r = try AVAudioRecorder(url: url, settings: Recorder.format)
        let ready = r.prepareToRecord(), audio = AVAudioSession.sharedInstance()
        print("DIAG micrófono: disponible=\(audio.isInputAvailable) entradas=\(audio.currentRoute.inputs.count) permiso=\(AVAudioApplication.shared.recordPermission.rawValue) preparado=\(ready)")
        // Sin micrófono o sin permiso, que falle no dice nada del formato.
        if audio.isInputAvailable, AVAudioApplication.shared.recordPermission == .granted { XCTAssertTrue(ready, "El iPad no admite el formato de grabación") }
        r.stop()
        try? FileManager.default.removeItem(at: url)
        // Voz sintética: el simulador no tiene micrófono fiable.
        let speech = AVSpeechSynthesizer(), text = AVSpeechUtterance(string: "Hoy vamos a hablar de la fotosíntesis. El examen será el quince de enero.")
        text.voice = AVSpeechSynthesisVoice(language: "es-ES")
        let done = expectation(description: "voz")
        done.assertForOverFulfill = false
        var file: AVAudioFile?
        speech.write(text) { b in
            guard let b = b as? AVAudioPCMBuffer, b.frameLength > 0 else { done.fulfill(); return }
            if file == nil {
                var f = Recorder.format
                f[AVSampleRateKey] = b.format.sampleRate
                file = try? AVAudioFile(forWriting: url, settings: f, commonFormat: b.format.commonFormat, interleaved: b.format.isInterleaved)
            }
            try? file?.write(from: b)
        }
        await fulfillment(of: [done], timeout: 40)
        file = nil
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(size, 4000)
    }

    func testSessionAutosavesAndUndoes() throws {
        let library = LibraryModel.shared
        let id = try XCTUnwrap(library.create(title: "Prueba \(UUID().uuidString)", template: PageTemplate(), size: PaperSize.a4.size, cover: Cover(), flow: .continuous, folder: nil))
        defer { library.purge([id]) }
        let session = try XCTUnwrap(library.open(id))
        XCTAssertNil(library.open(id), "Un cuaderno abierto no se puede abrir dos veces")
        let page = session.document.pages[0].id
        session.update(page, to: PageState(drawing: PKDrawing(strokes: [stroke(.zero, CGPoint(x: 90, y: 90))])))
        session.flush()
        XCTAssertEqual(try PKDrawing.decode(library.store.loadPage(id, page).drawing).strokes.count, 1)
        session.undo()
        session.flush()
        XCTAssertEqual(try PKDrawing.decode(library.store.loadPage(id, page).drawing).strokes.count, 0)
        session.redo()
        library.close(session)
        XCTAssertEqual(try PKDrawing.decode(library.store.loadPage(id, page).drawing).strokes.count, 1)
    }

    // MARK: Selección

    func testLassoAndTransform() throws {
        let page = UUID()
        let s = PageState(drawing: PKDrawing(strokes: [stroke(CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 10)), stroke(CGPoint(x: 300, y: 300), CGPoint(x: 360, y: 300))]))
        let square = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 50), CGPoint(x: 0, y: 50)]
        let sel = SelectionEngine.pick(polygon: square, in: s, page: page)
        XCTAssertEqual(sel.strokes, [0])
        let moved = SelectionEngine.transform(sel, s, by: .translation(CGPoint(x: 0, y: 100)))
        XCTAssertEqual(try XCTUnwrap(moved.drawing.strokes[0].visiblePoints().first).y, 110, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(moved.drawing.strokes[1].visiblePoints().first).y, 300, accuracy: 1)
        XCTAssertEqual(SelectionEngine.pick(at: CGPoint(x: 330, y: 302), in: s, page: page, tolerance: 8).strokes, [1])
    }

    func testRecolorKeepsOpacityAndThickenScales() throws {
        let faint = stroke(.zero, CGPoint(x: 50, y: 0), .highlighter, color: RGBA(r: 1, g: 1, b: 0, a: 0.5))
        var alpha: CGFloat = 0, red: CGFloat = 0
        faint.recolored(RGBA(r: 0, g: 0, b: 1)).ink.color.getRed(&red, green: nil, blue: nil, alpha: &alpha)
        XCTAssertEqual(alpha, 0.5, accuracy: 0.02)
        XCTAssertEqual(red, 0, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(faint.thickened(2).path.first).size.width, 6, accuracy: 0.1)
    }

    func testGroupAndUngroupKeepsPositions() throws {
        let page = UUID()
        let text = PageElement(center: CGPoint(x: 100, y: 200), size: CGSize(width: 60, height: 30), kind: .text(TextContent(text: "hola")))
        let s = PageState(drawing: PKDrawing(strokes: [stroke(CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 80))]), elements: [text])
        let sel = Selection(page: page, strokes: [0], elements: [text.id])
        let g = try XCTUnwrap(SelectionEngine.pack(sel, s))
        let (out, next) = try SelectionEngine.unpack(g, into: SelectionEngine.removing(sel, from: s), page: page)
        XCTAssertEqual(out.drawing.strokes.count, 1)
        XCTAssertEqual(next.elements.count, 1)
        XCTAssertLessThan(out.elements[0].center.distance(to: text.center), 0.5)
        let a = try XCTUnwrap(out.drawing.strokes[0].visiblePoints().first), b = try XCTUnwrap(s.drawing.strokes[0].visiblePoints().first)
        XCTAssertLessThan(a.distance(to: b), 0.5)
    }

    // MARK: PDF

    private func samplePDF() throws -> URL {
        let url = try URL.temporary(named: "apuntes.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 500, height: 700)).writePDF(to: url) { c in
            for i in 1...2 {
                c.beginPage()
                NSAttributedString(string: "Termodinámica \(i)", attributes: [.font: UIFont.systemFont(ofSize: 30)]).draw(at: CGPoint(x: 40, y: 40))
            }
        }
        return url
    }

    func testImportAnnotateAndExportPDF() throws {
        let s = try store(), source = try samplePDF(), original = try Data(contentsOf: source)
        let (doc, index) = try PDFService.importPDF(source, folder: nil, store: s)
        XCTAssertEqual(doc.pages.count, 2)
        XCTAssertEqual(index.search("termodinamica 2", order: doc.pages.map(\.id)).map(\.page), [doc.pages[1].id])

        let red = RGBA(r: 1, g: 0, b: 0)
        let ink = PKDrawing(strokes: [stroke(CGPoint(x: 100, y: 400), CGPoint(x: 400, y: 400), .felt, color: red)])
        try s.savePage(PageContent(drawing: ink.dataRepresentation()), doc: doc.id, page: doc.pages[0].id)
        let loader = AssetLoader(doc: doc.id, store: s)
        let out = try XCTUnwrap(PDFDocument(url: PDFService.exportPDF(doc, pages: doc.pages, loader: loader)))
        XCTAssertEqual(out.pageCount, 2)
        // El texto original sigue siendo texto y la anotación se ve en un lector ajeno.
        XCTAssertTrue(out.page(at: 0)?.string?.contains("Termodinámica 1") == true)
        let image = try XCTUnwrap(out.page(at: 0)).thumbnail(of: CGSize(width: 500, height: 700), for: .mediaBox)
        XCTAssertTrue(hasRed(image, near: CGPoint(x: 250, y: 400)))
        // El original guardado es idéntico byte a byte.
        XCTAssertEqual(try Data(contentsOf: s.assetURL(doc.id, doc.originals[0].asset)), original)
    }

    private func hasRed(_ image: UIImage, near p: CGPoint) -> Bool {
        var px = [UInt8](repeating: 0, count: 40 * 40 * 4)
        let ctx = CGContext(data: &px, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: 40)
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        image.draw(at: CGPoint(x: 20 - p.x, y: 20 - p.y))
        UIGraphicsPopContext()
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = px[i], g = px[i + 1], b = px[i + 2]
            if r > 180, g < 110, b < 110 { return true }
        }
        return false
    }

    /// Un PDF que no es tal no debe dejar restos en la biblioteca.
    func testInvalidPDFLeavesNothingBehind() throws {
        let s = try store(), url = try URL.temporary(named: "falso.pdf")
        try Data("esto no es un pdf".utf8).write(to: url)
        XCTAssertThrowsError(try PDFService.importPDF(url, folder: nil, store: s))
        XCTAssertEqual(try s.loadDocuments().documents.count, 0)
    }

    // MARK: Renderizado y rendimiento

    func testAllTemplatesRender() throws {
        let loader = AssetLoader(doc: UUID(), store: try store())
        for k in PaperKind.allCases {
            let image = PageRenderer.image(PageInfo(template: PageTemplate(kind: k)), PageState(), loader, scale: 1)
            XCTAssertEqual(image.size, PaperSize.a4.size)
        }
    }

    func testSavingADensePageIsFast() throws {
        let strokes = (0..<1500).map { i -> PKStroke in
            let x = CGFloat(i % 50) * 11, y = CGFloat(i / 50) * 26
            return stroke(CGPoint(x: x, y: y), CGPoint(x: x + 9, y: y + 12))
        }
        let drawing = PKDrawing(strokes: strokes)
        let s = try store(), doc = UUID(), page = UUID()
        try FileManager.default.createDirectory(at: s.docURL(doc).appendingPathComponent("pages"), withIntermediateDirectories: true)
        measure { try? s.savePage(PageContent(drawing: drawing.dataRepresentation()), doc: doc, page: page) }
    }
}
