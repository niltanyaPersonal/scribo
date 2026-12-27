import SwiftUI

/// Tarjetas y exámenes. Se guardan dentro de la biblioteca, así que entran en las copias.
@MainActor
final class StudyModel: ObservableObject {
    static let shared = StudyModel()
    @Published private(set) var data = StudyData()
    /// Si el fichero no se puede leer no se escribe encima: puede recuperarse de una copia.
    @Published private(set) var blocked = false
    /// Trabajos de IA en marcha y sus fallos, por cuaderno o examen.
    @Published var working: [UUID: String] = [:]
    @Published var failures: [UUID: String] = [:]
    @Published var drafts: [UUID: [Draft]] = [:]

    private init() { reload() }

    func reload() {
        do { data = try LibraryModel.shared.store.loadStudy(); blocked = false } catch { data = StudyData(); blocked = true }
    }

    func update(_ body: (inout StudyData) -> Void) {
        let library = LibraryModel.shared
        guard !blocked else { library.message = "No se pueden leer las tarjetas y exámenes guardados. No se han borrado: restaura una copia para recuperarlos."; return }
        var d = data
        body(&d)
        guard d != data else { return }
        library.attempt { try library.store.saveStudy(d); data = d }
    }

    /// Tarjetas de cuadernos y páginas que siguen existiendo.
    var liveCards: [StudyCard] {
        let pages = LibraryModel.shared.documents.values.filter { $0.trashedAt == nil }.reduce(into: [UUID: Set<UUID>]()) { $0[$1.id] = Set($1.pages.map(\.id)) }
        return data.cards.filter { c in
            guard let p = pages[c.doc] else { return false }
            if case .mask = c.content { return p.contains(c.page) }
            return true
        }
    }
    func due(_ now: Date = Date()) -> [StudyCard] { liveCards.filter { $0.due <= now }.sorted { $0.due < $1.due } }

    func grade(_ card: StudyCard, _ g: StudyCard.Grade) {
        update { d in
            guard let i = d.cards.firstIndex(where: { $0.id == card.id }) else { return }
            d.cards[i] = d.cards[i].graded(g, exam: d.nextExam(for: card.doc))
        }
    }

    /// Sustituye las zonas tapadas de una página; las que no cambian conservan su historial.
    func setMasks(_ rects: [CGRect], doc: UUID, page: UUID) {
        update { d in
            let old = d.cards.filter { $0.doc == doc && $0.page == page }
            d.cards.removeAll { c in if case .mask = c.content { return c.doc == doc && c.page == page } else { return false } }
            for r in rects {
                var c = old.first { if case .mask(let o, _) = $0.content { return o == r } else { return false } } ?? StudyCard(doc: doc, page: page, content: .mask(r, others: []))
                c.content = .mask(r, others: rects.filter { $0 != r })
                d.cards.append(c)
            }
        }
    }
    func masks(doc: UUID, page: UUID) -> [CGRect] {
        data.cards.filter { $0.doc == doc && $0.page == page }.compactMap { if case .mask(let r, _) = $0.content { return r } else { return nil } }
    }

    // MARK: Texto de los apuntes para la IA

    struct Source: Sendable { var page: PageRef; var number: Int; var title: String; var text: String }

    /// Páginas con texto de los cuadernos elegidos, en orden y numeradas para poder citarlas.
    static func sources(_ docs: [UUID], pages: Set<UUID>? = nil) async -> [Source] {
        let library = LibraryModel.shared, store = library.store
        library.flushAll()
        let list = docs.compactMap { library.documents[$0] }
        let loaded = await Task.detached { list.map { ($0, store.loadIndex($0.id)) } }.value
        var out: [Source] = []
        for (d, i) in loaded {
            for (n, p) in d.pages.enumerated() where pages?.contains(p.id) ?? true {
                let t = i[p.id].all.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { out.append(Source(page: PageRef(doc: d.id, page: p.id), number: n + 1, title: d.title, text: t)) }
            }
        }
        return out
    }

