import SwiftUI

/// Barra de herramientas flotante. Tocar la herramienta activa abre sus ajustes.
struct ToolStrip: View {
    @ObservedObject var model: EditorModel
    let insert: AnyView
    @EnvironmentObject private var prefs: PreferencesStore
    @State private var options = false

    private var vertical: Bool { prefs.value.toolbar.isVertical }
    private var tools: [EditorTool] { EditorTool.all.filter { !prefs.value.hiddenTools.contains($0.id) || $0 == model.tool } }

    var body: some View {
        let stack = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        let content = stack {
                ForEach(tools, id: \.self) { button($0) }
                insert
                if model.tool.hasColor {
                    Divider().frame(width: vertical ? 26 : nil, height: vertical ? nil : 26)
                    ForEach(prefs.value.favorites.prefix(7), id: \.self) { c in
                        Button { model.setColor(c) } label: {
                            Circle().fill(Color(c.with(alpha: 1).uiColor)).frame(width: 22, height: 22)
                                .overlay(Circle().stroke(.primary.opacity(0.2)))
                                .padding(4)
                                .overlay(Circle().stroke(Color.accentColor, lineWidth: model.color.sameColor(as: c) ? 2 : 0))
                        }
                        .buttonStyle(.plain).accessibilityLabel("Color favorito")
                    }
                }
            }
            .padding(6)
        // En ventanas estrechas, la barra se desplaza en lugar de cortarse.
        ViewThatFits(in: vertical ? .vertical : .horizontal) {
            content
            ScrollView(vertical ? .vertical : .horizontal, showsIndicators: false) { content }
                .fixedSize(horizontal: vertical, vertical: !vertical)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }

    private func button(_ t: EditorTool) -> some View {
        let active = t == model.tool
        return Button {
            if active { options = true } else { options = false; model.select(t) }
        } label: {
            Image(systemName: t.symbol).font(.system(size: 18))
                .frame(width: 36, height: 36)
                .background(active ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .bottom) {
                    if case .ink(let k) = t { Capsule().fill(Color(prefs.value.style(k).color.uiColor)).frame(width: 16, height: 3).padding(.bottom, 2) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.name)
        .accessibilityAddTraits(active ? .isSelected : [])
        .hoverEffect()
        .popover(isPresented: Binding(get: { options && active }, set: { options = $0 })) {
            ToolOptions(model: model).environmentObject(prefs).frame(width: 330).presentationCompactAdaptation(.popover)
        }
    }
}

extension EditorTool {
    var hasColor: Bool {
        switch self {
        case .ink, .shape, .text: return true
        case .eraser, .lasso: return false
        }
    }
}

struct ToolOptions: View {
    @ObservedObject var model: EditorModel
    @EnvironmentObject private var prefs: PreferencesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.tool.name).font(.headline)
            switch model.tool {
            case .ink(let k): ink(k)
            case .eraser:
                Picker("Modo", selection: refreshing(\.eraserPartial)) {
                    Text("Trazo entero").tag(false)
                    Text("Parcial").tag(true)
                }
                .pickerStyle(.segmented)
                if prefs.value.eraserPartial { slider("Tamaño", refreshing(\.eraserWidth), 4...60, "%.0f pt") }
            case .lasso:
                Picker("Forma", selection: refreshing(\.lassoRectangle)) {
                    Text("Libre").tag(false)
                    Text("Rectangular").tag(true)
                }
                .pickerStyle(.segmented)
                Text("Toca un elemento para seleccionarlo.").font(.footnote).foregroundStyle(.secondary)
                Button("Pegar", systemImage: "doc.on.clipboard") { model.controller?.paste() }
            case .shape: shape
            case .text:
                Text("Toca la página para escribir.").font(.footnote).foregroundStyle(.secondary)
                slider("Tamaño", $prefs.value.text.size, 8...72, "%.0f pt")
                ColorRow(color: $prefs.value.text.color)
            }
        }
        .padding(20)
    }

