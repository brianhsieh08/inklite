import CoreGraphics
import PencilKit
import UIKit

/// Converts page content when a notebook changes orientation.
///
/// A page's ink and images live in that orientation's fixed coordinate
/// space, so switching from 1140 × 1520 to 1520 × 1140 cannot simply keep
/// the old numbers: the content would either be cropped or stretched.
/// Everything here is a single uniform scale plus a translation — never a
/// non-uniform scale — so handwriting keeps its shape and photos keep their
/// aspect ratio.
enum PageOrientationTransform {

    /// The transform a page's content needs, or nil when the page has
    /// nothing to move.
    ///
    /// - Ordinary pages are scaled down only as far as needed to fit the new
    ///   page, then centred. Pages that already fit are not enlarged, and a
    ///   page that has been through a round trip cannot shrink again, so
    ///   repeated changes settle instead of creeping smaller.
    /// - A page backed by a PDF keeps its notes on the same part of the
    ///   document: the scale is the ratio between the PDF's old and new
    ///   fitted sizes, and the PDF's centre maps to the new centre. Without
    ///   this, the document would re-fit under stationery that stayed put.
    static func transform(
        for page: NotePage,
        from source: PageOrientation,
        to target: PageOrientation,
        pdfPageSize: CGSize? = nil
    ) -> CGAffineTransform? {
        let oldSize = source.drawingSize
        let newSize = target.drawingSize

        var content: CGRect?

        if !page.drawingData.isEmpty,
           let drawing = try? PKDrawing(data: page.drawingData),
           !drawing.strokes.isEmpty {
            // A hair of margin, so a stroke's outermost pixel is never
            // shaved by rounding.
            content = drawing.bounds.insetBy(dx: -4, dy: -4)
        }

        for image in page.images {
            let rect = image.frame(in: oldSize)

            content = content.map { $0.union(rect) } ?? rect
        }

        guard let content,
              content.width > 0,
              content.height > 0 else {
            return nil
        }

        let scale: CGFloat
        let tx: CGFloat
        let ty: CGFloat

        if let pdfPageSize,
           pdfPageSize.width > 0,
           pdfPageSize.height > 0 {
            let oldFit = fittedRect(pdfPageSize, in: oldSize)
            let newFit = fittedRect(pdfPageSize, in: newSize)

            let oldScale = oldFit.width / pdfPageSize.width
            let newScale = newFit.width / pdfPageSize.width

            scale = max(newScale / max(oldScale, 0.0001), 0.01)

            tx = newFit.midX - oldFit.midX * scale
            ty = newFit.midY - oldFit.midY * scale
        } else {
            scale = min(
                1,
                newSize.width / content.width,
                newSize.height / content.height
            )

            // Centre the content block in the new page.
            tx = (newSize.width - content.width * scale) / 2
                - content.minX * scale
            ty = (newSize.height - content.height * scale) / 2
                - content.minY * scale
        }

        var transform = CGAffineTransform(
            a: scale,
            b: 0,
            c: 0,
            d: scale,
            tx: tx,
            ty: ty
        )

        // Last line of defence: if the mapped content would cross an edge,
        // shift it back inside. Translation only, so nothing is scaled or
        // cropped by this step.
        let mapped = content.applying(transform)

        if mapped.minX < 0 {
            transform.tx -= mapped.minX
        } else if mapped.maxX > newSize.width {
            transform.tx -= mapped.maxX - newSize.width
        }

        if mapped.minY < 0 {
            transform.ty -= mapped.minY
        } else if mapped.maxY > newSize.height {
            transform.ty -= mapped.maxY - newSize.height
        }

        return transform
    }

    /// Applies a transform to a page's ink and image placements.
    ///
    /// The drawing is re-encoded from transformed strokes, so the stored
    /// geometry matches the new page rather than being reinterpreted later.
    /// Each image's reference page size becomes the new page size, which
    /// keeps its placement stable if the page size changes again.
    static func applied(
        _ transform: CGAffineTransform,
        to page: NotePage,
        from source: PageOrientation,
        to target: PageOrientation
    ) -> NotePage {
        var result = page

        if !page.drawingData.isEmpty,
           let drawing = try? PKDrawing(data: page.drawingData),
           !drawing.strokes.isEmpty {
            let strokes = drawing.strokes.map { stroke -> PKStroke in
                var copy = stroke
                copy.transform = copy.transform.concatenating(transform)
                return copy
            }

            result.drawingData = PKDrawing(strokes: strokes)
                .dataRepresentation()
        }

        let oldSize = source.drawingSize
        let newSize = target.drawingSize

        result.images = page.images.map { image in
            var copy = image

            let frame = image.frame(in: oldSize).applying(transform)

            copy.pageWidth = newSize.width
            copy.pageHeight = newSize.height
            copy.x = frame.minX
            copy.y = frame.minY
            copy.width = frame.width
            copy.height = frame.height

            return copy
        }

        // The PDF reference travels untouched; it is aspect-fitted again
        // inside the new page at display and export time.
        return result
    }

    /// The rectangle a PDF page occupies inside a page of `size`.
    private static func fittedRect(
        _ pdfSize: CGSize,
        in size: CGSize
    ) -> CGRect {
        let scale = min(
            size.width / pdfSize.width,
            size.height / pdfSize.height
        )

        let fitted = CGSize(
            width: pdfSize.width * scale,
            height: pdfSize.height * scale
        )

        return CGRect(
            x: (size.width - fitted.width) / 2,
            y: (size.height - fitted.height) / 2,
            width: fitted.width,
            height: fitted.height
        )
    }
}
