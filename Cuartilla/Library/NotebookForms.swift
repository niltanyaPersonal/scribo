import SwiftUI
import UniformTypeIdentifiers

/// Ajustes de papel. Los usan la creación de cuadernos, las páginas nuevas y el cambio de plantilla.
struct TemplateForm: View {
    @Binding var template: PageTemplate
    @Binding var size: PaperSize
    @Binding var landscape: Bool
    var showsSize = true
    @Binding var customURL: URL?
    @State private var picking = false
    static let papers: [RGBA] = [0xFFFFFF, 0xFBF6E9, 0xF1F4F8, 0xEAF3EA, 0x23262B, 0x16202E].map { RGBA(hex: $0) }

    var body: some View {
        Section("Plantilla") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 14)], spacing: 14) {
                ForEach(PaperKind.allCases) { k in
                    Button {
                        if k == .custom { picking = true } else { template.kind = k }
                    } label: {
                        VStack(spacing: 5) {
                            TemplatePreview(template: with(k), size: pageSize)
                                .frame(width: 66, height: 88)
                                .overlay { if k == .custom { Image(systemName: "square.and.arrow.down").foregroundStyle(.secondary) } }
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(template.kind == k ? Color.accentColor : .secondary.opacity(0.3), lineWidth: template.kind == k ? 2.5 : 1))
                            Text(k.name).font(.caption2).foregroundStyle(.primary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
            if template.kind == .custom, let customURL { LabeledContent("Archivo", value: customURL.lastPathComponent) }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf, .png, .jpeg, .heic]) { r in
            guard case .success(let u) = r else { return }
            // Se copia ya: el permiso sobre el fichero elegido no dura más allá de este momento.
            guard let temp = try? URL.temporary(named: u.lastPathComponent),
                  (try? u.withAccess { try FileManager.default.copyItem(at: $0, to: temp) }) != nil else { return }
            customURL = temp
            template.kind = .custom
        }
        Section("Papel") {
            if showsSize {
                Picker("Tamaño", selection: $size) { ForEach(PaperSize.allCases) { Text($0.name).tag($0) } }
                Toggle("Horizontal", isOn: $landscape)
            }
            HStack {
                Text("Color")
                Spacer()
                ForEach(Self.papers, id: \.self) { c in
                    Button {
                        template.paper = c
                        template.rule = c.luminance < 0.4 ? RGBA(hex: 0x4A5360) : .rule
                    } label: {
                        Circle().fill(Color(c.uiColor)).frame(width: 26, height: 26)
                            .overlay(Circle().stroke(template.paper == c ? Color.accentColor : .secondary.opacity(0.4), lineWidth: template.paper == c ? 2.5 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            if [.lines, .grid, .dots, .cornell, .weekly, .staff, .math].contains(template.kind) {
                LabeledContent("Separación: \(Int(template.spacing)) pt") { Slider(value: $template.spacing, in: 12...48, step: 1).frame(maxWidth: 260) }
            }
            if [.lines, .cornell, .weekly, .staff, .math].contains(template.kind) {
                LabeledContent("Margen: \(Int(template.margin)) pt") { Slider(value: $template.margin, in: 0...120, step: 2).frame(maxWidth: 260) }
            }
        }
    }

    private func with(_ k: PaperKind) -> PageTemplate { var t = template; t.kind = k; return t }
    var pageSize: CGSize { landscape ? CGSize(width: size.size.height, height: size.size.width) : size.size }
}

struct TemplatePreview: View {
    let template: PageTemplate
    let size: CGSize
    var body: some View {
        Canvas { ctx, area in
            ctx.fill(Path(CGRect(origin: .zero, size: area)), with: .color(Color(template.paper.uiColor)))
            let k = min(area.width / size.width, area.height / size.height)
            // A este tamaño, el milimetrado completo sería una mancha: se ven solo las líneas principales.
            let l = TemplateLayout(template, size: size), rule = Color(template.rule.uiColor)
            for s in l.lines where s.strength >= 0.55 {
                var p = Path()
                p.move(to: s.from * k); p.addLine(to: s.to * k)
                ctx.stroke(p, with: .color(rule.opacity(s.strength)), lineWidth: max(0.4, s.width * k * 2))
            }
            for d in l.dots { ctx.fill(Path(ellipseIn: CGRect(center: d * k, size: CGSize(width: 1.2, height: 1.2))), with: .color(rule)) }
        }
    }
}

struct NewNotebookView: View {
    let folder: UUID?
    let created: (UUID) -> Void
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var prefs: PreferencesStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var cover = Cover(style: Int.random(in: 0..<CoverView.styles.count), color: CoverView.colors.randomElement()!)
    @State private var template = PageTemplate()
    @State private var size = PaperSize.a4
    @State private var landscape = false
    @State private var flow = PageFlow.continuous
    @State private var custom: URL?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 20) {
                        GeneratedCover(title: title.isEmpty ? "Sin título" : title, cover: cover).frame(width: 104, height: 140).clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 14) {
                            TextField("Título", text: $title).font(.title3).textFieldStyle(.roundedBorder)
                            CoverPicker(cover: $cover)
                        }
                    }
                }
                TemplateForm(template: $template, size: $size, landscape: $landscape, customURL: $custom)
                Section("Navegación") { FlowPicker(flow: $flow) }
            }
            .navigationTitle("Nuevo cuaderno").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Crear") {
                        let s = landscape ? CGSize(width: size.size.height, height: size.size.width) : size.size
                        let id = library.create(title: title.trimmingCharacters(in: .whitespacesAndNewlines), template: template, size: s, cover: cover,
                                                flow: flow, folder: folder, customAsset: template.kind == .custom ? custom : nil)
                        if template.kind != .custom { prefs.value.template = template }
                        prefs.value.paperSize = size
                        dismiss()
                        if let id { created(id) }
                    }
                }
            }
            .onAppear { template = prefs.value.template; size = prefs.value.paperSize }
        }
    }
}

