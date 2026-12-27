import CryptoKit
import Foundation
import UIKit

/// IA que se ejecuta en el PC del usuario (carpeta `Servidor/`). Sin configurar, la app funciona igual.
final class Assistant: ObservableObject {
    static let shared = Assistant()

    enum Job: String, CaseIterable, Identifiable {
        case explicar, pista, revisar, resolver, resumir, preguntar, definir, traducir, corregir, formula, codigo, cronologia, mapa
        // Con pantalla propia en Estudiar.
        case asignatura, tarjetas, examen, calificar, resumen
        case ayudaPista = "ayuda_pista", ayudaPaso = "ayuda_paso", ayudaIdea = "ayuda_idea"
        var id: String { rawValue }
        var name: String {
            switch self {
            case .explicar: return "Explicar"
            case .pista: return "Dame una pista"
            case .revisar: return "Buscar errores"
            case .resolver: return "Resolver paso a paso"
            case .asignatura: return "Preguntar a los apuntes"
            case .tarjetas: return "Crear tarjetas"
            case .examen: return "Preparar examen"
            case .calificar: return "Corregir examen"
            case .resumen: return "Resumen de asignatura"
            case .ayudaPista, .ayudaPaso, .ayudaIdea: return "Ayuda del examen"
            case .resumir: return "Resumir"
            case .preguntar: return "Preguntar"
            case .definir: return "Definir"
            case .traducir: return "Traducir"
            case .corregir: return "Corregir texto"
            case .formula: return "Fórmula a limpio"
            case .codigo: return "Código a limpio"
            case .cronologia: return "Línea de tiempo"
            case .mapa: return "Mapa conceptual"
            }
        }
        var symbol: String {
            switch self {
            case .explicar: return "lightbulb"
            case .pista: return "questionmark.bubble"
            case .revisar: return "checkmark.magnifyingglass"
            case .resolver: return "list.number"
            case .asignatura: return "books.vertical"
            case .tarjetas: return "rectangle.on.rectangle.angled"
            case .examen, .calificar: return "checklist"
            case .resumen: return "doc.text"
            case .ayudaPista, .ayudaPaso, .ayudaIdea: return "lifepreserver"
            case .resumir: return "text.append"
            case .preguntar: return "bubble.left.and.text.bubble.right"
            case .definir: return "character.book.closed"
            case .traducir: return "translate"
            case .corregir: return "textformat.abc.dottedunderline"
            case .formula: return "x.squareroot"
            case .codigo: return "chevron.left.forwardslash.chevron.right"
            case .cronologia: return "calendar.day.timeline.left"
            case .mapa: return "point.3.connected.trianglepath.dotted"
            }
        }
    }

    struct Failure: LocalizedError { var errorDescription: String? }
    private struct Bad: Decodable { var error: String }
    struct Answer: Decodable { var texto: String; var lenguaje: String?; var cortado: Bool?; var datos: [Item]? }
    /// Tarjeta, pregunta de examen o corrección, según el encargo.
    struct Item: Decodable, Equatable {
        var pregunta: String?, respuesta: String?, pagina: Int?
        var enunciado: String?, solucion: String?, tema: String?, puntos: Double?
        var nota: Double?, comentario: String?
    }
    struct Progress: Decodable { var estado: String; var progreso: Double?; var texto: String?; var error: String?; var respuesta: Answer? }

    // Aparte de las preferencias: no deben viajar en ninguna copia.
    @Published var address: String { didSet { UserDefaults.standard.set(address, forKey: "ia.address") } }
    @Published var code: String { didSet { UserDefaults.standard.set(code, forKey: "ia.code") } }
    var isConfigured: Bool { Self.base(address) != nil && !code.trimmingCharacters(in: .whitespaces).isEmpty }

    private let session: URLSession

    init(session: URLSession? = nil) {
        address = UserDefaults.standard.string(forKey: "ia.address") ?? ""
        code = UserDefaults.standard.string(forKey: "ia.code") ?? ""
        if let session { self.session = session } else {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 60
            c.timeoutIntervalForResource = 7200
            self.session = URLSession(configuration: c)
        }
    }

    /// Acepta «mi-pc», «mi-pc.red.ts.net», «100.x.y.z» o una URL completa.
    static func base(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty else { return nil }
        if !t.contains("://") { t = "http://" + t }
        guard var c = URLComponents(string: t), let host = c.host, !host.isEmpty, c.scheme == "http" || c.scheme == "https" else { return nil }
        if c.port == nil, c.scheme == "http" { c.port = 11500 }
        c.path = ""
        c.query = nil
        return c.url
    }

