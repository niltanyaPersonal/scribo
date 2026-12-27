import SwiftUI

// MARK: - Tapar zonas

/// Se tapan partes de una página con el lápiz o el dedo; cada una pasa a ser una tarjeta de repaso.
struct CoverSheet: View {
    @ObservedObject var session: DocumentSession
    let page: PageInfo
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var rects: [CGRect] = []
    @State private var drag: CGRect?
    @State private var looking = false
    @State private var note: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Text(note ?? "Arrastra sobre lo que quieras tapar. Toca una zona para quitarla.").font(.footnote).foregroundStyle(.secondary)
                if looking { ProgressView() } else { Button("Tapar todos los textos de la lámina", systemImage: "text.viewfinder") { Task { await coverLabels() } }.buttonStyle(.bordered) }
                GeometryReader { g in
                    let k = min(g.size.width / page.size.width, g.size.height / page.size.height)
                    ZStack(alignment: .topLeading) {
                        if let image { Image(uiImage: image).resizable() } else { Color.white }
                        ForEach(Array(rects.enumerated()), id: \.offset) { _, r in
                            RoundedRectangle(cornerRadius: 3).fill(Color.orange.opacity(0.88)).frame(width: r.width * k, height: r.height * k).offset(x: r.minX * k, y: r.minY * k)
                        }
                        if let d = drag { Rectangle().fill(Color.orange.opacity(0.45)).frame(width: d.width * k, height: d.height * k).offset(x: d.minX * k, y: d.minY * k) }
                    }
                    .frame(width: page.size.width * k, height: page.size.height * k)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.4)))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        drag = CGRect(from: v.startLocation * (1 / k), to: v.location * (1 / k)).intersection(CGRect(origin: .zero, size: page.size))
                    }.onEnded { v in
                        defer { drag = nil }
                        let r = CGRect(from: v.startLocation * (1 / k), to: v.location * (1 / k)).intersection(CGRect(origin: .zero, size: page.size))
                        if r.isNull || r.width < 8 || r.height < 6 {
                            let p = v.location * (1 / k)
                            if let i = rects.lastIndex(where: { $0.insetBy(dx: -4, dy: -4).contains(p) }) { rects.remove(at: i) }
                        } else if !rects.contains(r) { rects.append(r) }
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement().accessibilityLabel("Página para tapar")
                }
            }
            .padding()
            .navigationTitle(rects.isEmpty ? "Tapar para repasar" : "\(rects.count) zonas tapadas").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Quitar todo", systemImage: "trash") { rects = [] }.disabled(rects.isEmpty)
                    Button("Guardar") { StudyModel.shared.setMasks(rects, doc: session.document.id, page: page.id); dismiss() }
                }
            }
            .task {
                rects = StudyModel.shared.masks(doc: session.document.id, page: page.id)
                image = PageRenderer.image(page, session.state(page.id), session.loader, scale: 2)
            }
        }
        .interactiveDismissDisabled()
    }

    /// Para una lámina con etiquetas impresas: se tapan todas y luego se quitan las que sobren.
    private func coverLabels() async {
        looking = true
        let found = await WordFinder.labels(on: page, session.state(page.id), session.loader, languages: PreferencesStore.shared.value.languages)
        let new = found.filter { f in !rects.contains { $0.intersects(f) } }
        rects += new
        note = new.isEmpty ? "No he encontrado textos nuevos en esta página. Tápalos arrastrando." : nil
        looking = false
    }
}

// MARK: - Crear tarjetas

struct CardMaker: View {
    @ObservedObject var session: DocumentSession
    let page: UUID
    @ObservedObject private var study = StudyModel.shared
    @ObservedObject private var ai = Assistant.shared
    @Environment(\.dismiss) private var dismiss
    @State private var whole = false
    @State private var count = 8
    @State private var front = ""
    @State private var back = ""

    private var doc: UUID { session.document.id }