    /// Texto con «[n]» delante de cada página. Si no cabe, todas ceden espacio por igual.
    static func prompt(_ s: [Source], limit: Int) -> String {
        guard !s.isEmpty else { return "" }
        // Con demasiadas páginas cada una quedaría en nada: se toman repartidas por todo el temario.
        let most = max(1, limit / 250), step = max(1, Double(s.count) / Double(most))
        let used = Array(stride(from: 0, to: Double(s.count), by: step)).map { Int($0) }.filter { $0 < s.count }
        return StudyText.sample(used.map { "[\($0 + 1)]\n\(s[$0].text)" }, limit: limit)
    }
}

extension LibraryModel {
    /// Lleva a una página concreta, esté el cuaderno abierto o no, y resalta unas palabras.
    func jump(to ref: PageRef, words: [String] = []) {
        guard let d = documents[ref.doc], d.trashedAt == nil else { message = "Ese cuaderno ya no está en la biblioteca."; return }
        guard d.pages.contains(where: { $0.id == ref.page }) else { message = "Esa página ya no existe."; return }
        jumpRequest = Jump(ref: ref, words: words)
        guard !isOpen(ref.doc) else { return }
        updateLocal { $0.lastPage[ref.doc.uuidString] = ref.page }
        openRequest = ref.doc
    }
}

// MARK: - Trabajos de IA

/// Preguntas al asistente que siguen en marcha aunque se cierre su ventana.
@MainActor
final class AssistantJobs: ObservableObject {
    static let shared = AssistantJobs()
    enum State { case running, done(Assistant.Answer), failed(String) }
    struct Entry: Identifiable {
        let id = UUID()
        var doc: UUID
        var input: AssistantInput
        var job: Assistant.Job
        var state = State.running
        var seen = false
        var isRunning: Bool { if case .running = state { return true } else { return false } }
    }
    @Published private(set) var entries: [Entry] = []
    private var tasks: [UUID: Task<Void, Never>] = [:]

    func start(_ job: Assistant.Job, _ input: AssistantInput, doc: UUID, question: String, language: String, target: String) -> UUID {
        let e = Entry(doc: doc, input: input, job: job)
        entries.append(e)
        // Las respuestas antiguas ya vistas dejan sitio.
        while entries.count > 8, let i = entries.firstIndex(where: { !$0.isRunning }) { entries.remove(at: i) }
        let image = input.image?.jpegForAssistant()
        tasks[e.id] = Task {
            let state: State
            do { state = .done(try await Assistant.shared.ask(job, text: input.text, image: image, question: question, language: language, target: target)) }
            catch is CancellationError { return } catch { state = .failed(error.localizedDescription) }
            if let i = entries.firstIndex(where: { $0.id == e.id }) { entries[i].state = state }
            tasks[e.id] = nil
        }
        return e.id
    }
    func see(_ id: UUID) { if let i = entries.firstIndex(where: { $0.id == id }), !entries[i].seen, !entries[i].isRunning { entries[i].seen = true } }
    func cancel(_ id: UUID) { tasks[id]?.cancel(); tasks[id] = nil; entries.removeAll { $0.id == id } }
}

extension StudyModel {
    private var language: String { UserDefaults.standard.string(forKey: "ia.language") ?? "es" }

    struct Draft: Identifiable, Equatable { let id = UUID(); var front: String; var back: String; var page: UUID; var keep = true }

    /// Prepara tarjetas para revisarlas antes de guardarlas.
    func draftCards(doc: UUID, pages: Set<UUID>?, count: Int) {
        guard working[doc] == nil else { return }
        working[doc] = "Preparando tarjetas…"
        failures[doc] = nil
        Task {
            defer { working[doc] = nil }
            do {
                let s = await Self.sources([doc], pages: pages)
                guard !s.isEmpty else { throw Assistant.Failure(errorDescription: "No hay texto que leer en esas páginas. Si acabas de escribir, espera unos segundos a que Scribo lo reconozca.") }
                let a = try await Assistant.shared.ask(.tarjetas, text: Self.prompt(s, limit: 20_000), language: language, count: count)
                drafts[doc] = (a.datos ?? []).compactMap { x in
                    guard let f = x.pregunta, let b = x.respuesta else { return nil }
                    return Draft(front: f, back: b, page: Self.at(s, x.pagina)?.page.page ?? s[0].page.page)
                }
            } catch { failures[doc] = error.localizedDescription }
        }
    }
    private static func at(_ s: [Source], _ n: Int?) -> Source? { n.flatMap { s.indices.contains($0 - 1) ? s[$0 - 1] : nil } }

