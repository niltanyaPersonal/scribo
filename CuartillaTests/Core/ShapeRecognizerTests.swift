import XCTest
#if canImport(CuartillaCore)
@testable import CuartillaCore
#else
@testable import Cuartilla
#endif

final class ShapeRecognizerTests: XCTestCase {
    /// Generador determinista para simular el pulso de la mano.
    private struct Noise {
        var s: UInt64
        mutating func next(_ amp: CGFloat) -> CGFloat {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return (CGFloat(s >> 33) / CGFloat(1 << 31) * 2 - 1) * amp
        }
    }

    private func walk(_ v: [CGPoint], jitter: CGFloat, seed: UInt64) -> [CGPoint] {
        var n = Noise(s: seed), out: [CGPoint] = []
        for i in 0..<(v.count - 1) {
            let steps = max(2, Int(v[i].distance(to: v[i + 1]) / 4))
            for k in 0..<steps {
                let p = v[i] + (v[i + 1] - v[i]) * (CGFloat(k) / CGFloat(steps))
                out.append(CGPoint(x: p.x + n.next(jitter), y: p.y + n.next(jitter)))
            }
        }
        return out
    }

    private func rotated(_ v: [CGPoint], _ a: CGFloat) -> [CGPoint] { v.map(Similarity.about(CGPoint(x: 150, y: 150), rotation: a).apply) }

    func testLineIsStraightenedAndLevelled() {
        let pts = walk([CGPoint(x: 10, y: 100), CGPoint(x: 210, y: 106)], jitter: 1.5, seed: 1)
        guard case .line(let a, let b)? = ShapeRecognizer.recognize(pts) else { return XCTFail() }
        XCTAssertEqual(a.y, b.y, accuracy: 0.001)
    }

    func testRectanglesAtManyAngles() {
        let r = [CGPoint(x: 80, y: 100), CGPoint(x: 220, y: 100), CGPoint(x: 220, y: 190), CGPoint(x: 80, y: 190), CGPoint(x: 80, y: 104)]
        for i in 0..<24 {
            let pts = walk(rotated(r, CGFloat(i) * .pi / 24), jitter: 1.5, seed: UInt64(i + 1))
            guard case .polygon(let v)? = ShapeRecognizer.recognize(pts) else { XCTFail("ángulo \(i)"); continue }
            XCTAssertEqual(v.count, 4, "ángulo \(i)")
        }
    }

    func testTrianglesAtManyAngles() {
        let t = [CGPoint(x: 150, y: 80), CGPoint(x: 230, y: 210), CGPoint(x: 80, y: 200), CGPoint(x: 147, y: 84)]
        for i in 0..<24 {
            let pts = walk(rotated(t, CGFloat(i) * .pi / 12), jitter: 1.5, seed: UInt64(i + 50))
            guard case .polygon(let v)? = ShapeRecognizer.recognize(pts) else { XCTFail("ángulo \(i)"); continue }
            XCTAssertEqual(v.count, 3, "ángulo \(i)")
        }
    }

    func testCirclesAndEllipses() {
        for (w, h) in [(120.0, 120.0), (200.0, 90.0), (60.0, 150.0)] {
            for i in 0..<12 {
                var n = Noise(s: UInt64(i + 7))
                let base = (0..<90).map { k -> CGPoint in
                    let a = Double(k) / 90 * 2 * .pi
                    return CGPoint(x: 150 + cos(a) * w / 2 + n.next(1.5), y: 150 + sin(a) * h / 2 + n.next(1.5))
                }
                guard case .ellipse(let c, let s, _)? = ShapeRecognizer.recognize(rotated(base, CGFloat(i) * .pi / 12)) else {
                    XCTFail("\(w)x\(h) ángulo \(i)"); continue
                }
                XCTAssertLessThan(c.distance(to: CGPoint(x: 150, y: 150)), 6)
                if w == h { XCTAssertEqual(s.width, s.height) }
            }
        }
    }

    func testHandwritingIsLeftAlone() {
        // Onda tipo «mmm», espiral y ángulo abierto: no son formas.
        let wave = (0..<80).map { CGPoint(x: CGFloat($0) * 2, y: 50 + 20 * sin(CGFloat($0) / 4)) }
        let spiral = (0..<160).map { i -> CGPoint in let a = CGFloat(i) / 12; return CGPoint(x: 100 + a * 6 * cos(a), y: 100 + a * 6 * sin(a)) }
        let corner = walk([CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 100), CGPoint(x: 100, y: 100)], jitter: 1, seed: 3)
        for (name, s) in [("onda", wave), ("espiral", spiral), ("ángulo", corner), ("punto", [CGPoint(x: 1, y: 1)]), ("vacío", [])] {
            XCTAssertNil(ShapeRecognizer.recognize(s), name)
        }
    }

    func testOutlineIsClosedAndDense() {
        let sq = RecognizedShape.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 90, y: 0), CGPoint(x: 90, y: 90), CGPoint(x: 0, y: 90)])
        let o = sq.outline()
        XCTAssertEqual(o.first, o.last)
        for i in 1..<o.count { XCTAssertLessThan(o[i].distance(to: o[i - 1]), 4) }
    }
}
