import UIKit
import Vision

/// Localiza texto dentro de una página ya dibujada: sirve igual para PDF, teclado, fotos y escritura.
enum WordFinder {
    /// Zonas, en coordenadas de página, donde aparece alguna de las palabras.
    static func find(_ words: [String], on page: PageInfo, _ state: PageState, _ loader: AssetLoader, languages: [String]) async -> [CGRect] {
        let wanted = words.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return [] }
        return await observations(page, state, loader, languages).flatMap { o -> [CGRect] in
            wanted.compactMap { w in
                // En letra manuscrita la palabra puede ser la segunda o tercera lectura posible.
                for c in o.topCandidates(3) {
                    if let r = c.string.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]), let b = try? c.boundingBox(for: r) { return place(b.boundingBox, page.size) }
                }
                return nil
            }
        }
    }

    /// Cada texto de la página; se usa para tapar las etiquetas de una lámina de una vez.
    static func labels(on page: PageInfo, _ state: PageState, _ loader: AssetLoader, languages: [String]) async -> [CGRect] {
        await observations(page, state, loader, languages).map { place($0.boundingBox, page.size) }
    }

    private static func place(_ b: CGRect, _ s: CGSize) -> CGRect {
        CGRect(x: b.minX * s.width, y: (1 - b.maxY) * s.height, width: b.width * s.width, height: b.height * s.height).insetBy(dx: -2, dy: -2)
    }

    private static func observations(_ page: PageInfo, _ state: PageState, _ loader: AssetLoader, _ languages: [String]) async -> [VNRecognizedTextObservation] {
        await Task.detached(priority: .userInitiated) {
            // Sin rayas de fondo, que se confunden con letras.
            var plain = page
            if plain.pdf == nil, plain.template.kind != .custom { plain.template = PageTemplate(kind: .blank) }
            guard let image = PageRenderer.image(plain, state, loader, scale: min(3, 3000 / max(page.size.width, page.size.height))).cgImage else { return [] }
            let r = VNRecognizeTextRequest()
            r.recognitionLevel = .accurate
            r.usesLanguageCorrection = false
            let available = (try? r.supportedRecognitionLanguages()) ?? []
            let wanted = languages.compactMap { l in available.first { $0.hasPrefix(l) } }
            if !wanted.isEmpty { r.recognitionLanguages = wanted }
            try? VNImageRequestHandler(cgImage: image).perform([r])
            return r.results ?? []
        }.value
    }
}
