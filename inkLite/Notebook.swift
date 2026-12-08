import Foundation
import CoreGraphics

// MARK: - Page Orientation

enum PageOrientation: String, Codable, CaseIterable, Identifiable {
    case portrait
    case landscape

    var id: String { rawValue }

    var title: String {
        switch self {
        case .portrait:
            return "Portrait"
        case .landscape:
            return "Landscape"
        }
    }

    var aspectRatio: CGFloat {
        switch self {
        case .portrait:
            return 3.0 / 4.0
        case .landscape:
            return 4.0 / 3.0
        }
    }

    /// All PencilKit drawings use these fixed document coordinates.
    /// Display zoom never changes the saved coordinates.
    var drawingSize: CGSize {
        switch self {
        case .portrait:
            return CGSize(width: 1140, height: 1520)
        case .landscape:
            return CGSize(width: 1520, height: 1140)
        }
    }

    /// PDF pages have the same aspect ratio as the drawing canvas.
    var pdfSize: CGSize {
        switch self {
        case .portrait:
            return CGSize(width: 612, height: 816)
        case .landscape:
            return CGSize(width: 816, height: 612)
        }
    }
}

// MARK: - Paper Style

enum PaperStyle: String, Codable, CaseIterable, Identifiable {
    case ruled
    case grid
    case blank

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ruled:
            return "Ruled"
        case .grid:
            return "Grid"
        case .blank:
            return "Blank"
        }
    }
}

// MARK: - Folder

/// A named group of notebooks in the library.
///
/// Folders are one level deep and hold nothing but notebooks, so this is
/// deliberately just an identity and a name. Notebooks point at a folder by
/// ID, never by name, so renaming a folder cannot detach its contents.
struct NotebookFolder: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String

    init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }
}

// MARK: - PDF Background

/// A page of an imported PDF, shown behind the ink layer.
///
/// The PDF itself lives in the store's PDFs folder beside the library.
/// Only the file name and the zero-based page index are saved here,
/// so the library file stays small.
struct PDFPageBackground: Codable, Hashable {
    var fileName: String
    var pageIndex: Int
}

// MARK: - Page Image

/// Container format of an imported page image.
///
/// Only this metadata is saved in the library; the bytes live beside it in
/// Application Support/InkLite/Images/.
enum ImageFileFormat: String, Codable {
    case jpeg
    case png
    case heic
    case gif
    case tiff
    case webp
    case other

    var fileExtension: String {
        switch self {
        case .jpeg:
            return "jpg"
        case .png:
            return "png"
        case .heic:
            return "heic"
        case .gif:
            return "gif"
        case .tiff:
            return "tiff"
        case .webp:
            return "webp"
        case .other:
            return "img"
        }
    }

    /// Identifies common photo formats from their file signature, so an
    /// imported file is stored with a truthful extension.
    static func detect(from data: Data) -> ImageFileFormat {
        let bytes = [UInt8](data.prefix(16))

        func matches(_ signature: [UInt8], at offset: Int = 0) -> Bool {
            guard bytes.count >= offset + signature.count else {
                return false
            }

            return Array(
                bytes[offset..<(offset + signature.count)]
            ) == signature
        }

        if matches([0xFF, 0xD8, 0xFF]) {
            return .jpeg
        }

        if matches([0x89, 0x50, 0x4E, 0x47]) {
            return .png
        }

        if matches([0x47, 0x49, 0x46, 0x38]) {
            return .gif
        }

        if matches([0x49, 0x49, 0x2A, 0x00])
            || matches([0x4D, 0x4D, 0x00, 0x2A]) {
            return .tiff
        }

        if matches([0x52, 0x49, 0x46, 0x46])
            && matches([0x57, 0x45, 0x42, 0x50], at: 8) {
            return .webp
        }

        // HEIF/HEIC: an ISO base media file with an "ftyp" box and a
        // HEIF brand.
        if matches([0x66, 0x74, 0x79, 0x70], at: 4) {
            let brand = String(
                bytes: bytes[8..<min(12, bytes.count)],
                encoding: .ascii
            ) ?? ""

            let heifBrands: Set<String> = [
                "heic", "heix", "heim", "heis",
                "hevc", "hevx", "hevm", "hevs",
                "mif1", "msf1", "heif"
            ]

            if heifBrands.contains(brand) {
                return .heic
            }
        }

        return .other
    }
}

/// An image placed on a page, shown above the paper and below the ink.
///
/// The bitmap lives in Application Support/InkLite/Images/, so the library
/// only carries this small record.
struct PageImage: Identifiable, Codable, Hashable {
    var id: UUID

    /// File name inside the store's images folder.
    var fileName: String

    /// Placement in page drawing coordinates.
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat

    /// Page size the placement was measured in, so a notebook whose page
    /// size changes can keep the image in proportion.
    var pageWidth: CGFloat
    var pageHeight: CGFloat

    /// Size of the stored bitmap, for quality and aspect restoration.
    var pixelWidth: Int
    var pixelHeight: Int

    /// Source container format, for example "jpeg".
    var format: String

    init(
        id: UUID = UUID(),
        fileName: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        pageWidth: CGFloat,
        pageHeight: CGFloat,
        pixelWidth: Int,
        pixelHeight: Int,
        format: String
    ) {
        self.id = id
        self.fileName = fileName
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.format = format
    }

    var aspectRatio: CGFloat {
        height > 0 ? width / height : 1
    }

