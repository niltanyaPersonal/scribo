import SwiftUI

/// Edita una gráfica, código, fórmula, cronología o mapa, con vista previa del resultado real.
struct SmartEditor: View {
    @State var kind: SmartContent.Kind
    let isNew: Bool
    /// Imagen de los apuntes, para comparar cuando lo ha rellenado la IA.
    var source: UIImage?
    let done: (SmartContent) -> Void
    @Environment(\.dismiss) private var dismiss

    private var problem: String? {
        switch kind {
        case .graph(let g):
            if g.functions.isEmpty { return "Añade una función." }
            for f in g.functions { do { _ = try Expression(f.text) } catch { return "«\(f.text)»: \(error.localizedDescription)" } }
            return g.xMin < g.xMax && (g.fitsY || g.yMin < g.yMax) ? nil : "El mínimo debe ser menor que el máximo."
        case .code(let c): return blank(c.text) ? "Escribe el código." : nil
        case .formula(let f):
            if blank(f.latex) { return "Escribe la fórmula." }
            return SmartRenderer.isValid(latex: f.latex) ? nil : "Hay algo en la fórmula que no se puede dibujar. Revisa llaves y nombres."
        case .timeline(let o): return o.events.isEmpty ? "Escribe al menos un hecho." : nil
        case .table(let t): return t.rows.count < 2 ? "Escribe una fila de nombres y al menos una de datos." : nil
        case .link(let l): return blank(l.title) ? "Escribe el texto del enlace." : nil
        case .map(let o): return o.tree == nil ? "Escribe al menos una idea." : nil
        }
    }
    private func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Lo que se va a insertar: con los rangos ya corregidos.
    private var final: SmartContent.Kind { if case .graph(let g) = kind { return .graph(g.normalized()) } else { return kind } }