    private func request(_ path: String) throws -> URLRequest {
        guard let b = Self.base(address), isConfigured else { throw Failure(errorDescription: "Configura antes la IA en Ajustes → IA en tu PC.") }
        var r = URLRequest(url: b.appendingPathComponent(path))
        r.setValue("Bearer " + code.trimmingCharacters(in: .whitespaces).lowercased(), forHTTPHeaderField: "Authorization")
        return r
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data, _ response: URLResponse) throws -> T {
        guard let h = response as? HTTPURLResponse, h.statusCode == 200 else {
            throw Failure(errorDescription: (try? JSONDecoder().decode(Bad.self, from: data))?.error ?? "El PC ha dado una respuesta que no entiendo.")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func reach<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw Failure(errorDescription: e.code == .timedOut ? "La IA ha tardado demasiado en responder." :
                "No llego a tu PC. Comprueba que está encendido, con la IA de Scribo abierta, y que Tailscale está conectado en los dos.")
        }
    }

    /// Nombre del modelo si todo está listo.
    func check() async throws -> String {
        struct Health: Decodable { var ok: Bool; var modelo: String }
        var r = try request("salud")
        r.timeoutInterval = 12
        let ready = r
        return try await reach {
            let (d, h) = try await session.data(for: ready)
            let v = try decode(Health.self, d, h)
            guard v.ok else { throw Failure(errorDescription: "Llego al PC, pero Ollama no está listo.") }
            return v.modelo
        }
    }

