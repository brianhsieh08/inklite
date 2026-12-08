import SwiftUI
import PDFKit
import PencilKit
import UIKit

// MARK: - Thumbnail Request

/// Everything one page thumbnail needs, captured on the main actor.
///
/// PencilKit drawings, PDF pages and bitmaps are not safe to reach for from
/// a background queue, so the view snapshots them first and the renderer
/// only ever sees this value.
struct PageThumbnailRequest {
    let pageID: UUID
    let pageSize: CGSize
    let paper: PaperStyle
    let appearance: PageAppearance
    let drawingData: Data
    let images: [(placement: PageImage, bitmap: UIImage)]
    let pdfPage: PDFPage?

    /// Changes whenever the page's visible content would change.
    ///
    /// The cache is keyed by this, so an edited page regenerates while every
    /// untouched page keeps its thumbnail.
    let version: String

    var cacheKey: String {
        "\(pageID.uuidString)|\(version)"
    }

    init(
        pageID: UUID,
        pageSize: CGSize,
        paper: PaperStyle,
        appearance: PageAppearance,
        drawingData: Data,
        images: [(placement: PageImage, bitmap: UIImage)],
        pdfPage: PDFPage?
    ) {
        self.pageID = pageID
        self.pageSize = pageSize
        self.paper = paper
        self.appearance = appearance
        self.drawingData = drawingData
        self.images = images
        self.pdfPage = pdfPage

        var parts = [
            "\(Int(pageSize.width))x\(Int(pageSize.height))",
            paper.rawValue,
            appearance.rawValue,
            "\(drawingData.count)-\(drawingData.hashValue)"
        ]

        for (placement, _) in images {
            parts.append(
                "\(placement.id.uuidString.prefix(8))" +
                "-\(Int(placement.x))-\(Int(placement.y))" +
                "-\(Int(placement.width))-\(Int(placement.height))"
            )
        }

        if let pdfPage {
            let bounds = pdfPage.bounds(for: .cropBox)

            parts.append(
                "pdf-\(Int(bounds.width))x\(Int(bounds.height))"
            )
        }

        version = parts.joined(separator: "|")
    }
}

// MARK: - Thumbnail Renderer

/// Draws page thumbnails off the main thread.
///
/// Renders are serialised on one utility queue: a thumbnail is a whole page,
/// so running many at once would spike memory and CPU for no visible gain.
/// Results go into an `NSCache` with both a count and a byte budget, so a
/// long notebook cannot accumulate full grids of bitmaps.
enum PageThumbnailRenderer {
    /// Thumbnail width in pixels. At 3:4 this is 336 × 448 (about 0.6 MB).
    private static let pixelWidth: CGFloat = 336

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()

        cache.countLimit = 24
        cache.totalCostLimit = 32 * 1024 * 1024