    /// Enlace a una preferencia que además actualiza la herramienta activa.
    private func refreshing<T>(_ path: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { prefs.value[keyPath: path] }, set: { prefs.value[keyPath: path] = $0; model.refreshTool() })
    }

    private func slider(_ label: String, _ v: Binding<CGFloat>, _ range: ClosedRange<CGFloat>, _ format: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(label, value: String(format: format, Double(v.wrappedValue))).font(.subheadline)
            Slider(value: v, in: range).accessibilityLabel(label)
        }
    }

    @ViewBuilder private func ink(_ k: InkKind) -> some View {
        let style = Binding(get: { prefs.value.style(k) }, set: { model.setStyle($0, for: k) })
        // Muestra del trazo real.
        Capsule().fill(Color(style.wrappedValue.color.uiColor)).frame(height: max(1, min(style.wrappedValue.width, 40))).frame(height: 40)
        slider("Grosor", style.width, k.widthRange, "%.1f pt")
        slider("Opacidad", Binding(get: { CGFloat(style.wrappedValue.color.a) }, set: { style.wrappedValue.color.a = Double($0) }), 0.1...1, "%.2f")
        ColorRow(color: Binding(get: { style.wrappedValue.color.with(alpha: 1) }, set: { style.wrappedValue.color = $0.with(alpha: style.wrappedValue.color.a) }))
        if !prefs.value.recents.isEmpty {
            Text("Recientes").font(.subheadline)
            HStack {
                ForEach(prefs.value.recents, id: \.self) { r in
                    Button {
                        model.setStyle(r.style, for: r.kind)
                        model.select(.ink(r.kind))
                    } label: {
                        Image(systemName: r.kind.symbol).foregroundStyle(Color(r.style.color.with(alpha: 1).uiColor)).frame(width: 38, height: 34)
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain).accessibilityLabel(r.kind.name)
                }
            }
        }
    }

    @ViewBuilder private var shape: some View {
        HStack {
            ForEach(ShapeKind.allCases) { k in
                Button { prefs.value.shape.kind = k } label: {
                    Image(systemName: Self.symbols[k] ?? "square").frame(width: 38, height: 34)
                        .background(prefs.value.shape.kind == k ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain).accessibilityLabel(k.rawValue)
            }
        }
        slider("Grosor", $prefs.value.shape.lineWidth, 0.5...20, "%.1f pt")
        ColorRow(color: $prefs.value.shape.stroke)
        Toggle("Relleno", isOn: Binding(get: { prefs.value.shape.fill != nil }, set: { prefs.value.shape.fill = $0 ? prefs.value.shape.stroke.with(alpha: 0.2) : nil }))
        Text("También puedes dibujarla con el bolígrafo y mantener el lápiz quieto al terminar.").font(.footnote).foregroundStyle(.secondary)
    }

    static let symbols: [ShapeKind: String] = [.line: "line.diagonal", .arrow: "arrow.up.right", .rectangle: "rectangle", .ellipse: "oval", .circle: "circle", .triangle: "triangle"]
}

/// Selector de color con favoritos editables.
struct ColorRow: View {
    @Binding var color: RGBA
    @EnvironmentObject private var prefs: PreferencesStore

    var body: some View {
        HStack {
            ColorPicker("Color", selection: Binding(get: { Color(color.uiColor) }, set: { color = RGBA(UIColor($0)) }), supportsOpacity: false)
            let saved = prefs.value.favorites.contains { $0.sameColor(as: color) }
            Button(saved ? "Quitar de favoritos" : "Guardar en favoritos", systemImage: saved ? "star.fill" : "star") {
                if saved { prefs.value.favorites.removeAll { $0.sameColor(as: color) } } else { prefs.value.favorites.insert(color.with(alpha: 1), at: 0) }
            }
            .labelStyle(.iconOnly)
        }
    }
}

