import CoreGraphics
import ImageIO
import UIKit

/// Lee los recursos de un cuaderno bajo demanda. La caché se vacía sola si falta memoria.
final class AssetLoader: @unchecked Sendable {
    let doc: UUID
    let store: LibraryStore
    private let images = NSCache<NSString, UIImage>()
    private let pdfs = NSCache<NSString, CGPDFDocument>()
    /// CGPDFDocument no admite dibujarse desde varios hilos a la vez.
    let pdfLock = NSLock()

    init(doc: UUID, store: LibraryStore) {
        self.doc = doc
        self.store = store
        images.countLimit = 40
        pdfs.countLimit = 3
    }

    /// Imagen decodificada como mucho a `maxPixel` por lado (en potencias de dos para reutilizar caché).
    func image(_ name: String, maxPixel: CGFloat) -> UIImage? {
        var side: CGFloat = 256
        while side < maxPixel, side < 4096 { side *= 2 }
        let key = "\(name)@\(Int(side))" as NSString
        if let hit = images.object(forKey: key) { return hit }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side]
        guard let source = CGImageSourceCreateWithURL(store.assetURL(doc, name) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        images.setObject(image, forKey: key)
        return image
    }

    func pdf(_ name: String) -> CGPDFDocument? {
        let key = name as NSString
        if let hit = pdfs.object(forKey: key) { return hit }
        guard let d = CGPDFDocument(store.assetURL(doc, name) as CFURL) else { return nil }
        pdfs.setObject(d, forKey: key)
        return d
    }
}
