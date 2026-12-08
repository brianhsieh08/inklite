import SwiftUI
import Combine
import PDFKit
import PencilKit
import UIKit

// MARK: - Drawing Tools

/// The active tool. Tool state lives in NotebookView, outside the
/// canvases, so it survives page and notebook switches.
enum DrawingTool: String, CaseIterable, Identifiable {
    case pen
    case highlighter
    case eraser
    case select

    var id: String { rawValue }
}

enum EraserMode: String, CaseIterable, Identifiable {
    case stroke
    case pixel

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stroke:
            return "Stroke"
        case .pixel:
            return "Pixel"
        }
    }

    /// `.vector` removes whole strokes, `.fixedWidthBitmap` removes only
    /// the pixels the eraser touches.
    ///
    /// The pixel eraser is the fixed-width kind because the plain bitmap
    /// eraser has no supported width: PencilKit discards it, which is why
    /// the size setting used to change nothing.
    var eraserType: PKEraserTool.EraserType {
        switch self {
        case .stroke:
            return .vector
        case .pixel:
            return .fixedWidthBitmap
        }
    }
}

enum EraserSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small:
            return "Small"
        case .medium:
            return "Medium"
        case .large:
            return "Large"
        }
    }

    /// Requested width in page points, clamped to the eraser type's
    /// supported range when the tool is built.
    /// The eraser's diameter in page points.
    ///
    /// Large is deliberately generous: the point of a size control is that
    /// a big eraser clears a lot of ink in one pass.
    var width: CGFloat {
        switch self {
        case .small:
            return 16
        case .medium:
            return 34
        case .large:
            return 72
        }
    }
}

enum PenThickness: String, CaseIterable, Identifiable {
    case thin
    case medium
    case thick
    case veryThick

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thin:
            return "Thin"
        case .medium:
            return "Medium"
        case .thick:
            return "Thick"
        case .veryThick:
            return "Very Thick"
        }
    }

    var width: CGFloat {
        switch self {
        case .thin:
            return 3
        case .medium:
            return 6
        case .thick:
            return 10
        case .veryThick:
            return 16
        }
    }
}

/// Highlighter widths are band heights.
///
/// They are chosen to cover a line of handwriting without swallowing the
/// line above or below it. All of them sit inside the marker ink's
/// supported width range.
enum HighlighterThickness: String, CaseIterable, Identifiable {
    case thin
    case medium
    case thick

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thin:
            return "Thin"
        case .medium:
            return "Medium"
        case .thick:
            return "Thick"
        }
    }

    var width: CGFloat {
        switch self {
        case .thin:
            return 20
        case .medium:
            return 30
        case .thick:
            return 42
        }
    }
}

// MARK: - Live Canvas Controller

/// NotebookView owns this controller.
///
/// Before exporting:
/// 1. Call flushDrawings().
/// 2. Call store.saveNow().
/// 3. Export the notebook.
@MainActor
final class NotebookCanvasController: ObservableObject {
    fileprivate var flushAction: (() -> Void)?
    fileprivate var deleteSelectionAction: (() -> Void)?
    fileprivate var clearSelectionAction: (() -> Void)?
    fileprivate var reloadDrawingAction: ((UUID, Data) -> Void)?
    fileprivate var isPageVisibleAction: ((UUID) -> Bool)?
    fileprivate var scrollToPageAction: ((UUID) -> Void)?

    @Published fileprivate(set) var hasSelection = false

    func flushDrawings() {
        flushAction?()
    }

    /// Shows the saved drawing for a page immediately.
    ///
    /// Undo and redo use this instead of waiting for the next SwiftUI
    /// update, so a restored page is never blocked by a PencilKit session
    /// that has not reported its end.
    func reloadDrawing(_ data: Data, for pageID: UUID) {
        reloadDrawingAction?(pageID, data)
    }

    /// Whether a page is currently on screen.
    ///
    /// History uses this to leave the viewport alone when the change only
    /// touches a page the reader can already see.
    func isPageVisible(_ pageID: UUID) -> Bool {
        isPageVisibleAction?(pageID) ?? false
    }

    func deleteSelectedStrokes() {
        deleteSelectionAction?()
    }

    func clearSelection() {
        clearSelectionAction?()
    }

    /// Scrolls the notebook to a page by ID.
    ///
    /// Page navigation uses the document's existing scroll request path, so
    /// the jump obeys the same zoom and clamping rules as the rest of the
    /// notebook.
    func scrollToPage(_ pageID: UUID) {
        scrollToPageAction?(pageID)
    }
}

// MARK: - Scroll View With Layout Notifications

final class NotebookScrollView: UIScrollView {
    var onViewportChanged: (() -> Void)?

    /// Ink Lite owns document history.
    ///
    /// Returning nil stops PencilKit from registering drawing changes
    /// with a responder-chain undo manager, so the system route and the
    /// toolbar can never undo the same edit twice.
    override var undoManager: UndoManager? { nil }

    private var previousViewportSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()

        let viewportSize = bounds.size

        guard viewportSize != previousViewportSize else {
            return
        }

        previousViewportSize = viewportSize
        onViewportChanged?()
    }
}

// MARK: - Paper Background

/// Draws paper in the same fixed coordinates used by PDF export.
final class NotebookPaperView: UIView {
    var style: PaperStyle = .ruled {
        didSet {
            if oldValue != style {
                setNeedsDisplay()
            }
        }
    }

    /// Dark pages are drawn on black paper with lighter rules.
    var appearance: PageAppearance = .light {
        didSet {
            guard oldValue != appearance else {
                return
            }

            backgroundColor = appearance.paperColor
            setNeedsDisplay()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        backgroundColor = .white
        isOpaque = true
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else {
            return
        }

        context.setFillColor(appearance.paperColor.cgColor)
        context.fill(bounds)

        guard style != .blank else {
            return
        }

        context.setStrokeColor(appearance.ruleColor.cgColor)

        context.setLineWidth(1.2)

        let spacing: CGFloat = 48

        var y = spacing

        while y < bounds.height {
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(
                to: CGPoint(x: bounds.width, y: y)
            )

            y += spacing
        }

        if style == .grid {
            var x = spacing

            while x < bounds.width {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(
                    to: CGPoint(x: x, y: bounds.height)
                )

                x += spacing
            }
        }

        context.strokePath()
    }
}

// MARK: - Widened Stroke Eraser

/// Erases whole strokes with a wider, visible tip.
///
/// PencilKit's own stroke eraser has no usable width: its supported width
/// range is empty, so the size setting could never enlarge it. This layer
/// follows the eraser and removes every stroke the tip reaches, using the
/// size picked in the toolbar.
final class NotebookStrokeEraserView: UIView {
    /// Half the selected eraser width, in page points.
    var radius: CGFloat = 8 {
        didSet {
            guard oldValue != radius else {
                return
            }

            setNeedsDisplay()
        }
    }

    var onEraseBegan: (() -> Void)?
    var onEraseMoved: ((CGPoint) -> Void)?
    var onEraseEnded: (() -> Void)?
    var onEraseCancelled: (() -> Void)?

    private var cursor: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)

        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
        isHidden = true
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        guard let point = touches.first?.location(in: self) else {
            return
        }

        cursor = point
        setNeedsDisplay()

        onEraseBegan?()
        onEraseMoved?(point)
    }

    override func touchesMoved(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        guard let touch = touches.first else {
            return
        }

        let point = touch.location(in: self)

        cursor = point
        setNeedsDisplay()

        // Erase along every Pencil sample, so a quick swipe cannot skip
        // over thin handwriting between frames.
        if let coalesced = event?.coalescedTouches(for: touch) {
            for sample in coalesced {
                onEraseMoved?(sample.location(in: self))
            }
        } else {
            onEraseMoved?(point)
        }
    }

    override func touchesEnded(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        cursor = nil
        setNeedsDisplay()

        onEraseEnded?()
    }

    override func touchesCancelled(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        cursor = nil
        setNeedsDisplay()

        onEraseCancelled?()
    }

    override func draw(_ rect: CGRect) {
        guard let cursor,
              let context = UIGraphicsGetCurrentContext() else {
            return
        }

        let tip = UIBezierPath(
            ovalIn: CGRect(
                x: cursor.x - radius,
                y: cursor.y - radius,
                width: radius * 2,
                height: radius * 2
            )
        )

        context.saveGState()

        UIColor.systemGray.withAlphaComponent(0.18).setFill()
        tip.fill()

        UIColor.systemGray.setStroke()
        tip.lineWidth = 1.5
        tip.stroke()

        context.restoreGState()
    }
}

// MARK: - Selection Overlay

/// Sits above a page canvas while the select pen is active.
///
/// Dragging on empty paper draws a selection rectangle, dragging inside an
/// existing selection moves the selected strokes, and tapping clears it.
/// Touch coordinates match the page's drawing coordinates.
final class NotebookSelectionView: UIView {
    var onTouchBegan: (() -> Void)?
    var onTouchEnded: (() -> Void)?

    var onSelectFrame: ((CGRect) -> Void)?

    var onMoveBegan: ((CGPoint) -> Void)?
    var onMoveChanged: ((CGPoint) -> Void)?
    var onMoveEnded: (() -> Void)?

        /// Page-space outlines of the selected strokes.
    var highlightRects: [CGRect] = [] {
        didSet {
            updateSelectionShape()
        }
    }

    /// The box and the marquee are shape layers, not `draw(_:)` output:
    /// redrawing a page-sized view on every touch move is what made a
    /// drag stutter.
    private let selectionShape = CAShapeLayer()
    private let marqueeShape = CAShapeLayer()

    private var marqueeRect: CGRect? {
        didSet {
            updateMarqueeShape()
        }
    }

    private var startPoint: CGPoint?
    private var isMovingSelection = false

    /// One box around everything currently selected.
    ///
    /// The drag that moves a selection starts anywhere inside this box,
    /// not only on a stroke, which is what makes it feel direct.
    private var selectionBounds: CGRect? {
        highlightRects.reduce(nil) { result, rect in
            result?.union(rect) ?? rect
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
        isHidden = true

        layer.addSublayer(selectionShape)
        layer.addSublayer(marqueeShape)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        for shape in [selectionShape, marqueeShape] {
            shape.frame = bounds
        }
    }

    private func updateSelectionShape() {
        guard let bounds = selectionBounds else {
            selectionShape.path = nil
            return
        }

        let blue = UIColor.systemBlue.resolvedColor(with: traitCollection)

        selectionShape.fillColor = blue.withAlphaComponent(0.14).cgColor
        selectionShape.strokeColor = blue.withAlphaComponent(0.9).cgColor
        selectionShape.lineWidth = 1.5
        selectionShape.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: -8, dy: -8),
            cornerRadius: 8
        ).cgPath
    }

    private func updateMarqueeShape() {
        guard let marqueeRect,
              marqueeRect.width > 0,
              marqueeRect.height > 0 else {
            marqueeShape.path = nil
            return
        }

        let blue = UIColor.systemBlue.resolvedColor(with: traitCollection)

        marqueeShape.fillColor = blue.withAlphaComponent(0.18).cgColor
        marqueeShape.strokeColor = blue.cgColor
        marqueeShape.lineWidth = 1.5
        marqueeShape.path = UIBezierPath(
            roundedRect: marqueeRect,
            cornerRadius: 6
        ).cgPath
    }

    func clearSelection() {
        highlightRects = []
        marqueeRect = nil
    }

    override func touchesBegan(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        guard let point = touches.first?.location(in: self) else {
            return
        }

        // Keep the page from scrolling under the selection gesture.
        onTouchBegan?()

        startPoint = point
        isMovingSelection = selectionBounds?.contains(point) ?? false

        if isMovingSelection {
            onMoveBegan?(point)
        } else {
            marqueeRect = CGRect(origin: point, size: .zero)
        }
    }

    override func touchesMoved(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        guard let point = touches.first?.location(in: self),
              let start = startPoint else {
            return
        }

        if isMovingSelection {
            onMoveChanged?(point)
            return
        }

        marqueeRect = CGRect(
            x: min(start.x, point.x),
            y: min(start.y, point.y),
            width: abs(point.x - start.x),
            height: abs(point.y - start.y)
        )
    }

    override func touchesEnded(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        finishTouches(cancelled: false)
    }

    override func touchesCancelled(
        _ touches: Set<UITouch>,
        with event: UIEvent?
    ) {
        finishTouches(cancelled: true)
    }

    private func finishTouches(cancelled: Bool) {
        defer {
            startPoint = nil
            isMovingSelection = false
            onTouchEnded?()
        }

        if isMovingSelection {
            // Commit whatever the drag already moved, even when the
            // touch was interrupted.
            onMoveEnded?()
            return
        }

        let rect = marqueeRect ?? .zero

        marqueeRect = nil

        // A tap clears the selection instead of selecting nothing.
        if !cancelled, rect.width >= 4, rect.height >= 4 {
            onSelectFrame?(rect)
        }
    }

}

// MARK: - Shared Notebook Document

/// A scroll request. The token makes repeated requests for the same page
/// distinct, so a request is never silently dropped.
struct NotebookScrollRequest: Equatable {
    let pageID: UUID
    let token: UUID

    init(pageID: UUID) {
        self.pageID = pageID
        self.token = UUID()
    }
}

struct NotebookDocumentView: UIViewRepresentable {
    let bookID: UUID
    let pages: [NotePage]
    let paper: PaperStyle

    /// Whether pages are drawn light or dark. Imported PDF pages stay light.
    let pageAppearance: PageAppearance

    let pageWidth: CGFloat
    let pageHeight: CGFloat

    let penColor: UIColor

    /// The highlighter's own colour, remembered separately from the pen.
    let highlighterColor: UIColor

    let penWidth: CGFloat
    let highlighterWidth: CGFloat

    /// Marker ink is translucent in PencilKit; its alpha is scaled by this
    /// so the band stays light enough to read the writing through.
    static let highlighterAlpha: CGFloat = 0.5
    let tool: DrawingTool
    let eraserMode: EraserMode
    let eraserSize: EraserSize

    let scrollRequest: NotebookScrollRequest?
    let controller: NotebookCanvasController

    /// Supplies the PDF page shown behind the ink, if any.
    let pdfPageProvider: (PDFPageBackground) -> PDFPage?

