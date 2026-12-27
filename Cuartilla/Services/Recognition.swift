import PencilKit
import UIKit
import Vision

/// Reconocimiento de texto, siempre en el dispositivo.
/// - Tinta: `PKStrokeRecognizer` en iPadOS 27 o posterior; en versiones anteriores, Vision sobre la tinta rasterizada.
/// - Imágenes y páginas escaneadas: Vision.
final class RecognitionService: @unchecked Sendable {
    static let shared = RecognitionService()
    struct Result { var text: String; var engine: String }

    /// Lo que el dispositivo admite de verdad, consultado al sistema (no una lista fija).
    struct Support { var ink: Set<String>; var images: Set<String>; var usesStrokes: Bool }

    static let support: Support = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let vision = Set(((try? request.supportedRecognitionLanguages()) ?? []).map(RecognitionService.base))
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let ink = Set(PKStrokeRecognizer.supportedLanguages.compactMap { $0.languageCode?.identifier })
            return Support(ink: ink, images: vision, usesStrokes: true)
        }
        #endif
        return Support(ink: vision, images: vision, usesStrokes: false)
    }()

    private static func base(_ id: String) -> String { String(id.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "") }

    func recognize(_ page: PageInfo, _ s: PageState, _ loader: AssetLoader, languages: [String]) async -> Result {
        var parts: [String] = []
        var engine = "vision"
        if let r = await recognize(s.drawing, languages: languages) { parts.append(r.text); engine = r.engine }
        // El fondo solo se analiza si es un PDF sin texto propio (escaneado); lo decide el índice al importar.
        let pictures = s.elements.contains { !$0.assets.isEmpty }
        let scanned = page.pdf != nil && loader.store.loadIndex(loader.doc)[page.id].pdf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if pictures || scanned {
            var plain = page
            if !scanned { plain.pdf = nil; plain.template = PageTemplate(kind: .blank) }
            let only = PageState(elements: s.elements.filter { !$0.assets.isEmpty })
            let text = await Task.detached(priority: .utility) {
                PageRenderer.image(plain, only, loader, scale: 2.5).cgImage.map { Self.vision($0, languages) } ?? ""
            }.value
            parts.append(text)
        }
        return Result(text: parts.filter { !$0.isEmpty }.joined(separator: "\n"), engine: engine)
    }

    func recognize(_ drawing: PKDrawing, languages: [String]) async -> Result? {
        // El subrayador no contiene texto y confunde al motor.
        let writing = PKDrawing(strokes: drawing.strokes.filter { $0.ink.inkType != .marker })
        guard !writing.strokes.isEmpty else { return nil }
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let supported = PKStrokeRecognizer.supportedLanguages
            let wanted = languages.filter { l in supported.contains { $0.languageCode?.identifier == l } }.map { Locale.Language(identifier: $0) }
            let r = PKStrokeRecognizer(preferredLanguages: wanted.isEmpty ? nil : wanted)
            await r.updateDrawing(writing)
            let text = await r.recognizedText(strokeIDs: nil) ?? ""
            return Result(text: text, engine: "strokes-\(PKStrokeRecognizer.recognitionVersion)")
        }
        #endif
        let text = await Task.detached(priority: .utility) { () -> String in
            let box = writing.bounds.insetBy(dx: -24, dy: -24)
            // Vision necesita alto contraste: la tinta se pasa a negro sobre blanco.
            let black = PKDrawing(strokes: writing.strokes.map { $0.recolored(RGBA(r: 0, g: 0, b: 0)) })
            let scale = min(3, 4000 / max(box.width, box.height))
            let ink = black.render(box, scale: scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            let image = UIGraphicsImageRenderer(size: box.size, format: format).image { c in
                UIColor.white.setFill()
                c.fill(CGRect(origin: .zero, size: box.size))
                ink.draw(in: CGRect(origin: .zero, size: box.size))
            }
            return image.cgImage.map { Self.vision($0, languages) } ?? ""
        }.value
        return Result(text: text, engine: "vision")
    }

    private static func vision(_ image: CGImage, _ languages: [String]) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let available = (try? request.supportedRecognitionLanguages()) ?? []
        let wanted = languages.compactMap { l in available.first { base($0) == l } }
        if !wanted.isEmpty { request.recognitionLanguages = wanted }
        // Si algún idioma pedido no está disponible (p. ej. catalán), la corrección ortográfica de otro
        // idioma estropearía palabras bien leídas: mejor el texto literal.
        request.usesLanguageCorrection = wanted.count == languages.count
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

/// Reconoce en segundo plano las páginas escaneadas tras importar un PDF.
@MainActor
final class IndexService: ObservableObject {
    static let shared = IndexService()
    @Published private(set) var remaining = 0
    private var queue: [(UUID, PageInfo)] = []
    private var task: Task<Void, Never>?

    func enqueueScanned(_ doc: NotebookDocument, _ index: TextIndex) {
        guard PreferencesStore.shared.value.recognize else { return }
        queue += doc.pages.filter { $0.pdf != nil && index[$0.id].stale && index[$0.id].pdf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { (doc.id, $0) }
        remaining = queue.count
        if task == nil { task = Task { await run() } }
    }

    /// Al arrancar: retoma lo que quedó a medias.
    func resume(_ library: LibraryModel) async {
        let docs = library.documents.values.filter { d in d.trashedAt == nil && d.pages.contains { $0.pdf != nil } }
        let store = library.store
        let indexes = await Task.detached(priority: .utility) { docs.map { ($0, store.loadIndex($0.id)) } }.value
        for (d, i) in indexes { enqueueScanned(d, i) }
    }

    private func run() async {
        defer { task = nil; remaining = 0 }
        while !queue.isEmpty {
            let (doc, page) = queue.removeFirst()
            remaining = queue.count + 1
            let library = LibraryModel.shared
            // Un cuaderno abierto se reconoce desde su propia sesión; aquí no se toca su índice.
            guard library.documents[doc] != nil, !library.isOpen(doc) else { continue }
            let store = library.store, loader = AssetLoader(doc: doc, store: store)
            guard let state = try? PDFService.load(page, loader) else { continue }
            let r = await RecognitionService.shared.recognize(page, state, loader, languages: PreferencesStore.shared.value.languages)
            guard library.documents[doc] != nil, !library.isOpen(doc) else { continue }
            var index = store.loadIndex(doc)
            index[page.id].recognized = r.text
            index[page.id].engine = r.engine
            index[page.id].stale = false
            try? store.saveIndex(index, doc: doc)
            library.indexDidChange(doc, index)
        }
    }
}