struct SelectionBar: View {
    @ObservedObject var model: EditorModel
    let info: EditorModel.SelectionInfo
    let crop: (UUID) -> Void
    let edit: (UUID, SmartContent) -> Void
    let assist: () -> Void
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var prefs: PreferencesStore
    @State private var converting = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            buttons
            ScrollView(.horizontal, showsIndicators: false) { buttons }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .padding(.horizontal, 12)
    }

    private var buttons: some View {
        let c = model.controller
        return HStack(spacing: 2) {
                if info.locked {
                    item("Desbloquear", "lock.open") { c?.toggleLock() }
                } else {
                    item("Asistente", "sparkles", assist)
                    if info.link { item("Ir a la página", "arrow.up.right.square") { c?.followSelectedLink() } }
                    if info.smart { item("Editar", "slider.horizontal.3") { if let s = c?.selectedSmart { edit(s.id, s.content) } } }
                    item("Copiar", "doc.on.doc") { c?.copySelection() }
                    item("Cortar", "scissors") { c?.copySelection(cut: true) }
                    item("Duplicar", "plus.square.on.square") { c?.duplicateSelection() }
                    if info.text { item("Editar texto", "character.cursor.ibeam") { c?.editSelectedText() } }
                    if info.image { item("Recortar", "crop") { if let e = c?.selectedImage?.element { crop(e.id) } } }
                    if !info.image {
                        Menu {
                            ForEach(prefs.value.favorites, id: \.self) { f in
                                Button { c?.recolorSelection(f) } label: { Label { Text("Color") } icon: { Image(uiImage: Self.swatch(f)) } }
                            }
                        } label: { icon("Color", "paintpalette") }
                    }
                    if info.hasInk || (info.hasElements && !info.image && !info.text && !info.group && !info.smart) {
                        item("Más fino", "minus") { c?.thickenSelection(1 / 1.25) }
                        item("Más grueso", "plus") { c?.thickenSelection(1.25) }
                    }
                    if info.hasInk {
                        if converting { ProgressView().frame(width: 40) } else {
                            item("Convertir en texto", "text.viewfinder") { converting = true; Task { await c?.convertSelectionToText(); converting = false } }
                        }
                    }
                    if info.hasInk { item("Enderezar diagrama", "square.on.square.squareshape.controlhandles") { c?.tidyDiagram() } }
                    if info.group { item("Desagrupar", "rectangle.3.group.bubble") { c?.ungroupSelection() } }
                    else if info.count > 1 { item("Agrupar", "rectangle.3.group") { c?.groupSelection() } }
                    Menu {
                        if info.hasElements {
                            Button("Traer al frente", systemImage: "square.3.layers.3d.top.filled") { c?.reorderSelection(.front) }
                            Button("Enviar al fondo", systemImage: "square.3.layers.3d.bottom.filled") { c?.reorderSelection(.back) }
                            Button("Por encima de la tinta") { c?.reorderSelection(.aboveInk) }
                            Button("Por debajo de la tinta") { c?.reorderSelection(.belowInk) }
                            Divider()
                        }
                        Button("Bloquear", systemImage: "lock") { c?.toggleLock() }
                        Button("Guardar como pegatina", systemImage: "face.smiling") { saveSticker() }
                    } label: { icon("Más", "ellipsis") }
                    item("Eliminar", "trash", role: .destructive) { c?.deleteSelection() }
                }
            }
            .padding(4)
    }

    private func item(_ label: String, _ symbol: String, role: ButtonRole? = nil, _ action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) { icon(label, symbol) }
    }
    private func icon(_ label: String, _ symbol: String) -> some View {
        Image(systemName: symbol).frame(width: 40, height: 38).contentShape(Rectangle()).accessibilityLabel(label)
    }
    private static func swatch(_ c: RGBA) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22)).image { r in
            c.with(alpha: 1).uiColor.setFill()
            r.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 20, height: 20))
        }.withRenderingMode(.alwaysOriginal)
    }

    private func saveSticker() {
        guard let s = model.controller?.selectionAsSticker else { return }
        library.attempt { try library.store.copyAssets(s.assets, from: model.session.document.id, to: LibraryStore.stickersID) }
        library.setStickers([s] + library.stickers)
    }
}

struct TextBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        if let t = model.editingText {
            HStack(spacing: 12) {
                Menu {
                    ForEach(TextStyle.fonts, id: \.self) { f in Button(name(f)) { model.updateText { $0.font = f } } }
                } label: { Text(name(t.font)).lineLimit(1).frame(maxWidth: 110) }
                Button("Reducir", systemImage: "textformat.size.smaller") { model.updateText { $0.size = max(6, $0.size - 1) } }
                Text("\(Int(t.size.rounded()))").monospacedDigit()
                Button("Aumentar", systemImage: "textformat.size.larger") { model.updateText { $0.size = min(120, $0.size + 1) } }
                Button("Negrita", systemImage: "bold") { model.updateText { $0.bold.toggle() } }.tint(t.bold ? .accentColor : .primary)
                Button("Cursiva", systemImage: "italic") { model.updateText { $0.italic.toggle() } }.tint(t.italic ? .accentColor : .primary)
                Button("Alineación", systemImage: ["text.alignleft", "text.aligncenter", "text.alignright"][t.align.rawValue]) {
                    model.updateText { $0.align = TextContent.Align(rawValue: ($0.align.rawValue + 1) % 3) ?? .left }
                }
                ColorPicker("Color", selection: Binding(get: { Color(t.color.uiColor) }, set: { c in model.updateText { $0.color = RGBA(UIColor(c)) } }), supportsOpacity: false).labelsHidden()
                Button("Hecho") { model.controller?.endText() }.fontWeight(.semibold)
            }
            .labelStyle(.iconOnly)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
    }

    private func name(_ f: String) -> String { f.isEmpty ? "Sistema" : UIFont(name: f, size: 12)?.familyName ?? f }
}