    func acceptDrafts(doc: UUID) {
        let new = (drafts[doc] ?? []).filter(\.keep).map { StudyCard(doc: doc, page: $0.page, content: .text(front: $0.front, back: $0.back)) }
        update { $0.cards += new }
        drafts[doc] = nil
    }

    // MARK: Exámenes

    func change(_ id: UUID, _ body: (inout Exam) -> Void) { update { d in if let i = d.exams.firstIndex(where: { $0.id == id }) { body(&d.exams[i]) } } }
    func exam(_ id: UUID) -> Exam? { data.exams.first { $0.id == id } }

    /// Redacta las preguntas a partir de los apuntes. Tarda un par de minutos y no bloquea la app.
    func prepare(_ id: UUID, topics: String, count: Int) {
        guard let e = exam(id), working[id] == nil else { return }
        working[id] = "Leyendo la asignatura entera…"
        failures[id] = nil
        Task {
            Awake.hold()
            defer { working[id] = nil; Awake.release() }
            do {
                let titles: (UUID) -> String? = { LibraryModel.shared.documents[$0]?.title }
                let theory = e.theory(title: titles), practice = e.practice(title: titles)
                // Primero se lee la asignatura entera, PEC incluidas. Solo cuesta la primera vez.
                let all = try await SubjectReader.shared.read(theory + practice)
                let s = await Self.sources(theory), models = await Self.sources(practice)
                guard !s.isEmpty else { throw Assistant.Failure(errorDescription: "Esos cuadernos no tienen texto reconocido todavía.") }
                var syllabus = all.topics.filter { theory.contains($0.doc) }
                if !topics.isEmpty {
                    let refs = syllabus.map { PageRef(doc: $0.doc, page: $0.topic.page) }
                    let best = Set(SubjectSearch.rank(topics, in: zip(syllabus, refs).map { .init(ref: $1, text: $0.text) }, limit: 40).map(\.ref))
                    syllabus = zip(syllabus, refs).filter { best.contains($1) }.map(\.0)
                    guard !syllabus.isEmpty else { throw Assistant.Failure(errorDescription: "No encuentro esos temas en los cuadernos elegidos.") }
                }
                let subject = Subject(sources: s, models: models, topics: syllabus, asked: all.topics.filter { practice.contains($0.doc) }, wish: topics)
                if let f = e.formatDoc(title: titles) { try await prepareLike(f, exam: e, subject) } else { try await prepareFree(e, subject, count: count) }
                if all.unread > 0 { failures[id] = [failures[id], "La IA no ha podido leer \(all.unread == 1 ? "una parte" : "\(all.unread) partes") de tus documentos; lo intentará otra vez en el próximo simulacro."].compactMap { $0 }.joined(separator: " ") }
            } catch is CancellationError { failures[id] = "Lectura parada. Lo que ya está leído se conserva: al volver a preparar el simulacro sigue por donde iba."
            } catch { failures[id] = error.localizedDescription }
        }
    }

