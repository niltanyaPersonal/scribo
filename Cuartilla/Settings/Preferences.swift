import SwiftUI
import UIKit

enum EditorTool: Codable, Hashable {
    case ink(InkKind), eraser, lasso, shape, text

    var id: String {
        switch self {
        case .ink(let k): return k.rawValue
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .shape: return "shape"
        case .text: return "text"
        }
    }
    var name: String {
        switch self {
        case .ink(let k): return k.name
        case .eraser: return "Borrador"
        case .lasso: return "Lazo"
        case .shape: return "Formas"
        case .text: return "Texto"
        }
    }
    var symbol: String {
        switch self {
        case .ink(let k): return k.symbol
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .shape: return "square.on.circle"
        case .text: return "character.textbox"
        }
    }
    /// Las dibuja PencilKit; el resto usa la capa de interacción propia.
    var usesCanvas: Bool {
        switch self {
        case .ink, .eraser: return true
        case .lasso, .shape, .text: return false
        }
    }
    static let all: [EditorTool] = InkKind.allCases.map(EditorTool.ink) + [.eraser, .lasso, .shape, .text]
}

enum ToolbarEdge: String, Codable, CaseIterable, Identifiable {
    case top, bottom, left, right
    var id: String { rawValue }
    var name: String { ["top": "Arriba", "bottom": "Abajo", "left": "Izquierda", "right": "Derecha"][rawValue] ?? rawValue }
    var isVertical: Bool { self == .left || self == .right }
}

enum PencilAction: String, Codable, CaseIterable, Identifiable {
    case system, eraser, previous, undo, lasso, none
    var id: String { rawValue }
    var name: String {
        switch self {
        case .system: return "Según Ajustes del iPad"
        case .eraser: return "Alternar borrador"
        case .previous: return "Herramienta anterior"
        case .undo: return "Deshacer"
        case .lasso: return "Lazo"
        case .none: return "Nada"
        }
    }
}

enum Appearance: String, Codable, CaseIterable { case system, light, dark }

struct Preferences: Codable, Equatable {
    var appearance = Appearance.system
    var fingerDraws = false
    var leftHanded = false
    var holdForShape = true
    var tapToUndo = true
    var doubleTap = PencilAction.system
    var squeeze = PencilAction.system
    var toolbar = ToolbarEdge.top
    var hiddenTools: Set<String> = []
    var tool = EditorTool.ink(.ballpoint)
    var inks: [String: InkStyle] = [:]
    var eraserPartial = false
    var eraserWidth: CGFloat = 14
    var lassoRectangle = false
    var shape = ShapeContent(kind: .rectangle)
    var text = TextContent()
    var favorites: [RGBA] = [.ink, RGBA(hex: 0x1F4FA8), RGBA(hex: 0xC2362F), RGBA(hex: 0x2E7D4F), RGBA(hex: 0xE08A1E), RGBA(hex: 0x7A4FB5), RGBA(hex: 0xFFD84D)]
    var recents: [RecentTool] = []
    var template = PageTemplate()
    var paperSize = PaperSize.a4
    var recognize = true
    /// Orden de preferencia para el reconocimiento.
    var languages = ["es", "ca", "en"]

    struct RecentTool: Codable, Hashable { var kind: InkKind; var style: InkStyle }

    func style(_ k: InkKind) -> InkStyle { inks[k.rawValue] ?? k.defaultStyle }

    mutating func remember(_ kind: InkKind) {
        let r = RecentTool(kind: kind, style: style(kind))
        recents.removeAll { $0 == r }
        recents.insert(r, at: 0)
        if recents.count > 6 { recents.removeLast(recents.count - 6) }
    }
}

@MainActor
final class PreferencesStore: ObservableObject {
    static let shared = PreferencesStore()
    private static let key = "preferences.v1"

    @Published var value: Preferences {
        didSet {
            guard value != oldValue, let d = try? JSONEncoder().encode(value) else { return }
            UserDefaults.standard.set(d, forKey: Self.key)
        }
    }

    private init() {
        value = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) } ?? Preferences()
    }

    var colorScheme: ColorScheme? {
        switch value.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