    var body: some View {
        NavigationStack {
            Form {
                if let drafts = study.drafts[doc] {
                    Section {
                        ForEach(drafts) { d in
                            Toggle(isOn: bind(d.id, \.keep, true)) {
                                VStack(alignment: .leading) {
                                    TextField("Pregunta", text: bind(d.id, \.front, ""), axis: .vertical).fontWeight(.medium)
                                    TextField("Respuesta", text: bind(d.id, \.back, ""), axis: .vertical).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: { Text("Revisa las tarjetas") } footer: { Text("Las ha preparado la IA con tus apuntes. Corrige o apaga las que no te sirvan.") }
                    Section {
                        Button("Guardar \(drafts.filter(\.keep).count) tarjetas") { study.acceptDrafts(doc: doc); dismiss() }.disabled(!drafts.contains(where: \.keep))
                        Button("Descartar todas", role: .destructive) { study.drafts[doc] = nil }
                    }
                } else {
                    Section {
                        if ai.isConfigured {
                            Picker("Usar", selection: $whole) { Text("Esta página").tag(false); Text("Todo el cuaderno").tag(true) }.pickerStyle(.segmented)
                            Stepper("Unas \(count) tarjetas", value: $count, in: 3...30)
                            if let w = study.working[doc] { HStack { ProgressView(); Text(w) } } else {
                                Button("Preparar con la IA", systemImage: "sparkles") { study.draftCards(doc: doc, pages: whole ? nil : [page], count: count) }
                            }
                            if let f = study.failures[doc] { Label(f, systemImage: "exclamationmark.triangle").font(.footnote) }
                        } else { Text("Activa la IA en Ajustes → IA en tu PC para que prepare tarjetas con tus apuntes.").font(.footnote).foregroundStyle(.secondary) }
                    } header: { Text("Con la IA") }
                    Section("A mano") {
                        TextField("Pregunta", text: $front, axis: .vertical)
                        TextField("Respuesta", text: $back, axis: .vertical)
                        Button("Añadir tarjeta", systemImage: "plus") {
                            study.update { $0.cards.append(StudyCard(doc: doc, page: page, content: .text(front: front, back: back))) }
                            front = ""
                            back = ""
                        }
                        .disabled(front.trimmingCharacters(in: .whitespaces).isEmpty || back.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    let mine = study.data.cards.filter { $0.doc == doc }
                    if !mine.isEmpty {
                        Section("Tarjetas de este cuaderno (\(mine.count))") {
                            ForEach(mine) { c in
                                switch c.content {
                                case .text(let f, let b): VStack(alignment: .leading) { Text(f); Text(b).font(.footnote).foregroundStyle(.secondary) }
                                case .mask: Label("Zona tapada, página \((session.document.pages.firstIndex { $0.id == c.page } ?? 0) + 1)", systemImage: "rectangle.dashed")
                                }
                            }
                            .onDelete { i in let ids = Set(i.map { mine[$0].id }); study.update { $0.cards.removeAll { ids.contains($0.id) } } }
                        }
                    }
                }
            }
            .navigationTitle("Tarjetas de repaso").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
        }
    }

    private func bind<T>(_ id: UUID, _ key: WritableKeyPath<StudyModel.Draft, T>, _ empty: T) -> Binding<T> {
        Binding(get: { study.drafts[doc]?.first { $0.id == id }?[keyPath: key] ?? empty },
                set: { v in if let i = study.drafts[doc]?.firstIndex(where: { $0.id == id }) { study.drafts[doc]?[i][keyPath: key] = v } })
    }
}

// MARK: - Índice y enlaces

struct IndexSheet: View {
    @ObservedObject var session: DocumentSession
    let go: (UUID) -> Void
    let insert: ([(page: UUID, title: String)]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var index: TextIndex?
    @State private var onlyMarked = false

    /// Una entrada por página con título; las que repiten el de la anterior son continuación.
    private var entries: [(page: UUID, number: Int, title: String)] {
        guard let index else { return [] }
        var last = ""
        return session.document.pages.enumerated().compactMap { i, p in
            if onlyMarked, !p.bookmarked { return nil }
            let t = Headings.title(index[p.id]) ?? (p.bookmarked ? "Página \(i + 1)" : nil)
            guard let t, TextIndex.fold(t) != last else { return nil }
            last = TextIndex.fold(t)
            return (p.id, i + 1, t)
        }
    }

    var body: some View {
        let list = entries
        NavigationStack {
            List {
                Toggle("Solo páginas con marcador", isOn: $onlyMarked)
                ForEach(list, id: \.page) { e in
                    Button { go(e.page) } label: { HStack { Text(e.title); Spacer(); Text("\(e.number)").foregroundStyle(.secondary).monospacedDigit() } }.foregroundStyle(.primary)
                }
            }
            .overlay {
                if index == nil { ProgressView() } else if list.isEmpty {
                    ContentUnavailableView("Todavía no hay títulos", systemImage: "list.bullet.indent", description: Text("El índice usa la primera línea de cada página."))
                }
            }
            .navigationTitle("Índice").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("Insertar como página") { insert(list.map { ($0.page, $0.title) }) }.disabled(list.isEmpty) }
            }
            .task {
                await session.recognizePending()
                session.flush()
                index = session.index()
            }
        }
    }
}

struct LinkPicker: View {
    let current: UUID
    let choose: (LinkContent) -> Void
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let d = library.documents[current] { Section("Este cuaderno") { row(d) } }
                Section("Otros cuadernos") {
                    ForEach(library.documents.values.filter { $0.trashedAt == nil && $0.id != current }.sorted { $0.modified > $1.modified }) { row($0) }
                }
            }
            .navigationTitle("Enlazar con…").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
        }
    }

    private func row(_ d: NotebookDocument) -> some View {
        NavigationLink(d.title) {
            LinkPages(document: d) { page, title in
                choose(LinkContent(doc: d.id == current ? nil : d.id, page: page, title: title))
                dismiss()
            }
        }
    }
}

private struct LinkPages: View {
    let document: NotebookDocument
    let choose: (UUID, String) -> Void
    @EnvironmentObject private var library: LibraryModel
    @State private var index = TextIndex()

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 16)], spacing: 16) {
                ForEach(Array(document.pages.enumerated()), id: \.element.id) { i, p in
                    let title = Headings.title(index[p.id])
                    Button { choose(p.id, title ?? "\(document.title), pág. \(i + 1)") } label: {
                        VStack {
                            PageThumbnail(page: p, doc: document.id, stamp: document.revision).aspectRatio(p.size.width / max(1, p.size.height), contentMode: .fit)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.3)))
                            Text(title ?? "Página \(i + 1)").font(.caption).lineLimit(2)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .navigationTitle(document.title)
        .task { index = library.store.loadIndex(document.id) }
    }
}

