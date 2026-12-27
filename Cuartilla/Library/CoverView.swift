import SwiftUI

/// Portada generada: color, textura y etiqueta con el título; o la primera página.
struct CoverView: View {
    let document: NotebookDocument
    @EnvironmentObject private var library: LibraryModel
    static let styles = ["Lisa", "Franja", "Rayas", "Puntos", "Arcos", "Cuadros"]
    static let colors: [RGBA] = [0x2F5D62, 0x26415E, 0x7D3C4A, 0xB4652F, 0x5B6B3A, 0x4A4063, 0x2B2D33, 0xC9A86A].map { RGBA(hex: $0) }

    var body: some View {
        Group {
            if document.cover.firstPage, let p = document.pages.first {
                PageThumbnail(page: p, doc: document.id, stamp: document.revision, fill: true)
            } else {
                GeneratedCover(title: document.title, cover: document.cover)
            }
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 10, topTrailingRadius: 10))
        .overlay(alignment: .leading) { Color.black.opacity(0.12).frame(width: 7) }
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 10, topTrailingRadius: 10).stroke(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
        .aspectRatio(0.74, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct GeneratedCover: View {
    let title: String
    let cover: Cover

    var body: some View {
        let base = Color(cover.color.uiColor), light = Color.white.opacity(0.13)
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(base))
            switch cover.style {
            case 1:
                ctx.fill(Path(CGRect(x: 0, y: size.height * 0.62, width: size.width, height: size.height * 0.12)), with: .color(light))
            case 2:
                for x in stride(from: -size.height, to: size.width, by: 16) {
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0))
                    ctx.stroke(p, with: .color(light), lineWidth: 5)
                }
            case 3:
                for y in stride(from: 10, to: size.height, by: 16) {
                    for x in stride(from: 12, to: size.width, by: 16) { ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 4, height: 4)), with: .color(light)) }
                }
            case 4:
                for r in stride(from: 30, to: size.height * 1.1, by: 24) {
                    ctx.stroke(Path(ellipseIn: CGRect(x: size.width - r, y: size.height - r, width: r * 2, height: r * 2)), with: .color(light), lineWidth: 7)
                }
            case 5:
                for (i, y) in stride(from: 0, to: size.height, by: 26).enumerated() {
                    for (j, x) in stride(from: 0, to: size.width, by: 26).enumerated() where (i + j) % 2 == 0 {
                        ctx.fill(Path(CGRect(x: x, y: y, width: 26, height: 26)), with: .color(light))
                    }
                }
            default: break
            }
        }
        .overlay(alignment: .top) {
            Text(title).font(.system(.footnote, design: .serif).weight(.semibold)).foregroundStyle(Color(RGBA.ink.uiColor))
                .lineLimit(3).multilineTextAlignment(.center).padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(Color(RGBA(hex: 0xFBF8F1).uiColor), in: RoundedRectangle(cornerRadius: 3))
                .padding(.horizontal, 20).padding(.top, 30)
        }
    }
}

struct RecentCard: View {
    let document: NotebookDocument
    @EnvironmentObject private var library: LibraryModel

    private var page: PageInfo? {
        let last = library.local.lastPage[document.id.uuidString]
        return document.pages.first { $0.id == last } ?? document.pages.first
    }

    var body: some View {
        HStack(spacing: 12) {
            if let page {
                PageThumbnail(page: page, doc: document.id, stamp: document.revision, fill: true)
                    .frame(width: 62, height: 82).clipShape(RoundedRectangle(cornerRadius: 5))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(document.title).font(.subheadline.weight(.medium)).lineLimit(2)
                if let page, let i = document.pages.firstIndex(where: { $0.id == page.id }) {
                    Text("Página \(i + 1) de \(document.pages.count)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12).frame(width: 250)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct PageThumbnail: View {
    let page: PageInfo
    let doc: UUID
    /// Cambia cuando puede haber contenido nuevo.
    var stamp = UUID()
    var fill = false
    @EnvironmentObject private var library: LibraryModel
    @State private var image: UIImage?

    private struct Key: Equatable { var page: PageInfo; var stamp: UUID }

    var body: some View {
        Color(page.template.paper.uiColor)
            .overlay {
                if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
            }
            .clipped()
            .task(id: Key(page: page, stamp: stamp)) {
                if let i = await Thumbnails.shared.image(page, doc: doc, store: library.store), !Task.isCancelled { image = i }
            }
    }
}
