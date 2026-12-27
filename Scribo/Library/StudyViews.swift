import SwiftUI

enum StudyTool: String, Identifiable, CaseIterable {
    case review, exams, summaries, ask, calendar
    var id: String { rawValue }
    var name: String {
        switch self {
        case .review: return "Repasar"
        case .exams: return "Exámenes"
        case .summaries: return "Resúmenes"
        case .ask: return "Preguntar"
        case .calendar: return "Calendario"
        }
    }
    var symbol: String {
        switch self {
        case .review: return "rectangle.on.rectangle.angled"
        case .exams: return "checklist"
        case .summaries: return "doc.text"
        case .ask: return "text.magnifyingglass"
        case .calendar: return "calendar"
        }
    }

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .review: ReviewHome()
        case .exams: ExamsView()
        case .summaries: SummariesView()
        case .ask: AskView()
        case .calendar: AgendaView()
        }
    }
}

// MARK: - Repaso

struct ReviewHome: View {
    @ObservedObject private var study = StudyModel.shared
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var session: Batch?
    private struct Batch: Identifiable { let id = UUID(); var cards: [StudyCard] }

    var body: some View {
        let live = study.liveCards, now = Date(), due = live.filter { $0.due <= now }
        NavigationStack {
            List {
                if !live.isEmpty {
                    Section {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(due.isEmpty ? "Todo repasado" : due.count == 1 ? "1 tarjeta para hoy" : "\(due.count) tarjetas para hoy").font(.title2.bold())
                                if due.isEmpty, let next = live.map(\.due).min() { Text("La siguiente, \(next.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button("Empezar") { session = Batch(cards: study.due()) }.buttonStyle(.borderedProminent).disabled(due.isEmpty)
                        }
                        .padding(.vertical, 6)
                    }
                    Section("Por cuaderno") {
                        ForEach(Dictionary(grouping: live, by: \.doc).sorted { (library.documents[$0.key]?.title ?? "") < (library.documents[$1.key]?.title ?? "") }, id: \.key) { doc, cards in
                            let n = cards.filter { $0.due <= now }.count
                            Button { session = Batch(cards: (n > 0 ? cards.filter { $0.due <= now } : cards).sorted { $0.due < $1.due }) } label: {
                                LabeledContent(library.documents[doc]?.title ?? "Cuaderno") { Text(n > 0 ? "\(n) de \(cards.count)" : "\(cards.count), al día") }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .overlay {
                if live.isEmpty {
                    ContentUnavailableView("Aún no hay tarjetas", systemImage: "rectangle.on.rectangle.angled",
                                           description: Text("En un cuaderno, abre ⋯ y elige «Tapar para repasar» o «Tarjetas de repaso». Scribo te las preguntará justo antes de que las olvides."))
                }
            }
            .navigationTitle("Repasar")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
            .fullScreenCover(item: $session) { ReviewView(queue: $0.cards) }
        }
    }
}

struct ReviewView: View {
    @State var queue: [StudyCard]
    @ObservedObject private var study = StudyModel.shared
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var shown = false
    @State private var done = 0
    @State private var picture: UIImage?
    private static let labels: [(StudyCard.Grade, String, Color)] = [(.again, "No la sabía", .red), (.hard, "Difícil", .orange), (.good, "Bien", .green), (.easy, "Fácil", .blue)]

    var body: some View {
        NavigationStack {
            Group {
                if let c = queue.first {
                    VStack(spacing: 16) {
                        Text(source(c)).font(.footnote).foregroundStyle(.secondary)
                        content(c).frame(maxWidth: .infinity, maxHeight: .infinity)
                        if shown { grades(c) } else {
                            Button { shown = true } label: { Text("Mostrar respuesta").frame(maxWidth: 420, minHeight: 40) }.buttonStyle(.borderedProminent).keyboardShortcut(.space, modifiers: [])
                        }
                    }
                    .padding(20)
                    .task(id: c.id) { await load(c) }
                } else {
                    ContentUnavailableView("Repaso terminado", systemImage: "checkmark.circle", description: Text(done == 1 ? "Has repasado 1 tarjeta." : "Has repasado \(done) tarjetas."))
                }
            }
            .navigationTitle(queue.isEmpty ? "" : "Quedan \(queue.count)").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
            }
        }
    }

    private func source(_ c: StudyCard) -> String {
        guard let d = library.documents[c.doc] else { return "" }
        return d.title + (d.pages.firstIndex { $0.id == c.page }.map { ", página \($0 + 1)" } ?? "")
    }

    @ViewBuilder private func content(_ c: StudyCard) -> some View {
        switch c.content {
        case .text(let front, let back):
            ScrollView {
                VStack(spacing: 24) {
                    Text(front).font(.title2.weight(.semibold))
                    if shown { Divider().frame(maxWidth: 300); Text(back).font(.title3).textSelection(.enabled) }
                }
                .multilineTextAlignment(.center).frame(maxWidth: 700).frame(maxWidth: .infinity).padding(.vertical, 40)
            }
        case .mask(let r, let others):
            if let size = library.documents[c.doc]?.pages.first(where: { $0.id == c.page })?.size {
                GeometryReader { g in
                    let k = min(g.size.width / size.width, g.size.height / size.height)
                    ZStack(alignment: .topLeading) {
                        if let picture { Image(uiImage: picture).resizable() } else { Color.white }
                        ForEach(Array(others.enumerated()), id: \.offset) { _, o in cover(o, k).foregroundStyle(Color(white: 0.55)) }
                        if shown { RoundedRectangle(cornerRadius: 3).stroke(.orange, lineWidth: 3).frame(width: r.width * k + 6, height: r.height * k + 6).offset(x: r.minX * k - 3, y: r.minY * k - 3) }
                        else { cover(r, k).foregroundStyle(.orange) }
                    }
                    .frame(width: size.width * k, height: size.height * k).clipShape(RoundedRectangle(cornerRadius: 4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func cover(_ r: CGRect, _ k: CGFloat) -> some View { RoundedRectangle(cornerRadius: 3).frame(width: r.width * k, height: r.height * k).offset(x: r.minX * k, y: r.minY * k) }

    private func load(_ c: StudyCard) async {
        picture = nil
        guard case .mask = c.content, let p = library.documents[c.doc]?.pages.first(where: { $0.id == c.page }) else { return }
        library.flushAll()
        let loader = AssetLoader(doc: c.doc, store: library.store)
        let image = await Task.detached(priority: .userInitiated) { (try? PDFService.load(p, loader)).map { PageRenderer.image(p, $0, loader, scale: 2.5) } }.value
        if !Task.isCancelled { picture = image }
    }

    private func grades(_ c: StudyCard) -> some View {
        HStack(spacing: 10) {
            ForEach(Self.labels, id: \.1) { g, name, color in
                let next = c.graded(g, exam: study.data.nextExam(for: c.doc))
                Button { answer(c, g) } label: {
                    VStack(spacing: 2) { Text(name).fontWeight(.semibold); Text(g == .again ? "10 min" : next.interval == 1 ? "1 día" : "\(Int(next.interval)) días").font(.caption) }.frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered).tint(color)
            }
        }
        .frame(maxWidth: 640)
    }

    private func answer(_ c: StudyCard, _ g: StudyCard.Grade) {
        study.grade(c, g)
        queue.removeFirst()
        // La que no se sabía vuelve al final de esta misma ronda.
        if g == .again, let n = study.data.cards.first(where: { $0.id == c.id }) { queue.append(n) } else { done += 1 }
        shown = false
    }
}

// MARK: - Elegir cuadernos

struct NotebookPicker: View {
    @Binding var chosen: Set<UUID>
    @EnvironmentObject private var library: LibraryModel

    var body: some View {
        let docs = library.documents.values.filter { $0.trashedAt == nil }
        let tree = TreeNode.build(docs.map { d in (d.id.uuidString, (d.folderID.map { library.folders.path(to: $0).map(\.name) } ?? []) + [d.title]) })
        TreePicker(nodes: tree, chosen: Binding(get: { Set(chosen.map(\.uuidString)) }, set: { chosen = Set($0.compactMap(UUID.init(uuidString:))) }))
    }
}

/// Árbol con casillas: marcar una carpeta marca todo lo que contiene.
struct TreePicker: View {
    let nodes: [TreeNode]
    @Binding var chosen: Set<String>
    /// Texto secundario de una hoja.
    var detail: (String) -> String? = { _ in nil }

    var body: some View { ForEach(nodes) { TreeRow(node: $0, chosen: $chosen, detail: detail) } }
}

private struct TreeRow: View {
    let node: TreeNode
    @Binding var chosen: Set<String>
    let detail: (String) -> String?

    var body: some View {
        if let c = node.children {
            DisclosureGroup { ForEach(c) { TreeRow(node: $0, chosen: $chosen, detail: detail) } } label: { row }
        } else { row }
    }

    private var row: some View {
        let n = node.leaves.reduce(0) { $0 + (chosen.contains($1) ? 1 : 0) }, all = n == node.leaves.count
        return Button { if all { chosen.subtract(node.leaves) } else { chosen.formUnion(node.leaves) } } label: {
            HStack {
                Image(systemName: all ? "checkmark.circle.fill" : n > 0 ? "minus.circle.fill" : "circle").foregroundStyle(n > 0 ? Color.accentColor : .secondary).font(.title3)
                if node.children != nil { Image(systemName: "folder").foregroundStyle(.secondary) }
                Text(node.name).foregroundStyle(Color.primary)
                Spacer()
                if node.children != nil { Text(n > 0 ? "\(n) de \(node.leaves.count)" : "\(node.leaves.count)").font(.footnote).foregroundStyle(.secondary) }
                else if let d = detail(node.id) { Text(d).font(.footnote).foregroundStyle(.secondary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(all ? .isSelected : [])
    }
}

// MARK: - Exámenes

struct ExamsView: View {
    @ObservedObject private var study = StudyModel.shared
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Exam?
    @State private var deleting: Exam?

    var body: some View {
        NavigationStack {
            List(study.data.exams.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }) { e in
                NavigationLink { ExamDetail(id: e.id) { dismiss() } } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(e.title).font(.headline)
                            Text(status(e)).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let d = e.date { Text(Agenda.countdown(d)).font(.subheadline.weight(.semibold)).foregroundStyle(Agenda.days(from: Date(), to: d) < 7 ? .red : .primary) }
                    }
                }
                .swipeActions { Button("Eliminar") { deleting = e }.tint(.red) }
            }
            .overlay {
                if study.data.exams.isEmpty {
                    ContentUnavailableView {
                        Label("Sin exámenes", systemImage: "checklist")
                    } description: { Text("Añade uno con su fecha y sus temas. Scribo ajusta los repasos para antes y puede prepararte un simulacro.") } actions: { Button("Añadir examen") { editing = Exam(title: "", docs: []) }.buttonStyle(.borderedProminent) }
                }
            }
            .navigationTitle("Exámenes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("Añadir examen", systemImage: "plus") { editing = Exam(title: "", docs: []) } }
            }
            .sheet(item: $editing) { ExamForm(exam: $0) }
            .confirmationDialog("¿Eliminar este examen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { e in
                Button("Eliminar", role: .destructive) { study.update { $0.exams.removeAll { $0.id == e.id } } }
            } message: { _ in Text("Se borran sus preguntas y notas. El cuaderno del simulacro se conserva.") }
        }
    }

    private func left(_ e: Exam) -> String { let m = Int((e.remaining() / 60).rounded(.up)); return m > 0 ? "Quedan \(m) min" : "Tiempo agotado" }

    private func status(_ e: Exam) -> String {
        if let w = study.working[e.id] { return w }
        if let g = e.grade { return "Último simulacro: \(Expression.format((g * 10).rounded() / 10))" }
        if e.isRunning { return e.paused == nil ? "Examen en marcha" : "A medias. " + left(e) }
        return e.questions.isEmpty ? "Sin simulacro" : e.finished != nil ? "Simulacro por corregir" : "Simulacro preparado"
    }
}

struct ExamForm: View {
    @State var exam: Exam
    @ObservedObject private var study = StudyModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var dated = true
    @State private var date = Calendar.current.date(byAdding: .day, value: 14, to: Date())!
    @State private var chosen: Set<UUID> = []
    @State private var marked: [UUID: Bool] = [:]
    @EnvironmentObject private var library: LibraryModel

    private func isModel(_ d: NotebookDocument) -> Bool { marked[d.id] ?? StudyText.isPractice(d.title) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Asignatura o nombre", text: $exam.title)
                    Toggle("Tiene fecha", isOn: $dated)
                    if dated { DatePicker("Día y hora", selection: $date) }
                }
                Section { NotebookPicker(chosen: $chosen) } header: { Text("Qué entra") } footer: { Text("Marca la carpeta de la asignatura: los recursos de aprendizaje y tus PEC.") }
                let docs = chosen.compactMap { library.documents[$0] }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                if !docs.isEmpty {
                    Section {
                        DisclosureGroup("PEC y exámenes de modelo: \(docs.filter(isModel).count)") {
                            ForEach(docs) { d in Toggle(d.title, isOn: Binding(get: { isModel(d) }, set: { marked[d.id] = $0 })) }
                        }
                    } footer: { Text("Las preguntas salen del resto y se parecen a estos en estilo y dificultad. Scribo los reconoce por el nombre: cámbialo si se equivoca.") }
                }
            }
            .navigationTitle("Examen").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        exam.date = dated ? date : nil
                        exam.docs = chosen.sorted { $0.uuidString < $1.uuidString }
                        exam.models = exam.docs.filter { library.documents[$0].map(isModel) ?? false }
                        study.update { d in if let i = d.exams.firstIndex(where: { $0.id == exam.id }) { d.exams[i] = exam } else { d.exams.append(exam) } }
                        // Se adelanta la lectura para que el primer simulacro tarde menos.
                        if Assistant.shared.isConfigured { let docs = exam.docs; Task { _ = try? await SubjectReader.shared.read(docs) } }
                        dismiss()
                    }
                    .disabled(exam.title.trimmingCharacters(in: .whitespaces).isEmpty || chosen.isEmpty)
                }
            }
            .onAppear {
                chosen = Set(exam.docs)
                if let m = exam.models { for d in exam.docs { marked[d] = m.contains(d) } }
                let new = !study.data.exams.contains { $0.id == exam.id }
                if let d = exam.date { date = d } else if !new { dated = false }
            }
        }
    }
}

struct ExamDetail: View {
    let id: UUID
    /// Cierra Exámenes para ver el cuaderno que se abre debajo.
    let close: () -> Void
    @ObservedObject private var study = StudyModel.shared
    @ObservedObject private var ai = Assistant.shared
    @EnvironmentObject private var library: LibraryModel
    @State private var topics = ""
    @State private var count = 5
    @State private var editing: Exam?
    @State private var made = false
    @ObservedObject private var reader = SubjectReader.shared
    @State private var state: SubjectReader.State?

    var body: some View {
        if let e = study.exam(id) {
            Form {
                Section {
                    if let d = e.date { LabeledContent(d.formatted(date: .complete, time: .shortened), value: Agenda.countdown(d)) }
                    LabeledContent("Entran", value: e.docs.count > 4 ? "\(e.docs.count) cuadernos" : e.docs.compactMap { library.documents[$0]?.title }.joined(separator: ", "))
                    Button("Cambiar") { editing = e }
                }
                if let w = study.working[id] {
                    Section {
                        if let p = reader.progress {
                            ProgressView(value: Double(p.done), total: Double(p.total)) { Text("Leyendo la asignatura entera: parte \(p.done + 1) de \(p.total)") } currentValueLabel: { Text(p.title) }
                            Button("Parar", role: .destructive) { reader.stop() }
                        } else { HStack { ProgressView(); Text(w) } }
                    } footer: { Text("Puedes salir de aquí y usar otros cuadernos, pero no cierres Scribo.") }
                } else if e.isRunning {
                    Section {
                        Button("Seguir con el examen", systemImage: "pencil.line") { open(e) }.font(.headline)
                        Button("Finalizar y corregir", systemImage: "checkmark") { study.finish(id) }
                    } header: { Text(e.paused == nil ? "Examen en marcha" : "Examen a medias") } footer: { Text("El reloj está parado mientras no tengas abierto el cuaderno del examen.") }
                } else {
                    if !e.questions.isEmpty, e.finished == nil {
                        Section {
                            Text("\(e.questions.count) preguntas preparadas, \(Expression.format(e.questions.reduce(0) { $0 + $1.points })) puntos.")
                            Stepper("Tiempo: \(e.minutes) min", value: Binding(get: { e.minutes }, set: { m in study.change(id) { $0.minutes = m } }), in: 5...240, step: 5)
                            Button("Empezar ahora", systemImage: "play.fill") { if study.start(id) != nil, let n = study.exam(id) { open(n) } }.font(.headline)
                        } header: { Text("Simulacro listo") } footer: { Text("Se crea un cuaderno para contestar a mano. El reloj empieza al tocar el botón. Puedes dejarlo a medias y pedir ayuda cuando te encalles.") }
                    }
                    if e.finished != nil { results(e) }
                    prepare(e)
                }
                if let f = study.failures[id] {
                    Section {
                        Label(f, systemImage: "exclamationmark.triangle")
                        if e.finished != nil, e.grade == nil { Button("Volver a intentar la corrección") { study.mark(id) } }
                    }
                }
            }
            .navigationTitle(e.title).navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { ExamForm(exam: $0) }
            .task(id: "\(e.docs.hashValue) \(reader.revision)") { state = await SubjectReader.state(e.docs) }
        } else { ContentUnavailableView("Este examen ya no existe", systemImage: "checklist") }
    }

    private func prepare(_ e: Exam) -> some View {
        Section {
            if ai.isConfigured {
                TextField("Temas concretos (opcional): integrales, matrices…", text: $topics, axis: .vertical)
                let titles: (UUID) -> String? = { library.documents[$0]?.title }, models = e.practice(title: titles), format = e.formatDoc(title: titles)
                if !models.isEmpty {
                    Picker("Mismo formato que", selection: Binding<UUID?>(get: { format }, set: { f in study.change(id) { $0.free = f == nil; $0.format = f } })) {
                        ForEach(models, id: \.self) { Text(titles($0) ?? "").tag(UUID?.some($0)) }
                        Text("Formato libre").tag(UUID?.none)
                    }
                }
                if format == nil { Stepper("\(count) preguntas", value: $count, in: 2...10) }
                if let s = state {
                    let covered = e.covered?.count ?? 0
                    Label(s.complete ? "Leído entero: \(s.pages) páginas, \(s.topics) temas" + (covered > 0 ? ". Ya te he preguntado \(covered)" : "") : "Antes leerá los \(e.docs.count == 1 ? "documentos" : "\(e.docs.count) documentos") enteros: unos \(max(1, (s.total - s.read) / 3)) minutos, solo esta vez", systemImage: s.complete ? "checkmark.circle" : "book").font(.footnote).foregroundStyle(.secondary)
                    if s.silent > 0 { Text("\(s.silent == 1 ? "1 página no tiene" : "\(s.silent) páginas no tienen") texto que leer: portadas, dibujos o páginas en blanco.").font(.footnote).foregroundStyle(.secondary) }
                }
                if format != nil, e.layoutOf == format, let l = e.layout { Text("\(l.count == 1 ? "1 ejercicio" : "\(l.count) ejercicios"): " + zip(l, ExamPart.points(l)).map { "\($0.type) (\(Expression.format($1)) p.)" }.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary) }
                Button(e.questions.isEmpty ? "Preparar simulacro" : "Preparar otro simulacro", systemImage: "sparkles") { study.prepare(id, topics: topics.trimmingCharacters(in: .whitespacesAndNewlines), count: count) }
            } else { Text("Para preparar y corregir simulacros, activa la IA en Ajustes → IA en tu PC.").foregroundStyle(.secondary) }
        } header: { Text("Simulacro") } footer: { Text(e.questions.isEmpty ? "La IA lee todos los documentos, estudia el formato de la PEC que elijas y redacta un examen igual que reparte los ejercicios por toda la asignatura. Cuenta con uno o dos minutos por ejercicio." : "Sustituye las preguntas y notas del anterior. Su cuaderno se conserva.") }
    }

    @ViewBuilder private func results(_ e: Exam) -> some View {
        Section {
            if let g = e.grade { LabeledContent("Nota orientativa") { Text("\(Expression.format((g * 10).rounded() / 10)) / 10").font(.title2.bold()) } }
            else { Button("Corregir", systemImage: "checkmark.seal") { study.mark(id) }.disabled(!ai.isConfigured) }
            if e.notebook != nil { Button("Ver lo que escribiste", systemImage: "book") { open(e) } }
            if !e.weak.isEmpty {
                Text("Repasa: " + e.weak.map { $0.topic.isEmpty ? $0.prompt : $0.topic }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")).fontWeight(.semibold)
                Button(made ? "Tarjetas creadas" : "Crear tarjetas con los fallos", systemImage: "rectangle.on.rectangle.angled") {
                    let new = e.weak.compactMap { q in (q.source ?? e.docs.first.flatMap { d in library.documents[d]?.pages.first.map { PageRef(doc: d, page: $0.id) } }).map { StudyCard(doc: $0.doc, page: $0.page, content: .text(front: q.prompt, back: q.solution)) } }
                    study.update { $0.cards += new }
                    made = true
                }
                .disabled(made)
            }
        } header: { Text("Resultado") } footer: { Text("La nota la pone una IA leyendo tu letra: revísala y cámbiala si no estás de acuerdo.") }
        ForEach(Array(e.questions.enumerated()), id: \.element.id) { i, q in
            Section("Pregunta \(i + 1)\(q.topic.isEmpty ? "" : ": \(q.topic)")") {
                Text(q.prompt)
                if let f = q.feedback { Text(f).foregroundStyle(.secondary) }
                if let h = q.helps, !h.isEmpty { Label(q.sawSolution ? "Viste la solución" : h.count == 1 ? "Con 1 ayuda" : "Con \(h.count) ayudas", systemImage: "lifepreserver").font(.footnote).foregroundStyle(.secondary) }
                Stepper("Nota: \(q.score.map { Expression.format(($0 * 10).rounded() / 10) } ?? "sin poner")", value: Binding(get: { q.score ?? 0 }, set: { v in study.change(id) { $0.questions[i].score = v } }), in: 0...10, step: 0.5)
                DisclosureGroup("Solución") { Text(q.solution).textSelection(.enabled); if q.unchecked == true { Label("La IA no ha podido comprobar esta solución. Contrástala con tus apuntes.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) } }
                if let s = q.source { Button("Ir a los apuntes", systemImage: "arrow.up.right.square") { close(); library.jump(to: s) } }
            }
        }
    }

    private func open(_ e: Exam) {
        guard let nb = e.notebook, let d = library.documents[nb], d.trashedAt == nil else { library.message = "El cuaderno del simulacro ya no está."; return }
        close()
        library.openRequest = nb
    }
}

// MARK: - Preguntar a la asignatura

struct AskView: View {
    @EnvironmentObject private var library: LibraryModel
    @ObservedObject private var ai = Assistant.shared
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var chosen: Set<UUID> = []
    @State private var hits: [StudyModel.Source] = []
    @State private var words: [String] = []
    @State private var answer = ""
    @State private var error: String?
    @State private var asking: Task<Void, Never>?
    @State private var searched = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("¿Dónde explicamos las derivadas parciales?", text: $question, axis: .vertical).lineLimit(1...4).onSubmit(ask)
                        Button("Preguntar", systemImage: "arrow.up.circle.fill", action: ask).labelStyle(.iconOnly).font(.title2).disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || asking != nil)
                    }
                    DisclosureGroup(chosen.isEmpty ? "Buscar en todos los cuadernos" : "Buscar en \(chosen.count) cuadernos") { NotebookPicker(chosen: $chosen) }
                }
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle") } }
                if asking != nil { Section { HStack { ProgressView(); Text("Leyendo tus apuntes…"); Spacer(); Button("Cancelar") { asking?.cancel(); asking = nil } } } }
                if !answer.isEmpty {
                    Section {
                        Text(answer).textSelection(.enabled)
                        let cited = SubjectSearch.citations(answer, count: hits.count)
                        if !cited.isEmpty { ScrollView(.horizontal, showsIndicators: false) { HStack { ForEach(cited, id: \.self) { n in Button("[\(n)] \(hits[n - 1].title), pág. \(hits[n - 1].number)") { go(hits[n - 1]) }.buttonStyle(.bordered) } } } }
                    } header: { Text("Según tus apuntes") } footer: { Text("Los números indican la página de la que sale cada cosa. La IA puede equivocarse.") }
                }
                if !hits.isEmpty {
                    Section("Páginas donde aparece") {
                        ForEach(Array(hits.enumerated()), id: \.offset) { i, h in
                            Button { go(h) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("[\(i + 1)] \(h.title), página \(h.number)").font(.caption).foregroundStyle(.secondary)
                                    Text(TextIndex.snippet(h.text, around: words.first { TextIndex.fold(h.text).contains($0) } ?? "", radius: 60)).foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                } else if searched, error == nil { Section { Text("No aparece en tus apuntes. Prueba con otras palabras.").foregroundStyle(.secondary) } }
            }
            .navigationTitle("Preguntar a tus apuntes").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
            .onDisappear { asking?.cancel() }
        }
    }

    private func go(_ h: StudyModel.Source) { dismiss(); library.jump(to: h.page, words: words) }

    private func ask() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, asking == nil else { return }
        error = nil
        answer = ""
        asking = Task {
            defer { if !Task.isCancelled { asking = nil; searched = true } }
            let docs = chosen.isEmpty ? library.documents.values.filter { $0.trashedAt == nil }.map(\.id) : Array(chosen)
            let all = await StudyModel.sources(docs)
            let byRef = Dictionary(all.map { ($0.page, $0) }, uniquingKeysWith: { a, _ in a })
            let store = library.store
            // Los temas que sacó la IA al leer la asignatura ayudan a encontrar páginas que lo dicen con otras palabras.
            let (ranked, outline) = await Task.detached { () -> ([SubjectSearch.Result], String) in
                let topics = docs.flatMap { store.loadOutline($0).parts.values.joined() }, byPage = Dictionary(grouping: topics, by: \.page)
                let refs = topics.map { _ in PageRef(doc: UUID(), page: UUID()) }, position = Dictionary(uniqueKeysWithValues: refs.enumerated().map { ($1, $0) })
                let related = SubjectSearch.rank(q, in: zip(topics, refs).map { .init(ref: $1, text: $0.name + " " + $0.content) }, limit: 20).compactMap { position[$0.ref] }
                return (SubjectSearch.rank(q, in: all.map { p in .init(ref: p.page, text: ([p.text] + (byPage[p.page.page] ?? []).map { $0.name + " " + $0.content }).joined(separator: " ")) }),
                        related.map { "- \(topics[$0].name): \(topics[$0].content)" }.joined(separator: "\n"))
            }.value
            guard !Task.isCancelled else { return }
            words = SubjectSearch.terms(q)
            hits = ranked.compactMap { byRef[$0.ref] }
            guard ai.isConfigured, !hits.isEmpty else { return }
            do {
                let a = try await ai.ask(.asignatura, text: StudyModel.prompt(hits, limit: 16_000) + (outline.isEmpty ? "" : "\n\nOtros puntos de la asignatura, sin número de página:\n" + outline.prefix(4_000)), question: q, language: UserDefaults.standard.string(forKey: "ia.language") ?? "es")
                if !Task.isCancelled { answer = a.texto }
            } catch is CancellationError {} catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

// MARK: - Calendario

struct AgendaView: View {
    @ObservedObject private var calendar = CalendarModel.shared
    @ObservedObject private var study = StudyModel.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())!.start
    @State private var day: Date?
    @State private var link = ""
    @State private var configuring = false
    private let cal = Calendar.current

    private var items: [CalendarModel.Item] {
        (calendar.items + study.data.exams.compactMap { e in
            e.date.map { CalendarModel.Item(id: e.id.uuidString, title: "Examen: " + e.title, start: $0, end: $0, allDay: false, place: nil, color: RGBA(hex: 0xC2362F), important: true) }
        }).sorted { $0.start < $1.start }
    }

    var body: some View {
        let all = items, now = Date()
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !calendar.allowed { connect }
                    let next = all.filter { $0.important && $0.end >= now }.prefix(8)
                    if !next.isEmpty {
                        Text("Lo que viene").font(.headline)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(next) { i in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(Agenda.countdown(i.start)).font(.title3.bold()).foregroundStyle(Agenda.days(from: now, to: i.start) < 7 ? .red : .primary)
                                        Text(i.title).lineLimit(2)
                                        Text(i.start.formatted(date: .abbreviated, time: i.allDay ? .omitted : .shortened)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    .frame(width: 190, alignment: .leading).padding(14).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                                }
                            }
                        }
                    }
                    grid(all)
                    list(all, now)
                }
                .padding(24)
            }
            .navigationTitle("Calendario").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                if calendar.allowed { ToolbarItem(placement: .primaryAction) { Button("Calendarios", systemImage: "slider.horizontal.3") { configuring = true } } }
            }
            .sheet(isPresented: $configuring) { settings }
            .onAppear { calendar.load() }
        }
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Conecta tu calendario").font(.headline)
            Text(calendar.asked ? "Scribo no tiene permiso. Dáselo en Ajustes del iPad → Privacidad y seguridad → Calendarios." : "Scribo mostrará aquí tus clases, entregas y exámenes. Solo los lee: no los cambia ni salen del iPad.").foregroundStyle(.secondary)
            if calendar.asked { Button("Abrir Ajustes") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } } }
            else { Button("Conectar") { Task { await calendar.connect() } }.buttonStyle(.borderedProminent) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…/calendario.ics", text: $link).plainTyping()
                    Button("Añadir calendario de clase") { if let u = CalendarModel.subscription(link) { openURL(u) } }.disabled(CalendarModel.subscription(link) == nil)
                } header: { Text("Por enlace") } footer: { Text("Busca «exportar calendario» o «suscribirse» en el campus virtual y pega el enlace. El iPad te pedirá confirmación y lo mantendrá al día.") }
                Section("Mostrar") {
                    ForEach(calendar.sources) { s in
                        Toggle(isOn: Binding(get: { !calendar.hidden.contains(s.id) }, set: { if $0 { calendar.hidden.remove(s.id) } else { calendar.hidden.insert(s.id) } })) {
                            Label { Text(s.name) } icon: { Circle().fill(Color(s.color.uiColor)).frame(width: 12, height: 12) }
                        }
                    }
                }
            }
            .navigationTitle("Calendarios").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Hecho") { configuring = false } } }
        }
    }

    /// Días del mes, con huecos delante hasta el primer día de la semana.
    private var days: [Date?] {
        let n = cal.range(of: .day, in: .month, for: month)!.count, first = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        return Array(repeating: nil, count: first) + (0..<n).map { cal.date(byAdding: .day, value: $0, to: month) }
    }

    private func on(_ d: Date, _ all: [CalendarModel.Item]) -> [CalendarModel.Item] {
        let end = cal.date(byAdding: .day, value: 1, to: d)!
        return all.filter { $0.start < end && ($0.end > d || $0.start >= d) }
    }

    private func grid(_ all: [CalendarModel.Item]) -> some View {
        VStack(spacing: 8) {
            HStack {
                Button("Mes anterior", systemImage: "chevron.left") { move(-1) }.labelStyle(.iconOnly)
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year())).font(.headline)
                Spacer()
                Button("Mes siguiente", systemImage: "chevron.right") { move(1) }.labelStyle(.iconOnly)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(0..<7, id: \.self) { i in Text(cal.shortWeekdaySymbols[(i + cal.firstWeekday - 1) % 7]).font(.caption).foregroundStyle(.secondary) }
                ForEach(Array(days.enumerated()), id: \.offset) { _, d in
                    if let d {
                        let its = on(d, all), selected = day == d
                        Button { day = selected ? nil : d } label: {
                            VStack(spacing: 3) {
                                Text("\(cal.component(.day, from: d))").fontWeight(cal.isDateInToday(d) ? .bold : .regular).foregroundStyle(cal.isDateInToday(d) ? Color.accentColor : .primary)
                                HStack(spacing: 3) { ForEach(its.sorted { $0.important && !$1.important }.prefix(4)) { i in Circle().fill(Color(i.color.uiColor)).frame(width: i.important ? 8 : 5, height: i.important ? 8 : 5) } }.frame(height: 8)
                            }
                            .frame(maxWidth: .infinity, minHeight: 46).background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else { Color.clear.frame(height: 46) }
                }
            }
        }
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
    }

    private func move(_ n: Int) { month = cal.date(byAdding: .month, value: n, to: month)!; day = nil }

    @ViewBuilder private func list(_ all: [CalendarModel.Item], _ now: Date) -> some View {
        let start = cal.startOfDay(for: now)
        let shown = day.map { [$0] } ?? (0..<14).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
        ForEach(shown, id: \.self) { d in
            let its = on(d, all)
            if !its.isEmpty || day != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text(cal.isDateInToday(d) ? "Hoy" : cal.isDateInTomorrow(d) ? "Mañana" : d.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.headline)
                    if its.isEmpty { Text("Nada este día").foregroundStyle(.secondary) }
                    ForEach(its) { i in
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 2).fill(Color(i.color.uiColor)).frame(width: 4, height: 34)
                            VStack(alignment: .leading) {
                                Text(i.title).fontWeight(i.important ? .semibold : .regular)
                                Text([i.allDay ? "Todo el día" : i.start.formatted(date: .omitted, time: .shortened) + (i.end > i.start ? " a " + i.end.formatted(date: .omitted, time: .shortened) : ""), i.place].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !i.allDay, i.start > now, i.start.timeIntervalSince(now) < 86_400 { Text(i.start.formatted(.relative(presentation: .numeric))).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
    }
}