struct FlowPicker: View {
    @Binding var flow: PageFlow
    var body: some View {
        Picker("Páginas", selection: $flow) {
            Text("Vertical continuo").tag(PageFlow.continuous)
            Text("Paginado horizontal").tag(PageFlow.paged)
        }
    }
}

struct CoverPicker: View {
    @Binding var cover: Cover
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(CoverView.colors, id: \.self) { c in
                    Button { cover.color = c } label: {
                        Circle().fill(Color(c.uiColor)).frame(width: 24, height: 24)
                            .overlay(Circle().stroke(.primary, lineWidth: cover.color == c ? 2 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                }
            }
            Picker("Diseño", selection: $cover.style) { ForEach(CoverView.styles.indices, id: \.self) { Text(CoverView.styles[$0]).tag($0) } }
                .pickerStyle(.menu)
        }
    }
}

/// Portada, etiquetas y archivos originales de un cuaderno.
struct DocumentDetails: View {
    let id: UUID
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var tag = ""
    @State private var share: URL?

    var body: some View {
        NavigationStack {
            Form {
                if let d = library.documents[id] {
                    if d.trashedAt != nil {
                        Section { Button("Restaurar cuaderno") { library.restore(id); dismiss() } }
                    }
                    Section("Portada") {
                        Toggle("Usar la primera página", isOn: Binding(get: { d.cover.firstPage }, set: { v in library.mutate(id) { $0.cover.firstPage = v } }))
                        if !d.cover.firstPage { CoverPicker(cover: Binding(get: { d.cover }, set: { v in library.mutate(id) { $0.cover = v } })) }
                    }
                    Section("Etiquetas") {
                        ForEach(d.tags, id: \.self) { Text($0) }
                            .onDelete { i in library.mutate(id) { $0.tags.remove(atOffsets: i) } }
                        HStack {
                            TextField("Nueva etiqueta", text: $tag).onSubmit(addTag)
                            Button("Añadir", action: addTag).disabled(tag.isEmpty)
                        }
                    }
                    if !d.originals.isEmpty {
                        Section("PDF originales, sin anotaciones") {
                            ForEach(d.originals, id: \.asset) { o in
                                Button(o.name, systemImage: "doc") {
                                    library.attempt { share = try PDFService.exportOriginal(o, loader: AssetLoader(doc: id, store: library.store)) }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(library.documents[id]?.title ?? "").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Hecho") { dismiss() } } }
            .sheet(item: $share) { ShareSheet(items: [$0]) }
        }
    }

    private func addTag() {
        let t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        tag = ""
        guard !t.isEmpty else { return }
        library.mutate(id) { if !$0.tags.contains(t) { $0.tags.append(t) } }
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