    /// Supplies the decoded bitmap for a page image, by file name.
    let imageProvider: (String) -> UIImage?

    /// The image currently selected for editing.
    let selectedImageID: UUID?

    /// Reports a finger tap on an image, or on the page to finish editing.
    let onImageSelected: (UUID?) -> Void

    /// Live image geometry while a drag or resize is in progress.
    let onImagesChanged: (UUID, [PageImage]) -> Void

    /// Records one finished image edit for history.
    let onImageEditCommitted: (UUID, [PageImage]) -> Void

    let onDrawingChanged: (PKDrawing, UUID) -> Void

    /// Reports the drawing that a finished edit replaced, for history.
    let onDrawingEditCommitted: (UUID, Data) -> Void

    /// Reports a selection moved from one page to another, with the data
    /// both pages had before the move. The two pages share one history
    /// step, so a single undo puts the strokes back.
    let onDrawingMoveCommitted: (UUID, Data, UUID, Data) -> Void

    let onPageSelected: (UUID) -> Void
    var onAutoAddPage: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> NotebookScrollView {
        let scrollView = NotebookScrollView()

        scrollView.backgroundColor = .systemGroupedBackground
        scrollView.delegate = context.coordinator

        scrollView.showsVerticalScrollIndicator = true
        scrollView.showsHorizontalScrollIndicator = true

        scrollView.alwaysBounceVertical = true
        scrollView.alwaysBounceHorizontal = false

        scrollView.bounces = true
        scrollView.bouncesZoom = true

        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.contentInset = .zero
        scrollView.clipsToBounds = true

        // Fingers navigate. Apple Pencil writes.
        scrollView.panGestureRecognizer.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue)
        ]

        let documentView = UIView()
        documentView.backgroundColor = .clear

        scrollView.addSubview(documentView)

        let coordinator = context.coordinator

        coordinator.scrollView = scrollView
        coordinator.documentView = documentView

        scrollView.onViewportChanged = { [weak coordinator] in
            coordinator?.viewportChanged()
        }

        coordinator.installActions()

        coordinator.updateDocument()

        return scrollView
    }

    func updateUIView(
        _ scrollView: NotebookScrollView,
        context: Context
    ) {
        let coordinator = context.coordinator

        coordinator.parent = self

        coordinator.installActions()

        coordinator.updateDocument()
    }

    static func dismantleUIView(
        _ scrollView: NotebookScrollView,
        coordinator: Coordinator
    ) {
        coordinator.flushDrawings()

        coordinator.parent.controller.flushAction = nil
        coordinator.parent.controller.deleteSelectionAction = nil
        coordinator.parent.controller.clearSelectionAction = nil
        coordinator.parent.controller.reloadDrawingAction = nil
        coordinator.parent.controller.isPageVisibleAction = nil

        // A correction that never reached a canvas is dropped; the
        // freehand stroke it would have replaced is already saved.
        coordinator.cancelPendingShapes()

        scrollView.onViewportChanged = nil
        scrollView.delegate = nil

        coordinator.removeCanvasDelegates()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject,
                             UIScrollViewDelegate,
                             PKCanvasViewDelegate,
                             UIGestureRecognizerDelegate {

        var parent: NotebookDocumentView

        weak var scrollView: NotebookScrollView?
        weak var documentView: UIView?

        private final class PageComponents {
            let container: UIView
            let header: UILabel
            let paperView: NotebookPaperView
            let pdfView: PDFView
            /// Holds page images between the paper and the ink.
            let imagesView: UIView
            /// Finger-only editing layer above the ink.
            let imageEditingView: NotebookImageEditingView
            /// Sizeable whole-stroke eraser above the ink.
            let eraserView: NotebookStrokeEraserView
            let selectionView: NotebookSelectionView
            let canvas: PKCanvasView

            /// Shows a clean shape above the ink while the pencil rests at
            /// the end of a stroke.
            let shapePreviewView = ShapePreviewView()

            /// Times the pause that asks for a shape.
            let shapeHold = PenShapeHoldRecognizer()

            /// Temporary on-page report of the shape pipeline.
            let shapeDiagnosticsView = ShapeDiagnosticsView()

            /// Diagnostic twin of the hold recognizer, attached to the page
            /// instead of the canvas.
            let shapeProbe = PenSampleProbe()

            /// The strokes being moved, drawn as an image that follows
            /// the finger.
            ///
            /// PencilKit renders nothing when it is handed a new drawing
            /// while another view owns the touch, so a live move is shown
            /// above the canvas and only committed when the drag ends.
            let movePreviewView = UIImageView()

            /// Live image views, keyed by page image ID.
            var imageViews: [UUID: UIImageView] = [:]

            /// Last data accepted from storage or sent to storage.
            var synchronizedData: Data

            /// Data this canvas replaced with its own edit, kept so an
            /// older model snapshot is never mistaken for a newer drawing.
            var supersededData: Data?

            /// Do not reload a drawing while a stroke is in progress.
            var isDrawing = false

            /// The appearance the canvas is currently drawn with.
            var appearance: PageAppearance = .light

            /// The model data the current edit started from.
            ///
            /// Captured from the last synchronized data when the first
            /// change of an edit arrives, so an in-progress snapshot can
            /// never be stored as the "before" state.
            var pendingHistoryBaseline: Data?

            /// Records the edit once PencilKit stops changing the canvas,
            /// so history is kept even if the end-of-tool callback is missed.
            var historyFlushWorkItem: DispatchWorkItem?

            /// The tool last applied to this canvas, so an unrelated
            /// SwiftUI update does not rebuild (and restart) the PencilKit
            /// tool session in the middle of an edit.
            var appliedToolSignature: String?

            init(
                container: UIView,
                header: UILabel,
                paperView: NotebookPaperView,
                pdfView: PDFView,
                imagesView: UIView,
                imageEditingView: NotebookImageEditingView,
                eraserView: NotebookStrokeEraserView,
                selectionView: NotebookSelectionView,
                canvas: PKCanvasView,
                synchronizedData: Data
            ) {
                self.container = container
                self.header = header
                self.paperView = paperView
                self.pdfView = pdfView
                self.imagesView = imagesView
                self.imageEditingView = imageEditingView
                self.eraserView = eraserView
                self.selectionView = selectionView
                self.canvas = canvas
                self.synchronizedData = synchronizedData
            }
        }

        private var components: [UUID: PageComponents] = [:]
        private var canvasPageIDs: [ObjectIdentifier: UUID] = [:]

        private var loadedBookID: UUID?
        private var pageIDs: [UUID] = []

        private var lastPageSize: CGSize = .zero
        private var lastFitScale: CGFloat = 0
        private var lastIsPortrait: Bool?

        private var lastScrollToken: UUID?
        private var pendingScrollPageID: UUID?

        private var lastReportedPageID: UUID?

        private var isApplyingStoredDrawing = false
        private var isUpdatingLayout = false

        private var autoAddedPageIDs = Set<UUID>()

        /// The page's images as they were when the current gesture began.
        private var imageEditBaseline: [PageImage]?
        private var isManipulatingImage = false

        private var selection: StrokeSelection?

        /// A recognised shape waiting for its stroke to be committed.
        ///
        /// The shape is recognised while the pencil is still down, which is
        /// before PencilKit adds the freehand stroke to the drawing, so the
        /// replacement is held until the stroke exists.
        private struct PendingShape {
            let shape: RecognizedShape

            /// Strokes in the drawing before this pen stroke was added.
            let strokeCountBefore: Int

            /// Bounds of the freehand samples, used to find that stroke.
            let bounds: CGRect

            /// The history baseline that was pending when the stroke ended.
            var previousBaseline: Data?

            /// The freehand stroke that was hidden when preview appeared.
            /// Stored so it can be restored if the hold is cancelled.
            var hiddenStroke: PKStroke?

            /// The index where the hidden stroke was removed.
            var hiddenStrokeIndex: Int?
        }

        private var pendingShapes: [UUID: PendingShape] = [:]

        private let headerHeight: CGFloat = 36
        private let pageSpacing: CGFloat = 18
        private let topMargin: CGFloat = 16
        private let bottomMargin: CGFloat = 16

        init(_ parent: NotebookDocumentView) {
            self.parent = parent
        }

        private var pageSize: CGSize {
            CGSize(
                width: parent.pageWidth,
                height: parent.pageHeight
            )
        }

        private var pageCardHeight: CGFloat {
            headerHeight + parent.pageHeight
        }

        private var documentSize: CGSize {
            let count = parent.pages.count

            let height =
                topMargin
                + CGFloat(count) * pageCardHeight
                + CGFloat(max(0, count - 1)) * pageSpacing
                + bottomMargin

            return CGSize(
                width: parent.pageWidth,
                height: height
            )
        }

        private func pageTop(at index: Int) -> CGFloat {
            topMargin
                + CGFloat(index) * (pageCardHeight + pageSpacing)
        }

        // MARK: Document Updates

        func updateDocument() {
            guard let scrollView,
                  let documentView else {
                return
            }

            isUpdatingLayout = true
            defer { isUpdatingLayout = false }

            let bookChanged = loadedBookID != parent.bookID
            let newIDs = parent.pages.map(\.id)

            let structureChanged =
                bookChanged
                || newIDs != pageIDs
                || lastPageSize != pageSize

            if bookChanged {
                // NotebookView also uses .id(bookID), so a different
                // notebook normally receives a new representable.
                removeAllPages()

                loadedBookID = parent.bookID
                lastReportedPageID = nil
                lastScrollToken = nil
                pendingScrollPageID = nil
                lastFitScale = 0
                lastIsPortrait = nil

                scrollView.setZoomScale(1, animated: false)
                scrollView.setContentOffset(.zero, animated: false)
            }

            let wantedIDs = Set(newIDs)

            for id in Array(components.keys)
            where !wantedIDs.contains(id) {
                removePage(id)
            }

            for (index, page) in parent.pages.enumerated() {
                if components[page.id] == nil {
                    addPage(page, at: index)
                }

                guard let item = components[page.id] else {
                    continue
                }

                item.header.text = "Page \(index + 1)"
                item.paperView.style = parent.paper

                let appearance = effectiveAppearance(for: page)

                item.paperView.appearance = appearance
                item.container.backgroundColor = appearance.paperColor
                applyPageAppearance(appearance, item: item)

                updatePDFBackground(page, item: item)
                updateImageLayer(page, item: item)

                let isSelecting = parent.tool == .select

                // Image editing and stroke selection are mutually
                // exclusive; drawing keeps the pencil and gives images
                // only the finger.
                item.imageEditingView.images = page.images
                item.imageEditingView.selectedImageID =
                    parent.selectedImageID

                // The layer only draws selection chrome. Finger gestures
                // are recognized on the canvas, so this view can never
                // take a touch away from the ink.
                item.imageEditingView.isHidden = isSelecting

                let isStrokeErasing =
                    parent.tool == .eraser
                    && parent.eraserMode == .stroke

                item.selectionView.isHidden = !isSelecting

                if !isSelecting {
                    hideMovePreview(for: item)
                }

                item.eraserView.radius = parent.eraserSize.width / 2
                item.eraserView.isHidden = !isStrokeErasing
                item.eraserView.isUserInteractionEnabled = isStrokeErasing

                item.canvas.isUserInteractionEnabled =
                    !isSelecting && !isStrokeErasing

                // Shapes belong to the pen alone: erasing, selecting and
                // highlighting must keep behaving exactly as before.
                let shapesEnabled = parent.tool == .pen

                if item.shapeHold.isEnabled != shapesEnabled {
                    shapeLog(
                        pageID: page.id,
                        "tool gate",
                        "\(parent.tool.rawValue) → "
                            + (shapesEnabled ? "on" : "off")
                    )
                }

                item.shapeHold.isEnabled = shapesEnabled

                if !shapesEnabled {
                    discardPendingShape(pageID: page.id)
                }

                updateTool(for: item)
                synchronizeStoredDrawing(page, item: item)
            }

            if structureChanged {
                layoutPages()

                // Never assign frame to a view with a zoom transform.
                // Its bounds remain in unscaled document coordinates.
                documentView.bounds = CGRect(
                    origin: .zero,
                    size: documentSize
                )

                updateScaledDocumentExtent()
            }

            pageIDs = newIDs
            lastPageSize = pageSize

            let currentIDs = Set(newIDs)
            autoAddedPageIDs = autoAddedPageIDs.intersection(currentIDs)

            updateZoomConfiguration()
            updateScaledDocumentExtentIfNeeded(
                structureChanged: structureChanged
            )

            if let request = parent.scrollRequest,
               request.token != lastScrollToken {
                lastScrollToken = request.token
                pendingScrollPageID = request.pageID
            }

            performPendingScroll()
        }

        private func addPage(_ page: NotePage, at index: Int) {
            guard let documentView else {
                return
            }

            let container = UIView()
            container.backgroundColor = .white

            let header = UILabel()
            header.backgroundColor = .secondarySystemBackground
            header.textColor = .secondaryLabel
            header.font = .systemFont(ofSize: 12)
            header.text = "Page \(index + 1)"
            header.textAlignment = .center

            let appearance = effectiveAppearance(for: page)

            let paperView = NotebookPaperView()
            paperView.style = parent.paper
            paperView.appearance = appearance

            let canvas = PKCanvasView()

            canvas.overrideUserInterfaceStyle = .light
            #if targetEnvironment(simulator)
            canvas.drawingPolicy = .anyInput
            #else
            canvas.drawingPolicy = .pencilOnly
            #endif

            // Navigation belongs exclusively to the outer scroll view.
            canvas.isScrollEnabled = false
            canvas.bounces = false
            canvas.alwaysBounceVertical = false
            canvas.alwaysBounceHorizontal = false

            canvas.minimumZoomScale = 1
            canvas.maximumZoomScale = 1
            canvas.zoomScale = 1

            canvas.contentInsetAdjustmentBehavior = .never
            canvas.contentInset = .zero
            canvas.contentOffset = .zero

            canvas.backgroundColor = .clear
            canvas.isOpaque = false
            canvas.clipsToBounds = true

            canvas.showsVerticalScrollIndicator = false
            canvas.showsHorizontalScrollIndicator = false

            canvas.panGestureRecognizer.isEnabled = false
            canvas.pinchGestureRecognizer?.isEnabled = false

            // Load before assigning the delegate so initialization
            // cannot save a blank drawing over stored data.
            if page.drawingData.isEmpty {
                canvas.drawing = PKDrawing()
            } else {
                do {
                    canvas.drawing = appearance.mapped(
                        try PKDrawing(data: page.drawingData)
                    )
                } catch {
                    print(
                        "InkLite: Could not load page \(page.id): \(error)"
                    )

                    canvas.drawing = PKDrawing()
                }
            }

            let imagesView = UIView()
            imagesView.backgroundColor = .clear
            imagesView.isUserInteractionEnabled = false

            let imageEditingView = NotebookImageEditingView()

            let selectionView = NotebookSelectionView()

            let eraserView = NotebookStrokeEraserView()

            let item = PageComponents(
                container: container,
                header: header,
                paperView: paperView,
                pdfView: PDFView(),
                imagesView: imagesView,
                imageEditingView: imageEditingView,
                eraserView: eraserView,
                selectionView: selectionView,
                canvas: canvas,
                synchronizedData: page.drawingData
            )

            item.appearance = appearance

            let shapeHold = item.shapeHold

            shapeHold.onHold = { [weak self] samples in
                self?.shapeHoldDetected(pageID: page.id, samples: samples)
            }

            shapeHold.onHoldCancelled = { [weak self] in
                self?.discardPendingShape(pageID: page.id)
            }

            shapeHold.onStrokeEnded = { [weak self] in
                self?.scheduleShapeCommit(pageID: page.id)
            }

            shapeHold.onHoldMoved = { [weak self] point in
                self?.updateShapePreview(pageID: page.id, point: point)
            }

            shapeHold.onDiagnostic = { [weak self] message in
                self?.shapeLog(pageID: page.id, message)
            }

            canvas.addGestureRecognizer(shapeHold)

            item.shapeProbe.onEvent = { [weak self] message in
                self?.shapeLog(pageID: page.id, message)
            }

            container.addGestureRecognizer(item.shapeProbe)

            // How PencilKit's own recognizer is configured decides whether a
            // sibling observer can see a pencil stroke at all.
            let drawingRecognizer = canvas.drawingGestureRecognizer
            let isExclusive =
                drawingRecognizer.requiresExclusiveTouchType
            let drawingTypes =
                "\(drawingRecognizer.allowedTouchTypes)"

            ShapeDiagnostics.console(
                "drawing recognizer: \(type(of: drawingRecognizer))"
                    + ", exclusive: \(isExclusive)"
                    + ", types: \(drawingTypes)",
                pageID: page.id
            )

            configurePDFView(item.pdfView)

            selectionView.onTouchBegan = { [weak self] in
                self?.scrollView?.isScrollEnabled = false
            }

            selectionView.onTouchEnded = { [weak self] in
                self?.scrollView?.isScrollEnabled = true
            }

            selectionView.onSelectFrame = { [weak self] rect in
                self?.selectStrokes(in: rect, pageID: page.id)
            }

            selectionView.onMoveBegan = { [weak self] point in
                self?.beginMovingSelection(at: point, pageID: page.id)
            }

            selectionView.onMoveChanged = { [weak self] point in
                self?.moveSelection(to: point, pageID: page.id)
            }

            selectionView.onMoveEnded = { [weak self] in
                self?.endMovingSelection(pageID: page.id)
            }

            eraserView.onEraseBegan = { [weak self] in
                // Erasing must not drag the page around.
                self?.scrollView?.isScrollEnabled = false
                self?.beginErasing(pageID: page.id)
            }

            eraserView.onEraseMoved = { [weak self] point in
                self?.eraseStrokes(at: point, pageID: page.id)
            }

            eraserView.onEraseEnded = { [weak self] in
                self?.scrollView?.isScrollEnabled = true
                self?.endErasing(pageID: page.id)
            }

            eraserView.onEraseCancelled = { [weak self] in
                self?.scrollView?.isScrollEnabled = true
                self?.endErasing(pageID: page.id)
            }

            // Fingers edit images. `allowedTouchTypes` is the reliable way
            // to keep an Apple Pencil out of these recognizers, so a stroke
            // can never be stolen by the image layer.
            let imageTap = UITapGestureRecognizer(
                target: self,
                action: #selector(handleImageTap(_:))
            )

            imageTap.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue)
            ]

            let imagePan = UIPanGestureRecognizer(
                target: self,
                action: #selector(handleImagePan(_:))
            )

            imagePan.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue)
            ]

            imagePan.maximumNumberOfTouches = 1
            imagePan.delegate = self

            canvas.addGestureRecognizer(imageTap)
            canvas.addGestureRecognizer(imagePan)

            components[page.id] = item
            canvasPageIDs[ObjectIdentifier(canvas)] = page.id

            container.addSubview(header)
            container.addSubview(paperView)
            container.addSubview(item.pdfView)

            // Layering: paper or PDF page, then images, then ink.
            container.addSubview(imagesView)

            container.addSubview(canvas)

            // The clean shape is previewed above the ink while the pencil
            // is still down, so the correction is visible before release.
            container.addSubview(item.shapePreviewView)
            container.addSubview(item.shapeDiagnosticsView)

            // A moving selection is previewed above the ink but below the
            // selection box, which stays on top of it.
            let preview = item.movePreviewView
            preview.isUserInteractionEnabled = false
            preview.backgroundColor = .clear
            preview.contentMode = .topLeft
            preview.isHidden = true
            container.addSubview(preview)

            // Finger editing chrome stays above the ink.
            container.addSubview(imageEditingView)

            container.addSubview(selectionView)

            // The eraser tip and its stroke filtering sit on top, so no
            // other layer can take a touch from it while erasing.
            container.addSubview(eraserView)

            documentView.addSubview(container)

            updateTool(for: item)

            canvas.delegate = self
        }

        private func removePage(_ id: UUID) {
            discardPendingShape(pageID: id)

            guard let item = components.removeValue(forKey: id) else {
                return
            }

            item.canvas.delegate = nil

            canvasPageIDs.removeValue(
                forKey: ObjectIdentifier(item.canvas)
            )

            item.container.removeFromSuperview()
            autoAddedPageIDs.remove(id)

            if imagePan?.pageID == id {
                imagePan = nil
            }

            if selection?.pageID == id {
                selection = nil

                DispatchQueue.main.async { [weak self] in
                    self?.setHasSelection(false)
                }
            }
        }

        private func removeAllPages() {
            for id in Array(components.keys) {
                removePage(id)
            }

            pageIDs = []
            autoAddedPageIDs.removeAll()
        }

        func removeCanvasDelegates() {
            for item in components.values {
                item.canvas.delegate = nil
                item.pdfView.document = nil
            }
        }

        // MARK: PDF Background

        private func configurePDFView(_ pdfView: PDFView) {
            pdfView.backgroundColor = .white
            pdfView.displayMode = .singlePage
            pdfView.displayDirection = .vertical
            pdfView.displayBox = .cropBox
            pdfView.displaysPageBreaks = false
            pdfView.pageBreakMargins = .zero
            pdfView.pageShadowsEnabled = false
            pdfView.autoScales = true
            pdfView.isUserInteractionEnabled = false
            pdfView.isHidden = true
        }

        private func updatePDFBackground(
            _ page: NotePage,
            item: PageComponents
        ) {
            guard let background = page.pdfBackground else {
                item.pdfView.isHidden = true
                item.paperView.isHidden = false
                return
            }

            if item.pdfView.document == nil,
               let pdfPage = parent.pdfPageProvider(background),
               let document = pdfPage.document {

                item.pdfView.document = document
                item.pdfView.go(to: pdfPage)
            }

            let showsPDF = item.pdfView.document != nil

            item.pdfView.isHidden = !showsPDF
            item.paperView.isHidden = showsPDF
        }

        /// Keeps the page's image views in step with the model.
        ///
        /// Images live in their own layer under the canvas, so adding or
        /// selecting one never touches the PencilKit drawing.
        private func updateImageLayer(
            _ page: NotePage,
            item: PageComponents
        ) {
            let wanted = Set(page.images.map(\.id))

            for id in item.imageViews.keys.filter(
                { !wanted.contains($0) }
            ) {
                item.imageViews[id]?.removeFromSuperview()
                item.imageViews.removeValue(forKey: id)
            }

            for image in page.images {
                let view: UIImageView

                if let existing = item.imageViews[image.id] {
                    view = existing
                } else {
                    view = UIImageView()
                    view.contentMode = .scaleAspectFit
                    view.clipsToBounds = true
                    view.image = parent.imageProvider(image.fileName)

                    item.imageViews[image.id] = view
                    item.imagesView.addSubview(view)
                }

                // Selection chrome is drawn by the editing layer above
                // the ink, so the bitmap itself stays untouched.
                view.frame = image.frame(in: pageSize)
            }
        }

        private func layoutPages() {
            for (index, page) in parent.pages.enumerated() {
                guard let item = components[page.id] else {
                    continue
                }

                item.container.frame = CGRect(
                    x: 0,
                    y: pageTop(at: index),
                    width: parent.pageWidth,
                    height: pageCardHeight
                )

                item.header.frame = CGRect(
                    x: 0,
                    y: 0,
                    width: parent.pageWidth,
                    height: headerHeight
                )

                let canvasRect = CGRect(
                    x: 0,
                    y: headerHeight,
                    width: parent.pageWidth,
                    height: parent.pageHeight
                )

                item.paperView.frame = canvasRect
                item.canvas.frame = canvasRect
                item.shapePreviewView.frame = canvasRect

                // The report sits at the bottom of the page, away from
                // where a shape is usually drawn.
                item.shapeDiagnosticsView.frame = CGRect(
                    x: 8,
                    y: canvasRect.maxY - 96,
                    width: max(0, canvasRect.width - 16),
                    height: 88
                )
                item.pdfView.frame = canvasRect
                item.imagesView.frame = canvasRect
                item.imageEditingView.frame = canvasRect
                item.selectionView.frame = canvasRect
                item.eraserView.frame = canvasRect

                item.canvas.contentSize = pageSize
            }

            updateHandleScale()
        }

        // MARK: Appearance

        /// The appearance a page is drawn with.
        ///
        /// An imported PDF is the page's own background and must never be
        /// inverted, so those pages keep light ink on their document.
        private func effectiveAppearance(
            for page: NotePage
        ) -> PageAppearance {
            page.pdfBackground == nil ? parent.pageAppearance : .light
        }

        /// Re-derives the on-screen drawing for a new appearance.
        ///
        /// Storage is untouched: the visible copy is built from the last
        /// synchronized data, which keeps the original ink colours.
        private func applyPageAppearance(
            _ appearance: PageAppearance,
            item: PageComponents
        ) {
            guard item.appearance != appearance,
                  !item.isDrawing else {
                return
            }

            item.appearance = appearance

            let stored: PKDrawing

            if item.synchronizedData.isEmpty {
                stored = PKDrawing()
            } else if let decoded = try? PKDrawing(
                data: item.synchronizedData
            ) {
                stored = decoded
            } else {
                return
            }

            isApplyingStoredDrawing = true

            item.canvas.drawing = appearance.mapped(stored)

            isApplyingStoredDrawing = false
        }

        // MARK: Drawing Synchronization

        private func synchronizeStoredDrawing(
            _ page: NotePage,
            item: PageComponents
        ) {
            guard !item.isDrawing,
                  page.drawingData != item.synchronizedData else {
                return
            }

            // The model can still hand over a snapshot taken before this
            // canvas published its own edit. Showing it would undo the
            // edit on screen even though the model already has it.
            if page.drawingData == item.supersededData {
                return
            }

            let drawing: PKDrawing

            do {
                drawing = page.drawingData.isEmpty
                    ? PKDrawing()
                    : try PKDrawing(data: page.drawingData)
            } catch {
                // Leave the live canvas unchanged if saved data
                // cannot be decoded.
                print(
                    "InkLite: Could not synchronize page \(page.id): \(error)"
                )
                return
            }

            // A different model drawing replaces whatever the canvas was
            // editing, so an unrecorded baseline no longer applies.
            clearPendingHistory(for: item)

            let appearance = effectiveAppearance(for: page)

            item.appearance = appearance

            isApplyingStoredDrawing = true

            item.synchronizedData = page.drawingData
            item.canvas.drawing = appearance.mapped(drawing)

            isApplyingStoredDrawing = false
        }

        /// Applies a history result to the visible canvas.
        func reloadDrawing(_ data: Data, for pageID: UUID) {
            guard let item = components[pageID] else {
                return
            }

            let drawing: PKDrawing

            if data.isEmpty {
                drawing = PKDrawing()
            } else if let decoded = try? PKDrawing(data: data) {
                drawing = decoded
            } else {
                return
            }

            item.isDrawing = false
            clearPendingHistory(for: item)

            if let page = parent.pages.first(where: { $0.id == pageID }) {
                item.appearance = effectiveAppearance(for: page)
            }

            isApplyingStoredDrawing = true

            item.synchronizedData = data
            item.canvas.drawing = item.appearance.mapped(drawing)

            isApplyingStoredDrawing = false
        }

        /// Whether a page's card intersects the visible viewport.
        ///
        /// Checking the live scroll view keeps Undo and Redo from moving a
        /// viewport that already shows the page being restored.
        func isPageVisible(_ pageID: UUID) -> Bool {
            guard let scrollView,
                  let item = components[pageID],
                  scrollView.bounds.width > 0,
                  scrollView.bounds.height > 0 else {
                return false
            }

            let frame = item.container.convert(
                item.container.bounds,
                to: scrollView
            )

            let visible = CGRect(
                origin: scrollView.contentOffset,
                size: scrollView.bounds.size
            )

            return visible.intersects(frame)
        }

        func canvasViewDidBeginUsingTool(
            _ canvasView: PKCanvasView
        ) {
            guard let id = canvasPageIDs[ObjectIdentifier(canvasView)],
                  let item = components[id] else {
                return
            }

            shapeLog(pageID: id, "tool began")

            // A correction left over from an earlier stroke cannot apply
            // to this one, which is about to replace it.
            if let pending = pendingShapes[id] {
                abandonPendingShape(pageID: id, pending: pending)
            }

            // The baseline is captured on the first drawing change instead.
            // PencilKit can begin a session again without ending the last
            // one, and capturing here could store an in-progress snapshot
            // as the "before" state.
            item.isDrawing = true
        }

        func canvasViewDidEndUsingTool(
            _ canvasView: PKCanvasView
        ) {
            guard let id = canvasPageIDs[ObjectIdentifier(canvasView)],
                  let item = components[id] else {
                return
            }

            item.isDrawing = false

            shapeLog(
                pageID: id,
                "tool ended",
                "pending: \(pendingShapes[id] != nil)"
            )

            if pendingShapes[id] != nil {
                // The correction is the undoable step, so the freehand
                // stroke is published but not recorded on its own.
                pendingShapes[id]?.previousBaseline =
                    item.pendingHistoryBaseline

                clearPendingHistory(for: item)
                publishDrawing(from: item, pageID: id)
                scheduleShapeCommit(pageID: id)
            } else {
                publishDrawing(from: item, pageID: id)
                recordPendingHistory(for: id, item: item)
            }

            // An appearance change that arrived mid-stroke was deferred
            // above; the settled canvas can adopt it now.
            if let page = parent.pages.first(where: { $0.id == id }) {
                applyPageAppearance(
                    effectiveAppearance(for: page),
                    item: item
                )
            }

            checkAutoAddPage(for: canvasView, pageID: id)
        }

        func canvasViewDrawingDidChange(
            _ canvasView: PKCanvasView
        ) {
            guard !isApplyingStoredDrawing,
                  let id = canvasPageIDs[ObjectIdentifier(canvasView)],
                  let item = components[id] else {
                return
            }

            captureHistoryBaseline(for: item)
            publishDrawing(from: item, pageID: id)
            scheduleHistoryRecord(for: id, item: item)

            if let pending = pendingShapes[id] {
                shapeLog(
                    pageID: id,
                    "drawing changed while pending",
                    "strokes: \(canvasView.drawing.strokes.count) (had \(pending.strokeCountBefore))"
                )

                // The freehand stroke just got added. Hide it so only the clean preview shows.
                if canvasView.drawing.strokes.count > pending.strokeCountBefore,
                   pending.hiddenStroke == nil {
                    let newStrokeIndex = pending.strokeCountBefore
                    if newStrokeIndex < canvasView.drawing.strokes.count {
                        let newStroke = canvasView.drawing.strokes[newStrokeIndex]
                        let newBounds = newStroke.renderBounds
                        let target = pending.bounds.insetBy(dx: -8, dy: -8)
                        let overlap = newBounds.intersection(target)
                        if !overlap.isNull, overlap.width > 0, overlap.height > 0 {
                            var strokes = canvasView.drawing.strokes
                            strokes.remove(at: newStrokeIndex)
                            canvasView.drawing = PKDrawing(strokes: strokes)
                            
                            // Update the pending shape with the hidden stroke info
                            pendingShapes[id] = PendingShape(
                                shape: pending.shape,
                                strokeCountBefore: pending.strokeCountBefore,
                                bounds: pending.bounds,
                                previousBaseline: pending.previousBaseline,
                                hiddenStroke: newStroke,
                                hiddenStrokeIndex: newStrokeIndex
                            )
                            
                            shapeLog(pageID: id, "hidden freehand stroke", "index \(newStrokeIndex)")
                        }
                    }
                }
            }

            checkAutoAddPage(for: canvasView, pageID: id)
        }

        // MARK: Drawing History

        /// Remembers the model data the current edit started from.
        private func captureHistoryBaseline(for item: PageComponents) {
            guard item.pendingHistoryBaseline == nil else {
                return
            }

            // `synchronizedData` holds the last data the model accepted, so
            // reading it before publishing keeps the pre-edit state.
            item.pendingHistoryBaseline = item.synchronizedData
        }

        /// Records the edit after a short pause, in case PencilKit does not
        /// report the end of the tool session.
        private func scheduleHistoryRecord(
            for pageID: UUID,
            item: PageComponents
        ) {
            item.historyFlushWorkItem?.cancel()

            let work = DispatchWorkItem { [weak self, weak item] in
                guard let self, let item else {
                    return
                }

                self.recordPendingHistory(for: pageID, item: item)
            }

            item.historyFlushWorkItem = work

            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.4,
                execute: work
            )
        }

        /// Adds the finished edit to the notebook's history, exactly once.
        private func recordPendingHistory(
            for pageID: UUID,
            item: PageComponents
        ) {
            item.historyFlushWorkItem?.cancel()
            item.historyFlushWorkItem = nil

            guard let baseline = item.pendingHistoryBaseline else {
                return
            }

            item.pendingHistoryBaseline = nil

            let after = item.appearance.mapped(item.canvas.drawing)
                .dataRepresentation()

            // A tap that changed nothing must not fill the undo stack.
            guard after != baseline else {
                return
            }

            parent.onDrawingEditCommitted(pageID, baseline)
        }

        /// Drops an edit that has not been recorded yet.
        private func clearPendingHistory(for item: PageComponents) {
            item.pendingHistoryBaseline = nil
            item.historyFlushWorkItem?.cancel()
            item.historyFlushWorkItem = nil
        }

        // MARK: Shape Recognition

        /// Reports one stage of the shape pipeline.
        ///
        /// Temporary: it goes to the debug console and to the page's own
        /// HUD, so a single iPad test shows which stage was reached. It does
        /// nothing unless `ShapeDiagnostics.isEnabled` is true.
        private func shapeLog(
            pageID: UUID,
            _ stage: String,
            _ detail: String = ""
        ) {
            guard ShapeDiagnostics.isEnabled else {
                return
            }

            let message = detail.isEmpty ? stage : "\(stage) · \(detail)"

            ShapeDiagnostics.console(message, pageID: pageID)
            components[pageID]?.shapeDiagnosticsView.report(message)
        }

        /// The pencil rested at the end of a stroke, so the stroke is
        /// offered as a clean shape.
        private func shapeHoldDetected(
            pageID: UUID,
            samples: [CGPoint]
        ) {
            guard parent.tool == .pen,
                  let item = components[pageID] else {
                return
            }

            // Whatever is already waiting belongs to an earlier stroke.
            discardPendingShape(pageID: pageID)

            let bounds = ShapeGeometry.boundingBox(samples)

            shapeLog(
                pageID: pageID,
                "recognize",
                "\(samples.count) samples, "
                    + "\(Int(ShapeGeometry.length(of: samples))) pt, "
                    + "\(Int(bounds.width))×\(Int(bounds.height))"
            )

            guard let shape = ShapeRecognizer.recognize(samples) else {
                shapeLog(pageID: pageID, "recognize → no shape")
                return
            }

            shapeLog(
                pageID: pageID,
                "recognize → \(shape.kind.rawValue)",
                "confidence "
                    + "\(String(format: "%.2f", Double(shape.confidence)))"
            )

            // The freehand stroke isn't in the drawing yet (PencilKit adds it after
            // the stroke ends). We'll hide it in canvasViewDrawingDidChange when it appears.
            // Record the stroke count before this stroke so we can find the new one.
            let strokeCountBefore = item.canvas.drawing.strokes.count

            pendingShapes[pageID] = PendingShape(
                shape: shape,
                strokeCountBefore: strokeCountBefore,
                bounds: bounds,
                previousBaseline: nil,
                hiddenStroke: nil,
                hiddenStrokeIndex: nil
            )

            // The freehand stroke will be hidden when it appears, so the clean shape is drawn above the ink.
            item.shapePreviewView.show(
                ShapeGeometry.path(for: shape),
                color: item.appearance.mapped(parent.penColor),
                width: parent.penWidth
            )
            
            // Store the hold anchor for stretching calculations
            if let anchor = samples.last {
                item.shapePreviewView.holdAnchor = anchor
            }

            shapeLog(
                pageID: pageID,
                "preview shown",
                "strokes: \(item.canvas.drawing.strokes.count), waiting for stroke at index \(strokeCountBefore)"
            )
        }

        /// Updates the shape preview while the user drags during an active hold.
        private func updateShapePreview(pageID: UUID, point: CGPoint) {
            guard let item = components[pageID] else { return }
            item.shapePreviewView.updatePath(for: point, holdAnchor: item.shapePreviewView.holdAnchor)
        }

        /// Applies a pending shape once its stroke has been committed.
        private func scheduleShapeCommit(pageID: UUID) {
            guard pendingShapes[pageID] != nil else {
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                [weak self] in

                self?.commitPendingShape(pageID: pageID, attempt: 0)
            }
        }

        private func commitPendingShape(pageID: UUID, attempt: Int) {
            guard let pending = pendingShapes[pageID],
                  let item = components[pageID] else {
                return
            }

            guard parent.tool == .pen else {
                discardPendingShape(pageID: pageID)
                return
            }

            let drawing = item.canvas.drawing

            shapeLog(
                pageID: pageID,
                "commit #\(attempt)",
                "strokes \(drawing.strokes.count)"
                    + " (had \(pending.strokeCountBefore))"
            )

            // PencilKit adds the finished stroke a moment after the touch
            // ends, so a missing stroke is retried rather than dropped.
            guard drawing.strokes.count > pending.strokeCountBefore,
                  let index = strokeIndex(for: pending, in: drawing) else {
                guard attempt < 12 else {
                    shapeLog(pageID: pageID, "stroke never appeared")
                    abandonPendingShape(pageID: pageID, pending: pending)
                    return
                }

                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.04
                ) { [weak self] in
                    self?.commitPendingShape(
                        pageID: pageID,
                        attempt: attempt + 1
                    )
                }

                return
            }

            pendingShapes.removeValue(forKey: pageID)

            shapeLog(
                pageID: pageID,
                "stroke found",
                "index \(index) of \(drawing.strokes.count)"
            )

            let original = drawing.strokes[index]
            let replacements = shapeStrokes(
                for: pending.shape,
                like: original
            )

            guard !replacements.isEmpty else {
                abandonPendingShape(pageID: pageID, pending: pending)
                return
            }

            var strokes = drawing.strokes

            // The shape takes the stroke's place in the stack, so it keeps
            // being drawn under the ink that was already above it.
            strokes.remove(at: index)
            strokes.insert(contentsOf: replacements, at: index)

            let corrected = PKDrawing(strokes: strokes)

            // The canvas holds the freehand stroke even if the model has
            // not been told about it yet, so it is the reliable "before"
            // state for a single undoable correction.
            let freehandData = item.appearance.mapped(drawing)
                .dataRepresentation()

            let correctedData = item.appearance.mapped(corrected)
                .dataRepresentation()

            guard correctedData != freehandData else {
                item.shapePreviewView.clear()
                return
            }

            clearPendingHistory(for: item)

            // The model takes the corrected drawing directly: PencilKit can
            // ignore a drawing assigned while it is still finishing a touch.
            commit(drawing: corrected, item: item, pageID: pageID)

            isApplyingStoredDrawing = true
            item.canvas.drawing = corrected
            isApplyingStoredDrawing = false

            // One undo step: the freehand stroke, then the clean shape.
            parent.onDrawingEditCommitted(pageID, freehandData)

            shapeLog(
                pageID: pageID,
                "replaced",
                "\(replacements.count) stroke(s), \(pending.shape.kind.rawValue)"
            )

            // If the canvas did not take the new drawing, it is reloaded so
            // the page never keeps showing ink the model no longer has.
            DispatchQueue.main.async { [weak self, weak item] in
                guard let self, let item else {
                    return
                }

                if item.appearance.mapped(item.canvas.drawing)
                    .dataRepresentation() != correctedData {
                    self.shapeLog(
                        pageID: pageID,
                        "canvas rejected the shape, reloaded"
                    )

                    self.reloadDrawing(correctedData, for: pageID)
                } else {
                    self.shapeLog(pageID: pageID, "verified in canvas")
                }

                // The preview stays up for one more frame so the page does
                // not blink between the freehand and the clean shape.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    item.shapePreviewView.clear()
                }
            }
        }

        /// Finds the stroke a pending shape belongs to.
        ///
        /// PencilKit appends a finished stroke, so the newest stroke is
        /// tried first; the bounds check keeps an unrelated edit from being
        /// replaced if the drawing moved on in the meantime.
        private func strokeIndex(
            for pending: PendingShape,
            in drawing: PKDrawing
        ) -> Int? {
            let target = pending.bounds.insetBy(dx: -8, dy: -8)

            var index = drawing.strokes.count - 1

            while index >= pending.strokeCountBefore {
                let bounds = drawing.strokes[index].renderBounds
                let overlap = bounds.intersection(target)

                if !overlap.isNull,
                   overlap.width > 0,
                   overlap.height > 0 {
                    let smaller = min(
                        bounds.width * bounds.height,
                        target.width * target.height
                    )

                    let coverage = (overlap.width * overlap.height)
                        / max(smaller, 1)

                    if coverage >= 0.5 {
                        return index
                    }
                }

                index -= 1
            }

            return nil
        }

        /// Builds PencilKit strokes for a recognised shape.
        ///
        /// The original stroke's ink and width are reused, so the clean
        /// shape keeps the user's colour and approximate thickness and is
        /// mapped by the page appearance like every other stroke.
        private func shapeStrokes(
            for shape: RecognizedShape,
            like original: PKStroke
        ) -> [PKStroke] {
            let width = max(
                1,
                original.path[original.path.startIndex].size.width
            )

            let size = CGSize(width: width, height: width)
            let spacing = max(1.5, min(4, width * 0.5))
            let date = Date()

            return shape.polylines.compactMap { polyline in
                let points = ShapeGeometry.densified(
                    polyline.points,
                    closed: polyline.isClosed,
                    spacing: spacing
                )

                guard points.count >= 2 else {
                    return nil
                }

                var strokePoints: [PKStrokePoint] = []
                var travelled: CGFloat = 0

                for (index, point) in points.enumerated() {
                    if index > 0 {
                        travelled += ShapeGeometry.distance(
                            points[index - 1],
                            point
                        )
                    }

                    strokePoints.append(
                        PKStrokePoint(
                            location: point,
                            timeOffset: TimeInterval(travelled / 400),
                            size: size,
                            opacity: 1,
                            force: 1,
                            azimuth: 0,
                            altitude: .pi / 2
                        )
                    )
                }

                let path = PKStrokePath(
                    controlPoints: strokePoints,
                    creationDate: date
                )

                return PKStroke(
                    ink: original.ink,
                    path: path,
                    transform: .identity,
                    mask: nil
                )
            }
        }

        /// Drops a correction that can no longer be applied.
        private func discardPendingShape(pageID: UUID) {
            if let pending = pendingShapes.removeValue(forKey: pageID) {
                shapeLog(pageID: pageID, "pending discarded")

                // Restore the hidden freehand stroke if it was removed
                if let hiddenStroke = pending.hiddenStroke,
                   let hiddenIndex = pending.hiddenStrokeIndex,
                   let item = components[pageID] {
                    var strokes = item.canvas.drawing.strokes
                    let insertIndex = min(hiddenIndex, strokes.count)
                    strokes.insert(hiddenStroke, at: insertIndex)
                    item.canvas.drawing = PKDrawing(strokes: strokes)
                    shapeLog(pageID: pageID, "restored freehand stroke", "index \(insertIndex)")
                }
            }

            components[pageID]?.shapePreviewView.clear()
        }

        /// Drops a correction and records the freehand stroke it belonged
        /// to, so the stroke can still be undone on its own.
        private func abandonPendingShape(
            pageID: UUID,
            pending: PendingShape
        ) {
            shapeLog(pageID: pageID, "pending abandoned")

            // Restore the hidden freehand stroke if it was removed
            if let hiddenStroke = pending.hiddenStroke,
               let hiddenIndex = pending.hiddenStrokeIndex,
               let item = components[pageID] {
                var strokes = item.canvas.drawing.strokes
                let insertIndex = min(hiddenIndex, strokes.count)
                strokes.insert(hiddenStroke, at: insertIndex)
                item.canvas.drawing = PKDrawing(strokes: strokes)
                shapeLog(pageID: pageID, "restored freehand stroke", "index \(insertIndex)")
            }

            discardPendingShape(pageID: pageID)

            guard let item = components[pageID] else {
                return
            }

            guard let baseline = pending.previousBaseline else {
                return
            }

            item.pendingHistoryBaseline = baseline
            recordPendingHistory(for: pageID, item: item)
        }

        /// Drops every correction that has not been applied yet.
        func cancelPendingShapes() {
            for pageID in Array(pendingShapes.keys) {
                guard let pending = pendingShapes.removeValue(
                    forKey: pageID
                ) else {
                    continue
                }

                // Restore the hidden freehand stroke if it was removed
                if let hiddenStroke = pending.hiddenStroke,
                   let hiddenIndex = pending.hiddenStrokeIndex,
                   let item = components[pageID] {
                    var strokes = item.canvas.drawing.strokes
                    let insertIndex = min(hiddenIndex, strokes.count)
                    strokes.insert(hiddenStroke, at: insertIndex)
                    item.canvas.drawing = PKDrawing(strokes: strokes)
                    shapeLog(pageID: pageID, "restored freehand stroke", "index \(insertIndex)")
                }

                components[pageID]?.shapePreviewView.clear()

                guard let item = components[pageID],
                      let baseline = pending.previousBaseline else {
                    continue
                }

                item.pendingHistoryBaseline = baseline
                recordPendingHistory(for: pageID, item: item)
            }
        }

        private func checkAutoAddPage(
            for canvasView: PKCanvasView,
            pageID: UUID
        ) {
            guard !isManipulatingImage,
                  parent.tool == .pen || parent.tool == .highlighter,
                  let lastPage = parent.pages.last,
                  lastPage.id == pageID,
                  !autoAddedPageIDs.contains(pageID) else {
                return
            }

            let drawing = canvasView.drawing
            guard !drawing.strokes.isEmpty else {
                return
            }

            // Ruled line spacing is ~48 points.
            // 200 points from bottom is roughly the bottom ~4 lines of the page.
            let canvasBottomThreshold = parent.pageHeight - 200
            let hitCanvasBottom = drawing.bounds.maxY >= canvasBottomThreshold

            // Viewport / screen coordinate space:
            // When drawing near the bottom of the visible screen.
            var hitScreenBottom = false
            if let scrollView {
                let drawingBoundsInScroll = canvasView.convert(
                    drawing.bounds,
                    to: scrollView
                )
                let visibleBottomInScroll =
                    scrollView.contentOffset.y + scrollView.bounds.height

                // Within 120 points of the bottom edge of the visible viewport,
                // and past the middle of the page.
                if drawingBoundsInScroll.maxY >= visibleBottomInScroll - 120
                    && drawing.bounds.maxY >= parent.pageHeight * 0.5 {
                    hitScreenBottom = true
                }
            }

            if hitCanvasBottom || hitScreenBottom {
                autoAddedPageIDs.insert(pageID)
                parent.onAutoAddPage?()
            }
        }

        private func publishDrawing(
            from item: PageComponents,
            pageID: UUID
        ) {
            commit(
                drawing: item.canvas.drawing,
                item: item,
                pageID: pageID
            )
        }

        /// Saves a drawing produced by the app itself and informs SwiftUI.
        ///
        /// `synchronizedData` is updated first, so the next view update
        /// sees matching data and does not reload this canvas.
        private func commit(
            drawing: PKDrawing,
            item: PageComponents,
            pageID: UUID
        ) {
            // The canvas shows the current appearance; storage always
            // keeps the original ink colours.
            let storedDrawing = item.appearance.mapped(drawing)
            let data = storedDrawing.dataRepresentation()

            guard data != item.synchronizedData else {
                return
            }

            item.supersededData = item.synchronizedData
            item.synchronizedData = data

            parent.onDrawingChanged(storedDrawing, pageID)
        }

        func flushDrawings() {
            for (pageID, item) in components {
                // Only the canvas can be ahead of the model here: applying
                // history updates `synchronizedData` before the canvas, and
                // any model change is adopted the same way. Comparing with
                // `parent.pages` would read the last SwiftUI snapshot, which
                // can be older than the store, and would write the pre-undo
                // drawing back into the model.
                let drawing = item.appearance.mapped(
                    item.canvas.drawing
                )
                let data = drawing.dataRepresentation()

                if data != item.synchronizedData {
                    item.synchronizedData = data
                    parent.onDrawingChanged(drawing, pageID)
                }

                // Publish the edit before the caller changes any history.
                recordPendingHistory(for: pageID, item: item)
            }
        }

        func installActions() {
            let controller = parent.controller

            controller.flushAction = { [weak self] in
                self?.flushDrawings()
            }

            controller.deleteSelectionAction = { [weak self] in
                self?.deleteSelectedStrokes()
            }

            controller.clearSelectionAction = { [weak self] in
                self?.clearSelection()
            }

            controller.reloadDrawingAction = { [weak self] pageID, data in
                self?.reloadDrawing(data, for: pageID)
            }

            controller.isPageVisibleAction = { [weak self] pageID in
                self?.isPageVisible(pageID) ?? false
            }

            controller.scrollToPageAction = { [weak self] pageID in
                self?.scrollToPage(pageID)
            }
        }

        // MARK: Selection

        private struct StrokeSelection {
            let pageID: UUID
            let strokeIndices: Set<Int>
            var rects: [CGRect]

            /// Drawing as it was when the current drag started.
            var baseData: Data

            var dragStart: CGPoint?
            var isMoving = false
        }

        /// Selects every stroke touched by the marquee rectangle.
        private func selectStrokes(
            in rect: CGRect,
            pageID: UUID
        ) {
            guard parent.tool == .select,
                  let item = components[pageID] else {
                return
            }

            let drawing = item.canvas.drawing

            var indices = Set<Int>()
            var rects: [CGRect] = []

            for (index, stroke) in drawing.strokes.enumerated() {
                let bounds = stroke.renderBounds

                guard bounds.intersects(rect) else {
                    continue
                }

                indices.insert(index)
                rects.append(bounds)
            }

            guard !indices.isEmpty else {
                clearSelection()
                return
            }

            selection = StrokeSelection(
                pageID: pageID,
                strokeIndices: indices,
                rects: rects,
                baseData: drawing.dataRepresentation()
            )

            item.selectionView.highlightRects = rects
            setHasSelection(true)
        }

        /// Offset of the in-flight selection drag, in page points.
        private var selectionTranslation: CGAffineTransform = .identity

        /// The page whose card is raised while its selection is dragged,
        /// so the preview can travel over the next page.
        private var draggedPageID: UUID?

        private func beginMovingSelection(
            at point: CGPoint,
            pageID: UUID
        ) {
            guard var selection = self.selection,
                  selection.pageID == pageID else {
                return
            }

            selection.dragStart = point
            selection.isMoving = true
            self.selection = selection
            selectionTranslation = .identity

            // Keep stored-drawing updates from resetting this canvas
            // while strokes are being moved.
            guard let item = components[pageID] else {
                return
            }

            item.isDrawing = true

            // The drag can leave this page, so its card must sit above its
            // neighbours while the preview travels.
            draggedPageID = pageID
            item.container.superview?.bringSubviewToFront(item.container)

            beginLiveMove(selection, item: item)
        }

        private func moveSelection(
            to point: CGPoint,
            pageID: UUID
        ) {
            guard let selection = self.selection,
                  selection.pageID == pageID,
                  let start = selection.dragStart,
                  let item = components[pageID] else {
                return
            }

            let transform = CGAffineTransform(
                translationX: point.x - start.x,
                y: point.y - start.y
            )

            selectionTranslation = transform

            // The strokes follow the finger on a preview layer above the
            // canvas. Handing PencilKit a new drawing while another view
            // still owns the touch leaves the page rendering nothing, so
            // the real drawing is only changed when the gesture ends.
            item.movePreviewView.transform = transform

            item.selectionView.highlightRects =
                selection.rects.map { $0.applying(transform) }

            autoScrollIfNeeded(dragging: point, from: item)
        }

        /// Scrolls the notebook when a drag reaches the viewport edge, so
        /// strokes can be dropped on a page that is not on screen yet.
        private func autoScrollIfNeeded(
            dragging point: CGPoint,
            from item: PageComponents
        ) {
            guard let scrollView,
                  let container = scrollView.superview else {
                return
            }

            let location = container.convert(point, from: item.canvas)
            let edge: CGFloat = 64
            let step: CGFloat = 18
            let viewport = scrollView.frame

            var offset = scrollView.contentOffset

            if location.y < viewport.minY + edge {
                offset.y -= step
            } else if location.y > viewport.maxY - edge {
                offset.y += step
            } else {
                return
            }

            let lowest = -scrollView.adjustedContentInset.top

            let highest = max(
                lowest,
                scrollView.contentSize.height
                    - scrollView.bounds.height
                    + scrollView.adjustedContentInset.bottom
            )

            offset.y = min(max(offset.y, lowest), highest)

            scrollView.setContentOffset(offset, animated: false)
        }

        private func endMovingSelection(pageID: UUID) {
            guard var selection = self.selection,
                  selection.pageID == pageID,
                  selection.isMoving,
                  let item = components[pageID] else {
                return
            }

            let previousData = selection.baseData

            // A drop on another page moves the strokes there instead.
            let dropPoint = CGPoint(
                x: (selection.dragStart?.x ?? 0) + selectionTranslation.tx,
                y: (selection.dragStart?.y ?? 0) + selectionTranslation.ty
            )

            if let targetPageID = dropTargetPageID(
                for: dropPoint,
                from: item
            ), targetPageID != pageID {
                selection.isMoving = false
                selection.dragStart = nil
                self.selection = selection
                item.isDrawing = false

                moveSelection(
                    selection,
                    from: pageID,
                    to: targetPageID,
                    translation: selectionTranslation
                )

                return
            }

            // Dropping in the space between pages would leave the strokes
            // off the paper, so that drag is abandoned.
            guard item.canvas.bounds.insetBy(dx: -8, dy: -8)
                .contains(dropPoint) else {
                selection.isMoving = false
                selection.dragStart = nil
                self.selection = selection
                item.isDrawing = false
                item.selectionView.highlightRects = selection.rects
                hideMovePreview(for: item)
                restorePageOrder()
                return
            }

            restorePageOrder()

            // The move is applied here, not while the finger is down.
            guard let moved = movedDrawing(
                from: selection.baseData,
                indices: selection.strokeIndices,
                transform: selectionTranslation
            ) else {
                selection.isMoving = false
                selection.dragStart = nil
                self.selection = selection
                item.isDrawing = false
                hideMovePreview(for: item)
                return
            }

            defer { item.isDrawing = false }

            let movedData = moved.dataRepresentation()

            selection.isMoving = false
            selection.dragStart = nil
            selection.baseData = movedData

            // Follow the strokes, so they stay selectable after moving.
            selection.rects = selection.strokeIndices.compactMap {
                index -> CGRect? in

                guard moved.strokes.indices.contains(index) else {
                    return nil
                }

                return moved.strokes[index].renderBounds
            }

            self.selection = selection
            item.selectionView.highlightRects = selection.rects

            guard movedData != previousData else {
                // Nothing moved, so the preview simply goes away.
                hideMovePreview(for: item)
                return
            }

            // The move is recorded below, so it is not a pending pen edit.
            clearPendingHistory(for: item)

            commit(drawing: moved, item: item, pageID: pageID)

            parent.onDrawingEditCommitted(
                pageID,
                logicalData(previousData, item: item)
            )

            // Show the move as soon as the gesture is over. The preview
            // stays up until the canvas has it, so nothing flashes back
            // to the old position.
            applyCommittedDrawing(for: pageID)
        }

        /// Draws the moving selection above the canvas.
        ///
        /// The canvas is masked so it stops drawing the selected strokes,
        /// and an image of those strokes carries them with the finger, so
        /// a drag looks live even though the canvas is never handed a new
        /// drawing while another view owns the touch.
        private func beginLiveMove(
            _ selection: StrokeSelection,
            item: PageComponents
        ) {
            guard let drawing = try? PKDrawing(data: selection.baseData),
                  let first = selection.rects.first else {
                return
            }

            let bounds = selection.rects.dropFirst().reduce(first) {
                $0.union($1)
            }

            guard bounds.width > 0, bounds.height > 0 else {
                return
            }

            let moved = drawing.strokes.enumerated()
                .filter { selection.strokeIndices.contains($0.offset) }
                .map(\.element)

            guard !moved.isEmpty else {
                return
            }

            // The canvas stops drawing the selected strokes; the page
            // underneath is never re-rendered, so paper, PDF pages, images
            // and neighbouring ink cannot drift or lose detail.
            showMoveMask(for: item, rects: selection.rects)

            let movedDrawing = PKDrawing(strokes: moved)
            let movedBounds = movedDrawing.bounds

            guard movedBounds.width > 0, movedBounds.height > 0 else {
                return
            }

            // A selection can cover most of a page, so the preview is
            // capped at a workable resolution.
            let format = UIGraphicsImageRendererFormat.preferred()
            format.opaque = false

            let longestSide = max(movedBounds.width, movedBounds.height, 1)
            let scale = min(
                format.scale,
                max(1, 1536 / longestSide)
            )

            // PencilKit resolves ink against the current traits. The page
            // canvas is forced light, so the preview is rendered the same
            // way or a dark page shows black instead of white ink.
            let renderTraits = UITraitCollection(userInterfaceStyle: .light)

            let origin = item.canvas.frame.origin

            var inkImage: UIImage?

            renderTraits.performAsCurrent {
                inkImage = movedDrawing.image(
                    from: movedBounds,
                    scale: scale
                )
            }

            var preview = inkImage ?? UIImage()

            if Self.isBlank(preview) {
                renderTraits.performAsCurrent {
                    preview = renderStrokes(
                        moved,
                        bounds: movedBounds,
                        scale: scale
                    ) ?? UIImage()
                }
            }

            item.movePreviewView.image = preview
            item.movePreviewView.frame = CGRect(
                x: movedBounds.minX + origin.x,
                y: movedBounds.minY + origin.y,
                width: movedBounds.width,
                height: movedBounds.height
            )
            item.movePreviewView.transform = .identity
            item.movePreviewView.isHidden = false
        }

        /// Stops the canvas drawing the strokes a drag is carrying.
        ///
        /// The mask keeps everything except the selection rects, so the
        /// page is untouched, PencilKit is not asked for a new drawing,
        /// and the strokes simply are not visible while they travel.
        private func showMoveMask(
            for item: PageComponents,
            rects: [CGRect]
        ) {
            let path = UIBezierPath(rect: item.canvas.bounds)

            for rect in mergedHoles(rects) {
                path.append(
                    UIBezierPath(
                        roundedRect: rect,
                        cornerRadius: 4
                    )
                )
            }

            path.usesEvenOddFillRule = true

            let mask = CAShapeLayer()
            mask.frame = item.canvas.bounds
            mask.fillRule = .evenOdd
            mask.fillColor = UIColor.black.cgColor
            mask.path = path.cgPath

            item.canvas.layer.mask = mask
        }

        private func hideMoveMask(for item: PageComponents) {
            item.canvas.layer.mask = nil
        }

        /// Overlapping holes must not overlap in the mask.
        ///
        /// The mask is even-odd, so two holes that cross would flip back
        /// to filled where they meet and leave ghost ink at the old spot.
        /// Overlapping rectangles are merged into one hole instead.
        private func mergedHoles(_ rects: [CGRect]) -> [CGRect] {
            var merged: [CGRect] = []

            for rect in rects {
                var candidate = rect.insetBy(dx: -2, dy: -2)
                var index = 0

                while index < merged.count {
                    if merged[index].intersects(candidate) {
                        candidate = merged[index].union(candidate)
                        merged.remove(at: index)
                        index = 0
                    } else {
                        index += 1
                    }
                }

                merged.append(candidate)
            }

            return merged
        }

        /// Whether a rendered image has no visible ink at all.
        private static func isBlank(_ image: UIImage) -> Bool {
            guard image.size.width > 0, image.size.height > 0 else {
                return true
            }

            guard let cg = image.cgImage,
                  let data = cg.dataProvider?.data,
                  let bytes = CFDataGetBytePtr(data) else {
                return true
            }

            let alpha = cg.alphaInfo
            let offset: Int

            switch alpha {
            case .premultipliedLast, .last:
                offset = 3
            case .premultipliedFirst, .first:
                offset = 0
            default:
                // No alpha channel means the render did produce content.
                return false
            }

            let length = CFDataGetLength(data)
            let rowBytes = cg.bytesPerRow

            // Sampled, not exhaustive: a missed thin stroke only means the
            // hand-drawn fallback is used, which is still visible.
            let stride = 2

            for y in Swift.stride(from: 0, to: cg.height, by: stride) {
                let row = y * rowBytes

                for x in Swift.stride(from: 0, to: cg.width, by: stride) {
                    let index = row + x * 4 + offset

                    if index < length, bytes[index] > 2 {
                        return false
                    }
                }
            }

            return true
        }

        /// Draws strokes with Core Graphics, for when PencilKit returns
        /// nothing for a drawing the app assembled.
        private func drawStrokes(
            _ strokes: [PKStroke],
            in context: CGContext
        ) {
            for stroke in strokes {
                var points: [CGPoint] = []
                var width: CGFloat = 0

                let transform = stroke.transform
                let scaleFactor = sqrt(
                    abs(transform.a * transform.d - transform.b * transform.c)
                )

                for point in stroke.path {
                    points.append(point.location.applying(transform))
                    width = max(width, point.size.width * scaleFactor)
                }

                guard points.count > 1 else {
                    continue
                }

                // Resolved for light, matching the canvas override.
                context.setStrokeColor(
                    stroke.ink.color.resolvedColor(
                        with: UITraitCollection(userInterfaceStyle: .light)
                    ).cgColor
                )
                context.setLineWidth(max(0.5, width))
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.move(to: points[0])

                for location in points.dropFirst() {
                    context.addLine(to: location)
                }

                context.strokePath()
            }
        }

        /// Draws strokes into an image of their own bounds.
        private func renderStrokes(
            _ strokes: [PKStroke],
            bounds: CGRect,
            scale: CGFloat
        ) -> UIImage? {
            let format = UIGraphicsImageRendererFormat.preferred()
            format.scale = scale
            format.opaque = false

            return UIGraphicsImageRenderer(
                size: bounds.size,
                format: format
            ).image { context in
                let cg = context.cgContext

                cg.translateBy(x: -bounds.minX, y: -bounds.minY)
                drawStrokes(strokes, in: cg)
            }
        }

        /// Puts the dragged page's card back in page order.
        private func restorePageOrder() {
            guard let pageID = draggedPageID else {
                return
            }

            draggedPageID = nil

            guard let item = components[pageID],
                  let documentView = item.container.superview,
                  let index = pageIDs.firstIndex(of: pageID) else {
                return
            }

            documentView.insertSubview(
                item.container,
                at: min(index, documentView.subviews.count - 1)
            )
        }

        /// Where one page's canvas sits relative to another's.
        private func pageOffset(
            from source: PageComponents,
            to target: PageComponents
        ) -> CGPoint {
            guard let documentView = source.container.superview else {
                return .zero
            }

            let sourceOrigin = source.canvas.convert(
                CGPoint.zero,
                to: documentView
            )

            let targetOrigin = target.canvas.convert(
                CGPoint.zero,
                to: documentView
            )

            return CGPoint(
                x: sourceOrigin.x - targetOrigin.x,
                y: sourceOrigin.y - targetOrigin.y
            )
        }

        /// The page whose canvas contains a drop point.
        private func dropTargetPageID(
            for point: CGPoint,
            from source: PageComponents
        ) -> UUID? {
            for (id, item) in components where item !== source {
                let local = item.canvas.convert(point, from: source.canvas)

                if item.canvas.bounds.contains(local) {
                    return id
                }
            }

            return nil
        }

        /// Drops a selection on another page as one undoable step.
        private func moveSelection(
            _ selection: StrokeSelection,
            from sourcePageID: UUID,
            to targetPageID: UUID,
            translation: CGAffineTransform
        ) {
            guard let source = components[sourcePageID],
                  let target = components[targetPageID],
                  let base = try? PKDrawing(data: selection.baseData),
                  let incoming = try? PKDrawing(
                    data: target.synchronizedData
                  ) else {
                restorePageOrder()
                hideMovePreviewIfNeeded(for: sourcePageID)
                return
            }

            var kept: [PKStroke] = []
            var moved: [PKStroke] = []

            for (index, stroke) in base.strokes.enumerated() {
                if selection.strokeIndices.contains(index) {
                    moved.append(stroke)
                } else {
                    kept.append(stroke)
                }
            }

            guard !moved.isEmpty else {
                restorePageOrder()
                hideMovePreviewIfNeeded(for: sourcePageID)
                return
            }

            // The drag is measured in the source page's coordinates, so
            // shift it into the destination page's own space.
            let offset = pageOffset(from: source, to: target)

            let targetTransform = translation.concatenating(
                CGAffineTransform(translationX: offset.x, y: offset.y)
            )

            let movedInTarget = moved.map { stroke -> PKStroke in
                var copy = stroke
                copy.transform = copy.transform.concatenating(targetTransform)
                return copy
            }

            let sourceBefore = source.synchronizedData
            let targetBefore = target.synchronizedData

            // The strokes travel as logical ink and are shown the way the
            // destination page shows it.
            let logical = source.appearance.mapped(
                PKDrawing(strokes: movedInTarget)
            )

            let shown = target.appearance.mapped(logical)
            let targetDrawing = target.appearance.mapped(incoming)

            commit(
                drawing: PKDrawing(strokes: kept),
                item: source,
                pageID: sourcePageID
            )

            commit(
                drawing: PKDrawing(
                    strokes: targetDrawing.strokes + shown.strokes
                ),
                item: target,
                pageID: targetPageID
            )

            parent.onDrawingMoveCommitted(
                sourcePageID,
                sourceBefore,
                targetPageID,
                targetBefore
            )

            // The selection points at strokes that are no longer here.
            self.selection = nil

            for other in components.values {
                other.selectionView.clearSelection()
            }

            setHasSelection(false)

            applyCommittedDrawing(for: sourcePageID)
            applyCommittedDrawing(for: targetPageID)

            // The cards go back in page order once the ink has landed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                [weak self] in

                self?.restorePageOrder()
            }
        }

        private func hideMovePreviewIfNeeded(for pageID: UUID) {
            guard let item = components[pageID] else {
                return
            }

            hideMovePreview(for: item)
        }

        /// Removes the moving-selection preview layers.
        private func hideMovePreview(for item: PageComponents) {
            item.movePreviewView.isHidden = true
            item.movePreviewView.image = nil
            item.movePreviewView.transform = .identity

            hideMoveMask(for: item)
        }

        /// The drawing with the selected strokes moved by `transform`.
        private func movedDrawing(
            from data: Data,
            indices: Set<Int>,
            transform: CGAffineTransform
        ) -> PKDrawing? {
            guard let base = try? PKDrawing(data: data) else {
                return nil
            }

            var strokes = base.strokes

            for index in indices where strokes.indices.contains(index) {
                // The stroke's own transform maps it into page space, so
                // concatenating the offset applies it there.
                strokes[index].transform = strokes[index].transform
                    .concatenating(transform)
            }

            return PKDrawing(strokes: strokes)
        }

        /// Shows a page's committed drawing once no touch is in flight.
        ///
        /// PencilKit can ignore, or render blank, a drawing assigned while
        /// another view is still receiving the touch that produced it. That
        /// is why a finished move looked unchanged until the notebook was
        /// reopened, and why the reload waits for the next run loop pass.
        private func applyCommittedDrawing(for pageID: UUID) {
            guard let item = components[pageID] else {
                return
            }

            let data = item.synchronizedData

            DispatchQueue.main.async { [weak self] in
                guard let self,
                      let item = self.components[pageID] else {
                    return
                }

                guard item.synchronizedData == data else {
                    self.hideMovePreview(for: item)
                    return
                }

                // A canvas that was handed a drawing mid-touch can keep
                // its old render, so clear it before reloading.
                self.isApplyingStoredDrawing = true
                item.canvas.drawing = PKDrawing()
                self.isApplyingStoredDrawing = false

                self.reloadDrawing(data, for: pageID)

                // PencilKit paints its new drawing a moment later. Keeping
                // the preview up for one more frame stops the page from
                // blanking between the two, which is the flick at release.
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.05
                ) { [weak self, weak item] in
                    guard let self, let item else {
                        return
                    }

                    // A new drag may already own the preview layers.
                    guard self.selection?.isMoving != true else {
                        return
                    }

                    self.hideMovePreview(for: item)
                }
            }
        }

        func deleteSelectedStrokes() {
            guard let selection = self.selection,
                  let item = components[selection.pageID] else {
                return
            }

            let current = item.canvas.drawing
            let previousData = current.dataRepresentation()

            var remaining: [PKStroke] = []

            for (index, stroke) in current.strokes.enumerated()
            where !selection.strokeIndices.contains(index) {
                remaining.append(stroke)
            }

            let updated = PKDrawing(strokes: remaining)

            isApplyingStoredDrawing = true
            item.canvas.drawing = updated
            isApplyingStoredDrawing = false

            clearSelection()

            clearPendingHistory(for: item)

            commit(
                drawing: updated,
                item: item,
                pageID: selection.pageID
            )

            parent.onDrawingEditCommitted(
                selection.pageID,
                logicalData(previousData, item: item)
            )
        }

        func clearSelection() {
            selection = nil

            for item in components.values {
                item.selectionView.clearSelection()
                hideMovePreview(for: item)
            }

            setHasSelection(false)
        }

        private func setHasSelection(_ value: Bool) {
            let controller = parent.controller

            guard controller.hasSelection != value else {
                return
            }

            controller.hasSelection = value
        }

        // MARK: - Image Editing

        /// A page's images, from the latest view snapshot.
        private func images(for pageID: UUID) -> [PageImage] {
            parent.pages.first(where: { $0.id == pageID })?.images ?? []
        }

        /// Starts one manipulation, remembering the images it began with so
        /// the whole gesture becomes a single history step.
        private func beginImageManipulation(pageID: UUID) {
            imageEditBaseline = images(for: pageID)
            isManipulatingImage = true

            // Dragging an image must not scroll the page beneath it.
            scrollView?.isScrollEnabled = false
        }

        private func endImageManipulation(pageID: UUID) {
            isManipulatingImage = false
            scrollView?.isScrollEnabled = true

            guard let baseline = imageEditBaseline else {
                return
            }

            imageEditBaseline = nil

            // The model already holds the final geometry; record it once.
            parent.onImageEditCommitted(pageID, baseline)
        }

        private func applyImageFrame(
            _ frame: CGRect,
            imageID: UUID,
            pageID: UUID
        ) {
            var updated = images(for: pageID)

            guard let index = updated.firstIndex(
                where: { $0.id == imageID }
            ) else {
                return
            }

            updated[index].setFrame(frame, in: pageSize)

            // Show the gesture immediately, then publish it.
            components[pageID]?.imageViews[imageID]?.frame = frame
            components[pageID]?.imageEditingView.setNeedsDisplay()

            parent.onImagesChanged(pageID, updated)
        }

        /// Removes an image from the page.
        ///
        /// Its file stays on disk, so Undo restores the exact original
        /// picture and dimensions.
        private func deleteImage(_ imageID: UUID, pageID: UUID) {
            let previous = images(for: pageID)
            let remaining = previous.filter { $0.id != imageID }

            guard remaining.count != previous.count else {
                return
            }

            parent.onImagesChanged(pageID, remaining)
            parent.onImageSelected(nil)
            parent.onImageEditCommitted(pageID, previous)
        }

        /// A drag that started on an image or on its resize handles.
        private struct ImagePan {
            let pageID: UUID
            let imageID: UUID
            let corner: ImageResizeCorner?
            let startFrame: CGRect
        }

        private var imagePan: ImagePan?

        /// Starts a move or resize only when the finger lands on an image
        /// or on the selected image's handles. Anywhere else fails at once,
        /// so the page scrolls exactly as before.
        func gestureRecognizerShouldBegin(
            _ gestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let canvas = pan.view as? PKCanvasView,
                  let pageID = canvasPageIDs[ObjectIdentifier(canvas)],
                  let item = components[pageID] else {
                return false
            }

            let point = pan.location(in: item.imageEditingView)

            if let imageID = item.imageEditingView.selectedImageID,
               let corner = item.imageEditingView.resizeCorner(at: point),
               let startFrame =
                item.imageEditingView.frame(ofImageID: imageID) {

                imagePan = ImagePan(
                    pageID: pageID,
                    imageID: imageID,
                    corner: corner,
                    startFrame: startFrame
                )

                return true
            }

            guard let imageID = item.imageEditingView.imageID(at: point),
                  let startFrame =
                    item.imageEditingView.frame(ofImageID: imageID) else {
                return false
            }

            imagePan = ImagePan(
                pageID: pageID,
                imageID: imageID,
                corner: nil,
                startFrame: startFrame
            )

            if parent.selectedImageID != imageID {
                parent.onImageSelected(imageID)
            }

            return true
        }

        @objc private func handleImagePan(
            _ gesture: UIPanGestureRecognizer
        ) {
            guard let state = imagePan,
                  let item = components[state.pageID] else {
                return
            }

            switch gesture.state {
            case .began:
                // Dragging an image must not scroll the page beneath it.
                beginImageManipulation(pageID: state.pageID)

            case .changed:
                let frame: CGRect

                if let corner = state.corner {
                    frame = item.imageEditingView.frameResizing(
                        startFrame: state.startFrame,
                        corner: corner,
                        point: gesture.location(
                            in: item.imageEditingView
                        )
                    )
                } else {
                    frame = item.imageEditingView.movedFrame(
                        state.startFrame,
                        by: gesture.translation(
                            in: item.imageEditingView
                        )
                    )
                }

                applyImageFrame(
                    frame,
                    imageID: state.imageID,
                    pageID: state.pageID
                )

            case .ended, .cancelled, .failed:
                imagePan = nil
                endImageManipulation(pageID: state.pageID)

            default:
                break
            }
        }

        /// A finger tap selects an image, deletes it from its badge, or
        /// finishes editing when it lands on empty paper.
        @objc private func handleImageTap(
            _ gesture: UITapGestureRecognizer
        ) {
            guard let canvas = gesture.view as? PKCanvasView,
                  let pageID = canvasPageIDs[ObjectIdentifier(canvas)],
                  let item = components[pageID] else {
                return
            }

            let point = gesture.location(in: item.imageEditingView)

            if let selectedImageID =
                item.imageEditingView.selectedImageID,
               item.imageEditingView.isOnDeleteBadge(point) {

                deleteImage(selectedImageID, pageID: pageID)
                return
            }

            if let imageID = item.imageEditingView.imageID(at: point) {
                if parent.selectedImageID != imageID {
                    parent.onImageSelected(imageID)
                }

                return
            }

            if parent.selectedImageID != nil {
                parent.onImageSelected(nil)
            }
        }

        /// Keeps image editing handles the same on-screen size at any zoom.
        private func updateHandleScale() {
            let scale = 1 / max(scrollView?.zoomScale ?? 1, 0.01)

            for item in components.values {
                item.imageEditingView.handleScale = scale
            }
        }

        // MARK: Widened Stroke Eraser

        /// The drawing the current erase gesture started from.
        private var eraseBaseline: Data?
        private var erasePageID: UUID?

        private func beginErasing(pageID: UUID) {
            guard let item = components[pageID] else {
                return
            }

            // The erase is recorded once, when the gesture ends.
            clearPendingHistory(for: item)

            erasePageID = pageID
            eraseBaseline = item.synchronizedData
        }

        private func eraseStrokes(at point: CGPoint, pageID: UUID) {
            guard erasePageID == pageID,
                  eraseBaseline != nil,
                  let item = components[pageID] else {
                return
            }

            let drawing = item.canvas.drawing
            let radius = max(parent.eraserSize.width / 2, 4)

            let remaining = drawing.strokes.filter {
                !erases(stroke: $0, at: point, radius: radius)
            }

            guard remaining.count != drawing.strokes.count else {
                return
            }

            let updated = PKDrawing(strokes: remaining)

            isApplyingStoredDrawing = true
            item.canvas.drawing = updated
            isApplyingStoredDrawing = false

            commit(drawing: updated, item: item, pageID: pageID)
        }

        private func endErasing(pageID: UUID) {
            defer {
                eraseBaseline = nil
                erasePageID = nil
            }

            guard let baseline = eraseBaseline,
                  let item = components[pageID],
                  item.synchronizedData != baseline else {
                return
            }

            parent.onDrawingEditCommitted(pageID, baseline)

            // Same as a moved selection: show the committed result as
            // soon as the eraser lifts.
            applyCommittedDrawing(for: pageID)
        }

        /// Whether the eraser tip reaches any part of a stroke.
        private func erases(
            stroke: PKStroke,
            at point: CGPoint,
            radius: CGFloat
        ) -> Bool {
            let reach = radius + 3

            // Quick reject before sampling the path.
            guard stroke.renderBounds
                .insetBy(dx: -reach, dy: -reach)
                .contains(point) else {
                return false
            }

            let transform = stroke.transform
            let reachSquared = reach * reach
            let count = stroke.path.count
            let step = max(1, count / 256)

            var index = 0
            var location = CGPoint.zero

            repeat {
                location = stroke.path[
                    stroke.path.index(
                        stroke.path.startIndex,
                        offsetBy: index
                    )
                ].location.applying(transform)

                let dx = location.x - point.x
                let dy = location.y - point.y

                if dx * dx + dy * dy <= reachSquared {
                    return true
                }

                index += step
            } while index < count

            // Always check the final point; the stride can skip it.
            location = stroke.path[
                stroke.path.index(before: stroke.path.endIndex)
            ].location.applying(transform)

            let dx = location.x - point.x
            let dy = location.y - point.y

            return dx * dx + dy * dy <= reachSquared
        }

        // MARK: Tools

        private func updateTool(for item: PageComponents) {
            let signature = toolSignature(for: item.appearance)

            // Rebuilding the tool on every SwiftUI update reassigns
            // `canvas.tool`, which restarts the PencilKit tool session while
            // a stroke may still be in progress.
            guard item.appliedToolSignature != signature else {
                return
            }

            let canvas = item.canvas

            switch parent.tool {
            case .eraser:
                let type = parent.eraserMode.eraserType
                let range = type.validWidthRange

                let width = min(
                    max(parent.eraserSize.width, range.lowerBound),
                    range.upperBound
                )

                canvas.tool = PKEraserTool(type, width: width)

            case .highlighter:
                let range =
                    PKInkingTool.InkType.marker.validWidthRange

                let width = min(
                    max(
                        parent.highlighterWidth,
                        range.lowerBound
                    ),
                    range.upperBound
                )

                // PencilKit's marker is a chisel nib: its footprint is an
                // ellipse whose long axis follows the ink's base angle. A
                // base angle of zero lays that ellipse on its narrow edge,
                // so the band comes out tall and reads as a vertical
                // streak instead of a highlight line. A quarter turn puts
                // the broad edge across the line of writing, the way a
                // highlighter lies on paper. The marker ink itself stays
                // translucent, so the writing underneath shows through.
                canvas.tool = PKInkingTool(
                    .marker,
                    color: Self.translucentHighlighterColor(
                        item.appearance.mapped(parent.highlighterColor)
                    ),
                    width: width,
                    azimuth: .pi / 2
                )

            case .pen, .select:
                canvas.tool = PKInkingTool(
                    .pen,
                    color: item.appearance.mapped(parent.penColor),
                    width: parent.penWidth
                )
            }

            item.appliedToolSignature = signature
        }

        /// The marker colour, made lighter than opaque.
        ///
        /// The colour is resolved first: `withAlphaComponent` on a dynamic
        /// colour would flatten it against whatever traits happen to be
        /// current, which would make the band shift with dark mode.
        private static func translucentHighlighterColor(
            _ color: UIColor
        ) -> UIColor {
            let resolved = color.resolvedColor(
                with: UITraitCollection(userInterfaceStyle: .light)
            )

            return resolved.withAlphaComponent(
                resolved.cgColor.alpha * NotebookDocumentView.highlighterAlpha
            )
        }

        /// Every setting that affects the built tool.
        ///
        /// The appearance is part of it because a dark page inks in the
        /// mapped colour, so a change must rebuild the PencilKit tool.
        private func toolSignature(
            for appearance: PageAppearance
        ) -> String {
            let color = parent.penColor.description
            let markerColor = parent.highlighterColor.description

            switch parent.tool {
            case .eraser:
                return "eraser|\(parent.eraserMode.rawValue)" +
                    "|\(parent.eraserSize.rawValue)"

            case .highlighter:
                return "marker|\(markerColor)|\(parent.highlighterWidth)" +
                    "|\(appearance.rawValue)"

            case .pen, .select:
                return "pen|\(color)|\(parent.penWidth)" +
                    "|\(appearance.rawValue)"
            }
        }

        /// Converts canvas-coloured data back to the stored colours.
        private func logicalData(
            _ data: Data,
            item: PageComponents
        ) -> Data {
            guard item.appearance == .dark,
                  let drawing = try? PKDrawing(data: data) else {
                return data
            }

            return item.appearance.mapped(drawing)
                .dataRepresentation()
        }

        // MARK: Zoom and Scroll Geometry

        func viewportChanged() {
            guard !isUpdatingLayout else {
                return
            }

            isUpdatingLayout = true
            defer { isUpdatingLayout = false }

            updateZoomConfiguration()
            performPendingScroll()
        }

        private var isPortraitMode: Bool {
            guard let scrollView,
                  scrollView.bounds.width > 0,
                  scrollView.bounds.height > 0 else {
                return false
            }

            return scrollView.bounds.height >= scrollView.bounds.width
        }

        private func updateZoomConfiguration() {
            guard let scrollView,
                  scrollView.bounds.width > 0,
                  parent.pageWidth > 0 else {
                return
            }

            let fitScale = scrollView.bounds.width / parent.pageWidth
            let isPortrait = isPortraitMode

            guard abs(fitScale - lastFitScale) > 0.0001 || isPortrait != lastIsPortrait else {
                return
            }

            let minScale = isPortrait ? (fitScale * 0.5) : fitScale
            let maxScale = fitScale * 4

            let oldScale = max(scrollView.zoomScale, 0.0001)

            let relativeZoom: CGFloat = lastFitScale > 0
                ? oldScale / lastFitScale
                : 1

            let visibleCenter = CGPoint(
                x: (
                    scrollView.contentOffset.x
                    + scrollView.bounds.width / 2
                ) / oldScale,
                y: (
                    scrollView.contentOffset.y
                    + scrollView.bounds.height / 2
                ) / oldScale
            )

            let newScale = min(
                max(fitScale * relativeZoom, minScale),
                maxScale
            )

            let wasConfigured = lastFitScale > 0

            // Temporarily widen the permitted range so changing
            // orientation cannot unexpectedly clamp the old scale.
            scrollView.minimumZoomScale = min(
                minScale,
                oldScale
            )

            scrollView.maximumZoomScale = max(
                maxScale,
                oldScale
            )

            scrollView.setZoomScale(newScale, animated: false)

            scrollView.minimumZoomScale = minScale
            scrollView.maximumZoomScale = maxScale

            lastFitScale = fitScale
            lastIsPortrait = isPortrait

            updateScaledDocumentExtent()

            if wasConfigured {
                let target = CGPoint(
                    x: visibleCenter.x * newScale
                        - scrollView.bounds.width / 2,
                    y: visibleCenter.y * newScale
                        - scrollView.bounds.height / 2
                )

                scrollView.setContentOffset(
                    clampedOffset(target),
                    animated: false
                )
            }
        }

        private func updateScaledDocumentExtentIfNeeded(
            structureChanged: Bool
        ) {
            // Do not reset contentSize during ordinary pen-color,
            // drawing, or page-selection updates.
            if structureChanged {
                updateScaledDocumentExtent()
            }
        }

        private func updateScaledDocumentExtent() {
            guard let scrollView,
                  let documentView else {
                return
            }

            let scale = scrollView.zoomScale

            let scaledSize = CGSize(
                width: documentView.bounds.width * scale,
                height: documentView.bounds.height * scale
            )

            let horizontalMargin = max(
                0,
                (scrollView.bounds.width - scaledSize.width) / 2
            )

            // Bounds are unscaled. Center is in the outer scroll
            // view's coordinate space. When the scaled document is narrower
            // than the viewport, center it horizontally.
            documentView.center = CGPoint(
                x: scaledSize.width / 2 + horizontalMargin,
                y: scaledSize.height / 2
            )

            // Crucially: use the SCALED size, never unscaled bounds.
            scrollView.contentSize = scaledSize
        }

        func viewForZooming(
            in scrollView: UIScrollView
        ) -> UIView? {
            documentView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            // UIKit handles the zoom transform. Maintain a matching
            // scrollable extent rather than replacing it with the
            // unscaled document dimensions.
            updateScaledDocumentExtent()
            updateHandleScale()
        }

        private func clampedOffset(_ offset: CGPoint) -> CGPoint {
            guard let scrollView else {
                return .zero
            }

            let maximumX = max(
                0,
                scrollView.contentSize.width - scrollView.bounds.width
            )

            let maximumY = max(
                0,
                scrollView.contentSize.height - scrollView.bounds.height
            )

            return CGPoint(
                x: min(max(offset.x, 0), maximumX),
                y: min(max(offset.y, 0), maximumY)
            )
        }

        // MARK: Page Navigation

        /// Jumps to a page by ID through the document's own scroll path.
        ///
        /// The ID is resolved against the live page list, so a page that
        /// was deleted before the jump cannot move the viewport to a stale
        /// position, and the jump obeys the same zoom clamping as every
        /// other scroll.
        private func scrollToPage(_ pageID: UUID) {
            guard let scrollView,
                  parent.pages.contains(where: { $0.id == pageID }),
                  scrollView.bounds.width > 0,
                  scrollView.bounds.height > 0 else {
                return
            }

            // A jump can arrive before the first layout pass has fitted the
            // page width; without a fit scale the scroll path bails out.
            if lastFitScale == 0 {
                updateZoomConfiguration()
            }

            pendingScrollPageID = pageID

            performPendingScroll()
        }

        private func performPendingScroll() {
            guard let scrollView,
                  scrollView.bounds.width > 0,
                  scrollView.bounds.height > 0,
                  lastFitScale > 0,
                  let pageID = pendingScrollPageID,
                  let index = parent.pages.firstIndex(
                    where: { $0.id == pageID }
                  ) else {
                return
            }

            pendingScrollPageID = nil

            let target = CGPoint(
                x: scrollView.contentOffset.x,
                y: pageTop(at: index) * scrollView.zoomScale
            )

            scrollView.setContentOffset(
                clampedOffset(target),
                animated: false
            )
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isUpdatingLayout,
                  !parent.pages.isEmpty else {
                return
            }

            let scale = max(scrollView.zoomScale, 0.0001)

            let visibleCenterY = (
                scrollView.contentOffset.y
                + scrollView.bounds.height / 2
            ) / scale

            var nearestPageID: UUID?
            var nearestDistance = CGFloat.greatestFiniteMagnitude

            for (index, page) in parent.pages.enumerated() {
                let centerY =
                    pageTop(at: index)
                    + pageCardHeight / 2

                let distance = abs(centerY - visibleCenterY)

                if distance < nearestDistance {
                    nearestDistance = distance
                    nearestPageID = page.id
                }
            }

            guard let pageID = nearestPageID,
                  pageID != lastReportedPageID else {
                return
            }

            lastReportedPageID = pageID

            let expectedBookID = parent.bookID

            // Scroll callbacks can occur during UIKit layout.
            // Defer the SwiftUI/store mutation to the next main turn.
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.parent.bookID == expectedBookID,
                      self.lastReportedPageID == pageID else {
                    return
                }

                self.parent.onPageSelected(pageID)
            }
        }
    }
}

