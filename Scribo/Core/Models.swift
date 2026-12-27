import Foundation

struct RGBA: Codable, Hashable {
    var r: Double, g: Double, b: Double, a: Double = 1

    init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }

    init(hex: UInt32, a: Double = 1) {
        self.init(r: Double((hex >> 16) & 255) / 255, g: Double((hex >> 8) & 255) / 255, b: Double(hex & 255) / 255, a: a)
    }

    func with(alpha: Double) -> RGBA { RGBA(r: r, g: g, b: b, a: alpha) }
    /// Mismo color sin tener en cuenta la opacidad (con tolerancia de redondeo de 8 bits).
    func sameColor(as o: RGBA) -> Bool { abs(r - o.r) < 0.004 && abs(g - o.g) < 0.004 && abs(b - o.b) < 0.004 }
    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    static let ink = RGBA(hex: 0x1B1D22)
    static let white = RGBA(hex: 0xFFFFFF)
    static let rule = RGBA(hex: 0xB9C4D0)
}

// MARK: - Páginas

/// Referencia a una página de un fichero guardado en `assets/` del cuaderno (PDF o imagen).
struct AssetPage: Codable, Hashable {
    var asset: String
    var index: Int = 0
}

enum PaperKind: String, Codable, CaseIterable, Identifiable {
    case blank, lines, grid, dots, millimeter, cornell, weekly, staff, math, custom
    var id: String { rawValue }
    var name: String {
        switch self {
        case .blank: return "Blanco"
        case .lines: return "Líneas finas"
        case .grid: return "Cuadrícula"
        case .dots: return "Puntos"
        case .millimeter: return "Milimetrado"
        case .cornell: return "Cornell"
        case .weekly: return "Agenda semanal"
        case .staff: return "Pentagrama"
        case .math: return "Matemáticas"
        case .custom: return "Propia"
        }
    }
}

struct PageTemplate: Codable, Hashable {
    var kind: PaperKind = .lines
    /// Separación entre líneas en puntos (1 pt = 1/72 de pulgada).
    var spacing: CGFloat = 24
    var margin: CGFloat = 56
    var paper: RGBA = .white
    var rule: RGBA = .rule
    /// Solo para plantillas propias importadas.
    var custom: AssetPage?
}

struct PageInfo: Codable, Equatable, Identifiable {
    var id = UUID()
    var size: CGSize = PaperSize.a4.size
    var template = PageTemplate()
    /// Página del PDF importado que hace de fondo. El fichero original nunca se modifica.
    var pdf: AssetPage?
    var bookmarked = false
}

enum PaperSize: String, Codable, CaseIterable, Identifiable {
    case a4, a5, letter, ipad, square
    var id: String { rawValue }
    var size: CGSize {
        switch self {
        case .a4: return CGSize(width: 595, height: 842)
        case .a5: return CGSize(width: 420, height: 595)
        case .letter: return CGSize(width: 612, height: 792)
        case .ipad: return CGSize(width: 620, height: 826)
        case .square: return CGSize(width: 640, height: 640)
        }
    }
    var name: String {
        switch self {
        case .a4: return "A4"
        case .a5: return "A5"
        case .letter: return "Carta"
        case .ipad: return "Pantalla iPad"
        case .square: return "Cuadrado"
        }
    }
}

struct DeletedPage: Codable, Equatable, Identifiable {
    var info: PageInfo
    var index: Int
    var date: Date
    var id: UUID { info.id }
}

/// Audio de una clase, guardado en `assets/`.
struct Recording: Codable, Equatable, Identifiable {
    var id = UUID()
    var asset: String
    var name: String
    var date = Date()
    var seconds: Double = 0
    var transcript: String?
}

// MARK: - Cuadernos

struct Cover: Codable, Hashable {
    var style: Int = 0
    var color = RGBA(hex: 0x2F5D62)
    /// Usar la miniatura de la primera página como portada.
    var firstPage = false
}

enum PageFlow: String, Codable, CaseIterable { case continuous, paged }

struct OriginalFile: Codable, Hashable {
    var asset: String
    var name: String
}

