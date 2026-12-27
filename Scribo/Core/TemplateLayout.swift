import Foundation

/// Describe una plantilla como primitivas. La pantalla, las miniaturas y el PDF dibujan lo mismo.
struct TemplateLayout {
    struct Line { var from: CGPoint; var to: CGPoint; var width: CGFloat; var strength: Double }
    struct Label { var text: String; var origin: CGPoint; var size: CGFloat }

    var lines: [Line] = []
    var dots: [CGPoint] = []
    var labels: [Label] = []

    init(_ t: PageTemplate, size: CGSize) {
        let w = size.width, h = size.height
        // Una separación minúscula generaría decenas de miles de líneas.
        let gap = max(6, t.spacing)
        let m = max(0, min(t.margin, min(w, h) * 0.4))

        func horizontal(_ y: CGFloat, _ x0: CGFloat = 0, _ x1: CGFloat? = nil, width: CGFloat = 0.6, strength: Double = 1) -> Line {
            Line(from: CGPoint(x: x0, y: y), to: CGPoint(x: x1 ?? w, y: y), width: width, strength: strength)
        }
        func vertical(_ x: CGFloat, _ y0: CGFloat = 0, _ y1: CGFloat? = nil, width: CGFloat = 0.6, strength: Double = 1) -> Line {
            Line(from: CGPoint(x: x, y: y0), to: CGPoint(x: x, y: y1 ?? h), width: width, strength: strength)
        }
        func ladder(_ from: CGFloat, _ to: CGFloat, _ step: CGFloat) -> [CGFloat] {
            from <= to ? Array(stride(from: from, through: to, by: step)) : []
        }

        switch t.kind {
        case .blank, .custom:
            break
        case .lines:
            lines = ladder(m + gap, h - m / 2, gap).map { horizontal($0) }
            if m > 0 { lines.append(vertical(m, width: 0.8, strength: 0.8)) }
        case .grid:
            lines = ladder(gap, h, gap).map { horizontal($0, width: 0.5, strength: 0.8) }
                + ladder(gap, w, gap).map { vertical($0, width: 0.5, strength: 0.8) }
        case .dots:
            for y in ladder(gap, h - 1, gap) { for x in ladder(gap, w - 1, gap) { dots.append(CGPoint(x: x, y: y)) } }
        case .millimeter:
            let mm: CGFloat = 72 / 25.4
            func weight(_ i: Int) -> (CGFloat, Double) { i % 10 == 0 ? (0.8, 1) : i % 5 == 0 ? (0.5, 0.7) : (0.25, 0.5) }
            for i in 0...Int(h / mm) { let s = weight(i); lines.append(horizontal(CGFloat(i) * mm, width: s.0, strength: s.1)) }
            for i in 0...Int(w / mm) { let s = weight(i); lines.append(vertical(CGFloat(i) * mm, width: s.0, strength: s.1)) }
        case .cornell:
            let top = max(64, m), cue = w * 0.3, summary = h * 0.8
            lines = ladder(top + gap, summary - gap / 2, gap).map { horizontal($0, cue) }
            lines += [horizontal(top, width: 1.2), horizontal(summary, width: 1.2), vertical(cue, top, summary, width: 1.2)]
            labels = [Label(text: "Tema", origin: CGPoint(x: 16, y: 14), size: 10),
                      Label(text: "Ideas clave", origin: CGPoint(x: 16, y: top + 8), size: 10),
                      Label(text: "Resumen", origin: CGPoint(x: 16, y: summary + 8), size: 10)]
        case .weekly:
            let top = max(48, m), days = ["Lunes", "Martes", "Miércoles", "Jueves", "Viernes", "Sábado", "Domingo", "Notas"]
            let cellH = (h - top) / 4
            lines = [vertical(w / 2, top, width: 1)]
            for (i, day) in days.enumerated() {
                let x = i % 2 == 0 ? 0 : w / 2, y = top + CGFloat(i / 2) * cellH
                if i % 2 == 0 { lines.append(horizontal(y, width: 1)) }
                labels.append(Label(text: day, origin: CGPoint(x: x + 12, y: y + 8), size: 11))
                lines += ladder(y + 28 + gap, y + cellH - 8, gap).map { horizontal($0, x + 12, x + w / 2 - 12, width: 0.4, strength: 0.6) }
            }
            labels.append(Label(text: "Semana", origin: CGPoint(x: 12, y: 16), size: 13))
        case .staff:
            // `spacing` es la distancia entre pentagramas; las cinco líneas van a 7 pt.
            let step: CGFloat = 7, block = step * 4 + max(24, gap * 1.6)
            for y in ladder(max(24, m), h - step * 4 - 12, block) {
                for i in 0..<5 { lines.append(horizontal(y + CGFloat(i) * step, 28, w - 28, width: 0.7)) }
            }
        case .math:
            // Cuadrícula fina con columna de resultados y cabecera de enunciado.
            let column = w - max(110, m * 1.6), top = max(44, m)
            lines = ladder(top, h, gap / 2).map { horizontal($0, width: 0.35, strength: 0.55) }
                + ladder(0, w, gap / 2).map { vertical($0, top, width: 0.35, strength: 0.55) }
            lines += [horizontal(top, width: 1.2), vertical(column, top, width: 1.2)]
            labels = [Label(text: "Ejercicio", origin: CGPoint(x: 14, y: 14), size: 10),
                      Label(text: "Resultado", origin: CGPoint(x: column + 8, y: 14), size: 10)]
        }
    }
}