// MARK: - Shape Preview

/// Draws the clean shape over a page while the pencil rests at the end of
/// a stroke.
///
/// At that moment the freehand stroke is still inside PencilKit and cannot
/// be replaced, so an overlay is the only way to show the correction before
/// the pencil lifts. The stroke itself is swapped when the touch ends.
final class ShapePreviewView: UIView {
    private var shapePath: CGPath?
    private var strokeColor: UIColor = .label
    private var strokeWidth: CGFloat = 3
    private var baseBounds: CGRect = .zero
    private var basePath: CGPath?
    /// The anchor point where the hold was first detected. Used for stretch calculations.
    var holdAnchor: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)

        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isHidden = true

        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ path: CGPath, color: UIColor, width: CGFloat) {
        shapePath = path
        basePath = path
        baseBounds = path.boundingBoxOfPath
        strokeColor = color
        strokeWidth = width

        isHidden = false
        setNeedsDisplay()
    }

    /// Updates the preview path by stretching from the original shape based on
    /// the current pencil position relative to the hold anchor.
    func updatePath(for currentPoint: CGPoint, holdAnchor: CGPoint) {
        guard let basePath = basePath else { return }

        let dx = currentPoint.x - holdAnchor.x
        let dy = currentPoint.y - holdAnchor.y

        // Stretch the shape proportionally based on drag distance from anchor
        let scaleX = baseBounds.width > 0 ? 1 + dx / baseBounds.width : 1
        let scaleY = baseBounds.height > 0 ? 1 + dy / baseBounds.height : 1

        var transform = CGAffineTransform.identity
        transform = transform.translatedBy(x: baseBounds.midX, y: baseBounds.midY)
        transform = transform.scaledBy(x: max(0.3, scaleX), y: max(0.3, scaleY))
        transform = transform.translatedBy(x: -baseBounds.midX, y: -baseBounds.midY)

        shapePath = basePath.copy(using: &transform)
        setNeedsDisplay()
    }

    func clear() {
        guard shapePath != nil || !isHidden else {
            return
        }

        shapePath = nil
        basePath = nil
        baseBounds = .zero
        isHidden = true
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let shapePath,
              let context = UIGraphicsGetCurrentContext() else {
            return
        }

        context.saveGState()

        context.setStrokeColor(strokeColor.cgColor)
        context.setLineWidth(strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(shapePath)
        context.strokePath()

        context.restoreGState()
    }
}