    /// The placement in whatever page size is being displayed.
    func frame(in pageSize: CGSize) -> CGRect {
        let scaleX = pageWidth > 0
            ? pageSize.width / pageWidth
            : 1

        let scaleY = pageHeight > 0
            ? pageSize.height / pageHeight
            : 1

        return CGRect(
            x: x * scaleX,
            y: y * scaleY,
            width: width * scaleX,
            height: height * scaleY
        )
    }

    /// Stores a placement measured in whatever page size is displayed.
    mutating func setFrame(_ rect: CGRect, in pageSize: CGSize) {
        let scaleX = pageWidth > 0
            ? pageSize.width / pageWidth
            : 1

        let scaleY = pageHeight > 0
            ? pageSize.height / pageHeight
            : 1

        x = rect.minX / scaleX
        y = rect.minY / scaleY
        width = rect.width / scaleX
        height = rect.height / scaleY
    }
}

// MARK: - Page

struct NotePage: Identifiable, Codable, Hashable {
    var id: UUID
    var drawingData: Data

    /// Set when this page came from an imported PDF.
    var pdfBackground: PDFPageBackground?

    /// Images placed on the page, in the order they were added.
    var images: [PageImage]

    init(
        id: UUID = UUID(),
        drawingData: Data = Data(),
        pdfBackground: PDFPageBackground? = nil,
        images: [PageImage] = []
    ) {
        self.id = id
        self.drawingData = drawingData
        self.pdfBackground = pdfBackground
        self.images = images
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case drawingData
        case pdfBackground
        case images
    }

    /// Pages saved before image insertion existed have no images key.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(
            keyedBy: CodingKeys.self
        )

        id = try container.decodeIfPresent(
            UUID.self,
            forKey: .id
        ) ?? UUID()

        drawingData = try container.decodeIfPresent(
            Data.self,
            forKey: .drawingData
        ) ?? Data()

        pdfBackground = try container.decodeIfPresent(
            PDFPageBackground.self,
            forKey: .pdfBackground
        )

        images = try container.decodeIfPresent(
            [PageImage].self,
            forKey: .images
        ) ?? []
    }
}

// MARK: - Notebook

struct NoteBook: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    var pages: [NotePage]
    var selectedPage: Int
    var orientation: PageOrientation
    var paper: PaperStyle

    /// The folder holding this notebook, or nil for the root library.
    var folderID: UUID?

    var selectedPageID: UUID? {
        guard pages.indices.contains(selectedPage) else {
            return nil
        }

        return pages[selectedPage].id
    }

    init(
        id: UUID = UUID(),
        title: String = "My notebook",
        pages: [NotePage] = [NotePage()],
        selectedPage: Int = 0,
        orientation: PageOrientation = .landscape,
        paper: PaperStyle = .ruled,
        folderID: UUID? = nil
    ) {
        self.id = id

        let cleanedTitle = title.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        self.title = cleanedTitle.isEmpty
            ? "My notebook"
            : cleanedTitle

        self.pages = pages.isEmpty ? [NotePage()] : pages

        self.selectedPage = min(
            max(0, selectedPage),
            self.pages.count - 1
        )

        self.orientation = orientation
        self.paper = paper
        self.folderID = folderID
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case pages
        case selectedPage
        case orientation
        case paper
        case folderID
    }

    /// Allows notebooks saved by the original app to load.
    /// Older notebooks have no paper field, so they default to ruled.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(
            keyedBy: CodingKeys.self
        )

        let decodedID = try container.decodeIfPresent(
            UUID.self,
            forKey: .id
        ) ?? UUID()

        let decodedTitle = try container.decodeIfPresent(
            String.self,
            forKey: .title
        ) ?? "My notebook"

        let decodedPages = try container.decodeIfPresent(
            [NotePage].self,
            forKey: .pages
        ) ?? [NotePage()]

        let decodedSelectedPage = try container.decodeIfPresent(
            Int.self,
            forKey: .selectedPage
        ) ?? 0

        let decodedOrientation = try container.decodeIfPresent(
            PageOrientation.self,
            forKey: .orientation
        ) ?? .landscape

        let decodedPaper = try container.decodeIfPresent(
            PaperStyle.self,
            forKey: .paper
        ) ?? .ruled

        // Notebooks saved before folders existed have no folder, so they
        // load into the root library.
        let decodedFolderID = try container.decodeIfPresent(
            UUID.self,
            forKey: .folderID
        )

        self.init(
            id: decodedID,
            title: decodedTitle,
            pages: decodedPages,
            selectedPage: decodedSelectedPage,
            orientation: decodedOrientation,
            paper: decodedPaper,
            folderID: decodedFolderID
        )
    }
}

// MARK: - Saved Library

struct NotebookLibrary: Codable {
    var notebooks: [NoteBook]
    var selectedNotebookID: UUID?

    /// Folders saved beside the notebooks. Older libraries have none, so
    /// every notebook in them stays at the root.
    var folders: [NotebookFolder] = []

    private enum CodingKeys: String, CodingKey {
        case notebooks
        case selectedNotebookID
        case folders
    }

    init(
        notebooks: [NoteBook],
        selectedNotebookID: UUID?,
        folders: [NotebookFolder] = []
    ) {
        self.notebooks = notebooks
        self.selectedNotebookID = selectedNotebookID
        self.folders = folders
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(
            keyedBy: CodingKeys.self
        )

        notebooks = try container.decodeIfPresent(
            [NoteBook].self,
            forKey: .notebooks
        ) ?? []

        selectedNotebookID = try container.decodeIfPresent(
            UUID.self,
            forKey: .selectedNotebookID
        )

        folders = try container.decodeIfPresent(
            [NotebookFolder].self,
            forKey: .folders
        ) ?? []
    }
}
