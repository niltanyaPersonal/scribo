import Foundation

/// ZIP sin compresión (método «store»), escrito y leído en flujo. Se abre en cualquier ordenador,
/// así que las copias se pueden recuperar aunque la app deje de existir. PDF, JPEG y tinta ya van
/// comprimidos, por lo que comprimir de nuevo apenas ahorraría espacio.
enum ZipArchive {
    private static let chunk = 1 << 20

    static let table: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }
    static func crc(_ data: Data, _ seed: UInt32 = 0) -> UInt32 {
        var c = ~seed
        data.withUnsafeBytes { raw in for b in raw { c = table[Int((c ^ UInt32(b)) & 255)] ^ (c >> 8) } }
        return ~c
    }

    /// `files`: ruta dentro del ZIP → fichero en disco. `extra`: pequeños ficheros en memoria.
    static func create(at url: URL, files: [(path: String, url: URL)], extra: [(path: String, data: Data)] = []) throws {
        let fm = FileManager.default
        let partial = url.appendingPathExtension("partial")
        try? fm.removeItem(at: partial)
        guard fm.createFile(atPath: partial.path, contents: nil) else { throw StoreError.write(url.lastPathComponent) }
        let out = try FileHandle(forWritingTo: partial)
        var offset: UInt64 = 0
        var directory = Data()
        var count = 0

        func put(_ d: Data) throws { try out.write(contentsOf: d); offset += UInt64(d.count) }
        func entry(_ path: String, size: UInt64, crc: UInt32, body: () throws -> Void) throws {
            guard size < 0xFFFF_FFFF, offset + size < 0xFFFF_0000, count < 65_000 else { throw StoreError.tooLarge }
            let name = Data(path.utf8), start = UInt32(offset)
            var common = Data()
            // versión 2.0, bit 11 = nombres en UTF-8, método 0, fecha fija 1980-01-01
            for v: UInt16 in [20, 0x0800, 0, 0, 0x21] { common.le(v) }
            common.le(crc); common.le(UInt32(size)); common.le(UInt32(size))
            common.le(UInt16(name.count)); common.le(UInt16(0))
            var local = Data(); local.le(UInt32(0x0403_4B50)); local += common; local += name
            try put(local)
            try body()
            directory.le(UInt32(0x0201_4B50)); directory.le(UInt16(20)); directory += common
            for v: UInt16 in [0, 0, 0] { directory.le(v) }
            directory.le(UInt32(0)); directory.le(start); directory += name
            count += 1
        }

        do {
            for e in extra { try entry(e.path, size: UInt64(e.data.count), crc: crc(e.data)) { try put(e.data) } }
            for f in files {
                // Dos pasadas: una para el CRC y otra para copiar. Memoria constante.
                var c: UInt32 = 0, size: UInt64 = 0
                try read(f.url) { c = crc($0, c); size += UInt64($0.count) }
                try entry(f.path, size: size, crc: c) { try read(f.url) { try put($0) } }
            }
            let start = UInt32(offset), size = UInt32(directory.count)
            try put(directory)
            var end = Data(); end.le(UInt32(0x0605_4B50))
            for v: UInt16 in [0, 0, UInt16(count), UInt16(count)] { end.le(v) }
            end.le(size); end.le(start); end.le(UInt16(0))
            try put(end)
            try out.synchronize()
            try out.close()
            try? fm.removeItem(at: url)
            try fm.moveItem(at: partial, to: url)
        } catch {
            try? out.close()
            try? fm.removeItem(at: partial)
            throw error
        }
    }

    /// Extrae y verifica el CRC de cada fichero. Rechaza rutas que salgan de la carpeta destino.
    static func extract(_ url: URL, to folder: URL) throws {
        let fm = FileManager.default
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let total = try h.seekToEnd()
        guard total >= 22 else { throw StoreError.badArchive("fichero incompleto") }
        let tailSize = min(total, 65_557)
        try h.seek(toOffset: total - tailSize)
        let tail = Data(try h.read(upToCount: Int(tailSize)) ?? Data())
        guard let e = stride(from: tail.count - 22, through: 0, by: -1).first(where: { tail.u32($0) == 0x0605_4B50 }) else {
            throw StoreError.badArchive("no es un ZIP completo")
        }
        let count = Int(tail.u16(e + 10)), dirSize = Int(tail.u32(e + 12)), dirStart = UInt64(tail.u32(e + 16))
        guard dirStart + UInt64(dirSize) <= total else { throw StoreError.badArchive("índice fuera de rango") }
        try h.seek(toOffset: dirStart)
        let dir = Data(try h.read(upToCount: dirSize) ?? Data())
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= dir.count, dir.u32(p) == 0x0201_4B50 else { throw StoreError.badArchive("índice dañado") }
            let method = dir.u16(p + 10), sum = dir.u32(p + 16), size = UInt64(dir.u32(p + 24))
            let n = Int(dir.u16(p + 28)), x = Int(dir.u16(p + 30)), k = Int(dir.u16(p + 32)), start = UInt64(dir.u32(p + 42))
            guard p + 46 + n <= dir.count, let name = String(data: dir.subdata(in: p + 46..<p + 46 + n), encoding: .utf8) else {
                throw StoreError.badArchive("nombre ilegible")
            }
            p += 46 + n + x + k
            if name.hasSuffix("/") { continue }
            guard method == 0 else { throw StoreError.badArchive("se ha recomprimido con otro programa") }
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            guard !name.contains("\\"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw StoreError.badArchive("ruta no permitida")
            }
            try h.seek(toOffset: start)
            let local = Data(try h.read(upToCount: 30) ?? Data())
            guard local.count == 30, local.u32(0) == 0x0403_4B50 else { throw StoreError.badArchive("cabecera dañada") }
            try h.seek(toOffset: start + 30 + UInt64(local.u16(26)) + UInt64(local.u16(28)))

            let target = folder.appendingPathComponent(name)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: target.path, contents: nil) else { throw StoreError.write(name) }
            let out = try FileHandle(forWritingTo: target)
            defer { try? out.close() }
            var left = size, c: UInt32 = 0
            while left > 0 {
                guard let d = try h.read(upToCount: Int(min(left, UInt64(chunk)))), !d.isEmpty else {
                    throw StoreError.badArchive("datos incompletos")
                }
                c = crc(d, c)
                try out.write(contentsOf: d)
                left -= UInt64(d.count)
            }
            guard c == sum else { throw StoreError.badArchive("«\(name)» está dañado") }
        }
    }

    private static func read(_ url: URL, _ body: (Data) throws -> Void) throws {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        while let d = try h.read(upToCount: chunk), !d.isEmpty { try body(d) }
    }
}

private extension Data {
    mutating func le(_ v: UInt16) { append(UInt8(v & 255)); append(UInt8(v >> 8)) }
    mutating func le(_ v: UInt32) { le(UInt16(v & 0xFFFF)); le(UInt16(v >> 16)) }
    func u16(_ i: Int) -> UInt16 { UInt16(self[startIndex + i]) | UInt16(self[startIndex + i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
}
