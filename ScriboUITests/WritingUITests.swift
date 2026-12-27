import XCTest

/// Usa la app como una persona: botones de verdad y trazos con el dedo.
final class WritingUITests: XCTestCase {
    private let app = XCUIApplication()

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let dir = URL(fileURLWithPath: "/tmp/scribo-shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
    }

    override func tearDown() { shot("ui-final"); super.tearDown() }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let b = app.buttons[label].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 30), "No aparece «\(label)»", file: file, line: line)
        b.tap()
    }

    func testWriteWithEveryToolAndSurviveAForcedQuit() throws {
        continueAfterFailure = false
        app.launch()
        tap("Ajustes")
        let toggle = app.switches["Dibujar también con el dedo"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 30))
        if toggle.value as? String == "0" { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap() }
        XCTAssertEqual(toggle.value as? String, "1")
        tap("Hecho")

        tap("Nuevo")
        tap("Cuaderno")
        let title = app.textFields["Título"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        title.tap()
        title.typeText("Prueba real")
        shot("ui-nuevo-cuaderno")
        tap("Crear")

        XCTAssertTrue(app.buttons["Bolígrafo"].firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Deshacer"].firstMatch.isEnabled)
        for (i, tool) in ["Bolígrafo", "Pluma estilográfica", "Rotulador fino", "Lápiz", "Subrayador"].enumerated() {
            // La primera ya está activa; volver a tocarla abriría sus ajustes.
            if i > 0 { tap(tool) }
            let y = 0.26 + CGFloat(i) * 0.06
            point(0.2, y).press(forDuration: 0.05, thenDragTo: point(0.5, y + 0.03))
            point(0.55, y + 0.03).press(forDuration: 0.05, thenDragTo: point(0.85, y))
        }
        XCTAssertTrue(app.buttons["Deshacer"].firstMatch.isEnabled, "Escribir no ha registrado ningún trazo")
        tap("Pluma estilográfica")
        // Mantener al final: la línea casi horizontal debe quedar recta y nivelada.
        point(0.2, 0.62).press(forDuration: 0.05, thenDragTo: point(0.8, 0.63), withVelocity: .slow, thenHoldForDuration: 1.2)
        sleep(1)
        shot("ui-escritura")

        tap("Pluma estilográfica")
        sleep(1)
        shot("ui-ajustes-herramienta")
        point(0.5, 0.9).tap()
        tap("Páginas")
        sleep(2)
        shot("ui-paginas")
        tap("Hecho")

        // Cierre forzado, sin volver a la biblioteca.
        sleep(2)
        app.terminate()
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Prueba real'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "El cuaderno no está tras el cierre forzado")
        shot("ui-biblioteca")
        card.tap()
        XCTAssertTrue(app.buttons["Bolígrafo"].firstMatch.waitForExistence(timeout: 30))
        sleep(2)
        shot("ui-tras-cierre")
    }
}