    var body: some View {
        NavigationStack {
            Form {
                if let source {
                    Section("Tus apuntes") { Image(uiImage: source).resizable().scaledToFit().frame(maxHeight: 150).frame(maxWidth: .infinity).background(.white) }
                }
                Section {
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary) } else {
                        Image(uiImage: SmartRenderer.image(SmartRenderer.make(final))).resizable().scaledToFit()
                            .frame(maxHeight: 280).frame(maxWidth: .infinity).padding(8).background(.white, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("Vista previa")
                    }
                } footer: { if source != nil { Text("Lo ha leído la IA: compáralo con tus apuntes antes de insertarlo.") } }
                fields
            }
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Insertar" : "Guardar") { done(SmartRenderer.make(final)); dismiss() }.disabled(problem != nil)
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private var name: String {
        switch kind {
        case .graph: return "Gráfica"
        case .code: return "Código"
        case .formula: return "Fórmula"
        case .timeline: return "Línea de tiempo"
        case .map: return "Mapa conceptual"
        case .table: return "Tabla de datos"
        case .link: return "Enlace"
        }
    }

    @ViewBuilder private var fields: some View {
        switch kind {
        case .graph(let g): graph(Binding(get: { g }, set: { kind = .graph($0) }))
        case .code(let c): code(Binding(get: { c }, set: { kind = .code($0) }))
        case .formula(let f): formula(Binding(get: { f }, set: { kind = .formula($0) }))
        case .table(let t): TableFields(table: Binding(get: { t }, set: { kind = .table($0) }))
        case .link(let l): Section("Texto") { TextField("Título", text: Binding(get: { l.title }, set: { v in var n = l; n.title = v; kind = .link(n) })) }
        case .timeline(let o):
            outline(Binding(get: { o }, set: { kind = .timeline($0) }), help: "Un hecho por línea, con la fecha delante:\n1931: Se proclama la República\n1936: Empieza la guerra")
        case .map(let o):
            outline(Binding(get: { o }, set: { kind = .map($0) }), help: "Una idea por línea. Dos espacios al principio la cuelgan de la anterior:\nCélula\n  Núcleo\n    ADN\n  Membrana")
        }
    }

    @ViewBuilder private func graph(_ g: Binding<GraphContent>) -> some View {
        Section {
            ForEach(g.wrappedValue.functions.indices, id: \.self) { i in
                HStack {
                    Circle().fill(Color(g.wrappedValue.functions[i].color.uiColor)).frame(width: 14, height: 14)
                    Text("y =").foregroundStyle(.secondary)
                    TextField("x^2 - 3x", text: Binding(get: { g.wrappedValue.functions.indices.contains(i) ? g.wrappedValue.functions[i].text : "" },
                                                       set: { if g.wrappedValue.functions.indices.contains(i) { g.wrappedValue.functions[i].text = $0 } })).plainTyping()
                }
            }
            .onDelete { g.wrappedValue.functions.remove(atOffsets: $0) }
            if g.wrappedValue.functions.count < GraphContent.palette.count {
                Button("Añadir función", systemImage: "plus") {
                    let used = g.wrappedValue.functions.map(\.color)
                    g.wrappedValue.functions.append(.init(text: "x", color: GraphContent.palette.first { !used.contains($0) } ?? .ink))
                }
            }
        } header: { Text("Funciones") } footer: { Text("Puedes escribir sen(x), cos(x), ln(x), √(x), |x|, 2x, x^3… Los ángulos van en radianes.") }
        Section("Vista") {
            range("x", g.xMin, g.xMax)
            Toggle("Ajustar la altura automáticamente", isOn: Binding(get: { g.wrappedValue.fitsY }, set: { on in
                // Al pasar a manual se parte de lo que se estaba viendo.
                var n = g.wrappedValue.normalized()
                n.fitsY = on
                g.wrappedValue = n
            }))
            if !g.wrappedValue.fitsY { range("y", g.yMin, g.yMax) }
        }
    }

    private func range(_ v: String, _ a: Binding<Double>, _ b: Binding<Double>) -> some View {
        HStack {
            Text("\(v) desde")
            TextField("mín.", value: a, format: .number).textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation)
            Text("hasta")
            TextField("máx.", value: b, format: .number).textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation)
        }
    }

    @ViewBuilder private func code(_ c: Binding<CodeContent>) -> some View {
        Section {
            Picker("Lenguaje", selection: c.language) { ForEach(CodeLanguage.allCases) { Text($0.name).tag($0) } }
            Toggle("Fondo oscuro", isOn: c.dark)
            Toggle("Números de línea", isOn: c.numbers)
        }
        Section("Código") { TextEditor(text: c.text).font(.system(.body, design: .monospaced)).plainTyping().frame(minHeight: 260) }
    }

    @ViewBuilder private func formula(_ f: Binding<FormulaContent>) -> some View {
        Section {
            TextEditor(text: f.latex).font(.system(.body, design: .monospaced)).plainTyping().frame(minHeight: 90)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(Self.snippets, id: \.0) { s in Button(s.0) { f.wrappedValue.latex += s.1 }.buttonStyle(.bordered) }
                }
            }
            ColorRow(color: f.color)
        } header: { Text("Fórmula en LaTeX") } footer: { Text("Rodea una fórmula manuscrita con el lazo y usa el asistente para rellenar esto automáticamente.") }
    }

    private static let snippets = [("a⁄b", "\\frac{a}{b}"), ("√", "\\sqrt{x}"), ("xⁿ", "^{n}"), ("xₙ", "_{n}"), ("∑", "\\sum_{i=1}^{n} "), ("∫", "\\int_{a}^{b} "), ("lím", "\\lim_{x \\to 0} "),
                                   ("π", "\\pi "), ("∞", "\\infty "), ("≤", "\\leq "), ("≠", "\\neq "), ("→", "\\to "), ("matriz", "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}")]

    @ViewBuilder private func outline(_ o: Binding<OutlineContent>, help: String) -> some View {
        Section {
            TextField("Título (opcional)", text: o.title)
            TextEditor(text: o.text).frame(minHeight: 220)
            ColorRow(color: o.color)
        } header: { Text("Contenido") } footer: { Text(help) }
    }
}

extension View {
    /// Sin mayúsculas ni comillas tipográficas: estropean fórmulas y código.
    func plainTyping() -> some View { autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.asciiCapable) }
}

private struct TableFields: View {
    @Binding var table: TableContent

    /// Al escribir se guarda siempre con «;» para no perder filas o columnas vacías.
    private func write(_ rows: [[String]]) { table.text = rows.map { $0.map { $0.replacingOccurrences(of: ";", with: ",") }.joined(separator: ";") }.joined(separator: "\n") }

