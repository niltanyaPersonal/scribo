import UIKit

/// Portapapeles: entre páginas, cuadernos y ventanas viaja editable; hacia otras apps, como imagen o texto.
enum Clipboard {
    static let type = "app.cuartilla.clip"
    struct Clip: Codable { var doc: UUID; var element: PageElement }

    static func copy(_ element: PageElement, from doc: UUID, preview: UIImage?) {
        guard let data = try? JSONEncoder().encode(Clip(doc: doc, element: element)) else { return }
        var item: [String: Any] = [type: data]
        if let png = preview?.pngData() { item["public.png"] = png }
        let text = element.plainText
        if !text.isEmpty { item["public.utf8-plain-text"] = text }
        UIPasteboard.general.items = [item]
    }

    static var clip: Clip? {
        guard let data = UIPasteboard.general.data(forPasteboardType: type) else { return nil }
        return try? JSONDecoder().decode(Clip.self, from: data)
    }
}
