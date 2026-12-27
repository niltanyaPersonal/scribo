import UIKit

/// Miniaturas en disco (carpeta de caché, que iOS puede vaciar). De una en una, sin saturar la CPU.
actor Thumbnails {
    static let shared = Thumbnails()
    private let memory = NSCache<NSString, UIImage>()
    private let folder: URL

    init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("thumbnails")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        memory.countLimit = 200
    }

    func image(_ page: PageInfo, doc: UUID, store: LibraryStore, width: CGFloat = 320) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        // La clave cambia con el contenido (fecha del fichero) y con la plantilla.
        let file = store.pageURL(doc, page.id)
        let date = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        var plain = page
        plain.bookmarked = false
        let look = (try? LibraryStore.encodeJSON(plain)).map { ZipArchive.crc($0) } ?? 0
        let name = "\(doc.uuidString)-\(page.id.uuidString)-\(Int(date * 1000))-\(look)-\(Int(width))"
        if let hit = memory.object(forKey: name as NSString) { return hit }
        let url = folder.appendingPathComponent(name + ".jpg")
        if let hit = UIImage(contentsOfFile: url.path) {
            memory.setObject(hit, forKey: name as NSString)
            return hit
        }
        let loader = AssetLoader(doc: doc, store: store)
        guard let state = try? PDFService.load(page, loader) else { return nil }
        let image = PageRenderer.image(page, state, loader, scale: width / page.size.width)
        memory.setObject(image, forKey: name as NSString)
        try? image.jpegData(compressionQuality: 0.8)?.write(to: url)
        return image
    }
}
