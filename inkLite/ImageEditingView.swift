import UIKit

/// The corner a resize gesture started from.
enum ImageResizeCorner: CaseIterable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

/// Selection chrome for page images.
///
/// It sits above the ink so the outline and handles stay visible, but it
/// takes no touches at all. Finger gestures are recognized on the canvas
/// with finger-only gesture recognizers instead, which keeps this view from
/// ever standing between the Apple Pencil and the ink.
final class NotebookImageEditingView: UIView {

    /// Page images, in page coordinates.
    var images: [PageImage] = [] {
        didSet { setNeedsDisplay() }
    }

    var selectedImageID: UUID? {
        didSet {
            if oldValue != selectedImageID {
                setNeedsDisplay()
            }
        }
    }

    /// One divided by the zoom scale, so handles keep a constant on-screen
    /// size at every zoom level.
    var handleScale: CGFloat = 1 {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Hit Geometry

    /// A page image's frame, in page coordinates.
    func frame(ofImageID id: UUID) -> CGRect? {
        guard let image = images.first(where: { $0.id == id }) else {
            return nil
        }

        return frame(of: image)
    }

    /// The topmost image under a page point.
    func imageID(at point: CGPoint) -> UUID? {
        images.reversed().first { frame(of: $0).contains(point) }?.id
    }

    /// The resize handle under a page point, when one is showing.
    func resizeCorner(at point: CGPoint) -> ImageResizeCorner? {
        guard let image = selectedImage else {
            return nil
        }

        return corner(at: point, in: frame(of: image))
    }

    /// Whether a page point is on the selected image's delete badge.
    func isOnDeleteBadge(_ point: CGPoint) -> Bool {
        guard let image = selectedImage else {
            return false
        }

        let center = deleteCenter(for: frame(of: image))

        return hypot(point.x - center.x, point.y - center.y)
            <= deleteRadius * 1.5
    }

    /// An image frame moved by a drag, kept on the page.
    func movedFrame(_ rect: CGRect, by translation: CGPoint) -> CGRect {
        keepingOnPage(
            rect.offsetBy(dx: translation.x, dy: translation.y)
        )
    }

    /// An image frame resized by a handle drag.
    func frameResizing(
        startFrame: CGRect,
        corner: ImageResizeCorner,
        point: CGPoint
    ) -> CGRect {
        resizedFrame(
            startFrame: startFrame,
            corner: corner,
            point: point
        )
    }

    // MARK: - Geometry

    private var handleRadius: CGFloat { 11 * handleScale }

    private var deleteRadius: CGFloat { 13 * handleScale }

    private var minimumSize: CGFloat { 80 * handleScale }

    private var selectedImage: PageImage? {
        guard let selectedImageID else {
            return nil
        }

        return images.first { $0.id == selectedImageID }
    }

    private func frame(of image: PageImage) -> CGRect {
        image.frame(in: bounds.size)
    }

    private func cornerPoint(
        _ corner: ImageResizeCorner,
        in rect: CGRect
    ) -> CGPoint {
        switch corner {
        case .topLeft:
            return CGPoint(x: rect.minX, y: rect.minY)
        case .topRight:
            return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft:
            return CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight:
            return CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }

    private func opposite(
        of corner: ImageResizeCorner
    ) -> ImageResizeCorner {
        switch corner {
        case .topLeft:
            return .bottomRight
        case .topRight:
            return .bottomLeft
        case .bottomLeft:
            return .topRight
        case .bottomRight:
            return .topLeft
        }
    }

    /// The delete badge sits inside the image's top-right corner, kept on
    /// the page when the image touches an edge.
    private func deleteCenter(for rect: CGRect) -> CGPoint {
        let inset = deleteRadius + 4 * handleScale

        return CGPoint(
            x: min(max(rect.maxX - inset, inset), bounds.width - inset),
            y: min(max(rect.minY + inset, inset), bounds.height - inset)
        )
    }

    private func corner(
        at point: CGPoint,
        in rect: CGRect
    ) -> ImageResizeCorner? {
        let reach = handleRadius * 2.2

        for corner in ImageResizeCorner.allCases {
            let center = cornerPoint(corner, in: rect)

            if hypot(point.x - center.x, point.y - center.y) <= reach {
                return corner
            }
        }

        return nil
    }

    // MARK: - Drawing

    override func draw(_ rect: CGRect) {
        guard let image = selectedImage,
              let context = UIGraphicsGetCurrentContext() else {
            return
        }

        let imageRect = frame(of: image)
        let lineWidth = 2 * handleScale

        context.saveGState()

        UIColor.systemBlue.setStroke()

        let outline = UIBezierPath(rect: imageRect)
        outline.lineWidth = lineWidth
        outline.stroke()

        for corner in ImageResizeCorner.allCases {
            let center = cornerPoint(corner, in: imageRect)

            let handle = UIBezierPath(
                ovalIn: CGRect(
                    x: center.x - handleRadius,
                    y: center.y - handleRadius,
                    width: handleRadius * 2,
                    height: handleRadius * 2
                )
            )

            UIColor.white.setFill()
            handle.fill()

            UIColor.systemBlue.setStroke()
            handle.lineWidth = 1.5 * handleScale
            handle.stroke()
        }

        let badgeCenter = deleteCenter(for: imageRect)

        let badge = UIBezierPath(
            ovalIn: CGRect(
                x: badgeCenter.x - deleteRadius,
                y: badgeCenter.y - deleteRadius,
                width: deleteRadius * 2,
                height: deleteRadius * 2
            )
        )

        UIColor.white.setFill()
        badge.fill()

        UIColor.systemBlue.setStroke()
        badge.lineWidth = 1.5 * handleScale
        badge.stroke()

        let arm = deleteRadius * 0.45

        let cross = UIBezierPath()
        cross.move(
            to: CGPoint(
                x: badgeCenter.x - arm,
                y: badgeCenter.y - arm
            )
        )
        cross.addLine(
            to: CGPoint(
                x: badgeCenter.x + arm,
                y: badgeCenter.y + arm
            )
        )
        cross.move(
            to: CGPoint(
                x: badgeCenter.x + arm,
                y: badgeCenter.y - arm
            )
        )
        cross.addLine(
            to: CGPoint(
                x: badgeCenter.x - arm,
                y: badgeCenter.y + arm
            )
        )

        cross.lineWidth = 2 * handleScale
        cross.lineCapStyle = .round
        cross.stroke()

        context.restoreGState()
    }

    // MARK: - Manipulation Math

    /// Keeps a dragged image inside the page.
    private func keepingOnPage(_ rect: CGRect) -> CGRect {
        var result = rect

        result.origin.x = min(
            max(result.origin.x, 0),
            max(bounds.width - result.width, 0)
        )

        result.origin.y = min(
            max(result.origin.y, 0),
            max(bounds.height - result.height, 0)
        )

        return result
    }

    /// Corner resize around the opposite corner, keeping the photo's
    /// aspect ratio so it is never distorted.
    private func resizedFrame(
        startFrame: CGRect,
        corner: ImageResizeCorner,
        point: CGPoint
    ) -> CGRect {
        let aspect = startFrame.width / max(startFrame.height, 1)
        let anchor = cornerPoint(opposite(of: corner), in: startFrame)

        let horizontal = abs(point.x - anchor.x)
        let vertical = abs(point.y - anchor.y)

        var width = max(horizontal, vertical * aspect)
        width = max(width, minimumSize)

        var height = width / aspect

        // Never grow past the page.
        if width > bounds.width {
            width = bounds.width
            height = width / aspect
        }

        if height > bounds.height {
            height = bounds.height
            width = height * aspect
        }

        let origin: CGPoint

        switch corner {
        case .bottomRight:
            origin = anchor

        case .bottomLeft:
            origin = CGPoint(x: anchor.x - width, y: anchor.y)

        case .topRight:
            origin = CGPoint(x: anchor.x, y: anchor.y - height)

        case .topLeft:
            origin = CGPoint(
                x: anchor.x - width,
                y: anchor.y - height
            )
        }

        return CGRect(
            origin: origin,
            size: CGSize(width: width, height: height)
        )
    }
}