// MARK: - Pencil Sample Probe

/// Diagnostic twin of `PenShapeHoldRecognizer`.
///
/// It is attached to the page container instead of the page canvas, so one
/// iPad test can tell three cases apart: no pencil samples reach gesture
/// recognizers at all, samples reach the page but not the canvas, or both
/// receive them and the pause itself is what fails. The hold recognizer is
/// the feature; this probe only reports.
final class PenSampleProbe: UIGestureRecognizer,
                            UIGestureRecognizerDelegate {

    var onEvent: ((String) -> Void)?

    private var moves = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)

        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]

        // The same arbitration opt-out as the hold recognizer, so a silent
        // probe means the samples never arrived rather than that they were
        // taken by the canvas's drawing gesture recognizer.
        delegate = self
    }

    override func canPrevent(
        _ preventedGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    override func canBePrevented(
        by preventingGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer:
            UIGestureRecognizer
    ) -> Bool {
        true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    override func touchesBegan(
        _ touches: Set<UITouch>,
        with event: UIEvent
    ) {
        guard touches.contains(where: { $0.type == .pencil }) else {
            return
        }

        moves = 0
        onEvent?("probe: pencil down")
    }

    override func touchesMoved(
        _ touches: Set<UITouch>,
        with event: UIEvent
    ) {
        moves += 1

        if moves == 12 {
            onEvent?("probe: samples arriving")
        }
    }

    override func touchesEnded(
        _ touches: Set<UITouch>,
        with event: UIEvent
    ) {
        onEvent?("probe: up · \(moves) moves")
    }

    override func touchesCancelled(
        _ touches: Set<UITouch>,
        with event: UIEvent
    ) {
        onEvent?("probe: cancelled · \(moves) moves")
    }
}

// MARK: - Shape Hold Gesture

/// Times the pause at the end of one pencil stroke.
///
/// The recognizer never leaves `.possible`, so it never cancels a touch and
/// PencilKit keeps drawing exactly as before: all it does is watch the
/// pencil come to rest. Only Apple Pencil samples are tracked, so a finger
/// can never trigger a correction.
final class PenShapeHoldRecognizer: UIGestureRecognizer,
                                   UIGestureRecognizerDelegate {

    /// How long the pencil must rest before a shape is offered.
    var holdDelay: TimeInterval = 0.5

    /// Movement smaller than this counts as resting. Lower = more sensitive.
    var restTolerance: CGFloat = 3

    /// During an active hold, allow more drift without cancelling (for stretching).
    var driftTolerance: CGFloat = 15

    /// Strokes shorter than this cannot be a shape. Lower = more sensitive.
    var minimumPathLength: CGFloat = 15

    var onHold: (([CGPoint]) -> Void)?
    var onHoldCancelled: (() -> Void)?
    var onStrokeEnded: (() -> Void)?

    /// Called when the pencil moves during an active hold, enabling real-time
    /// preview stretching. Parameter is the current pencil location.
    var onHoldMoved: ((CGPoint) -> Void)?

    /// Reports one stage of the pause to the page's diagnostics.
    var onDiagnostic: ((String) -> Void)?

    private var samples: [CGPoint] = []
    private var travelled: CGFloat = 0
    private var restAnchor: CGPoint?
    private var restWorkItem: DispatchWorkItem?
    private var hasHeld = false

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)

        // PencilKit's own touch handling must see every event at the same
        // moment it would without this recognizer.
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]

        // The canvas has a drawing gesture recognizer of its own, and it
        // begins on the first sample of every pencil stroke. A recognizer
        // that another one can prevent is failed and receives
        // `touchesCancelled` at that moment, so this observer opts out of
        // touch arbitration entirely: it cannot hold up the drawing, and
        // the drawing cannot cancel it.
        delegate = self
    }

    /// Never hold up the canvas's own drawing gesture recognizer.
    override func canPrevent(
        _ preventedGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    /// Never be cancelled by the canvas's drawing gesture recognizer, or
    /// by the notebook scrolling under the pencil.
    override func canBePrevented(
        by preventingGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer:
            UIGestureRecognizer
    ) -> Bool {
        true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    override func touchesBegan(
        _ touches: Set<UITouch>,
        with event: UIEvent
    ) {
        // A finger or a resting palm never starts, ends or interrupts a
        // shape: only the pencil's own touch sequence matters here.
        guard let touch = touches.first(where: { $0.type == .pencil }) else {
            return
        }

        guard touches.count == 1 else {
            cancelHold()
            return
        }

        resetStroke()
        append(touch.preciseLocation(in: view))

        restAnchor = samples.last
        onDiagnostic?("pencil down")
        scheduleRest()
    }

    override func touchesMoved(
        _ touches: Set<UITouch>,
        with event: UIEvent
    ) {
        guard let touch = touches.first(where: { $0.type == .pencil }) else {
            return
        }

        if let coalesced = event.coalescedTouches(for: touch) {
            for sample in coalesced {
                append(sample.preciseLocation(in: view))
            }
        } else {
            append(touch.preciseLocation(in: view))
        }

        guard let current = samples.last,
              let anchor = restAnchor else {
            return
        }

        let distance = ShapeGeometry.distance(anchor, current)

        // If we're in an active hold, report movement for preview stretching
        // and use the larger driftTolerance so the preview stretches without cancelling.
        if hasHeld {
            onHoldMoved?(current)
            guard distance > driftTolerance else {
                return
            }
            hasHeld = false
            onHoldCancelled?()
            restAnchor = current
            scheduleRest()
            return
        }

        // Before hold: movement larger than restTolerance means the user is writing again.
        guard distance > restTolerance else {
            return
        }

        restAnchor = current
        scheduleRest()
    }

    override func touchesEnded(
        _ touches: Set<UITouch>,
        with event: UIEvent
    ) {
        guard touches.contains(where: { $0.type == .pencil }) else {
            return
        }

        restWorkItem?.cancel()
        restWorkItem = nil

        onDiagnostic?(
            "pencil up · samples \(samples.count), "
            + "\(Int(travelled)) pt, held: \(hasHeld)"
        )

        if hasHeld {
            onStrokeEnded?()
        }

        resetStroke()
    }

    override func touchesCancelled(
        _ touches: Set<UITouch>,
        with event: UIEvent
    ) {
        onDiagnostic?(
            "touches cancelled · samples \(samples.count), "
            + "held: \(hasHeld)"
        )

        restWorkItem?.cancel()
        restWorkItem = nil

        // PencilKit ends a sequence it no longer uses (palm rejection, a
        // tool change). A pause that was already recognised is still
        // offered rather than thrown away.
        if hasHeld {
            hasHeld = false
            onStrokeEnded?()
        }

        resetStroke()
    }

    override func reset() {
        super.reset()

        restWorkItem?.cancel()
        restWorkItem = nil

        resetStroke()
    }

    private func append(_ point: CGPoint) {
        guard let last = samples.last else {
            samples = [point]
            return
        }

        let step = ShapeGeometry.distance(last, point)

        guard step > 0.4 else {
            return
        }

        samples.append(point)
        travelled += step
    }

    private func scheduleRest() {
        restWorkItem?.cancel()

        if samples.count <= 1 {
            onDiagnostic?(
                "rest timer armed · \(Int(holdDelay * 1000)) ms"
            )
        }

        let work = DispatchWorkItem { [weak self] in
            self?.restElapsed()
        }

        restWorkItem = work

        DispatchQueue.main.asyncAfter(
            deadline: .now() + holdDelay,
            execute: work
        )
    }

    private func restElapsed() {
        guard !hasHeld else {
            return
        }

        guard travelled >= minimumPathLength,
              samples.count >= 6 else {
            onDiagnostic?(
                "rest too short · samples \(samples.count), "
                + "\(Int(travelled)) pt"
            )
            return
        }

        hasHeld = true
        onDiagnostic?(
            "hold fired · samples \(samples.count), "
            + "\(Int(travelled)) pt"
        )
        onHold?(samples)
    }

    private func cancelHold() {
        restWorkItem?.cancel()
        restWorkItem = nil

        guard hasHeld else {
            return
        }

        hasHeld = false
        onHoldCancelled?()
    }

    private func resetStroke() {
        samples = []
        travelled = 0
        restAnchor = nil
        hasHeld = false
    }
}