struct NotebookDocument: Codable, Equatable, Identifiable {
    static let currentSchema = 1

    var schema = NotebookDocument.currentSchema
    var id = UUID()
    var title: String
    var created = Date()
    var modified = Date()
    /// Cambia en cada guardado; la sincronización compara revisiones, no fechas.
    var revision = UUID()
    var folderID: UUID?
    var tags: [String] = []
    var favorite = false
    var trashedAt: Date?
    var cover = Cover()
    var flow = PageFlow.continuous
    var pages: [PageInfo] = []
    var deletedPages: [DeletedPage] = []
    var originals: [OriginalFile] = []
    /// Opcional para que los cuadernos anteriores se sigan leyendo.
    var recordings: [Recording]?
    /// De dónde se importó y en qué versión, para no traer dos veces el mismo archivo.
    var source: String?

    mutating func touch(_ now: Date = Date()) {
        modified = now
        revision = UUID()
    }

    // Operaciones de página: puras y probadas; la interfaz solo las invoca.

    mutating func insertPages(_ new: [PageInfo], at index: Int) {
        pages.insert(contentsOf: new, at: max(0, min(index, pages.count)))
    }

    /// Mueve la página a la papelera de páginas. Un cuaderno siempre conserva al menos una.
    @discardableResult
    mutating func deletePage(_ id: UUID, now: Date = Date()) -> Bool {
        guard pages.count > 1, let i = pages.firstIndex(where: { $0.id == id }) else { return false }
        deletedPages.append(DeletedPage(info: pages.remove(at: i), index: i, date: now))
        return true
    }

    mutating func restorePage(_ id: UUID) {
        guard let i = deletedPages.firstIndex(where: { $0.id == id }) else { return }
        let page = deletedPages.remove(at: i)
        insertPages([page.info], at: page.index)
    }

    /// Coloca `id` en la posición que ocupa `target`.
    mutating func movePage(_ id: UUID, to target: UUID) {
        guard id != target,
              let from = pages.firstIndex(where: { $0.id == id }),
              let to = pages.firstIndex(where: { $0.id == target }) else { return }
        let page = pages.remove(at: from)
        pages.insert(page, at: to)
    }
}

struct Folder: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var parentID: UUID?
}

extension Array where Element == Folder {
    /// Hijos directos, ordenados por nombre.
    func children(of parent: UUID?) -> [Folder] {
        filter { $0.parentID == parent }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// La carpeta y todas las que contiene. Tolera ciclos en datos dañados.
    func descendants(of id: UUID) -> Set<UUID> {
        var seen: Set<UUID> = [id]
        var queue = [id]
        while let next = queue.popLast() {
            for f in self where f.parentID == next && !seen.contains(f.id) { seen.insert(f.id); queue.append(f.id) }
        }
        return seen
    }

    /// De la raíz hasta la carpeta indicada.
    func path(to id: UUID?) -> [Folder] {
        var out: [Folder] = []
        var current = id
        while let c = current, let f = first(where: { $0.id == c }), !out.contains(f) {
            out.insert(f, at: 0)
            current = f.parentID
        }
        return out
    }
}

// MARK: - Contenido de una página

struct TextContent: Codable, Hashable {
    enum Align: Int, Codable, CaseIterable { case left, center, right }
    var text = ""
    /// Vacío = fuente del sistema.
    var font = ""
    var size: CGFloat = 18
    var color = RGBA.ink
    var bold = false
    var italic = false
    var align = Align.left
}

struct ImageContent: Codable, Equatable {
    var asset: String
    /// Recorte en coordenadas 0…1 de la imagen; no destruye el original.
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
}

enum ShapeKind: String, Codable, CaseIterable, Identifiable {
    case line, arrow, rectangle, ellipse, circle, triangle
    var id: String { rawValue }
    var isLinear: Bool { self == .line || self == .arrow }
}

/// Líneas y flechas van de izquierda a derecha en el eje horizontal local; la dirección la da `rotation`.
struct ShapeContent: Codable, Hashable {
    var kind: ShapeKind
    var stroke = RGBA.ink
    var lineWidth: CGFloat = 2
    var fill: RGBA?
}

/// Trazos y elementos agrupados. Las coordenadas internas van de (0,0) a `naturalSize`.
struct GroupContent: Codable, Equatable {
    var naturalSize: CGSize
    var ink: Data
    var children: [PageElement]
}

struct PageElement: Codable, Equatable, Identifiable {
    enum Kind: Codable, Equatable {
        case text(TextContent)
        case image(ImageContent)
        case shape(ShapeContent)
        case group(GroupContent)
        case smart(SmartContent)
    }