    var body: some View {
        let rows = table.rows
        Section {
            TextField("Título (opcional)", text: $table.title)
            ScrollView(.horizontal) {
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(rows.indices, id: \.self) { r in
                        GridRow {
                            ForEach(rows[r].indices, id: \.self) { c in
                                TextField(r == 0 ? "Nombre (unidad)" : "", text: Binding(get: { rows.indices.contains(r) && rows[r].indices.contains(c) ? rows[r][c] : "" }, set: { v in
                                    var n = table.rows
                                    guard n.indices.contains(r), n[r].indices.contains(c) else { return }
                                    n[r][c] = v
                                    write(n)
                                }))
                                .textFieldStyle(.roundedBorder).frame(width: 130).fontWeight(r == 0 ? .semibold : .regular).keyboardType(r == 0 ? .default : .numbersAndPunctuation)
                            }
                        }
                    }
                }
            }
            HStack {
                Button("Fila", systemImage: "plus") { write(rows + [Array(repeating: "", count: max(2, rows.first?.count ?? 2))]) }.disabled(rows.count >= 60)
                Button("Columna", systemImage: "plus") { write(rows.map { $0 + [""] }) }.disabled((rows.first?.count ?? 0) >= 8)
                Spacer()
                Button("Quitar fila") { write(rows.dropLast()) }.disabled(rows.count < 3)
                Button("Quitar columna") { write(rows.map { $0.dropLast() }) }.disabled((rows.first?.count ?? 0) < 2)
            }
            .buttonStyle(.borderless).font(.footnote)
            Button("Pegar de una hoja de cálculo", systemImage: "doc.on.clipboard") { if let s = UIPasteboard.general.string { var t = table; t.text = s; if !t.rows.isEmpty { write(t.rows) } } }
        } header: { Text("Datos") } footer: { Text("Pon la unidad entre paréntesis: «Tiempo (s)». La primera columna es el eje horizontal.") }
        Section {
            Toggle("Dibujar la gráfica", isOn: $table.plot)
            Toggle("Recta que mejor se ajusta", isOn: $table.fit).disabled(!table.plot)
            ColorRow(color: $table.color)
        }
    }
}

// MARK: - Calculadora

struct CalculatorView: View {
    let insert: (String) -> Void
    let graph: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var history: [(String, String)] = []
    @AppStorage("calculator.degrees") private var degrees = true
    @State private var units = false
    private static let keys = [["sen(", "cos(", "tan(", "^", "√("], ["ln(", "log(", "π", "e", "!"], ["7", "8", "9", "÷", "("], ["4", "5", "6", "×", ")"], ["1", "2", "3", "-", "x"], ["0", ",", "⌫", "+", "="]]

    private var parsed: Result<Expression, Error> { Result { try Expression(text) } }
    private var result: String? {
        guard case .success(let e) = parsed, !e.usesX else { return nil }
        return Expression.format(e.value(degrees: degrees))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Picker("Modo", selection: $units) { Text("Calcular").tag(false); Text("Unidades").tag(true) }.pickerStyle(.segmented)
                if units { UnitConverter { insert($0); dismiss() } } else {
                Picker("Ángulos", selection: $degrees) { Text("Grados").tag(true); Text("Radianes").tag(false) }.pickerStyle(.segmented)
                ScrollView {
                    ForEach(history.indices.reversed(), id: \.self) { i in
                        HStack { Text(history[i].0).foregroundStyle(.secondary); Spacer(); Button(history[i].1) { text += history[i].1 }.monospacedDigit() }
                    }
                }
                .frame(maxHeight: 110)
                TextField("2(3 + 4)^2", text: $text).font(.title2.monospaced()).textFieldStyle(.roundedBorder).plainTyping().onSubmit(calculate)
                HStack {
                    if case .success(let e) = parsed, e.usesX { Text("Tiene x: puedes dibujar su gráfica").font(.footnote).foregroundStyle(.secondary) }
                    else if case .failure(let e) = parsed, !text.isEmpty { Text(e.localizedDescription).font(.footnote).foregroundStyle(.secondary) }
                    Spacer()
                    Text(result.map { "= " + $0 } ?? " ").font(.title.monospacedDigit().bold()).textSelection(.enabled).accessibilityIdentifier("resultado")
                }
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(Self.keys, id: \.self) { row in
                        GridRow { ForEach(row, id: \.self) { k in key(k) } }
                    }
                }
                Spacer(minLength: 0)
                }
            }
            .padding(20)
            .navigationTitle("Calculadora").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !units, case .success(let e) = parsed, e.usesX { Button("Gráfica", systemImage: "chart.xyaxis.line") { graph(text) } }
                    if !units { Button("Insertar en la página") { if let r = result { insert("\(text) = \(r)"); dismiss() } }.disabled(result == nil) }
                }
            }
        }
    }

    private func key(_ k: String) -> some View {
        Button {
            switch k {
            case "⌫": if !text.isEmpty { text.removeLast() }
            case "=": calculate()
            default: text += k
            }
        } label: { Text(k.hasSuffix("(") && k.count > 1 ? String(k.dropLast()) : k).font(.title3).frame(maxWidth: .infinity, minHeight: 44) }
            .buttonStyle(.bordered).tint(k == "=" ? .accentColor : .primary).accessibilityLabel(k == "⌫" ? "Borrar" : k)
    }

    private func calculate() {
        guard let r = result, r != "No existe" else { return }
        history.append((text, r))
        text = r
    }
}
