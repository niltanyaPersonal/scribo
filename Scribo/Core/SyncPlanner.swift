import Foundation

/// Decide qué hacer con cada cuaderno comparando la revisión local, la remota y la última
/// sincronizada. Nunca descarta trabajo: si ambos lados cambiaron, se conservan los dos.
enum SyncPlanner {
    enum Action: Equatable {
        case upload(UUID)
        case download(UUID, revision: UUID)
        /// Importar la versión remota como copia y luego subir la local.
        case conflict(UUID, revision: UUID)
    }

    /// - Parameters:
    ///   - ignored: cuadernos eliminados aquí definitivamente; no se vuelven a descargar.
    static func plan(local: [UUID: UUID], remote: [UUID: UUID], base: [UUID: UUID], ignored: Set<UUID> = []) -> [Action] {
        Set(local.keys).union(remote.keys).sorted { $0.uuidString < $1.uuidString }.compactMap { id in
            switch (local[id], remote[id]) {
            case (nil, let r?): return ignored.contains(id) ? nil : .download(id, revision: r)
            case (_?, nil): return .upload(id)
            case (let l?, let r?):
                if l == r { return nil }
                if base[id] == r { return .upload(id) }
                if base[id] == l { return .download(id, revision: r) }
                return .conflict(id, revision: r)
            case (nil, nil): return nil
            }
        }
    }

    // El nombre lleva la revisión: basta con listar la carpeta para conocer el estado remoto.

    private static let ext = ".scribo"

    static func fileName(_ id: UUID, _ revision: UUID) -> String { "\(id.uuidString)_\(revision.uuidString)\(ext)" }

    static func parse(_ name: String) -> (id: UUID, revision: UUID)? {
        // iCloud Drive muestra lo no descargado como «.nombre.icloud».
        var n = name
        if n.hasPrefix("."), n.hasSuffix(".icloud") { n = String(n.dropFirst().dropLast(7)) }
        guard n.hasSuffix(ext) else { return nil }
        let parts = n.dropLast(ext.count).split(separator: "_")
        guard parts.count == 2, let a = UUID(uuidString: String(parts[0])), let b = UUID(uuidString: String(parts[1])) else { return nil }
        return (a, b)
    }
}