// MARK: - Reloj del simulacro

struct ExamClock: View {
    let exam: Exam
    let finish: () -> Void
    @State private var asking = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            let left = exam.remaining(t.date)
            Button { asking = true } label: {
                Label(left > 0 ? RecordingsView.time(left) : "Tiempo agotado", systemImage: "timer").monospacedDigit().foregroundStyle(left < 300 ? .red : .primary)
                    .padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain).accessibilityLabel("Terminar simulacro")
        }
        .confirmationDialog("¿Entregar el simulacro?", isPresented: $asking, titleVisibility: .visible) {
            Button("Entregar y corregir", action: finish)
        } message: { Text("El reloj se para y puedes ver la corrección en Exámenes.") }
    }
}

// MARK: - Tabla periódica

struct PeriodicTableView: View {
    /// Texto que se añade a la página.
    let insert: (String) -> Void
    let insertBlank: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Element.all[5]
    @State private var formula = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                GeometryReader { g in
                    let w = g.size.width / 18, h = min(w * 1.15, g.size.height / 9.4)
                    ZStack(alignment: .topLeading) {
                        ForEach(Element.all) { e in
                            Button { selected = e } label: {
                                VStack(spacing: 0) {
                                    Text("\(e.number)").font(.system(size: max(6, w * 0.2)))
                                    Text(e.symbol).font(.system(size: max(9, w * 0.4), weight: .semibold))
                                }
                                .frame(width: w - 2, height: h - 2)
                                .background(Color(e.color.uiColor), in: RoundedRectangle(cornerRadius: 4))
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary, lineWidth: e == selected ? 2 : 0))
                                .foregroundStyle(.black)
                            }
                            .buttonStyle(.plain).accessibilityLabel(e.name)
                            .offset(x: CGFloat(e.column - 1) * w, y: Self.y(e.row) * h)
                        }
                    }
                }
                HStack(alignment: .top) {
                    VStack(alignment: .leading) {
                        Text("\(selected.name) (\(selected.symbol))").font(.title2.bold())
                        Text("Número atómico \(selected.number) · \(selected.stable ? "Masa atómica \(Expression.format(selected.mass))" : "Isótopo más estable: \(Int(selected.mass))")")
                        Text(place + " · " + selected.family.rawValue).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        TextField("Fórmula: Ca(OH)2", text: $formula).textFieldStyle(.roundedBorder).plainTyping().frame(maxWidth: 230)
                        if let m = Element.molarMass(formula) {
                            Text("\(Expression.format((m * 1000).rounded() / 1000)) g/mol").font(.title3.monospacedDigit().bold()).accessibilityIdentifier("masa molar")
                            Button("Insertar en la página") { insert("M(\(formula)) = \(Expression.format((m * 1000).rounded() / 1000)) g/mol"); dismiss() }
                        } else if !formula.isEmpty { Text("No entiendo esa fórmula").font(.footnote).foregroundStyle(.secondary) } else { Text("Masa molar").font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
            .padding()
            .navigationTitle("Tabla periódica").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("Insertar tabla muda para rellenar") { insertBlank(Self.blank()); dismiss() } }
            }
        }
    }

    private var place: String { selected.row > 8 ? "Periodo \(selected.row - 3)" : "Grupo \(selected.column), periodo \(selected.row)" }
    /// Lantánidos y actínidos, un poco separados del resto.
    private static func y(_ row: Int) -> CGFloat { row > 8 ? CGFloat(row) - 1.6 : CGFloat(row - 1) }

    /// Solo casillas y números: para rellenarla con el lápiz.
    static func blank() -> UIImage {
        let w: CGFloat = 60, h: CGFloat = 62, size = CGSize(width: w * 18 + 2, height: h * 9.4 + 2), f = UIGraphicsImageRendererFormat()
        f.scale = 2
        f.opaque = true
        return UIGraphicsImageRenderer(size: size, format: f).image { c in
            UIColor.white.setFill()
            c.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 0.45, alpha: 1).setStroke()
            for e in Element.all {
                let r = CGRect(x: CGFloat(e.column - 1) * w + 1, y: y(e.row) * h + 1, width: w, height: h)
                UIBezierPath(rect: r).stroke()
                ("\(e.number)" as NSString).draw(at: CGPoint(x: r.minX + 4, y: r.minY + 2), withAttributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.darkGray])
            }
        }
    }
}

