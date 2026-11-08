
import SwiftUI
import PencilKit
import UIKit

// MARK: - Shared Notebook Document

struct NotebookDocumentView: UIViewRepresentable {
    let pages: [NotePage]
    let paper: PaperStyle

    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let viewportWidth: CGFloat

    let penColor: UIColor
    let penWidth: CGFloat
    let isErasing: Bool

    let scrollToPageID: UUID?

    let onDrawingChanged: (PKDrawing, UUID) -> Void
    let onPageSelected: (UUID) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()

        scrollView.delegate = context.coordinator
        scrollView.backgroundColor = .systemGroupedBackground

        scrollView.showsHorizontalScrollIndicator = true
        scrollView.showsVerticalScrollIndicator = true

        scrollView.bounces = true
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceVertical = true

        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.clipsToBounds = true

        // Finger gestures navigate the notebook.
        // Pencil touches are handled by PencilKit.
        scrollView.panGestureRecognizer.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue)
        ]

        let documentView = UIView()
        documentView.backgroundColor = .clear

        scrollView.addSubview(documentView)

        context.coordinator.scrollView = scrollView
        context.coordinator.documentView = documentView

        context.coordinator.parent = self

        context.coordinator.rebuildDocument()

        let fitScale = context.coordinator.currentFitScale

        scrollView.minimumZoomScale = fitScale
        scrollView.maximumZoomScale = fitScale * 4
        scrollView.zoomScale = fitScale

        context.coordinator.lastFitScale = fitScale
        context.coordinator.lastScrollRequestID = nil

        scrollView.contentSize = documentView.bounds.size

        context.coordinator.scrollToRequestedPage()

        return scrollView
    }

    func updateUIView(
        _ scrollView: UIScrollView,
        context: Context
    ) {
        context.coordinator.parent = self
        context.coordinator.updateDocument()
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject,
                             UIScrollViewDelegate,
                             PKCanvasViewDelegate {

        var parent: NotebookDocumentView

        weak var scrollView: UIScrollView?
        weak var documentView: UIView?

        private struct PageComponents {
            let container: UIView
            let header: UILabel
            let canvas: PKCanvasView
        }

        private var pageComponents: [UUID: PageComponents] = [:]
        private var pageIDs: [UUID] = []
        private var lastReportedPageID: UUID?

        private let headerHeight: CGFloat = 36
        private let pageSpacing: CGFloat = 18
        private let topMargin: CGFloat = 16
        private let bottomMargin: CGFloat = 16

        var lastFitScale: CGFloat = 0
        var lastScrollRequestID: UUID?

        init(_ parent: NotebookDocumentView) {
            self.parent = parent
        }

        var currentFitScale: CGFloat {
            guard parent.pageWidth > 0 else {
                return 1
            }

            return max(
                0.1,
                parent.viewportWidth / parent.pageWidth
            )
        }

        private var pageCardHeight: CGFloat {
            headerHeight + parent.pageHeight
        }

        private var documentHeight: CGFloat {
            let count = parent.pages.count

            guard count > 0 else {
                return topMargin + bottomMargin
            }

            return topMargin
                + CGFloat(count) * pageCardHeight
                + CGFloat(max(0, count - 1)) * pageSpacing
                + bottomMargin
        }

        // MARK: Build Document

        func rebuildDocument() {
            guard let documentView else {
                return
            }

            for subview in documentView.subviews {
                subview.removeFromSuperview()
            }

            pageComponents.removeAll()
            pageIDs = parent.pages.map(\.id)
            lastReportedPageID = nil

            documentView.frame = CGRect(
                x: 0,
                y: 0,
                width: parent.pageWidth,
                height: documentHeight
            )

            for (index, page) in parent.pages.enumerated() {
                addPageView(page, at: index)
            }

            scrollView?.contentSize = documentView.bounds.size
        }

        private func addPageView(_ page: NotePage, at index: Int) {
            guard let documentView else {
                return
            }

            let y = topMargin
                + CGFloat(index) * (pageCardHeight + pageSpacing)

            let container = UIView(
                frame: CGRect(
                    x: 0,
                    y: y,
                    width: parent.pageWidth,
                    height: pageCardHeight
                )
            )

            container.backgroundColor = .white
            container.layer.cornerRadius = 8
            container.layer.shadowColor = UIColor.black.cgColor
            container.layer.shadowOpacity = 0.12
            container.layer.shadowRadius = 4
            container.layer.shadowOffset = CGSize(width: 0, height: 2)

            let header = UILabel(
                frame: CGRect(
                    x: 0,
                    y: 0,
                    width: parent.pageWidth,
                    height: headerHeight
                )
            )

            header.text = "Page \(index + 1)"
            header.font = .systemFont(ofSize: 12)
            header.textColor = .secondaryLabel
            header.backgroundColor = .secondarySystemBackground

            let paragraph = NSMutableParagraphStyle()
            paragraph.firstLineHeadIndent = 10

            header.attributedText = NSAttributedString(
                string: "Page \(index + 1)",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 12),
                    .foregroundColor: UIColor.secondaryLabel,
                    .paragraphStyle: paragraph
                ]
            )

            let canvas = PKCanvasView(
                frame: CGRect(
                    x: 0,
                    y: headerHeight,
                    width: parent.pageWidth,
                    height: parent.pageHeight
                )
            )

            canvas.overrideUserInterfaceStyle = .light
            canvas.delegate = self
            canvas.drawingPolicy = .pencilOnly
            canvas.isScrollEnabled = false
            canvas.backgroundColor = .white
            canvas.isOpaque = true

            canvas.drawing = decodeDrawing(page.drawingData)

            container.addSubview(header)
            container.addSubview(canvas)
            documentView.addSubview(container)

            pageComponents[page.id] = PageComponents(
                container: container,
                header: header,
                canvas: canvas
            )

            applyPaper(to: canvas)
            updateTool(for: canvas)
        }

        // MARK: Update Document

        func updateDocument() {
            guard let scrollView,
                  let documentView else {
                return
            }

            let newIDs = parent.pages.map(\.id)

            let geometryChanged =
                abs(documentView.bounds.width - parent.pageWidth) > 0.5

            if geometryChanged {
                rebuildDocument()
            } else {
                updateExistingPages()

                // Add only newly created pages.
                if newIDs != pageIDs {
                    let oldIDs = Set(pageIDs)

                    for (index, page) in parent.pages.enumerated()
                    where !oldIDs.contains(page.id) {
                        addPageView(page, at: index)
                    }

                    // Reposition all pages after insertions.
                    repositionPages()

                    pageIDs = newIDs
                }
            }

            updateZoomConfiguration()

            scrollView.contentSize = documentView.bounds.size

            if lastScrollRequestID != parent.scrollToPageID {
                lastScrollRequestID = parent.scrollToPageID
                scrollToRequestedPage()
            }
        }

        private func repositionPages() {
            guard let documentView else {
                return
            }

            for (index, page) in parent.pages.enumerated() {
                guard let components = pageComponents[page.id] else {
                    continue
                }

                let y = topMargin
                    + CGFloat(index) * (pageCardHeight + pageSpacing)

                components.container.frame = CGRect(
                    x: 0,
                    y: y,
                    width: parent.pageWidth,
                    height: pageCardHeight
                )

                components.header.frame = CGRect(
                    x: 0,
                    y: 0,
                    width: parent.pageWidth,
                    height: headerHeight
                )

                components.header.text = "Page \(index + 1)"

                components.canvas.frame = CGRect(
                    x: 0,
                    y: headerHeight,
                    width: parent.pageWidth,
                    height: parent.pageHeight
                )
            }

            documentView.frame.size = CGSize(
                width: parent.pageWidth,
                height: documentHeight
            )
        }

        private func updateExistingPages() {
            for (index, page) in parent.pages.enumerated() {
                guard let components = pageComponents[page.id] else {
                    continue
                }

                components.header.text = "Page \(index + 1)"

                let storedDrawing = decodeDrawing(page.drawingData)

                if components.canvas.drawing != storedDrawing {
                    components.canvas.drawing = storedDrawing
                }

                applyPaper(to: components.canvas)
                updateTool(for: components.canvas)
            }
        }

        private func decodeDrawing(_ data: Data) -> PKDrawing {
            guard !data.isEmpty else {
                return PKDrawing()
            }

            do {
                return try PKDrawing(data: data)
            } catch {
                print("InkLite: Failed to decode drawing: \(error)")
                return PKDrawing()
            }
        }

        // MARK: Shared Zoom

        private func updateZoomConfiguration() {
            guard let scrollView else {
                return
            }

            let newFitScale = currentFitScale

            guard abs(newFitScale - lastFitScale) > 0.001 else {
                return
            }

            let oldFitScale = max(lastFitScale, 0.001)
            let relativeZoom = scrollView.zoomScale / oldFitScale

            scrollView.minimumZoomScale = newFitScale
            scrollView.maximumZoomScale = newFitScale * 4

            scrollView.setZoomScale(
                min(max(newFitScale * relativeZoom, newFitScale),
                    newFitScale * 4),
                animated: false
            )

            lastFitScale = newFitScale
        }

        func viewForZooming(
            in scrollView: UIScrollView
        ) -> UIView? {
            documentView
        }

        // MARK: Page Navigation

        func scrollToRequestedPage() {
            guard let scrollView,
                  let pageID = parent.scrollToPageID,
                  let index = parent.pages.firstIndex(
                    where: { $0.id == pageID }
                  ) else {
                return
            }

            let pageTop = topMargin
                + CGFloat(index) * (pageCardHeight + pageSpacing)

            let targetY = pageTop * scrollView.zoomScale

            scrollView.setContentOffset(
                CGPoint(x: scrollView.contentOffset.x, y: targetY),
                animated: false
            )
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !parent.pages.isEmpty else {
                return
            }

            let visibleCenterY =
                (scrollView.contentOffset.y
                 + scrollView.bounds.height / 2)
                / max(scrollView.zoomScale, 0.001)

            var closestPageID: UUID?
            var smallestDistance = CGFloat.greatestFiniteMagnitude

            for (index, page) in parent.pages.enumerated() {
                let pageTop = topMargin
                    + CGFloat(index) * (pageCardHeight + pageSpacing)

                let pageCenter = pageTop + pageCardHeight / 2
                let distance = abs(pageCenter - visibleCenterY)

                if distance < smallestDistance {
                    smallestDistance = distance
                    closestPageID = page.id
                }
            }

            guard let closestPageID,
                  closestPageID != lastReportedPageID else {
                return
            }

            lastReportedPageID = closestPageID
            parent.onPageSelected(closestPageID)
        }

        // MARK: PencilKit Drawing

        func canvasViewDrawingDidChange(
            _ canvasView: PKCanvasView
        ) {
            guard let pageID = pageComponents.first(
                where: { $0.value.canvas === canvasView }
            )?.key else {
                return
            }

            parent.onDrawingChanged(
                canvasView.drawing,
                pageID
            )
        }

        // MARK: Tool and Paper

        private func updateTool(for canvas: PKCanvasView) {
            if parent.isErasing {
                canvas.tool = PKEraserTool(.vector)
            } else {
                canvas.tool = PKInkingTool(
                    .pen,
                    color: parent.penColor,
                    width: parent.penWidth
                )
            }
        }

        private func applyPaper(to canvas: PKCanvasView) {
            canvas.backgroundColor = parent.paper == .blank
                ? .white
                : UIColor(patternImage: parent.paper.image)
        }
    }
}

// MARK: - Paper Styles

enum PaperStyle: String, CaseIterable, Identifiable {
    case ruled
    case grid
    case blank

    var id: String {
        rawValue
    }

    var image: UIImage {
        let size = CGSize(width: 200, height: 200)
        let renderer = UIGraphicsImageRenderer(size: size)

        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            let path = UIBezierPath()

            if self == .ruled || self == .grid {
                for position in stride(
                    from: CGFloat(24),
                    through: size.height,
                    by: 24
                ) {
                    path.move(to: CGPoint(x: 0, y: position))
                    path.addLine(to: CGPoint(x: size.width, y: position))
                }
            }

            if self == .grid {
                for position in stride(
                    from: CGFloat(24),
                    through: size.width,
                    by: 24
                ) {
                    path.move(to: CGPoint(x: position, y: 0))
                    path.addLine(to: CGPoint(x: position, y: size.height))
                }
            }

            UIColor(
                red: 0.82,
                green: 0.86,
                blue: 0.91,
                alpha: 1
            ).setStroke()

            path.lineWidth = 0.7
            path.stroke()
        }
    }
}