    /// Copia el formato de un examen o una PEC: primero estudia su estructura y luego redacta cada ejercicio con material distinto.
    private func prepareLike(_ f: UUID, exam e: Exam, _ subject: Subject) async throws {
        let id = e.id, original = subject.models.filter { $0.page.doc == f }
        var layout = e.layoutOf == f ? e.layout ?? [] : [], minutes = 0
        if layout.isEmpty {
            guard !original.isEmpty else { throw Assistant.Failure(errorDescription: "El examen de modelo no tiene texto reconocido todavía.") }
            var lists: [[ExamPart]] = [], lastError: Error?
            let chunks = StudyText.chunks(original.map(\.text.count), limit: 11_000)
            for (n, c) in chunks.enumerated() {
                working[id] = "Estudiando el formato de «\(original[0].title)»…" + (chunks.count > 1 ? " \(n + 1) de \(chunks.count)" : "")
                // Una portada o una hoja de respuestas no tiene preguntas: no es un fallo si otras sí.
                do {
                    let a = try await Assistant.shared.ask(.formato, text: original[c].map(\.text).joined(separator: "\n\n"), question: lists.joined().isEmpty ? "" : "Este trozo continúa el examen. Ya se han descrito: " + lists.joined().map(\.title).joined(separator: ", ") + ".", language: language)
                    lists.append((a.datos ?? []).compactMap { x in
                        guard let t = x.titulo, let d = x.descripcion else { return nil }
                        minutes = max(minutes, x.minutos ?? 0)
                        return ExamPart(title: t, type: x.tipo ?? "", points: x.puntos ?? 0, parts: x.apartados ?? 0, description: d, topics: x.temas ?? "")
                    })
                } catch is CancellationError { throw CancellationError() } catch { lastError = error }
            }
            layout = Array(ExamPart.merge(lists).prefix(12))
            guard !layout.isEmpty else { throw lastError ?? Assistant.Failure(errorDescription: "No encuentro las preguntas en ese documento.") }
            let found = layout, time = minutes
            change(id) { $0.layout = found; $0.layoutOf = f; if (10...300).contains(time) { $0.minutes = time } }
        }
        let points = ExamPart.points(layout)
        let plan = Syllabus.plan(subject.topics, exercises: layout.map { ($0.type + " " + $0.topics + " " + $0.description, max(2, min(4, $0.parts))) }, seen: Set(e.covered ?? []))
        var q: [ExamQuestion] = [], missing: [String] = []
        for (n, p) in layout.enumerated() {
            working[id] = "Redactando el ejercicio \(n + 1) de \(layout.count)…"
            let about = p.type + " " + p.topics + " " + p.description
            let material = subject.material(plan[n], limit: 9_000), sample = await Self.example(original, like: about, limit: 2_600) + subject.asked(about: plan[n])
            let format = "Tipo: \(p.type). Apartados: \(p.parts == 0 ? "ninguno" : "\(p.parts)"). Vale \(Expression.format(points[n])) puntos sobre 10" + (p.points > 0 ? "; en el original, \(Expression.format(p.points)): conserva la proporción entre apartados" : "") + ".\n\(p.description)"
            let ask = subject.request(plan[n], done: q)
            var made: ExamQuestion?, doubtful: ExamQuestion?
            // Se redacta y después se resuelve a ciegas: así la solución no arrastra los errores de quien lo inventó.
            // Si no se puede resolver, o la IA se atasca al hacerlo, lo normal es que el enunciado esté mal: se redacta otro.
            for attempt in 0..<3 where made == nil {
                if attempt > 0 { working[id] = "Rehaciendo el ejercicio \(n + 1) de \(layout.count)…" }
                do {
                    let a = try await Assistant.shared.ask(.ejercicio, text: Self.prompt(material, limit: 9_000), question: ask, language: language, model: sample, format: format, parts: p.parts, value: points[n])
                    guard let x = a.datos?.first, let t = x.enunciado, let r = x.solucion else { continue }
                    var new = ExamQuestion(prompt: t, solution: r, topic: x.tema ?? "", points: points[n], source: Self.at(material, x.pagina)?.page)
                    working[id] = "Comprobando la solución del ejercicio \(n + 1) de \(layout.count)…"
                    do {
                        let c = try await Assistant.shared.ask(.comprobar, text: "Ejercicio:\n" + t, language: language).datos?.first
                        if c?.valido != false, let good = c?.solucion { new.solution = good; made = new }
                    } catch is CancellationError { throw CancellationError() } catch {
                        new.unchecked = true
                        doubtful = new
                        throw error
                    }
                } catch is CancellationError { throw CancellationError() } catch {
                    // Si el PC no contesta, no es culpa del ejercicio: se para y se dice.
                    _ = try await Assistant.shared.check()
                }
            }
            if let q1 = made ?? doubtful { q.append(q1) } else { missing.append("\(n + 1)") }
        }
        guard !q.isEmpty else { throw Assistant.Failure(errorDescription: "La IA no ha preparado ninguna pregunta. Prueba otra vez.") }
        change(id) { $0.renew(q); $0.cover(plan.joined()) }
        if !missing.isEmpty { failures[id] = "No se ha podido redactar el ejercicio \(missing.joined(separator: ", ")) del original. El resto está listo; puedes preparar otro simulacro." }
    }

