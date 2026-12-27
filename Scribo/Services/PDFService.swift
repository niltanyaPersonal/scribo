import PDFKit
import PencilKit
import UIKit

enum PDFService {
    enum Failure: LocalizedError {
        case unreadable, locked, empty, render
        var errorDescription: String? {
            switch self {
            case .unreadable: return "El archivo no es un PDF válido."
            case .locked: return "El PDF está protegido con contraseña. Guarda antes una copia sin contraseña."
            case .empty: return "El PDF no tiene páginas."
            case .render: return "No se ha podido generar el archivo."
            }
        }
    }

    // MARK: Importar

    static func importPDF(_ url: URL, folder: UUID?, source: String? = nil, store: LibraryStore) throws -> (NotebookDocument, TextIndex) {
        var doc = NotebookDocument(title: url.deletingPathExtension().lastPathComponent)
        doc.folderID = folder
        doc.cover.firstPage = true
        doc.source = source
        do {
            let (pages, original, index) = try copyPages(of: url, into: doc.id, store: store)
            doc.pages = pages
            doc.originals = [original]
            try store.saveDocument(doc)
            try store.saveIndex(index, doc: doc.id)
            return (doc, index)
        } catch {
            try? store.purge(doc.id)
            throw error
        }
    }

    /// Copia el original intacto al cuaderno y crea una página por cada una del PDF.
    static func copyPages(of url: URL, into doc: UUID, store: LibraryStore) throws -> ([PageInfo], OriginalFile, TextIndex) {
        guard let pdf = PDFDocument(url: url) else { throw Failure.unreadable }
        guard !pdf.isLocked else { throw Failure.locked }
        guard pdf.pageCount > 0 else { throw Failure.empty }
        let asset = try store.addAsset(copying: url, ext: "pdf", doc: doc)
        var pages: [PageInfo] = [], index = TextIndex()
        for i in 0..<pdf.pageCount {
            autoreleasepool {
                let page = pdf.page(at: i)
                var size = page?.pageRef.map(PageRenderer.displaySize) ?? PaperSize.a4.size
                if size.width < 10 || size.height < 10 { size = PaperSize.a4.size }
                // Las páginas enormes (carteles, planos) o diminutas se normalizan para que el grosor de la tinta sea razonable.
                let longest = max(size.width, size.height)
                if longest > 1400 || longest < 400 { size = size * (842 / longest) }
                let info = PageInfo(size: size, template: PageTemplate(kind: .blank), pdf: AssetPage(asset: asset, index: i))
                pages.append(info)
                index[info.id].pdf = page?.string ?? ""
            }
        }
        return (pages, OriginalFile(asset: asset, name: url.lastPathComponent), index)
    }

    // MARK: Exportar

    /// PDF con las anotaciones integradas en la página: se ven en cualquier lector. El texto del PDF original
    /// sigue siendo seleccionable, porque la página se copia como vector; la tinta va a 288 ppp.
    static func exportPDF(_ doc: NotebookDocument, pages: [PageInfo], loader: AssetLoader) throws -> URL {
        let url = try URL.temporary(named: doc.title + ".pdf")
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: doc.title, kCGPDFContextCreator as String: "Scribo"]
        // Se cargan antes de dibujar cada página; un error de lectura cancela la exportación en vez de dejar un hueco.
        var failure: Error?
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pages.first?.size ?? PaperSize.a4.size), format: format).writePDF(to: url) { ctx in
            for p in pages where failure == nil {
                autoreleasepool {
                    do {
                        let state = try load(p, loader)
                        ctx.beginPage(withBounds: CGRect(origin: .zero, size: p.size), pageInfo: [:])
                        PageRenderer.draw(p, state, loader, in: ctx.cgContext, inkScale: 4)
                    } catch { failure = error }
                }
            }
        }
        if let failure { throw failure }
        return url
    }

    static func exportImage(_ doc: NotebookDocument, page: PageInfo, loader: AssetLoader) throws -> URL {
        let number = (doc.pages.firstIndex { $0.id == page.id } ?? 0) + 1
        let url = try URL.temporary(named: "\(doc.title) - \(number).png")
        guard let png = PageRenderer.image(page, try load(page, loader), loader, scale: 3).pngData() else { throw Failure.render }
        try png.write(to: url)
        return url
    }

    static func exportOriginal(_ o: OriginalFile, loader: AssetLoader) throws -> URL {
        let url = try URL.temporary(named: o.name)
        try FileManager.default.copyItem(at: loader.store.assetURL(loader.doc, o.asset), to: url)
        return url
    }

    static func load(_ p: PageInfo, _ loader: AssetLoader) throws -> PageState {
        let c = try loader.store.loadPage(loader.doc, p.id)
        return PageState(drawing: try PKDrawing.decode(c.drawing), elements: c.elements)
    }
}
