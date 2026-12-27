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
    /// Cuánto lleva hecho el PC de cada simulacro, de 0 a 1.
    @Published private(set) var progress: [UUID: Double] = [:]
    /// Cambia cuando hay temas leídos nuevos.
    @Published private(set) var outlines = 0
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

    /// Manda al PC todo lo que entra en el examen. El PC lee, redacta y comprueba solo: se puede salir de Scribo.
    func prepare(_ id: UUID, topics: String, count: Int) {
        guard let e = exam(id), working[id] == nil else { return }
        working[id] = "Enviando los documentos al PC. No salgas todavía…"
        failures[id] = nil
        Task {
            let app = UIApplication.shared
            var token = UIBackgroundTaskIdentifier.invalid
            token = app.beginBackgroundTask { app.endBackgroundTask(token); token = .invalid }
            defer { if token != .invalid { app.endBackgroundTask(token) } }
            do {
                // Las páginas escaneadas y las fotos tienen que pasar antes por el reconocimiento de texto, que se hace aquí.
                while IndexService.shared.remaining > 0 {
                    working[id] = "Reconociendo \(IndexService.shared.remaining) páginas escaneadas. No salgas todavía…"
                    try await Task.sleep(nanoseconds: 500_000_000)
                }
                working[id] = "Enviando los documentos al PC. No salgas todavía…"
                let titles: (UUID) -> String? = { LibraryModel.shared.documents[$0]?.title }
                let theory = e.theory(title: titles), practice = e.practice(title: titles), store = LibraryModel.shared.store
                let parts = await SubjectReader.parts(theory + practice)
                guard parts.contains(where: { theory.contains($0.doc) }) else { throw Assistant.Failure(errorDescription: "Esos cuadernos no tienen texto reconocido todavía.") }
                let known = Dictionary(uniqueKeysWithValues: Set(parts.map(\.doc)).map { ($0, store.loadOutline($0).parts) })
                let format = e.formatDoc(title: titles)
                let pieces: [Assistant.ExamOrder.Part] = parts.map { p in
                    let sheets = p.sources.map { Assistant.ExamOrder.Sheet(doc: $0.page.doc.uuidString, pagina: $0.page.page.uuidString, texto: $0.text) }
                    let topics = known[p.doc]?[p.key]?.map { Assistant.ExamOrder.Known(tema: $0.name, contenido: $0.content, pagina: $0.page.uuidString) }
                    return Assistant.ExamOrder.Part(clave: p.key, practica: practice.contains(p.doc), hojas: sheets, temas: topics)
                }
                let layout: [ExamPart] = format != nil && e.layoutOf == format ? e.layout ?? [] : []
                let exercises = layout.map { Assistant.ExamOrder.Exercise(titulo: $0.title, tipo: $0.type, puntos: $0.points, apartados: $0.parts, descripcion: $0.description, temas: $0.topics) }
                let order = Assistant.ExamOrder(partes: pieces, idioma: language, deseo: topics, cantidad: count, formato: format?.uuidString, estructura: exercises, vistos: e.covered ?? [])
                let job = try await Assistant.shared.order(order)
                working[id] = nil
                guard exam(id) != nil else { Assistant.shared.cancelOrder(job); return }
                change(id) { $0.job = job; if let format, $0.layoutOf != format { $0.layout = nil; $0.layoutOf = format } }
                follow(id)
            } catch { working[id] = nil; failures[id] = error.localizedDescription }
        }
    }

    /// Recoge lo que el PC haya hecho mientras Scribo estaba cerrado o en segundo plano.
    func resumeExams() { for e in data.exams where e.job != nil { follow(e.id) } }

    func stopPreparing(_ id: UUID) {
        guard let job = exam(id)?.job else { return }
        Assistant.shared.cancelOrder(job)
        change(id) { $0.job = nil }
        working[id] = nil
        progress[id] = nil
    }

    private func follow(_ id: UUID) {
        guard let job = exam(id)?.job, working[id] == nil else { return }
        working[id] = "Preguntando al PC cómo va…"
        Task {
            // Al pararlo o borrar el examen cambia el encargo, y este seguimiento termina sin tocar nada.
            while exam(id)?.job == job {
                do {
                    let p = try await Assistant.shared.orderProgress(job)
                    guard exam(id)?.job == job else { return }
                    if let p, p.estado == "en curso" {
                        working[id] = (p.texto ?? "Preparando el simulacro") + "…"
                        progress[id] = p.progreso
                    } else {
                        progress[id] = nil
                        change(id) { $0.job = nil }
                        defer { working[id] = nil }
                        if let r = p?.examen { await collect(r, id) } else { failures[id] = p?.error ?? "El PC ya no tiene ese encargo. Prepáralo otra vez: lo que ya está leído no se vuelve a leer." }
                        return
                    }
                } catch is Assistant.Unreachable {
                    if exam(id)?.job == job { working[id] = "Ahora no llego al PC. El examen sigue allí; lo recogeré cuando conteste…" }
                } catch {
                    guard exam(id)?.job == job else { return }
                    // El encargo se conserva: se reintenta al volver a la app.
                    working[id] = nil
                    failures[id] = error.localizedDescription
                    return
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func collect(_ r: Assistant.ExamResult, _ id: UUID) async {
        let q = r.preguntas.map { x in
            ExamQuestion(prompt: x.enunciado, solution: x.solucion, topic: x.tema, points: x.puntos,
                         source: x.doc.flatMap(UUID.init(uuidString:)).flatMap { d in x.pagina.flatMap(UUID.init(uuidString:)).map { PageRef(doc: d, page: $0) } }, unchecked: x.dudosa ? true : nil)
        }
        change(id) { e in
            e.renew(q)
            e.covered = Array(Set(e.covered ?? []).union(r.cubiertos)).sorted()
            if let l = r.estructura {
                e.layout = l.map { ExamPart(title: $0.titulo, type: $0.tipo, points: $0.puntos, parts: $0.apartados, description: $0.descripcion, topics: $0.temas) }
                if r.minutos > 0 { e.minutes = r.minutos }
            }
        }
        if !r.aviso.isEmpty { failures[id] = r.aviso }
        guard let e = exam(id) else { return }
        let read = r.leido.mapValues { $0.compactMap { t in UUID(uuidString: t.pagina).map { Topic(name: t.tema, content: t.contenido, page: $0) } } }
        SubjectReader.save(read, await SubjectReader.parts(e.docs))
        outlines += 1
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
