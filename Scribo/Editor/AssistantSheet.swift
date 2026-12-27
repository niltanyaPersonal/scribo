import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// Lo que se le enseña a la IA: una selección, una página o una transcripción.
struct AssistantInput: Identifiable {
    var id = UUID()
    var text: String
    var image: UIImage?
    var page: UUID
    /// Zona de la selección; el resultado se coloca debajo, sin tocar el original.
    var area: CGRect?
}

struct AssistantSheet: View {
    let model: EditorModel
    @State var input: AssistantInput
    @EnvironmentObject private var prefs: PreferencesStore
    @ObservedObject private var ai = Assistant.shared
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var answer = ""
    @State private var title = ""
    @State private var error: String?
    @State private var running: Task<Void, Never>?
    @State private var smart: Smart?
    @State private var term: Term?
    @State private var translating = false
    @AppStorage("ia.target") private var target = "en"
    @AppStorage("ia.language") private var language = "es"

    private struct Smart: Identifiable { let id = UUID(); var kind: SmartContent.Kind }
    private struct Term: Identifiable { var id: String }
    private static let languages = [("es", "Español"), ("ca", "Catalán"), ("en", "Inglés"), ("fr", "Francés"), ("de", "Alemán"), ("it", "Italiano"), ("pt", "Portugués")]
    private var hasText: Bool { !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let i = input.image { Image(uiImage: i).resizable().scaledToFit().frame(maxHeight: 170).frame(maxWidth: .infinity).background(.white) }
                    TextField("Texto (opcional)", text: $input.text, axis: .vertical).lineLimit(1...8)
                } header: { Text("Tus apuntes") } footer: { if input.image != nil, hasText { Text("Texto leído en el iPad. Corrígelo si hace falta.") } }