        return cache
    }()

    private static let queue = DispatchQueue(
        label: "InkLite.pageThumbnail",
        qos: .utility
    )

    static func image(
        for request: PageThumbnailRequest
    ) async -> UIImage? {
        let key = request.cacheKey as NSString

        if let cached = cache.object(forKey: key) {
            return cached
        }

        let rendered: UIImage? = await withCheckedContinuation {
            continuation in

            queue.async {
                continuation.resume(returning: render(request))
            }
        }

        if let rendered {
            let cost = Int(
                rendered.size.width
                * rendered.scale
                * rendered.size.height
                * rendered.scale
                * 4
            )

            cache.setObject(rendered, forKey: key, cost: cost)
        }

        return rendered
    }

    private static func render(
        _ request: PageThumbnailRequest
    ) -> UIImage? {
        guard request.pageSize.width > 0,
              request.pageSize.height > 0 else {
            return nil
        }

        let width = pixelWidth
        let height = (
            width * request.pageSize.height / request.pageSize.width
        ).rounded()

        let size = CGSize(width: width, height: max(height, 1))

        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = true

        // Ink is resolved against light traits everywhere in the app; the
        // appearance mapping has already produced the paper's colours.
        var rendered: UIImage?

        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            rendered = UIGraphicsImageRenderer(
                size: size,
                format: format
            ).image { context in
                let cg = context.cgContext

                cg.saveGState()

                cg.scaleBy(
                    x: size.width / request.pageSize.width,
                    y: size.height / request.pageSize.height
                )

                drawPaper(request, in: cg)
                drawImages(request, in: cg)
                drawInk(
                    request,
                    in: cg,
                    pixelScale: width / request.pageSize.width
                )

                cg.restoreGState()
            }
        }

        return rendered
    }

    /// Paper and rules, or the imported PDF page, exactly as the screen
    /// shows them.
    private static func drawPaper(
        _ request: PageThumbnailRequest,
        in context: CGContext
    ) {
        let rect = CGRect(origin: .zero, size: request.pageSize)

        if let page = request.pdfPage {
            context.setFillColor(UIColor.white.cgColor)
            context.fill(rect)

            drawPDFPage(page, in: rect, context: context)
            return
        }

        context.setFillColor(request.appearance.paperColor.cgColor)
        context.fill(rect)

        guard request.paper != .blank else {
            return
        }

        context.setStrokeColor(request.appearance.ruleColor.cgColor)
        context.setLineWidth(1.2)

        let spacing: CGFloat = 48
        var y = spacing

        while y < rect.height {
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: rect.width, y: y))

            y += spacing
        }

        if request.paper == .grid {
            var x = spacing

            while x < rect.width {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: rect.height))

                x += spacing
            }
        }

        context.strokePath()
    }

    /// An imported PDF page, aspect-fitted and flipped into the y-down
    /// context, exactly like the export does.
    private static func drawPDFPage(
        _ page: PDFPage,
        in rect: CGRect,
        context: CGContext
    ) {
        let pageSize = page.bounds(for: .cropBox).size

        guard pageSize.width > 0, pageSize.height > 0 else {
            return
        }

        let scale = min(
            rect.width / pageSize.width,
            rect.height / pageSize.height
        )

        let drawSize = CGSize(
            width: pageSize.width * scale,
            height: pageSize.height * scale
        )

        context.saveGState()

        context.translateBy(
            x: rect.midX - drawSize.width / 2,
            y: rect.midY - drawSize.height / 2 + drawSize.height
        )

        context.scaleBy(x: scale, y: -scale)

        page.draw(with: .cropBox, to: context)

        context.restoreGState()
    }

    /// Page images, aspect-fitted inside their saved frames, under the ink.
    private static func drawImages(
        _ request: PageThumbnailRequest,
        in context: CGContext
    ) {
        for (placement, bitmap) in request.images {
            let target = aspectFitRect(
                for: bitmap.size,
                in: placement.frame(in: request.pageSize)
            )

            context.saveGState()
            bitmap.draw(in: target)
            context.restoreGState()
        }
    }

    /// The page's handwriting, rendered at the thumbnail's own resolution
    /// rather than at full page size.
    private static func drawInk(
        _ request: PageThumbnailRequest,
        in context: CGContext,
        pixelScale: CGFloat
    ) {
        guard !request.drawingData.isEmpty,
              let drawing = try? PKDrawing(data: request.drawingData),
              !drawing.strokes.isEmpty else {
            return
        }

        let shown = request.appearance.mapped(drawing)
        let rect = CGRect(origin: .zero, size: request.pageSize)

        let ink = shown.image(
            from: rect,
            scale: max(pixelScale, 0.1)
        )

        ink.draw(in: rect)
    }

    private static func aspectFitRect(
        for imageSize: CGSize,
        in rect: CGRect
    ) -> CGRect {
        guard imageSize.width > 0,
              imageSize.height > 0,
              rect.width > 0,
              rect.height > 0 else {
            return rect
        }

        let scale = min(
            rect.width / imageSize.width,
            rect.height / imageSize.height
        )

        let size = CGSize(
            width: imageSize.width * scale,
            height: imageSize.height * scale
        )

        return CGRect(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }
}

// MARK: - Thumbnail Image View

/// One page's thumbnail, rendered when it comes into view.
///
/// The same view serves the page grid and the Home covers, so both share
/// the renderer's cache instead of rendering the same page twice.
struct PageThumbnailView: View {
    let request: PageThumbnailRequest
    let aspectRatio: CGFloat

    /// Shown when the page cannot be rendered, so a tile never goes blank.
    var fallbackSymbol: String? = nil

    @State private var image: UIImage?
    @State private var didFail = false

