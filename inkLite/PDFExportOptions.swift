import CoreGraphics

/// The media size an exported PDF is written at.
enum PDFExportPaperSize: String, CaseIterable, Identifiable {
    /// Ink Lite's own page shape, which is what earlier versions exported.
    case notebook
    case a4
    case usLetter

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notebook:
            return "Ink Lite"
        case .a4:
            return "A4"
        case .usLetter:
            return "US Letter"
        }
    }

    /// Portrait media size in points at 72 dpi.
    ///
    /// A4 and US Letter use their standard sizes; "Ink Lite" keeps the
    /// notebook's existing 3:4 export size exactly.
    var portraitSize: CGSize {
        switch self {
        case .notebook:
            return PageOrientation.portrait.pdfSize
        case .a4:
            return CGSize(width: 595, height: 842)
        case .usLetter:
            return CGSize(width: 612, height: 792)
        }
    }

    /// The media size for a notebook's orientation.
    func outputSize(for orientation: PageOrientation) -> CGSize {
        let size = portraitSize

        return orientation == .portrait
            ? size
            : CGSize(width: size.height, height: size.width)
    }
}

/// What to write when the reader exports a notebook.
struct PDFExportOptions {
    var paperSize: PDFExportPaperSize = .notebook

    /// Page indices to export, or nil for every page.
    ///
    /// Indices are resolved against the notebook at export time, so a page
    /// removed between choosing and writing cannot shift the output.
    var pageIndices: [Int]?

    /// Valid, de-duplicated indices in document order.
    func resolvedIndices(pageCount: Int) -> [Int] {
        let candidates = pageIndices ?? Array(0..<pageCount)

        var seen = Set<Int>()

        return candidates
            .filter { (0..<pageCount).contains($0) }
            .filter { seen.insert($0).inserted }
            .sorted()
    }
}