                Section("En el iPad, sin conexión") {
                    Button("Buscar en el diccionario", systemImage: "character.book.closed") {
                        // Una definición pide una palabra o locución, no un párrafo.
                        let w = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if w.count <= 40, UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: w) { term = Term(id: w) }
                        else { error = w.count > 40 ? "Deja solo la palabra que quieres buscar." : "No está en los diccionarios de este iPad. Puedes añadir más en Ajustes → General → Diccionario." }
                    }
                    .disabled(!hasText)
                    if #available(iOS 17.4, *) { Button("Traducir con Apple", systemImage: "translate") { translating = true }.disabled(!hasText) }
                }

                if ai.isConfigured { jobs } else {
                    Section("IA en tu PC") { Text("Actívala en Ajustes → IA en tu PC para explicar, corregir y pasar a limpio.").font(.footnote).foregroundStyle(.secondary) }
                }
                result
            }
            .navigationTitle("Asistente").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
            .sheet(item: $smart) { s in
                SmartEditor(kind: s.kind, isNew: true, source: input.image) { c in
                    model.controller?.insertSmart(c, on: input.page, below: input.area)
                    // Se cierran las dos hojas para ver el resultado en la página.
                    DispatchQueue.main.async { dismiss() }
                }
            }
            .sheet(item: $term) { DictionaryView(term: $0.id) }
            .modifier(SystemTranslation(shown: $translating, text: input.text))
            .onDisappear { running?.cancel() }
        }
    }

    @ViewBuilder private var jobs: some View {
        Section {
            grid([.explicar, .pista, .revisar, .resumir, .definir, .corregir])
            HStack {
                TextField("Pregunta lo que quieras sobre esto", text: $question, axis: .vertical).lineLimit(1...4)
                Button("Preguntar", systemImage: "arrow.up.circle.fill") { run(.preguntar) }.labelStyle(.iconOnly).font(.title2)
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || running != nil)
            }
            HStack {
                Button(Assistant.Job.traducir.name, systemImage: Assistant.Job.traducir.symbol) { run(.traducir) }.disabled(running != nil)
                Spacer()
                Picker("Traducir al", selection: $target) { ForEach(Self.languages, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden()
            }
        } header: { Text("IA en tu PC") }
        Section {
            grid([.formula, .codigo, .cronologia, .mapa])
            Picker("Idioma de las respuestas", selection: $language) { ForEach(Self.languages.prefix(3), id: \.0) { Text($0.1).tag($0.0) } }
        } header: { Text("Pasar a limpio") }
    }

    private func grid(_ jobs: [Assistant.Job]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))], spacing: 8) {
            ForEach(jobs) { j in
                Button { run(j) } label: { Label(j.name, systemImage: j.symbol).font(.subheadline).frame(maxWidth: .infinity, minHeight: 34) }.buttonStyle(.bordered)
            }
        }
        .disabled(running != nil)
    }

    @ViewBuilder private var result: some View {
        if running != nil {
            Section { HStack { ProgressView(); Text("\(title)…"); Spacer(); Button("Cancelar") { running?.cancel(); running = nil } } }
        }
        if let error { Section { Label(error, systemImage: "exclamationmark.triangle") } }
        if !answer.isEmpty {
            Section {
                Text((try? AttributedString(markdown: answer, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(answer)).textSelection(.enabled)
                HStack {
                    Button("Insertar en la página", systemImage: "square.and.arrow.down.on.square") {
                        model.controller?.insertText(answer.replacingOccurrences(of: "**", with: ""), on: input.page, below: input.area)
                        dismiss()
                    }
                    Spacer()
                    Button("Copiar", systemImage: "doc.on.doc") { UIPasteboard.general.string = answer }
                }
                .buttonStyle(.borderless)
            } header: { Text(title) } footer: { Text("La IA puede equivocarse, sobre todo en cálculos. Compruébalo.") }
        }
    }

    private func run(_ job: Assistant.Job) {
        error = nil
        answer = ""
        title = job.name
        let text = input.text, q = question
        let image = input.image?.jpegForAssistant
        running = Task {
            defer { if !Task.isCancelled { running = nil } }
            do {
                let a = try await ai.ask(job, text: text, image: image, question: job == .preguntar ? q : "", language: language, target: target)
                guard !Task.isCancelled else { return }
                switch job {
                case .formula: smart = Smart(kind: .formula(FormulaContent(latex: a.texto)))
                case .codigo: smart = Smart(kind: .code(CodeContent(language: CodeLanguage(named: a.lenguaje ?? ""), text: a.texto)))
                case .cronologia: smart = Smart(kind: .timeline(OutlineContent(text: a.texto)))
                case .mapa: smart = Smart(kind: .map(OutlineContent(text: a.texto)))
                default: answer = a.texto + (a.cortado == true ? "\n\n(Respuesta cortada por ser muy larga)" : "")
                }
            } catch is CancellationError {} catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private extension UIImage {
    /// Fondo blanco y tamaño contenido: la tinta suelta es transparente y el modelo no la vería.
    var jpegForAssistant: Data? {
        let k = min(1, 1600 / max(size.width * scale, size.height * scale, 1)), s = CGSize(width: max(1, size.width * scale * k), height: max(1, size.height * scale * k))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: s.width + 40, height: s.height + 40), format: f).image { c in
            UIColor.white.setFill()
            c.fill(CGRect(x: 0, y: 0, width: s.width + 40, height: s.height + 40))
            draw(in: CGRect(origin: CGPoint(x: 20, y: 20), size: s))
        }.jpegData(compressionQuality: 0.9)
    }
}

private struct DictionaryView: UIViewControllerRepresentable {
    let term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController { UIReferenceLibraryViewController(term: term) }
    func updateUIViewController(_ c: UIReferenceLibraryViewController, context: Context) {}
}

private struct SystemTranslation: ViewModifier {
    @Binding var shown: Bool
    let text: String
    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(iOS 17.4, *) { content.translationPresentation(isPresented: $shown, text: text) } else { content }
        #else
        content
        #endif
    }
}

// MARK: - Grabaciones

struct RecordingsView: View {
    let model: EditorModel
    @ObservedObject var session: DocumentSession
    /// Abre el asistente con una transcripción.
    let assist: (AssistantInput) -> Void
    @ObservedObject private var recorder = Recorder.shared
    @ObservedObject private var ai = Assistant.shared
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var progress: [UUID: Double] = [:]
    @State private var open: UUID?
    @State private var deleting: Recording?

    private var here: Bool { recorder.recording?.doc == session.document.id }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if here {
                        HStack {
                            Image(systemName: recorder.paused ? "pause.circle" : "waveform").foregroundStyle(.red)
                            TimelineView(.periodic(from: .now, by: 1)) { _ in Text(recorder.paused ? "En pausa" : "Grabando  \(Self.time(recorder.elapsed))").monospacedDigit() }
                            Spacer()
                            Button("Terminar") { recorder.stop() }.buttonStyle(.borderedProminent).tint(.red)
                        }
                    } else {
                        Button("Grabar la clase", systemImage: "record.circle") {
                            Task { do { try await recorder.start(in: session) } catch { self.error = error.localizedDescription } }
                        }
                        .disabled(recorder.recording != nil)
                    }
                } footer: { Text("Pide permiso antes de grabar a otras personas. Puedes cerrar esta ventana y seguir escribiendo; al salir del cuaderno, la grabación termina.") }
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle") } }
                Section {
                    ForEach((session.document.recordings ?? []).reversed()) { r in row(r) }
                } footer: { if !ai.isConfigured { Text("Para transcribir, activa la IA en Ajustes → IA en tu PC.") } }
            }
            .navigationTitle("Grabaciones").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
            .onDisappear { recorder.stopPlaying() }
            .confirmationDialog("¿Eliminar esta grabación?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { r in
                Button("Eliminar audio y transcripción", role: .destructive) { remove(r) }
            } message: { _ in Text("No se puede deshacer.") }
        }
    }

    @ViewBuilder private func row(_ r: Recording) -> some View {
        let active = recorder.recording?.id == r.id
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(recorder.playing == r.id ? "Parar" : "Escuchar", systemImage: recorder.playing == r.id ? "stop.circle.fill" : "play.circle.fill") {
                    do { try recorder.toggle(r, url: session.store.assetURL(session.document.id, r.asset)) } catch { self.error = "No se puede reproducir: \(error.localizedDescription)" }
                }
                .labelStyle(.iconOnly).font(.title2)
                VStack(alignment: .leading) {
                    Text(r.name)
                    Text(active ? "Grabando" : r.seconds > 0 ? Self.time(r.seconds) : "Interrumpida").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let p = progress[r.id] { ProgressView(value: p).frame(width: 90); Text("\(Int(p * 100)) %").font(.caption.monospacedDigit()) }
                else if r.transcript == nil { Button("Transcribir") { transcribe(r) }.disabled(!ai.isConfigured) }
                else { Button(open == r.id ? "Ocultar" : "Ver texto") { open = open == r.id ? nil : r.id } }
                Button("Eliminar", systemImage: "trash", role: .destructive) { deleting = r }.labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless).disabled(active)
            if open == r.id, let t = r.transcript {
                Text(t.isEmpty ? "No se ha oído ninguna voz." : t).font(.callout).textSelection(.enabled)
                if !t.isEmpty {
                    HStack {
                        Button("Resumir y más…", systemImage: "sparkles") {
                            if let p = model.currentPage { assist(AssistantInput(text: t, page: p.id)) }
                        }
                        Button("Añadir como páginas", systemImage: "doc.badge.plus") { model.controller?.insertPages(text: "\(r.name)\n\n\(t)"); dismiss() }
                        Button("Copiar", systemImage: "doc.on.doc") { UIPasteboard.general.string = t }
                    }
                    .buttonStyle(.borderless).font(.footnote)
                }
            }
        }
    }

    private func transcribe(_ r: Recording) {
        error = nil
        progress[r.id] = 0
        let doc = session.document.id, url = session.store.assetURL(doc, r.asset)
        // Sigue aunque se cierre esta hoja.
        Task {
            do {
                let t = try await ai.transcribe(url) { progress[r.id] = $0 }
                // El cuaderno puede haberse cerrado y vuelto a abrir: se cambia el que esté vigente, nunca esta sesión.
                LibraryModel.shared.mutate(doc) { d in if let i = d.recordings?.firstIndex(where: { $0.id == r.id }) { d.recordings?[i].transcript = t } }
                open = r.id
            } catch { self.error = error.localizedDescription }
            progress[r.id] = nil
        }
    }

    private func remove(_ r: Recording) {
        recorder.stopPlaying()
        session.mutate { $0.recordings?.removeAll { $0.id == r.id } }
        session.flush()
        // Primero deja de estar en el cuaderno y solo después se borra el fichero.
        try? FileManager.default.removeItem(at: session.store.assetURL(session.document.id, r.asset))
    }

    static func time(_ s: Double) -> String {
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}
