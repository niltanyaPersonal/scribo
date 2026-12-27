import PencilKit
import SwiftUI

/// Estado de la interfaz del editor. Las órdenes se delegan en el controlador.
@MainActor
final class EditorModel: ObservableObject {
    let session: DocumentSession
    let prefs = PreferencesStore.shared
    weak var controller: EditorViewController?

    @Published private(set) var tool: EditorTool
    @Published var readOnly = false { didSet { controller?.toolChanged() } }
    @Published var ruler = false { didSet { controller?.toolChanged() } }
    /// Endereza cada figura nada más dibujarla.
    @Published var diagram = false
    @Published var magnifier = false { didSet { controller?.setMagnifier(magnifier) } }
    @Published var pageIndex = 0
    @Published var chromeHidden = false
    @Published var selection: SelectionInfo?
    /// Texto en edición; `nil` si no se está escribiendo ningún cuadro.
    @Published var editingText: TextContent?
    @Published var notice: String?
    /// Aviso breve que se quita solo.
    @Published var hint: String?
    private var previousTool = EditorTool.eraser

    struct SelectionInfo: Equatable {
        var count = 0
        var hasInk = false, hasElements = false
        var locked = false, group = false, image = false, text = false, smart = false, link = false
    }

    init(session: DocumentSession) {
        self.session = session
        tool = PreferencesStore.shared.value.tool
    }

    var currentPage: PageInfo? {
        let p = session.document.pages
        return p.indices.contains(pageIndex) ? p[pageIndex] : p.last
    }

    func select(_ t: EditorTool) {
        guard t != tool else { return }
        previousTool = tool
        tool = t
        prefs.value.tool = t
        controller?.toolChanged()
    }

    /// Un ajuste de grosor, color o borrador se aplica al momento.
    func refreshTool() { controller?.toolChanged() }

    func setStyle(_ s: InkStyle, for k: InkKind) {
        prefs.value.inks[k.rawValue] = s
        controller?.toolChanged()
    }

    /// Color activo según la herramienta.
    var color: RGBA {
        switch tool {
        case .ink(let k): return prefs.value.style(k).color
        case .shape: return prefs.value.shape.stroke
        case .text: return editingText?.color ?? prefs.value.text.color
        case .eraser, .lasso: return .ink
        }
    }

    func setColor(_ c: RGBA) {
        switch tool {
        case .ink(let k):
            var s = prefs.value.style(k)
            s.color = c.with(alpha: s.color.a)
            setStyle(s, for: k)
        case .shape: prefs.value.shape.stroke = c
        case .text: updateText { $0.color = c }
        case .eraser, .lasso: break
        }
    }

    /// Cambia el estilo del texto en edición y el de los próximos cuadros.
    func updateText(_ body: (inout TextContent) -> Void) {
        body(&prefs.value.text)
        prefs.value.text.text = ""
        guard var t = editingText else { return }
        body(&t)
        editingText = t
        controller?.textStyleChanged(t)
    }

    func perform(_ a: PencilAction, system: UIPencilPreferredAction) {
        guard !readOnly else { return }
        switch a {
        case .system:
            switch system {
            case .switchEraser: toggleEraser()
            case .switchPrevious: select(previousTool)
            case .ignore: break
            // Paletas y atajos del sistema: en esta app, mostrar u ocultar la barra de herramientas.
            default: chromeHidden.toggle()
            }
        case .eraser: toggleEraser()
        case .previous: select(previousTool)
        case .undo: controller?.undo()
        case .lasso: tool == .lasso ? select(previousTool) : select(.lasso)
        case .none: break
        }
    }

    private func toggleEraser() { tool == .eraser ? select(previousTool) : select(.eraser) }
}
