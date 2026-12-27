import Foundation

/// Tarjeta de repaso: pregunta y respuesta, o una zona tapada de una página.
struct StudyCard: Codable, Equatable, Identifiable {
    enum Content: Codable, Equatable {
        case text(front: String, back: String)
        /// `others` son las demás zonas de la misma lámina: también se tapan, para no dar pistas.
        case mask(CGRect, others: [CGRect])
    }
    enum Grade: Int, CaseIterable { case again, hard, good, easy }

    var id = UUID()
    var doc: UUID
    var page: UUID
    var content: Content
    var created = Date()
    var due = Date()
    /// Días hasta el siguiente repaso.
    var interval: Double = 0
    var ease = 2.5
    var reps = 0
    var lapses = 0

    /// Repetición espaciada (familia SM-2): cada acierto alarga el plazo y cada fallo lo reinicia.
    /// - Parameter exam: si hay examen a la vista, el siguiente repaso cae antes.
    func graded(_ g: Grade, now: Date = Date(), exam: Date? = nil, calendar: Calendar = .current) -> StudyCard {
        var c = self
        if g == .again {
            c.lapses += 1
            c.reps = 0
            c.interval = 0
            c.ease = max(1.3, ease - 0.2)
            c.due = now.addingTimeInterval(600)
            return c
        }
        // Acordarse con retraso demuestra más memoria de la prevista: cuenta en parte.
        let late = reps > 0 ? max(0, now.timeIntervalSince(due) / 86_400) : 0
        let base = interval + late * (g == .hard ? 0 : g == .good ? 0.5 : 1)
        switch g {
        case .hard: c.ease = max(1.3, ease - 0.15); c.interval = reps == 0 ? 1 : max(interval + 1, base * 1.2)
        case .good: c.interval = reps == 0 ? 1 : reps == 1 ? max(3, base * 2) : max(interval + 1, base * ease)
        default: c.ease = min(3.2, ease + 0.15); c.interval = reps == 0 ? 4 : max(interval + 2, base * ease * 1.3)
        }
        c.interval = min(365, c.interval.rounded())
        if let exam {
            let left = Double(Agenda.days(from: now, to: exam, calendar: calendar))
            if left > 1 { c.interval = min(c.interval, left - 1) }
        }
        c.reps += 1
        // Los plazos de días vencen al empezar el día, no a la hora exacta del último repaso.
        c.due = calendar.date(byAdding: .day, value: max(1, Int(c.interval)), to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(c.interval * 86_400)
        return c
    }
}

struct PageRef: Codable, Hashable { var doc: UUID; var page: UUID }

/// Ayuda pedida durante un simulacro.
struct ExamHelp: Codable, Equatable {
    enum Kind: String, Codable { case hint, step, idea, solution }
    var kind: Kind
    var question = ""
    var text: String
}

/// Un ejercicio del examen que se imita: cómo es, no de qué trata.
struct ExamPart: Codable, Equatable {
    var title: String
    var type: String
    var points: Double
    var parts: Int
    var description: String
    var topics: String

    /// Reparte 10 puntos en la misma proporción que el original; si no los dice todos, a partes iguales.
    static func points(_ p: [ExamPart]) -> [Double] {
        let total = p.reduce(0) { $0 + $1.points }
        guard !p.isEmpty else { return [] }
        guard total > 0, p.allSatisfy({ $0.points > 0 }) else { return p.map { _ in (1000 / Double(p.count)).rounded() / 100 } }
        return p.map { ($0.points / total * 1000).rounded() / 100 }
    }
    /// Un ejercicio partido entre dos trozos del documento puede salir dos veces.
    static func merge(_ lists: [[ExamPart]]) -> [ExamPart] {
        var out: [ExamPart] = [], seen: Set<String> = []
        for p in lists.joined() {
            let name = TextIndex.fold(p.title + " " + p.type)
            if ["instruccion", "administrativ", "entrega"].contains(where: name.contains) { continue }
            // «Pregunta 2» y «2.» son la misma.
            let title = TextIndex.fold(p.title), digits = title.filter(\.isNumber), key = digits.isEmpty ? title.filter(\.isLetter) : digits
            if seen.insert(key).inserted { out.append(p) }
        }
        return out
    }
}

struct ExamQuestion: Codable, Equatable, Identifiable {
    var id = UUID()
    var prompt: String
    var solution: String
    var topic: String
    var points: Double = 1
    /// Dónde está explicado en los apuntes.
    var source: PageRef?
    /// Primera página del simulacro en la que se responde.
    var sheet: UUID?
    var score: Double?
    var feedback: String?
    var helps: [ExamHelp]?
    /// La IA no ha podido resolverla por segunda vez para confirmar la solución.
    var unchecked: Bool?
    var sawSolution: Bool { helps?.contains { $0.kind == .solution } ?? false }
}

struct Exam: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    /// Día del examen de verdad.
    var date: Date?
    var docs: [UUID]
    var minutes = 60
    var questions: [ExamQuestion] = []
    /// Cuaderno del simulacro, con una página por pregunta.
    var notebook: UUID?
    var started: Date?
    var finished: Date?
    /// PEC y exámenes hechos que sirven de modelo. `nil`: se deducen por el título.
    var models: [UUID]?
    /// Desde cuándo está en pausa el reloj.
    var paused: Date?
    /// Documento cuyo formato se imita. `nil`: el que parezca más un examen. `free`: sin imitar ninguno.
    var format: UUID?
    var free: Bool?
    /// Formato ya analizado, y de qué documento es.
    var layout: [ExamPart]?
    var layoutOf: UUID?
    /// Temas que ya han salido en algún simulacro: los siguientes avanzan por el resto.
    var covered: [String]?

