import Foundation
import UIKit

/// IA que se ejecuta en el PC del usuario (carpeta `Servidor/`). Sin configurar, la app funciona igual.
final class Assistant: ObservableObject {
    static let shared = Assistant()

    enum Job: String, CaseIterable, Identifiable {
        case explicar, pista, revisar, resumir, preguntar, definir, traducir, corregir, formula, codigo, cronologia, mapa
        var id: String { rawValue }
        var name: String {
            switch self {
            case .explicar: return "Explicar"
            case .pista: return "Dame una pista"
            case .revisar: return "Buscar errores"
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
    struct Answer: Decodable { var texto: String; var lenguaje: String?; var cortado: Bool? }
    struct Progress: Decodable { var estado: String; var progreso: Double?; var texto: String?; var error: String? }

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
            c.timeoutIntervalForRequest = 420
            c.timeoutIntervalForResource = 3600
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

    func ask(_ job: Job, text: String, image: Data?, question: String = "", language: String = "es", target: String = "en") async throws -> Answer {
        var r = try request("preguntar")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: String] = ["tarea": job.rawValue, "texto": text, "pregunta": question, "idioma": language, "destino": target]
        if let image { body["imagen"] = image.base64EncodedString() }
        r.httpBody = try JSONEncoder().encode(body)
        let ready = r
        return try await reach {
            let (d, h) = try await session.data(for: ready)
            return try decode(Answer.self, d, h)
        }
    }

    /// Envía la grabación y espera el resultado. La transcripción sigue en el PC aunque se corte la conexión.
    func transcribe(_ file: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> String {
        struct Started: Decodable { var trabajo: String }
        var r = try request("transcribir")
        r.httpMethod = "POST"
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let ready = r
        let id = try await reach {
            let (d, h) = try await session.upload(for: ready, fromFile: file)
            return try decode(Started.self, d, h).trabajo
        }
        var lost = 0
        while true {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            do {
                let poll = try request("trabajo/" + id)
                let p: Progress = try await reach {
                    let (d, h) = try await session.data(for: poll)
                    return try decode(Progress.self, d, h)
                }
                lost = 0
                if p.estado == "listo" { return p.texto ?? "" }
                if p.estado == "error" { throw Failure(errorDescription: p.error ?? "No se ha podido transcribir.") }
                await progress(p.progreso ?? 0)
            } catch let e as Failure where e.errorDescription?.hasPrefix("No llego") == true {
                // Un corte breve de red no pierde el trabajo.
                lost += 1
                if lost > 15 { throw e }
            }
        }
    }
}