    var body: some View {
        Color(uiColor: .tertiarySystemFill)
            .aspectRatio(max(aspectRatio, 0.1), contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else if didFail, let fallbackSymbol {
                    Image(systemName: fallbackSymbol)
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .task(id: request.cacheKey) {
                didFail = false

                let rendered = await PageThumbnailRenderer.image(
                    for: request
                )

                image = rendered
                didFail = rendered == nil
            }
    }
}

// MARK: - Cover Preview

extension PageThumbnailRequest {
    /// A Home cover for a notebook.
    ///
    /// The representative page is the one the reader was last on — it is
    /// already persisted with the notebook, so the cover shows the page they
    /// left open rather than always the first page. An empty first page is
    /// still a truthful preview: it shows the notebook's paper.
    static func cover(
        for notebook: NoteBook,
        appearance: PageAppearance,
        imageProvider: (String) -> UIImage?,
        pdfPageProvider: (PDFPageBackground) -> PDFPage?
    ) -> PageThumbnailRequest? {
        guard !notebook.pages.isEmpty else {
            return nil
        }

        let index = min(
            max(notebook.selectedPage, 0),
            notebook.pages.count - 1
        )

        let page = notebook.pages[index]

        let images = page.images.compactMap {
            placement -> (placement: PageImage, bitmap: UIImage)? in

            guard let bitmap = imageProvider(placement.fileName) else {
                return nil
            }

            return (placement, bitmap)
        }

        return PageThumbnailRequest(
            pageID: page.id,
            pageSize: notebook.orientation.drawingSize,
            paper: notebook.paper,
            // An imported PDF is its page's own background and stays light,
            // exactly as it does in the editor.
            appearance: page.pdfBackground == nil ? appearance : .light,
            drawingData: page.drawingData,
            images: images,
            pdfPage: page.pdfBackground.flatMap {
                pdfPageProvider($0)
            }
        )
    }
}

extension NotebookStore {
    /// A Home cover for a notebook, built from stored content.
    ///
    /// Only the representative page is touched, and its images come from the
    /// preview-sized cache, so a grid never decodes full pictures.
    func cover(
        for notebook: NoteBook,
        appearance: PageAppearance
    ) -> PageThumbnailRequest? {
        PageThumbnailRequest.cover(
            for: notebook,
            appearance: appearance,
            imageProvider: { [weak self] fileName in
                self?.pageImageForPreview(named: fileName)
            },
            pdfPageProvider: { [weak self] background in
                self?.pdfPage(for: background)
            }
        )
    }
}

// MARK: - Page Cell

/// One page in the grid: a thumbnail, a tap target, and a drag handle for
/// reordering.
private struct PageNavigationCell: View {
    let pageID: UUID
    let number: Int
    let total: Int
    let isCurrent: Bool
    let request: PageThumbnailRequest
    let aspectRatio: CGFloat
    let onSelect: () -> Void
    let onMove: (UUID, UUID) -> Void

    @State private var isDropTarget = false

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 6) {
                PageThumbnailView(
                    request: request,
                    aspectRatio: aspectRatio
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            isDropTarget
                                ? Color.accentColor
                                : isCurrent
                                    ? Color.blue
                                    : Color.primary.opacity(0.12),
                            lineWidth: isDropTarget
                                ? 3
                                : isCurrent ? 2.5 : 1
                        )
                }

                Text("\(number)")
                    .font(
                        .caption.weight(isCurrent ? .semibold : .regular)
                    )
                    .foregroundStyle(
                        isCurrent ? Color.blue : Color.secondary
                    )
                    .monospacedDigit()
            }
        }
        .buttonStyle(.plain)
        .draggable(pageID.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first,
                  let dragged = UUID(uuidString: raw) else {
                return false
            }

            onMove(dragged, pageID)
            return true
        } isTargeted: { targeted in
            isDropTarget = targeted
        }
        .accessibilityLabel(
            "Page \(number) of \(total)" +
            (isCurrent ? ", current page" : "")
        )
        .accessibilityHint("Drag onto another page to reorder")
    }
}

// MARK: - Page Navigation

/// A compact grid of page thumbnails.
///
/// The grid is lazy, so only the pages the reader can see are rendered, and
/// the renderer caches the rest. Selecting a page hands its ID back and
/// closes the sheet.
struct PageNavigationView: View {
    let pages: [NotePage]
    let paper: PaperStyle
    let appearance: PageAppearance
    let selectedPageID: UUID?
    let pageSize: CGSize
    let imageProvider: (String) -> UIImage?
    let pdfPageProvider: (PDFPageBackground) -> PDFPage?
    let onSelect: (UUID) -> Void

    /// Drag-to-reorder: the page being dragged, and the page it was dropped
    /// on. The store decides what that means for the order.
    let onMove: (UUID, UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    private let columns = [
        GridItem(.adaptive(minimum: 112), spacing: 14)
    ]

    private var aspectRatio: CGFloat {
        pageSize.width / max(pageSize.height, 1)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Drag a page onto another to reorder.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(
                            Array(pages.enumerated()),
                            id: \.element.id
                        ) { index, page in
                            pageCell(page, number: index + 1)
                        }
                    }
                }
                .padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func pageCell(
        _ page: NotePage,
        number: Int
    ) -> some View {
        PageNavigationCell(
            pageID: page.id,
            number: number,
            total: pages.count,
            isCurrent: page.id == selectedPageID,
            request: request(for: page),
            aspectRatio: aspectRatio,
            onSelect: {
                onSelect(page.id)
                dismiss()
            },
            onMove: onMove
        )
    }

    /// Captures what the thumbnail needs, on the main actor.
    private func request(for page: NotePage) -> PageThumbnailRequest {
        let images = page.images.compactMap {
            placement -> (placement: PageImage, bitmap: UIImage)? in

            guard let bitmap = imageProvider(placement.fileName) else {
                return nil
            }

            return (placement, bitmap)
        }

        return PageThumbnailRequest(
            pageID: page.id,
            pageSize: pageSize,
            paper: paper,
            // An imported PDF is the page's own background and must stay
            // light, matching the canvas.
            appearance: page.pdfBackground == nil ? appearance : .light,
            drawingData: page.drawingData,
            images: images,
            pdfPage: page.pdfBackground.flatMap {
                pdfPageProvider($0)
            }
        )
    }
}