    var id = UUID()
    var center: CGPoint
    var size: CGSize
    var rotation: CGFloat = 0
    var locked = false
    /// Por encima o por debajo de la capa de tinta.
    var aboveInk = false
    var kind: Kind

    var corners: [CGPoint] {
        let t = Similarity(scale: 1, rotation: rotation, tx: center.x, ty: center.y)
        let w = size.width / 2, h = size.height / 2
        return [CGPoint(x: -w, y: -h), CGPoint(x: w, y: -h), CGPoint(x: w, y: h), CGPoint(x: -w, y: h)].map(t.apply)
    }

    var bounds: CGRect { CGRect.bounding(corners) ?? .zero }

    func contains(_ p: CGPoint, tolerance: CGFloat = 0) -> Bool {
        let c = cos(-rotation), s = sin(-rotation), d = p - center
        let local = CGPoint(x: c * d.x - s * d.y, y: s * d.x + c * d.y)
        return abs(local.x) <= size.width / 2 + tolerance && abs(local.y) <= size.height / 2 + tolerance
    }

    func applying(_ t: Similarity) -> PageElement {
        var e = self
        e.center = t.apply(center)
        e.size = size * t.scale
        e.rotation += t.rotation
        switch kind {
        case .text(var c): c.size *= t.scale; e.kind = .text(c)
        case .shape(var c): c.lineWidth *= t.scale; e.kind = .shape(c)
        case .image, .group, .smart: break
        }
        return e
    }

    /// Copia con identificadores nuevos (también los de los hijos de un grupo).
    func duplicated() -> PageElement {
        var e = self
        e.id = UUID()
        if case .group(var g) = kind { g.children = g.children.map { $0.duplicated() }; e.kind = .group(g) }
        return e
    }

    /// Nombres de los ficheros de `assets/` que necesita este elemento.
    var assets: Set<String> {
        switch kind {
        case .image(let c): return [c.asset]
        case .group(let g): return g.children.reduce(into: []) { $0.formUnion($1.assets) }
        case .text, .shape, .smart: return []
        }
    }

    var plainText: String {
        switch kind {
        case .text(let c): return c.text
        case .group(let g): return g.children.map(\.plainText).filter { !$0.isEmpty }.joined(separator: "\n")
        case .smart(let s): return s.plainText
        case .image, .shape: return ""
        }
    }

    /// De coordenadas internas del grupo a coordenadas de página.
    func groupTransform(_ g: GroupContent) -> Similarity {
        let k = g.naturalSize.width > 0 ? size.width / g.naturalSize.width : 1
        let mid = Similarity(scale: k, rotation: rotation)
            .apply(CGPoint(x: g.naturalSize.width / 2, y: g.naturalSize.height / 2))
        return Similarity(scale: k, rotation: rotation, tx: center.x - mid.x, ty: center.y - mid.y)
    }
}

/// Lo que se guarda en disco por página. `drawing` es `PKDrawing.dataRepresentation()`.
struct PageContent: Codable, Equatable {
    var drawing = Data()
    var elements: [PageElement] = []
}

enum ZOrder { case front, back, aboveInk, belowInk }

extension Array where Element == PageElement {
    mutating func reorder(_ ids: Set<UUID>, _ order: ZOrder) {
        var picked = filter { ids.contains($0.id) }
        let rest = filter { !ids.contains($0.id) }
        switch order {
        case .front: self = rest + picked
        case .back: self = picked + rest
        case .aboveInk, .belowInk:
            for i in picked.indices { picked[i].aboveInk = order == .aboveInk }
            self = order == .aboveInk ? rest + picked : picked + rest
        }
    }
}