    /// Preguntas sin copiar ningún formato: cada una sobre temas de una zona distinta de la asignatura.
    private func prepareFree(_ e: Exam, _ subject: Subject, count: Int) async throws {
        let id = e.id
        var q: [ExamQuestion] = []
        // Si todo cabe de una vez, la IA lo tiene entero delante.
        let small = subject.sources.reduce(0) { $0 + $1.text.count } <= 11_000 || subject.topics.isEmpty
        let plan = small ? [] : Syllabus.plan(subject.topics, exercises: (0..<count).map { _ in ("", 2) }, seen: Set(e.covered ?? []))
        let groups: [(sources: [Source], count: Int, topics: [Syllabus.Entry])] = small ? Self.examGroups(subject.sources, count: count).map { ($0.sources, $0.count, []) }
            : stride(from: 0, to: count, by: 2).map { i in
                let t = Array(plan[i..<min(i + 2, count)].joined())
                return (subject.material(t, limit: 11_000), min(2, count - i), t)
            }
        for (n, g) in groups.enumerated() {
            working[id] = "Redactando las preguntas…" + (groups.count > 1 ? " \(n + 1) de \(groups.count)" : "")
            let like = g.topics.isEmpty ? g.sources.map(\.text).joined(separator: " ") : g.topics.map(\.text).joined(separator: " ")
            let a = try await Assistant.shared.ask(.examen, text: Self.prompt(g.sources, limit: 11_000), question: subject.request(g.topics, done: q), language: language, count: g.count, model: await Self.example(subject.models, like: like) )
            q += (a.datos ?? []).prefix(g.count).compactMap { x -> ExamQuestion? in
                guard let p = x.enunciado, let r = x.solucion else { return nil }
                return ExamQuestion(prompt: p, solution: r, topic: x.tema ?? "", points: x.puntos ?? 1, source: Self.at(g.sources, x.pagina)?.page)
            }
        }
        guard !q.isEmpty else { throw Assistant.Failure(errorDescription: "La IA no ha preparado ninguna pregunta. Prueba otra vez.") }
        change(id) { $0.renew(q); $0.cover(plan.joined()) }
    }

    /// Una asignatura ya leída: su texto, sus PEC y los temas de cada cosa.
    struct Subject {
        var sources: [Source], models: [Source], topics: [Syllabus.Entry], asked: [Syllabus.Entry], wish: String

        /// Las páginas donde se explican unos temas y las siguientes, por si la explicación continúa.
        func material(_ t: [Syllabus.Entry], limit: Int) -> [Source] {
            if sources.reduce(0, { $0 + $1.text.count }) <= limit { return sources }
            let main = Set(t.map(\.topic.page))
            guard !main.isEmpty else { let l = sources.map(\.text.count); return Array(sources[StudyText.window(l, in: sources.indices, limit: limit, at: .random(in: 0...1))]) }
            var chosen = main, size = sources.filter { main.contains($0.page.page) }.reduce(0) { $0 + $1.text.count }
            for (a, b) in zip(sources, sources.dropFirst()) where main.contains(a.page.page) && !chosen.contains(b.page.page) && a.page.doc == b.page.doc && size + b.text.count <= limit {
                chosen.insert(b.page.page)
                size += b.text.count
            }
            return sources.filter { chosen.contains($0.page.page) }
        }