    /// Cuadernos que sirven de modelo. Si todos parecen PEC, no hay teoría de la que preguntar: entonces cuentan como temario.
    func practice(title: (UUID) -> String?) -> [UUID] {
        let p = docs.filter { d in models?.contains(d) ?? title(d).map(StudyText.isPractice) ?? false }
        return p.count == docs.count ? [] : p
    }
    func theory(title: (UUID) -> String?) -> [UUID] { let p = Set(practice(title: title)); return docs.filter { !p.contains($0) } }

    var isRunning: Bool { started != nil && finished == nil }
    func remaining(_ now: Date = Date()) -> TimeInterval { started.map { Double(minutes) * 60 - (paused ?? now).timeIntervalSince($0) } ?? Double(minutes) * 60 }

    mutating func pause(_ now: Date = Date()) { if isRunning, paused == nil { paused = now } }
    /// El tiempo en pausa no cuenta: se retrasa el comienzo lo mismo que ha durado.
    mutating func resume(_ now: Date = Date()) {
        guard let p = paused else { return }
        started = started?.addingTimeInterval(max(0, now.timeIntervalSince(p)))
        paused = nil
    }

    func formatDoc(title: (UUID) -> String?) -> UUID? {
        guard free != true else { return nil }
        let p = practice(title: title)
        if let format, p.contains(format) { return format }
        func rank(_ d: UUID) -> Int {
            let t = TextIndex.fold(title(d) ?? "")
            return (t.contains("examen") ? 4 : 0) + (t.contains("enun") ? 2 : 0) + (t.contains("pec") || t.contains("pac") ? 1 : 0) - (t.contains("declaraci") || t.contains("soluci") ? 3 : 0)
        }
        return p.max { rank($0) == rank($1) ? (title($0) ?? "") > (title($1) ?? "") : rank($0) < rank($1) }
    }

    /// Nota sobre 10 con lo corregido; `nil` si aún falta alguna pregunta.
    var grade: Double? {
        guard !questions.isEmpty, questions.allSatisfy({ $0.score != nil }) else { return nil }
        let total = questions.reduce(0) { $0 + max(0, $1.points) }
        guard total > 0 else { return nil }
        return questions.reduce(0) { $0 + max(0, $1.points) * min(10, max(0, $1.score ?? 0)) } / total
    }
    var weak: [ExamQuestion] { questions.filter { ($0.score ?? 10) < 6 || $0.sawSolution }.sorted { ($0.score ?? 0) < ($1.score ?? 0) } }
}

struct StudyData: Codable, Equatable {
    var cards: [StudyCard] = []
    var exams: [Exam] = []

    func due(_ now: Date = Date(), docs: Set<UUID>) -> [StudyCard] {
        cards.filter { $0.due <= now && docs.contains($0.doc) }.sorted { $0.due < $1.due }
    }
    /// Examen más próximo que incluye el cuaderno.
    func nextExam(for doc: UUID, now: Date = Date()) -> Date? { exams.filter { $0.docs.contains(doc) }.compactMap(\.date).filter { $0 > now }.min() }
}

extension LibraryStore {
    private var studyURL: URL { root.appendingPathComponent("study.json") }
    /// Lanza si existe y no se puede leer: así nunca se sustituye por uno vacío.
    func loadStudy() throws -> StudyData { try SafeFile.read(studyURL) { try JSONDecoder().decode(StudyData.self, from: $0) } ?? StudyData() }
    func saveStudy(_ s: StudyData) throws { try SafeFile.write(Self.encodeJSON(s), to: studyURL) }
}

// MARK: - Agenda

enum Agenda {
    /// Días de calendario entre dos fechas: mañana es 1 aunque falten dos horas.
    static func days(from a: Date, to b: Date, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? 0
    }

    static func countdown(_ d: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        switch days(from: now, to: d, calendar: calendar) {
        case ..<0: return "Ya ha pasado"
        case 0: return "Hoy"
        case 1: return "Mañana"
        case let n: return "Faltan \(n) días"
        }
    }