private extension Element {
    var color: RGBA {
        switch family {
        case .alkali: return RGBA(hex: 0xF4B6A6)
        case .alkaline: return RGBA(hex: 0xF6D5A3)
        case .transition: return RGBA(hex: 0xF3E6A8)
        case .post: return RGBA(hex: 0xC9D6DF)
        case .metalloid: return RGBA(hex: 0xBFE0D2)
        case .nonmetal: return RGBA(hex: 0xBBE3A9)
        case .halogen: return RGBA(hex: 0xA9DCE3)
        case .noble: return RGBA(hex: 0xCDBFEA)
        case .lanthanide: return RGBA(hex: 0xF0C4DC)
        case .actinide: return RGBA(hex: 0xE6B9C2)
        }
    }
}

// MARK: - Unidades

struct UnitConverter: View {
    let insert: (String) -> Void
    @State private var kind = 0
    @State private var from = 0
    @State private var to = 1
    @State private var text = "1"

    private var units: [UnitKind.Unit] { UnitKind.all[kind].units }
    private var result: String? {
        guard let v = TableContent.number(text), units.indices.contains(from), units.indices.contains(to) else { return nil }
        return Expression.format(UnitKind.convert(v, units[from], units[to]))
    }

    var body: some View {
        Form {
            Picker("Magnitud", selection: Binding(get: { kind }, set: { kind = $0; from = 0; to = 1 })) { ForEach(UnitKind.all.indices, id: \.self) { Text(UnitKind.all[$0].name).tag($0) } }
            HStack {
                TextField("Valor", text: $text).keyboardType(.numbersAndPunctuation).textFieldStyle(.roundedBorder)
                Picker("De", selection: $from) { ForEach(units.indices, id: \.self) { Text(units[$0].symbol).tag($0) } }.labelsHidden()
            }
            HStack {
                Text(result.map { "= " + $0 } ?? "Escribe un número").font(.title2.monospacedDigit().bold()).textSelection(.enabled)
                Spacer()
                Picker("A", selection: $to) { ForEach(units.indices, id: \.self) { Text(units[$0].symbol).tag($0) } }.labelsHidden()
            }
            Button("Intercambiar", systemImage: "arrow.up.arrow.down") { swap(&from, &to) }
            Button("Insertar en la página") { if let result { insert("\(text) \(units[from].symbol) = \(result) \(units[to].symbol)") } }.disabled(result == nil)
        }
    }
}