        func request(_ t: [Syllabus.Entry], done: [ExamQuestion]) -> String {
            let d = done.map(\.topic).filter { !$0.isEmpty }.joined(separator: ", ")
            return [t.isEmpty ? "" : "Tiene que evaluar estos temas, aunque el formato original tratara de otros:\n" + t.map { "- " + $0.text.prefix(300) }.joined(separator: "\n"),
                    wish.isEmpty ? "" : "Céntrate en: \(wish).", d.isEmpty ? "" : "Ya hay ejercicios sobre: \(d). Elige otra cosa."].filter { !$0.isEmpty }.joined(separator: "\n")
        }

        /// Qué se ha pedido en las PEC sobre esos temas.
        func asked(about t: [Syllabus.Entry]) -> String {
            let refs = asked.map { _ in PageRef(doc: UUID(), page: UUID()) }
            let best = SubjectSearch.rank(t.map(\.text).joined(separator: " "), in: zip(asked, refs).map { .init(ref: $1, text: $0.text) }, limit: 4).compactMap { r in refs.firstIndex(of: r.ref) }
            return best.isEmpty ? "" : "\n\nEn las PEC de la asignatura se ha pedido:\n" + best.map { "- " + asked[$0].text.prefix(250) }.joined(separator: "\n")
        }
    }

    /// Zonas del temario para cada grupo de preguntas. Si todo cabe de una vez, hay un solo grupo.
    static func examGroups(_ s: [Source], count: Int, limit: Int = 11_000, random: () -> Double = { .random(in: 0...1) }) -> [(sources: [Source], count: Int)] {
        let lengths = s.map(\.text.count)
        if lengths.reduce(0, +) <= limit { return [(s, count)] }
        let zones = StudyText.stretches(lengths, parts: count).map { StudyText.window(lengths, in: $0, limit: limit / 2, at: random()) }
        return stride(from: 0, to: zones.count, by: 2).map { i in
            let pair = zones[i..<min(i + 2, zones.count)]
            // Con pocas páginas largas puede haber menos zonas que preguntas: el último grupo pone las que falten.
            return (pair.flatMap { Array(s[$0]) }, i + 2 >= zones.count ? count - i : pair.count)
        }
    }

    /// Trozo de las PEC hechas que más se parece a esa parte del temario.
    private static func example(_ models: [Source], like text: String, limit: Int = 3_500) async -> String {
        guard !models.isEmpty else { return "" }
        return await Task.detached {
            let best = SubjectSearch.rank(text, in: models.map { .init(ref: $0.page, text: $0.text) }, limit: 2).map(\.ref)
            let used = models.filter { best.contains($0.page) }
            return StudyText.sample((used.isEmpty ? Array(models.prefix(2)) : used).map(\.text), limit: limit)
        }.value
    }

    /// Crea el cuaderno del simulacro, con una página por pregunta, y pone el reloj en marcha.
    func start(_ id: UUID) -> UUID? {
        guard var e = exam(id), !e.questions.isEmpty else { return nil }
        let library = LibraryModel.shared, size = PaperSize.a4.size
        var doc = NotebookDocument(title: "Simulacro: " + e.title)
        doc.folderID = e.docs.first.flatMap { library.documents[$0]?.folderID }
        doc.pages = []
        var contents: [(UUID, PageContent)] = []
        for (i, q) in e.questions.enumerated() {
            let sheets = Self.sheets("Ejercicio \(i + 1)  (\(Expression.format(q.points)) puntos)", q.prompt, size)
            for (n, elements) in sheets.enumerated() {
                let page = PageInfo(size: size, template: PageTemplate(kind: .grid, spacing: 18))
                contents.append((page.id, PageContent(elements: elements)))
                doc.pages.append(page)
                if n == 0 { e.questions[i].sheet = page.id }
            }
        }
        do {
            // Guardar el cuaderno crea sus carpetas: va antes que las páginas.
            try library.store.saveDocument(doc)
            for (p, c) in contents { try library.store.savePage(c, doc: doc.id, page: p) }
        } catch { try? library.store.purge(doc.id); library.message = error.localizedDescription; return nil }
        library.adopt(doc)
        e.notebook = doc.id
        e.started = Date()
        e.finished = nil
        e.paused = nil
        for i in e.questions.indices { e.questions[i].score = nil; e.questions[i].feedback = nil; e.questions[i].helps = nil }
        change(id) { $0 = e }
        return doc.id
    }