    /// La respuesta se prepara en el PC aunque se cambie de app o se corte la red: aquí solo se recoge.
    func ask(_ job: Job, text: String, image: Data? = nil, more: [Data] = [], question: String = "", language: String = "es", target: String = "en", count: Int = 8) async throws -> Answer {
        var r = try request("encargar")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: String] = ["tarea": job.rawValue, "texto": text, "pregunta": question, "idioma": language, "destino": target, "cantidad": String(count)]
        if let image { body["imagen"] = image.base64EncodedString() }
        for (n, d) in more.prefix(2).enumerated() { body["imagen\(n + 2)"] = d.base64EncodedString() }
        r.httpBody = try JSONEncoder().encode(body)
        let ready = r
        let id = try await reach {
            let (d, h) = try await session.data(for: ready)
            return try decode(Started.self, d, h).trabajo
        }
        do {
            let p = try await wait(id, every: 0.6) { _ in }
            guard let a = p.respuesta else { throw Failure(errorDescription: "El PC ha dado una respuesta que no entiendo.") }
            return a
        } catch is CancellationError {
            // Que el PC deje de trabajar en algo que ya no interesa.
            if var c = try? request("cancelar/" + id) {
                c.httpMethod = "POST"
                c.httpBody = Data("{}".utf8)
                session.dataTask(with: c).resume()
            }
            throw CancellationError()
        }
    }

    // MARK: Simulacros

    /// Todo lo que el PC necesita para preparar un simulacro sin el iPad delante.
    struct ExamOrder: Encodable {
        struct Sheet: Encodable { var doc: String, pagina: String, texto: String }
        struct Known: Codable { var tema: String, contenido: String, pagina: String }
        struct Part: Encodable { var clave: String, practica: Bool, hojas: [Sheet], temas: [Known]? }
        struct Exercise: Codable { var titulo: String, tipo: String, puntos: Double, apartados: Int, descripcion: String, temas: String }
        var partes: [Part], idioma: String, deseo: String, cantidad: Int, formato: String?, estructura: [Exercise], vistos: [String]
    }
    struct ExamResult: Decodable {
        struct Question: Decodable { var enunciado: String, solucion: String, tema: String, puntos: Double, doc: String?, pagina: String?, dudosa: Bool }
        var preguntas: [Question], estructura: [ExamOrder.Exercise]?, minutos: Int, cubiertos: [String], leido: [String: [ExamOrder.Known]], aviso: String
    }
    struct ExamProgress: Decodable { var estado: String; var progreso: Double?; var texto: String?; var error: String?; var examen: ExamResult? }
    /// El PC no contesta ahora, pero el encargo sigue allí.
    struct Unreachable: Error {}

    func order(_ e: ExamOrder) async throws -> String {
        var r = try request("examen")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(e)
        let ready = r
        return try await reach {
            let (d, h) = try await session.data(for: ready)
            if (h as? HTTPURLResponse)?.statusCode == 404 { throw Failure(errorDescription: "El PC tiene abierta una versión anterior. Cierra allí la ventana de la IA de Scribo y vuelve a abrirla.") }
            return try decode(Started.self, d, h).trabajo
        }
    }

    /// `nil` si el PC ya no tiene ese encargo.
    func orderProgress(_ id: String) async throws -> ExamProgress? {
        var r = try request("examen/" + id)
        r.timeoutInterval = 15
        let ready = r
        do {
            let (d, h) = try await session.data(for: ready)
            if (h as? HTTPURLResponse)?.statusCode == 404 { return nil }
            return try decode(ExamProgress.self, d, h)
        } catch is URLError { throw Unreachable() }
    }

    func cancelOrder(_ id: String) {
        guard var c = try? request("cancelar/" + id) else { return }
        c.httpMethod = "POST"
        c.httpBody = Data("{}".utf8)
        session.dataTask(with: c).resume()
    }

    /// Envía la grabación y espera el resultado. La transcripción sigue en el PC aunque se corte la conexión.
    func transcribe(_ file: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> String {
        var r = try request("transcribir")
        r.httpMethod = "POST"
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let ready = r
        let id = try await reach {
            let (d, h) = try await session.upload(for: ready, fromFile: file)
            return try decode(Started.self, d, h).trabajo
        }
        return try await wait(id, every: 2, progress: progress).texto ?? ""
    }

    private struct Started: Decodable { var trabajo: String }

    private func wait(_ id: String, every seconds: Double, progress: @escaping @MainActor (Double) -> Void) async throws -> Progress {
        var failures = 0
        while true {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            var poll = try request("trabajo/" + id)
            poll.timeoutInterval = 15
            let ready = poll
            do {
                let (d, h) = try await session.data(for: ready)
                let p = try decode(Progress.self, d, h)
                failures = 0
                if p.estado == "listo" { return p }
                if p.estado == "error" { throw Failure(errorDescription: p.error ?? "El PC no ha podido terminar.") }
                await progress(p.progreso ?? 0)
            } catch let e as URLError {
                if e.code == .cancelled || Task.isCancelled { throw CancellationError() }
                // Un corte breve o cambiar de app no pierde el trabajo. Se cuentan intentos, no tiempo: con la app suspendida no corre.
                failures += 1
                if failures > 30 { return try await reach { throw e } }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    // MARK: Carpetas del PC

    struct PCFile: Decodable, Hashable, Identifiable { var id: String; var ruta: [String]; var bytes: Int; var version: String; var ext: String }
    struct PCFolder: Decodable { var nombre: String; var existe: Bool; var archivos: [PCFile]; var omitidos: Int }

    func folders() async throws -> [PCFolder] {
        struct List: Decodable { var carpetas: [PCFolder] }
        var r = try request("carpetas")
        r.timeoutInterval = 30
        let ready = r
        return try await reach {
            let (d, h) = try await session.data(for: ready)
            if (h as? HTTPURLResponse)?.statusCode == 404 { throw Failure(errorDescription: "El PC tiene abierta una versión anterior. Cierra allí la ventana de la IA de Scribo y vuelve a abrirla.") }
            return try decode(List.self, d, h).carpetas
        }
    }

    /// Los Word y PowerPoint llegan convertidos en PDF; la conversión puede tardar.
    func file(_ f: PCFile) async throws -> URL {
        var r = try request("archivo/" + f.id)
        r.timeoutInterval = 400
        let ready = r
        return try await reach {
            let (tmp, h) = try await session.download(for: ready)
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard (h as? HTTPURLResponse)?.statusCode == 200 else {
                throw Failure(errorDescription: (try? JSONDecoder().decode(Bad.self, from: Data(contentsOf: tmp)))?.error ?? "El PC no ha podido enviar el archivo.")
            }
            let out = try URL.temporary(named: ((f.ruta.last ?? "Archivo") as NSString).deletingPathExtension + "." + f.ext)
            try FileManager.default.moveItem(at: tmp, to: out)
            return out
        }
    }

    // MARK: Copias en el PC

    struct Copy: Decodable, Identifiable, Hashable { var nombre: String; var bytes: Int; var id: String { nombre } }
    struct Saved: Decodable { var nombre: String; var cuadernos: Int }

    func copies() async throws -> [Copy] {
        struct List: Decodable { var copias: [Copy] }
        var r = try request("copias")
        r.timeoutInterval = 12
        let ready = r
        return try await reach { let (d, h) = try await session.data(for: ready); return try decode(List.self, d, h).copias }
    }

    /// El PC comprueba la huella y que el ZIP se abre antes de darla por buena.
    func upload(_ zip: URL, cellular: Bool) async throws -> Saved {
        var r = try request("copia")
        r.httpMethod = "POST"
        r.allowsExpensiveNetworkAccess = cellular
        r.timeoutInterval = 300
        r.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        r.setValue(try await Task.detached(priority: .utility) { try Self.sha256(zip) }.value, forHTTPHeaderField: "X-Huella")
        let ready = r
        return try await reach { let (d, h) = try await session.upload(for: ready, fromFile: zip); return try decode(Saved.self, d, h) }
    }

    func download(_ c: Copy) async throws -> URL {
        let r = try request("copia/" + c.nombre)
        return try await reach {
            let (tmp, h) = try await session.download(for: r)
            guard (h as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(errorDescription: "Esa copia ya no está en el PC.") }
            let out = try URL.temporary(named: c.nombre)
            try FileManager.default.moveItem(at: tmp, to: out)
            return out
        }
    }

    static func sha256(_ url: URL) throws -> String {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        var h = SHA256()
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let d = try f.read(upToCount: 1 << 20), !d.isEmpty else { return false }
            h.update(data: d)
            return true
        }) {}
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
