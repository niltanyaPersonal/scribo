import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(WASILibc)
import WASILibc
#endif

enum StoreError: LocalizedError, Equatable {
    case write(String)
    case unreadable(String)
    case newerVersion
    case badArchive(String)
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .write(let f): return "No se ha podido guardar «\(f)». Comprueba el espacio libre del iPad."
        case .unreadable(let f): return "«\(f)» está dañado y no hay ninguna copia anterior legible."
        case .newerVersion: return "Este cuaderno se creó con una versión más nueva de la app."
        case .badArchive(let why): return "La copia no es válida: \(why)"
        case .tooLarge: return "La copia supera los 4 GB que admite el formato. Exporta los cuadernos por separado."
        }
    }
}

/// Escritura a prueba de cortes. En todo momento hay en disco una versión completa:
/// 1. se escribe `x.new` entero y se fuerza a disco;
/// 2. `x` pasa a ser `x.bak`;
/// 3. `x.new` pasa a ser `x`.
/// La lectura prueba `x`, `x.new` y `x.bak`, en ese orden, y se queda con la primera que se decodifica.
enum SafeFile {
    static func write(_ data: Data, to url: URL) throws {
        let new = url.appendingPathExtension("new"), bak = url.appendingPathExtension("bak")
        do {
            try data.write(to: new)
            let handle = try FileHandle(forUpdating: new)
            try handle.synchronize()
            try handle.close()
        } catch {
            throw StoreError.write(url.lastPathComponent)
        }
        if FileManager.default.fileExists(atPath: url.path), rename(url.path, bak.path) != 0 {
            throw StoreError.write(url.lastPathComponent)
        }
        guard rename(new.path, url.path) == 0 else { throw StoreError.write(url.lastPathComponent) }
    }

    /// `nil` si el fichero no ha existido nunca; lanza si existe pero ninguna versión es legible.
    static func read<T>(_ url: URL, decode: (Data) throws -> T) throws -> T? {
        let candidates = [url, url.appendingPathExtension("new"), url.appendingPathExtension("bak")]
        var found = false
        var failure: Error?
        for c in candidates where FileManager.default.fileExists(atPath: c.path) {
            found = true
            do { return try decode(Data(contentsOf: c)) } catch { failure = failure ?? error }
        }
        if let failure, failure as? StoreError == .newerVersion { throw failure }
        if found { throw StoreError.unreadable(url.lastPathComponent) }
        return nil
    }

    static func remove(_ url: URL) {
        for u in [url, url.appendingPathExtension("new"), url.appendingPathExtension("bak")] {
            try? FileManager.default.removeItem(at: u)
        }
    }
}