    /// Enunciado repartido en páginas, con sitio para contestar debajo o en una página más.
    private static func sheets(_ title: String, _ prompt: String, _ size: CGSize) -> [[PageElement]] {
        let width = size.width - 72, bottom = size.height - 36
        var pages: [[PageElement]] = [[]], y: CGFloat = 28
        func put(_ t: TextContent) {
            let h = TextStyle.height(t, width: width)
            pages[pages.count - 1].append(PageElement(center: CGPoint(x: size.width / 2, y: y + h / 2), size: CGSize(width: width, height: h), locked: true, kind: .text(t)))
            y += h
        }
        put(TextContent(text: title, size: 15, bold: true))
        var block = TextContent(text: "", size: 13)
        for line in prompt.components(separatedBy: "\n").flatMap(Summaries.pieces) {
            var next = block
            next.text += (block.text.isEmpty ? "" : "\n") + line
            if y + TextStyle.height(next, width: width) <= bottom { block = next; continue }
            if !block.text.isEmpty { put(block) }
            pages.append([])
            y = 28
            block.text = line
        }
        if !block.text.isEmpty { put(block) }
        if y > size.height * 0.5 { pages.append([]) }
        return pages
    }

    /// Fotos de lo contestado en una pregunta, sin las páginas en blanco.
    func answer(_ e: Exam, _ n: Int) async throws -> [Data] {
        let library = LibraryModel.shared
        library.flushAll()
        guard let nb = e.notebook, let doc = library.documents[nb], let first = doc.pages.firstIndex(where: { $0.id == e.questions[n].sheet }) else { throw Assistant.Failure(errorDescription: "Falta la página de la pregunta \(n + 1). Ponle tú la nota.") }
        let sheets = Set(e.questions.compactMap(\.sheet)), loader = AssetLoader(doc: nb, store: library.store)
        // Las páginas de detrás, hasta la siguiente pregunta, son continuación de la respuesta.
        let pages = [doc.pages[first]] + doc.pages[(first + 1)...].prefix { !sheets.contains($0.id) }
        return try await Task.detached(priority: .userInitiated) { () throws -> [Data] in
            let states = try pages.map { ($0, try PDFService.load($0, loader)) }.filter { !$0.1.drawing.strokes.isEmpty || $0.1.elements.contains { !$0.locked } }
            // Más páginas, más pequeñas: a la IA le cabe una cantidad fija de imagen. A partir de tres se juntan.
            let images = states.map { PageRenderer.image($0.0, $0.1, loader, scale: 2) }
            let groups = images.count <= 3 ? images : stride(from: 0, to: images.count, by: (images.count + 2) / 3).compactMap { UIImage.stacked(Array(images[$0..<min($0 + (images.count + 2) / 3, images.count)])) }
            return groups.compactMap { $0.jpegForAssistant(side: groups.count == 1 ? 2000 : groups.count == 2 ? 1500 : 1250) }
        }.value
    }