    /// Exámenes y entregas, por lo que dice el título (castellano, catalán e inglés).
    static func isImportant(_ title: String) -> Bool {
        let words = TextIndex.fold(title).split { !$0.isLetter }.map(String.init)
        let marks: Set<String> = ["examen", "examens", "examenes", "parcial", "parcials", "parciales", "final", "finals", "finales", "entrega", "entregues", "entregas", "lliurament", "lliuraments",
                                  "test", "exam", "exams", "midterm", "deadline", "quiz", "prueba", "prova", "proves", "recuperacion", "recuperacio"]
        return words.contains { marks.contains($0) }
    }
}

// MARK: - Buscar en toda la asignatura

/// Ordena páginas por relevancia (BM25). No necesita IA ni conexión.
struct SubjectSearch {
    struct Entry { var ref: PageRef; var text: String }
    struct Result: Equatable { var ref: PageRef; var score: Double }

    private static let stop: Set<String> = Set("a al amb an and are as at be by com como con cual cuando de del dels do does donde el els en es esta este esto explica explicamos explicar for from ha hay how i in is it la las les lo los me mi mis mas no o of on or para per pero por quan que quin quina se si sobre son su sus te that the this to un una uns unes una what when where which with y ya on hem hemos vimos sale dice".split(separator: " ").map(String.init))

    /// Palabras sin acentos y sin la terminación que cambia con el género o el número.
    static func terms(_ s: String) -> [String] {
        TextIndex.fold(s).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { ($0.count > 1 || $0.first!.isNumber) && !stop.contains($0) }.map(stem)
    }
    private static func stem(_ w: String) -> String {
        guard w.count > 4 else { return w }
        for e in ["ciones", "cions", "cion", "cio", "mente", "ment", "ales", "als", "ades", "adas", "ados", "ada", "ado", "es", "os", "as", "s", "a", "o", "e"] where w.hasSuffix(e) && w.count - e.count >= 4 {
            return String(w.dropLast(e.count))
        }
        return w
    }

    static func rank(_ query: String, in pages: [Entry], limit: Int = 8) -> [Result] {
        let q = Set(terms(query))
        guard !q.isEmpty, !pages.isEmpty else { return [] }
        let docs = pages.map { p in terms(p.text).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 } }
        let lengths = docs.map { Double($0.values.reduce(0, +)) }, mean = max(1, lengths.reduce(0, +) / Double(pages.count)), n = Double(pages.count)
        var score = [Double](repeating: 0, count: pages.count)
        for t in q {
            let df = Double(docs.filter { $0[t] != nil }.count)
            guard df > 0 else { continue }
            let idf = log(1 + (n - df + 0.5) / (df + 0.5))
            for i in docs.indices { if let f = docs[i][t].map(Double.init) { score[i] += idf * f * 2.2 / (f + 1.2 * (0.25 + 0.75 * lengths[i] / mean)) } }
        }
        return score.indices.filter { score[$0] > 0 }.sorted { score[$0] == score[$1] ? $0 < $1 : score[$0] > score[$1] }.prefix(limit).map { Result(ref: pages[$0].ref, score: score[$0]) }
    }

    /// Números citados como [1] o [1, 3] que existen, sin repetir y en orden de aparición.
    static func citations(_ answer: String, count: Int) -> [Int] {
        var out: [Int] = [], inside = false, digits = ""
        func close() { if let n = Int(digits), n >= 1, n <= count, !out.contains(n) { out.append(n) }; digits = "" }
        for c in answer {
            if c == "[" { inside = true; digits = "" } else if c == "]" { if inside { close() }; inside = false }
            else if inside { if c.isASCII, c.isNumber { digits.append(c) } else if c == "," || c == " " { close() } else { inside = false } }
        }
        return out
    }
}

/// Reparte un límite de texto entre todas las páginas, para que un tema largo no deje fuera al resto.
enum StudyText {
    static func sample(_ pages: [String], limit: Int) -> String {
        let p = pages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !p.isEmpty else { return "" }
        if p.reduce(0, { $0 + $1.count }) <= limit { return p.joined(separator: "\n\n") }
        // Las páginas cortas entran enteras y lo que les sobra se lo reparten las largas.
        var left = limit, share = [Int](repeating: 0, count: p.count)
        for (k, i) in p.indices.sorted(by: { p[$0].count < p[$1].count }).enumerated() {
            share[i] = min(p[i].count, left / (p.count - k))
            left -= share[i]
        }
        return zip(p, share).map { String($0.prefix($1)) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

// MARK: - Índice

enum Headings {
    /// Título probable de una página: su primera línea con sentido.
    static func title(_ t: PageText) -> String? {
        for source in [t.typed, t.handwriting, t.pdf] {
            for l in source.split(whereSeparator: \.isNewline) {
                let s = l.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.filter(\.isLetter).count >= 3 { return s.count > 60 ? s.prefix(59).trimmingCharacters(in: .whitespaces) + "…" : s }
            }
        }
        return nil
    }
}