    /// Ayuda en una pregunta a partir de lo que ya hay escrito. Queda apuntada en el examen.
    func help(_ id: UUID, _ n: Int, _ kind: ExamHelp.Kind, question: String) async throws {
        guard let e = exam(id), e.questions.indices.contains(n) else { return }
        let q = e.questions[n]
        var text = q.solution
        if kind != .solution {
            let photos = try await answer(e, n)
            var notes = ""
            if let s = q.source { notes = await Self.sources([s.doc], pages: [s.page]).first?.text ?? "" }
            let before = (q.helps ?? []).suffix(3).map(\.text).joined(separator: "\n")
            let body = ["Enunciado: " + q.prompt, "Solución de referencia: " + q.solution, notes.isEmpty ? "" : "Apuntes: " + notes.prefix(3_500), before.isEmpty ? "" : "Ayudas que ya ha recibido, no las repitas: " + before,
                        photos.isEmpty ? "El estudiante todavía no ha escrito nada." : ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
            let job: Assistant.Job = kind == .hint ? .ayudaPista : kind == .step ? .ayudaPaso : .ayudaIdea
            text = try await Assistant.shared.ask(job, text: body, image: photos.first, more: Array(photos.dropFirst()), question: question, language: language).texto
        }
        change(id) { x in if x.questions.indices.contains(n), x.questions[n].id == q.id { x.questions[n].helps = (x.questions[n].helps ?? []) + [ExamHelp(kind: kind, question: question, text: text)] } }
    }

    /// Entrega el examen y lo corrige si el PC está configurado.
    func finish(_ id: UUID) {
        change(id) { $0.resume(); $0.finished = Date() }
        if Assistant.shared.isConfigured { mark(id) }
    }

    /// Corrige las preguntas que falten; si se corta, se puede retomar.
    func mark(_ id: UUID) {
        guard let e = exam(id), let nb = e.notebook, working[id] == nil else { return }
        working[id] = "Corrigiendo…"
        failures[id] = nil
        Task {
            defer { working[id] = nil }
            guard LibraryModel.shared.documents[nb] != nil else { failures[id] = "El cuaderno del simulacro ya no está."; return }
            for (n, q) in e.questions.enumerated() where q.score == nil {
                working[id] = "Corrigiendo la pregunta \(n + 1) de \(e.questions.count)…"
                do {
                    let photos = try await answer(e, n)
                    guard let first = photos.first else { change(id) { $0.questions[n].score = 0; $0.questions[n].feedback = "En blanco." }; continue }
                    let a = try await Assistant.shared.ask(.calificar, text: "Pregunta: \(q.prompt)\n\nSolución de referencia: \(q.solution)", image: first, more: Array(photos.dropFirst()), language: language)
                    guard let r = a.datos?.first, let score = r.nota else { throw Assistant.Failure(errorDescription: "La IA no ha puesto nota.") }
                    change(id) { x in if x.questions.indices.contains(n) { x.questions[n].score = score; x.questions[n].feedback = r.comentario } }
                } catch { failures[id] = error.localizedDescription; return }
            }
        }
    }
}

extension Exam {
    /// Preguntas nuevas: el simulacro anterior deja de contar, pero su cuaderno sigue en la biblioteca.
    mutating func renew(_ q: [ExamQuestion]) { questions = q; started = nil; finished = nil; paused = nil; notebook = nil }
    mutating func cover(_ t: some Sequence<Syllabus.Entry>) { covered = Array(Set(covered ?? []).union(t.map(\.key))).sorted() }
}

extension UIImage {
    /// Fondo blanco y tamaño contenido: la tinta suelta es transparente y el modelo no la vería.
    func jpegForAssistant(side: CGFloat = 1600) -> Data? {
        let k = min(1, side / max(size.width * scale, size.height * scale, 1)), s = CGSize(width: max(1, size.width * scale * k), height: max(1, size.height * scale * k))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: s.width + 40, height: s.height + 40), format: f).image { c in
            UIColor.white.setFill()
            c.fill(CGRect(x: 0, y: 0, width: s.width + 40, height: s.height + 40))
            draw(in: CGRect(origin: CGPoint(x: 20, y: 20), size: s))
        }.jpegData(compressionQuality: 0.9)
    }

    static func stacked(_ images: [UIImage]) -> UIImage? {
        guard let first = images.first else { return nil }
        if images.count == 1 { return first }
        let size = CGSize(width: images.map(\.size.width).max()!, height: images.reduce(0) { $0 + $1.size.height })
        let f = UIGraphicsImageRendererFormat()
        f.scale = first.scale
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in
            var y: CGFloat = 0
            for i in images { i.draw(at: CGPoint(x: 0, y: y)); y += i.size.height }
        }
    }
}
