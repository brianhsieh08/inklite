import Foundation
import Combine
import ImageIO
import PDFKit
import PencilKit
import UIKit

// MARK: - Document History

/// One undoable action, stored as a typed operation with value payloads.
///
/// History lives in memory for the app session and is never encoded into
/// the library file, so it resets when the app restarts.
enum DocumentOperation {
    case drawing(pageID: UUID, before: Data, after: Data)

    /// Image insertion, deletion, movement and resizing.
    ///
    /// One entry holds the page's whole image list before and after, so a
    /// finished drag or resize is a single step that restores exact
    /// placements and dimensions.
    case images(
        pageID: UUID,
        before: [PageImage],
        after: [PageImage]
    )

    case pageAdded(
        page: NotePage,
        index: Int,
        previousSelection: Int,
        newSelection: Int
    )

    case pageRemoved(
        page: NotePage,
        index: Int,
        previousSelection: Int,
        newSelection: Int
    )

    /// A page dragged to a new position.
    ///
    /// Only the page's identity and its indices are stored: the page itself
    /// is never copied, so reordering cannot duplicate drawing data or
    /// detach an image or PDF background from its page.
    case pageMoved(
        pageID: UUID,
        fromIndex: Int,
        toIndex: Int,
        previousSelection: Int,
        newSelection: Int
    )

    /// A notebook-wide orientation change.
    ///
    /// The pages before and after are whole copies, because changing the
    /// page shape rewrites every page's ink geometry and image placements.
    /// `NotePage` holds its drawing as `Data`, which is copy-on-write, so a
    /// snapshot costs structure rather than pixels.
    case notebookOrientation(
        before: PageOrientation,
        after: PageOrientation,
        pagesBefore: [NotePage],
        pagesAfter: [NotePage],
        previousSelection: Int,
        newSelection: Int
    )

    /// Strokes dragged from one page onto another.
    ///
    /// Both pages are stored in one entry, so undo and redo restore the
    /// whole move in a single step.
    case drawingsMoved(
        sourcePageID: UUID,
        sourceBefore: Data,
        sourceAfter: Data,
        destinationPageID: UUID,
        destinationBefore: Data,
        destinationAfter: Data
    )
}

@MainActor
final class NotebookStore: ObservableObject {

    // MARK: - Published State

    @Published private(set) var notebooks: [NoteBook] = []
    @Published private(set) var selectedNotebookID: UUID?

    /// Folders beside the notebooks. One level only, and never nested.
    @Published private(set) var folders: [NotebookFolder] = []

    @Published private(set) var lastError: String?

    // MARK: - Storage

    private let legacyLibraryKey = "InkLite.native.library.v2"
    private let legacyBookKey = "InkLite.native.book.v1"

    private var libraryURL: URL?
    private var pdfDirectoryURL: URL?
    private var imageDirectoryURL: URL?

    /// Imported PDFs stay closed until a page needs them.
    private var pdfDocumentCache: [String: PDFDocument] = [:]

    /// On-screen bitmaps, downsampled so a large photo never holds its
    /// full resolution in memory while it is being displayed.
    private let imageCache = NSCache<NSString, UIImage>()

    /// Sharper bitmaps used while a PDF is written. They are dropped as
    /// soon as the export finishes.
    private let exportImageCache = NSCache<NSString, UIImage>()

    /// Small bitmaps for Home covers and page thumbnails.
    private let previewImageCache = NSCache<NSString, UIImage>()

    /// Longest edge kept for a displayed image.
    ///
    /// A page is at most 1520 points wide, so this covers a zoomed-in view
    /// without keeping the original 24–48 MP bitmap, which can be hundreds
    /// of megabytes once decoded.
    private let displayImageMaxPixelSize = 2048

    /// Longest edge kept for an exported image: sharper than the screen
    /// copy, still small enough to keep exported PDFs portable.
    private let exportImageMaxPixelSize = 2800

    /// Missing files are reported once, so the alert cannot repeat on every
    /// page update.
    private var reportedMissingImageFileNames = Set<String>()

    private var pendingSave: DispatchWorkItem?
    private var hasUnsavedChanges = false

    /// Prevents overwriting a file that failed to decode.
    private var persistenceEnabled = true

    // MARK: - History State

    /// Bumped whenever a history stack changes, so views can rebind
    /// their undo and redo buttons.
    @Published private(set) var historyVersion = 0

    /// Session-only history. One undo/redo pair per notebook, so
    /// notebook histories can never mix.
    private var histories: [UUID: NotebookHistory] = [:]

    /// Number of undo steps kept per notebook.
    private let historyLimit = 20

    private struct NotebookHistory {
        var undo: [DocumentOperation] = []
        var redo: [DocumentOperation] = []
    }

    // MARK: - Initialization

    init() {
        do {
            let applicationSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )

            let folder = applicationSupport.appendingPathComponent(
                "InkLite",
                isDirectory: true
            )

            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: nil
            )

            // A 2048 px bitmap costs roughly 12 MB decoded at worst.
            imageCache.countLimit = 6
            exportImageCache.countLimit = 2

            // A 512 px preview costs about 1 MB decoded, so a whole Home
            // screen of notebooks fits comfortably.
            previewImageCache.countLimit = 32

            libraryURL = folder.appendingPathComponent(
                "NotebookLibrary.json"
            )

            let pdfFolder = folder.appendingPathComponent(
                "PDFs",
                isDirectory: true
            )

            try FileManager.default.createDirectory(
                at: pdfFolder,
                withIntermediateDirectories: true,
                attributes: nil
            )

            pdfDirectoryURL = pdfFolder

            let imageFolder = folder.appendingPathComponent(
                "Images",
                isDirectory: true
            )

            try FileManager.default.createDirectory(
                at: imageFolder,
                withIntermediateDirectories: true,
                attributes: nil
            )

            imageDirectoryURL = imageFolder

            try loadLibrary()

        } catch {
            persistenceEnabled = false

            lastError =
                "Could not load notebook storage. " +
                "Existing saved data has not been overwritten. " +
                error.localizedDescription

            // Provide a usable in-memory notebook without replacing
            // potentially recoverable data on disk.
            let notebook = NoteBook()
            notebooks = [notebook]
            selectedNotebookID = notebook.id
        }
    }

    private func loadLibrary() throws {
        guard let libraryURL else {
            throw StoreError.storageUnavailable
        }

        let decoder = JSONDecoder()

        // Prefer the new file once migration has succeeded.
        if FileManager.default.fileExists(atPath: libraryURL.path) {
            let data = try Data(contentsOf: libraryURL)

            let library = try decoder.decode(
                NotebookLibrary.self,
                from: data
            )

            installLibrary(library)
            return
        }

        // Migrate the original multi-notebook library.
        if let data = UserDefaults.standard.data(
            forKey: legacyLibraryKey
        ) {
            let library = try decoder.decode(
                NotebookLibrary.self,
                from: data
            )

            installLibrary(library)

            hasUnsavedChanges = true
            saveNow()

            // Deliberately keep the original UserDefaults data.
            return
        }

        // Migrate the older single-notebook format.
        if let data = UserDefaults.standard.data(
            forKey: legacyBookKey
        ) {
            let notebook = try decoder.decode(
                NoteBook.self,
                from: data
            )

            installLibrary(
                NotebookLibrary(
                    notebooks: [notebook],
                    selectedNotebookID: notebook.id
                )
            )

            hasUnsavedChanges = true
            saveNow()
            return
        }

        // First launch with no existing data.
        let notebook = NoteBook()

        notebooks = [notebook]
        selectedNotebookID = notebook.id

        hasUnsavedChanges = true
        saveNow()
    }

    private func installLibrary(_ library: NotebookLibrary) {
        // A corrupted folder list must never cost the reader a notebook:
        // duplicate IDs are dropped, and any notebook pointing at a folder
        // that is not there simply returns to the root library.
        var seenFolderIDs = Set<UUID>()

        folders = library.folders.filter {
            seenFolderIDs.insert($0.id).inserted
        }

        let knownFolderIDs = seenFolderIDs

        notebooks = library.notebooks.isEmpty
            ? [NoteBook()]
            : library.notebooks.map { notebook in
                guard let folderID = notebook.folderID,
                      !knownFolderIDs.contains(folderID) else {
                    return notebook
                }

                var repaired = notebook
                repaired.folderID = nil
                return repaired
            }

        if let selectedID = library.selectedNotebookID,
           notebooks.contains(where: { $0.id == selectedID }) {
            selectedNotebookID = selectedID
        } else {
            selectedNotebookID = notebooks.first?.id
        }
    }

    // MARK: - Notebook Lookup

    func notebook(for id: UUID) -> NoteBook? {
        notebooks.first(where: { $0.id == id })
    }

    private func notebookIndex(for id: UUID) -> Int? {
        notebooks.firstIndex(where: { $0.id == id })
    }

    /// Compatibility with the original views during replacement.
    /// The finished NotebookView will use notebook(for:) instead.
    var book: NoteBook {
        if let selectedNotebookID,
           let notebook = notebook(for: selectedNotebookID) {
            return notebook
        }

        return notebooks.first ?? NoteBook()
    }

    var currentPageID: UUID {
        book.pages[book.selectedPage].id
    }

    var drawing: PKDrawing {
        drawing(for: currentPageID, in: book.id)
    }

    // MARK: - Notebook Management

    @discardableResult
    func createNotebook(
        title: String = "New notebook",
        orientation: PageOrientation = .landscape,
        folderID: UUID? = nil
    ) -> UUID {
        let cleanTitle = title.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        let notebook = NoteBook(
            title: cleanTitle.isEmpty ? "New notebook" : cleanTitle,
            orientation: orientation,
            folderID: existingFolderID(folderID)
        )

        notebooks.append(notebook)
        selectedNotebookID = notebook.id

        markChanged()
        saveNow()

        return notebook.id
    }

    func selectNotebook(_ id: UUID) {
        guard notebookIndex(for: id) != nil,
              selectedNotebookID != id else {
            return
        }

        selectedNotebookID = id
        markChanged()
    }

    func renameNotebook(_ id: UUID, to title: String) {
        let cleanTitle = title.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !cleanTitle.isEmpty,
              let index = notebookIndex(for: id),
              notebooks[index].title != cleanTitle else {
            return
        }

        notebooks[index].title = cleanTitle

        markChanged()
        saveNow()
    }

    func deleteNotebook(_ id: UUID) {
        guard notebooks.count > 1,
              let index = notebookIndex(for: id) else {
            return
        }

        let removedPDFFileNames = Set(
            notebooks[index].pages.compactMap {
                $0.pdfBackground?.fileName
            }
        )

        let removedImageFileNames = Set(
            notebooks[index].pages.flatMap { page in
                page.images.map(\.fileName)
            }
        )

        notebooks.remove(at: index)

        if selectedNotebookID == id {
            selectedNotebookID = notebooks[
                min(index, notebooks.count - 1)
            ].id
        }

        // Session history must not outlive its notebook.
        histories.removeValue(forKey: id)

        // Save before deleting any file. If the library write fails, the
        // notebook still exists on disk and must keep its files; an
        // orphaned file is harmless, a missing one would break the page.
        markChanged()
        saveNow()

        removeUnusedPDFFiles(removedPDFFileNames)
        removeUnusedImageFiles(removedImageFileNames)
    }

    /// Changes a notebook's page shape, transforming every page's content
    /// into the new coordinate space as one undoable step.
    @discardableResult
    func setOrientation(
        _ orientation: PageOrientation,
        for notebookID: UUID
    ) -> Bool {
        guard let index = notebookIndex(for: notebookID),
              notebooks[index].orientation != orientation else {
            return false
        }

        let previousOrientation = notebooks[index].orientation
        let previousPages = notebooks[index].pages
        let previousSelection = notebooks[index].selectedPage

        let newPages = previousPages.map { page -> NotePage in
            // A PDF page's notes follow the document as it re-fits, so the
            // transform needs the page's own size.
            let pdfSize = page.pdfBackground.flatMap {
                pdfPage(for: $0)?.bounds(for: .cropBox).size
            }

            guard let transform = PageOrientationTransform.transform(
                for: page,
                from: previousOrientation,
                to: orientation,
                pdfPageSize: pdfSize
            ) else {
                return page
            }

            return PageOrientationTransform.applied(
                transform,
                to: page,
                from: previousOrientation,
                to: orientation
            )
        }

        notebooks[index].orientation = orientation
        notebooks[index].pages = newPages

        record(
            .notebookOrientation(
                before: previousOrientation,
                after: orientation,
                pagesBefore: previousPages,
                pagesAfter: newPages,
                previousSelection: previousSelection,
                newSelection: notebooks[index].selectedPage
            ),
            in: notebookID
        )

        markChanged()
        saveNow()

        return true
    }

    // MARK: - Folders

    /// Notebooks that live in the root library.
    var rootNotebooks: [NoteBook] {
        notebooks.filter { $0.folderID == nil }
    }

    func notebooksInFolder(_ folderID: UUID) -> [NoteBook] {
        notebooks.filter { $0.folderID == folderID }
    }

    func notebookCount(inFolder folderID: UUID) -> Int {
        notebooks.reduce(into: 0) { count, notebook in
            if notebook.folderID == folderID {
                count += 1
            }
        }
    }

    func folder(for id: UUID) -> NotebookFolder? {
        folders.first { $0.id == id }
    }

    @discardableResult
    func createFolder(named name: String) -> UUID? {
        let cleanName = name.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !cleanName.isEmpty else {
            lastError = "A folder needs a name."
            return nil
        }

        guard !folderNameIsTaken(cleanName, excluding: nil) else {
            lastError = "A folder named “\(cleanName)” already exists."
            return nil
        }

        let folder = NotebookFolder(name: cleanName)

        folders.append(folder)

        markChanged()
        saveNow()

        return folder.id
    }

    @discardableResult
    func renameFolder(_ folderID: UUID, to name: String) -> Bool {
        let cleanName = name.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !cleanName.isEmpty else {
            lastError = "A folder needs a name."
            return false
        }

        guard let index = folders.firstIndex(
            where: { $0.id == folderID }
        ) else {
            return false
        }

        guard folders[index].name != cleanName else {
            return true
        }

        guard !folderNameIsTaken(cleanName, excluding: folderID) else {
            lastError = "A folder named “\(cleanName)” already exists."
            return false
        }

        folders[index].name = cleanName

        markChanged()
        saveNow()

        return true
    }

    /// Removes a folder and returns its notebooks to the root library.
    ///
    /// Notebooks are never deleted with their folder: the folder is only a
    /// grouping, so deleting it cannot destroy any writing.
    func deleteFolder(_ folderID: UUID) {
        guard folders.contains(where: { $0.id == folderID }) else {
            return
        }

        folders.removeAll { $0.id == folderID }

        for index in notebooks.indices
        where notebooks[index].folderID == folderID {
            notebooks[index].folderID = nil
        }

        markChanged()
        saveNow()
    }

    /// Moves a notebook into a folder, or back to the root with nil.
    ///
    /// An unknown folder ID means the root library rather than an error:
    /// the notebook must always remain reachable.
    func moveNotebook(_ notebookID: UUID, to folderID: UUID?) {
        guard let index = notebookIndex(for: notebookID) else {
            return
        }

        let destination = existingFolderID(folderID)

        guard notebooks[index].folderID != destination else {
            return
        }

        notebooks[index].folderID = destination

        markChanged()
        saveNow()
    }

    /// Folder names are user-facing, so two folders cannot share one; the
    /// comparison ignores case and surrounding spaces.
    private func folderNameIsTaken(
        _ name: String,
        excluding folderID: UUID?
    ) -> Bool {
        folders.contains { folder in
            folder.id != folderID
                && folder.name.caseInsensitiveCompare(name)
                    == .orderedSame
        }
    }

    private func existingFolderID(_ folderID: UUID?) -> UUID? {
        guard let folderID,
              folders.contains(where: { $0.id == folderID }) else {
            return nil
        }

        return folderID
    }

    func setPaper(_ paper: PaperStyle, for notebookID: UUID) {
        guard let index = notebookIndex(for: notebookID),
              notebooks[index].paper != paper else {
            return
        }

        notebooks[index].paper = paper
        markChanged()
    }

    // MARK: - PDF Import

    /// Imports every page of a PDF as a new notebook.
    ///
    /// The PDF is copied into the app's own storage, so the notebook keeps
    /// working after the original file is moved, renamed or deleted.
    /// Returns the new notebook's ID, or nil when the store reports an error.
    @discardableResult
    func importPDF(from url: URL) -> UUID? {
        guard let pdfDirectoryURL else {
            lastError =
                "PDF import is unavailable because notebook " +
                "storage could not be opened."
            return nil
        }

        let isSecurityScoped =
            url.startAccessingSecurityScopedResource()

        defer {
            if isSecurityScoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard let document = PDFDocument(url: url),
              document.pageCount > 0 else {
            lastError =
                "“\(url.lastPathComponent)” could not be read as a PDF."
            return nil
        }

        let fileName = "\(UUID().uuidString).pdf"
        let destination = pdfDirectoryURL
            .appendingPathComponent(fileName)

        do {
            try FileManager.default.copyItem(
                at: url,
                to: destination
            )
        } catch {
            lastError =
                "Could not copy the PDF into notebook storage: " +
                error.localizedDescription
            return nil
        }

        let firstPageBounds = document.page(at: 0)?
            .bounds(for: .cropBox) ?? .zero

        let orientation: PageOrientation =
            firstPageBounds.width > firstPageBounds.height
            ? .landscape
            : .portrait

        let pages = (0..<document.pageCount).map { index in
            NotePage(
                pdfBackground: PDFPageBackground(
                    fileName: fileName,
                    pageIndex: index
                )
            )
        }

        // Blank paper keeps ruled lines off the imported document.
        let notebook = NoteBook(
            title: url.deletingPathExtension().lastPathComponent,
            pages: pages,
            orientation: orientation,
            paper: .blank
        )

        notebooks.append(notebook)
        selectedNotebookID = notebook.id

        markChanged()
        saveNow()

        return notebook.id
    }

    /// The PDF page shown behind the ink on an imported page.
    func pdfPage(for background: PDFPageBackground) -> PDFPage? {
        pdfDocument(named: background.fileName)?
            .page(at: background.pageIndex)
    }

    private func pdfDocument(named fileName: String) -> PDFDocument? {
        if let cached = pdfDocumentCache[fileName] {
            return cached
        }

        guard let pdfDirectoryURL else {
            return nil
        }

        let url = pdfDirectoryURL
            .appendingPathComponent(fileName)

        guard let document = PDFDocument(url: url) else {
            return nil
        }

        // Each open document can be large, so keep only a few around.
        if pdfDocumentCache.count >= 3 {
            pdfDocumentCache.removeAll()
        }

        pdfDocumentCache[fileName] = document

        return document
    }

    private func removeUnusedPDFFiles(_ fileNames: Set<String>) {
        guard let pdfDirectoryURL else {
            return
        }

        for fileName in fileNames {
            let stillInUse = notebooks.contains { notebook in
                notebook.pages.contains {
                    $0.pdfBackground?.fileName == fileName
                }
            }

            guard !stillInUse else {
                continue
            }

            pdfDocumentCache.removeValue(forKey: fileName)

            try? FileManager.default.removeItem(
                at: pdfDirectoryURL.appendingPathComponent(fileName)
            )
        }
    }

    private func removeUnusedImageFiles(_ fileNames: Set<String>) {
        guard let imageDirectoryURL else {
            return
        }

        let inUse = imageFileNamesInUse()

        for fileName in fileNames where !inUse.contains(fileName) {
            removeCachedImages(named: fileName)

            try? FileManager.default.removeItem(
                at: imageDirectoryURL.appendingPathComponent(fileName)
            )
        }
    }

    /// Every image file still referenced anywhere: pages, and the undo and
    /// redo stacks that can put a deleted image back on a page.
    private func imageFileNamesInUse() -> Set<String> {
        var names = Set<String>()

        for notebook in notebooks {
            for page in notebook.pages {
                names.formUnion(page.images.map(\.fileName))
            }
        }

        for history in histories.values {
            for operation in history.undo + history.redo {
                switch operation {
                case let .images(_, before, after):
                    names.formUnion(before.map(\.fileName))
                    names.formUnion(after.map(\.fileName))

                case let .pageAdded(page, _, _, _),
                     let .pageRemoved(page, _, _, _):
                    names.formUnion(page.images.map(\.fileName))

                case let .notebookOrientation(
                    _, _, pagesBefore, pagesAfter, _, _
                ):
                    names.formUnion(
                        pagesBefore.flatMap { $0.images.map(\.fileName) }
                    )
                    names.formUnion(
                        pagesAfter.flatMap { $0.images.map(\.fileName) }
                    )

                case .drawing, .drawingsMoved, .pageMoved:
                    break
                }
            }
        }

        return names
    }

    // MARK: - Page Images

    /// Copies an imported image into app storage and places it on a page.
    ///
    /// The original bytes are kept, so the picture's quality is preserved;
    /// the library only records its file name and placement.
    @discardableResult
    func importPageImage(
        data: Data,
        into pageID: UUID,
        in notebookID: UUID
    ) -> PageImage? {
        guard let imageDirectoryURL else {
            lastError =
                "Image import is unavailable because notebook " +
                "storage could not be opened."
            return nil
        }

        guard let notebookIndex = notebookIndex(for: notebookID),
              let pageIndex = notebooks[notebookIndex].pages
                .firstIndex(where: { $0.id == pageID }) else {
            return nil
        }

        guard let image = UIImage(data: data),
              image.size.width > 0,
              image.size.height > 0 else {
            lastError = "That image could not be read."
            return nil
        }

        let format = ImageFileFormat.detect(from: data)
        let fileName = "\(UUID().uuidString).\(format.fileExtension)"

        let destination = imageDirectoryURL
            .appendingPathComponent(fileName)

        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            lastError =
                "Could not save the image: " +
                error.localizedDescription
            return nil
        }

        let pageSize = notebooks[notebookIndex]
            .orientation
            .drawingSize

        let previousImages = notebooks[notebookIndex]
            .pages[pageIndex]
            .images

        // A photo's stored orientation swaps its width and height, so the
        // aspect ratio must come from the size it is displayed at. Reading
        // it from the file's metadata avoids decoding the bitmap just to
        // measure it.
        let imageSize = Self.pixelSize(of: data)
            ?? Self.orientedSize(of: image)

        let placement = Self.initialPlacement(
            for: imageSize,
            on: pageSize
        )

        let pageImage = PageImage(
            fileName: fileName,
            x: placement.origin.x,
            y: placement.origin.y,
            width: placement.width,
            height: placement.height,
            pageWidth: pageSize.width,
            pageHeight: pageSize.height,
            pixelWidth: Int(imageSize.width.rounded()),
            pixelHeight: Int(imageSize.height.rounded()),
            format: format.rawValue
        )

        notebooks[notebookIndex]
            .pages[pageIndex]
            .images
            .append(pageImage)

        markChanged()
        saveNow()

        // Insertion is undoable like any other image edit.
        record(
            .images(
                pageID: pageID,
                before: previousImages,
                after: notebooks[notebookIndex]
                    .pages[pageIndex]
                    .images
            ),
            in: notebookID
        )

        return pageImage
    }

    /// Updates image placements without touching history.
    ///
    /// Live drags and resizes publish through here, so the canvas and the
    /// model always agree; the finished gesture records one history step.
    func updateImages(
        _ images: [PageImage],
        for pageID: UUID,
        in notebookID: UUID
    ) {
        guard let notebookIndex = notebookIndex(for: notebookID),
              let pageIndex = notebooks[notebookIndex].pages
                .firstIndex(where: { $0.id == pageID }),
              notebooks[notebookIndex].pages[pageIndex].images != images
        else {
            return
        }

        notebooks[notebookIndex].pages[pageIndex].images = images
        markChanged()
    }

    /// Records one finished image edit, such as a completed drag, resize
    /// or delete.
    func recordImageEdit(
        pageID: UUID,
        previousImages: [PageImage],
        in notebookID: UUID
    ) {
        guard let notebookIndex = notebookIndex(for: notebookID),
              let pageIndex = notebooks[notebookIndex].pages
                .firstIndex(where: { $0.id == pageID }) else {
            return
        }

        let current = notebooks[notebookIndex]
            .pages[pageIndex]
            .images

        guard current != previousImages else {
            return
        }

        record(
            .images(
                pageID: pageID,
                before: previousImages,
                after: current
            ),
            in: notebookID
        )
    }

    /// Fits a newly imported image inside the page at its own aspect ratio.
    ///
    /// It is centred horizontally and placed in the upper part of the page,
    /// where the reader is looking after an import.
    private static func initialPlacement(
        for imageSize: CGSize,
        on pageSize: CGSize
    ) -> CGRect {
        let aspect = imageSize.width / max(imageSize.height, 1)

        var width = pageSize.width * 0.6
        var height = width / aspect

        // A tall photo must not run off the page.
        let maximumHeight = pageSize.height * 0.6

        if height > maximumHeight {
            height = maximumHeight
            width = height * aspect
        }

        return CGRect(
            x: (pageSize.width - width) / 2,
            y: (pageSize.height - height) / 3,
            width: width,
            height: height
        )
    }

    /// The bitmap shown on screen, downsampled from the stored file.
    func pageImage(named fileName: String) -> UIImage? {
        image(
            named: fileName,
            maxPixelSize: displayImageMaxPixelSize,
            cache: imageCache
        )
    }

    /// A small bitmap for a Home cover or a page thumbnail.
    ///
    /// Covers are drawn a few hundred pixels wide, so decoding a page image
    /// at display size for them would be wasteful across a grid of
    /// notebooks.
    func pageImageForPreview(named fileName: String) -> UIImage? {
        image(
            named: fileName,
            maxPixelSize: 512,
            cache: previewImageCache
        )
    }

    /// A sharper bitmap for writing a PDF.
    func pageImageForExport(named fileName: String) -> UIImage? {
        image(
            named: fileName,
            maxPixelSize: exportImageMaxPixelSize,
            cache: exportImageCache
        )
    }

    /// Loads a bitmap through ImageIO, which decodes only the pixels needed
    /// for the requested size instead of the whole original photo.
    private func image(
        named fileName: String,
        maxPixelSize: Int,
        cache: NSCache<NSString, UIImage>
    ) -> UIImage? {
        let key = "\(fileName)@\(maxPixelSize)" as NSString

        if let cached = cache.object(forKey: key) {
            return cached
        }

        guard let imageDirectoryURL else {
            return nil
        }

        let url = imageDirectoryURL
            .appendingPathComponent(fileName)

        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(
                  url as CFURL,
                  nil
              )
        else {
            reportMissingImage(named: fileName)
            return nil
        }

        // The transform option applies the file's orientation, so a
        // rotated photo is not displayed or exported sideways.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else {
            reportMissingImage(named: fileName)
            return nil
        }

        let image = UIImage(cgImage: cgImage)

        cache.setObject(image, forKey: key)

        return image
    }

    /// A reference that no longer resolves is reported once instead of
    /// leaving a silently blank area on the page.
    private func reportMissingImage(named fileName: String) {
        guard !reportedMissingImageFileNames.contains(fileName) else {
            return
        }

        reportedMissingImageFileNames.insert(fileName)

        lastError =
            "An inserted image could not be found in notebook storage " +
            "(\(fileName)). The rest of the page is unaffected."
    }

    private func removeCachedImages(named fileName: String) {
        imageCache.removeObject(
            forKey: "\(fileName)@\(displayImageMaxPixelSize)" as NSString
        )

        previewImageCache.removeObject(
            forKey: "\(fileName)@512" as NSString
        )

        exportImageCache.removeObject(
            forKey: "\(fileName)@\(exportImageMaxPixelSize)" as NSString
        )
    }

    /// Pixel size from the file's metadata, including its stored
    /// orientation, without decoding the bitmap.
    private static func pixelSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            nil
        ),
        let properties = CGImageSourceCopyPropertiesAtIndex(
            source,
            0,
            nil
        ) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? Double,
        let height = properties[kCGImagePropertyPixelHeight] as? Double
        else {
            return nil
        }

        let orientation =
            properties[kCGImagePropertyOrientation] as? UInt32 ?? 1

        // 5–8 are the quarter-turn orientations.
        if (5...8).contains(orientation) {
            return CGSize(width: height, height: width)
        }

        return CGSize(width: width, height: height)
    }

    /// Pixel size with the image's stored orientation applied.
    private static func orientedSize(of image: UIImage) -> CGSize {
        guard let cgImage = image.cgImage else {
            return image.size
        }

        switch image.imageOrientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            return CGSize(
                width: cgImage.height,
                height: cgImage.width
            )

        default:
            return CGSize(
                width: cgImage.width,
                height: cgImage.height
            )
        }
    }

    // MARK: - Undo and Redo

    func canUndo(_ notebookID: UUID) -> Bool {
        !(histories[notebookID]?.undo.isEmpty ?? true)
    }

    func canRedo(_ notebookID: UUID) -> Bool {
        !(histories[notebookID]?.redo.isEmpty ?? true)
    }

    /// Reverses the most recent action and returns the page it affected,
    /// so the view can scroll to it.
    @discardableResult
    func undo(in notebookID: UUID) -> UUID? {
        guard var history = histories[notebookID],
              let operation = history.undo.popLast() else {
            return nil
        }

        history.redo.append(operation)
        histories[notebookID] = history

        defer { historyVersion += 1 }

        return apply(operation, forward: false, in: notebookID)
    }

    /// Replays the most recently undone action.
    @discardableResult
    func redo(in notebookID: UUID) -> UUID? {
        guard var history = histories[notebookID],
              let operation = history.redo.popLast() else {
            return nil
        }

        history.undo.append(operation)
        histories[notebookID] = history

        defer { historyVersion += 1 }

        return apply(operation, forward: true, in: notebookID)
    }

    /// Records the drawing that a finished pen, eraser, highlighter or
    /// selection edit replaced. The canvas saves the new drawing first.
    func recordDrawingEdit(
        pageID: UUID,
        previousData: Data,
        in notebookID: UUID
    ) {
        guard let index = notebookIndex(for: notebookID),
              let pageIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == pageID }
              ) else {
            return
        }

        let currentData =
            notebooks[index].pages[pageIndex].drawingData

        guard currentData != previousData else {
            return
        }

        record(
            .drawing(
                pageID: pageID,
                before: previousData,
                after: currentData
            ),
            in: notebookID
        )
    }

    /// Records a selection moved from one page to another.
    func recordDrawingMove(
        sourcePageID: UUID,
        sourcePreviousData: Data,
        destinationPageID: UUID,
        destinationPreviousData: Data,
        in notebookID: UUID
    ) {
        guard let index = notebookIndex(for: notebookID),
              let sourceIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == sourcePageID }
              ),
              let destinationIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == destinationPageID }
              ) else {
            return
        }

        let sourceData =
            notebooks[index].pages[sourceIndex].drawingData

        let destinationData =
            notebooks[index].pages[destinationIndex].drawingData

        guard sourceData != sourcePreviousData
                || destinationData != destinationPreviousData else {
            return
        }

        record(
            .drawingsMoved(
                sourcePageID: sourcePageID,
                sourceBefore: sourcePreviousData,
                sourceAfter: sourceData,
                destinationPageID: destinationPageID,
                destinationBefore: destinationPreviousData,
                destinationAfter: destinationData
            ),
            in: notebookID
        )
    }

    private func record(
        _ operation: DocumentOperation,
        in notebookID: UUID
    ) {
        var history = histories[notebookID] ?? NotebookHistory()

        history.undo.append(operation)

        if history.undo.count > historyLimit {
            history.undo.removeFirst(
                history.undo.count - historyLimit
            )
        }

        // A new action makes the redo chain obsolete.
        history.redo.removeAll()

        histories[notebookID] = history

        historyVersion += 1
    }

    /// Applies an operation forwards or backwards and returns the page
    /// that changed, if any.
    private func apply(
        _ operation: DocumentOperation,
        forward: Bool,
        in notebookID: UUID
    ) -> UUID? {
        guard let index = notebookIndex(for: notebookID) else {
            return nil
        }

        switch operation {
        case let .drawing(pageID, before, after):
            guard let pageIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == pageID }
            ) else {
                return nil
            }

            notebooks[index].pages[pageIndex].drawingData =
                forward ? after : before

            markChanged()
            saveNow()

            return pageID

        case let .drawingsMoved(
            sourcePageID,
            sourceBefore,
            sourceAfter,
            destinationPageID,
            destinationBefore,
            destinationAfter
        ):
            guard let sourceIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == sourcePageID }
            ), let destinationIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == destinationPageID }
            ) else {
                return nil
            }

            notebooks[index].pages[sourceIndex].drawingData =
                forward ? sourceAfter : sourceBefore

            notebooks[index].pages[destinationIndex].drawingData =
                forward ? destinationAfter : destinationBefore

            markChanged()
            saveNow()

            return sourcePageID

        case let .images(pageID, before, after):
            guard let pageIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == pageID }
            ) else {
                return nil
            }

            notebooks[index].pages[pageIndex].images =
                forward ? after : before

            markChanged()
            saveNow()

            return pageID

        case let .pageAdded(
            page,
            insertIndex,
            previousSelection,
            newSelection
        ):
            if forward {
                let target = min(
                    insertIndex,
                    notebooks[index].pages.count
                )

                notebooks[index].pages.insert(page, at: target)

                notebooks[index].selectedPage = min(
                    newSelection,
                    notebooks[index].pages.count - 1
                )
            } else {
                // Never leave a notebook without pages.
                guard notebooks[index].pages.count > 1 else {
                    return nil
                }

                if let pageIndex = notebooks[index].pages.firstIndex(
                    where: { $0.id == page.id }
                ) {
                    notebooks[index].pages.remove(at: pageIndex)
                }

                notebooks[index].selectedPage = min(
                    previousSelection,
                    notebooks[index].pages.count - 1
                )
            }

            markChanged()
            saveNow()

            return page.id

        case let .notebookOrientation(
            before,
            after,
            pagesBefore,
            pagesAfter,
            previousSelection,
            newSelection
        ):
            notebooks[index].orientation = forward ? after : before
            notebooks[index].pages = forward ? pagesAfter : pagesBefore
            notebooks[index].selectedPage = min(
                max(0, forward ? newSelection : previousSelection),
                notebooks[index].pages.count - 1
            )

            markChanged()
            saveNow()

            return notebooks[index].selectedPageID

        case let .pageMoved(
            pageID,
            fromIndex,
            toIndex,
            previousSelection,
            newSelection
        ):
            guard let pageIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == pageID }
            ) else {
                return nil
            }

            let page = notebooks[index].pages.remove(at: pageIndex)

            let destination = forward ? toIndex : fromIndex

            notebooks[index].pages.insert(
                page,
                at: min(
                    max(0, destination),
                    notebooks[index].pages.count
                )
            )

            notebooks[index].selectedPage = min(
                max(0, forward ? newSelection : previousSelection),
                notebooks[index].pages.count - 1
            )

            markChanged()
            saveNow()

            return pageID

        case let .pageRemoved(
            page,
            removeIndex,
            previousSelection,
            newSelection
        ):
            if forward {
                guard notebooks[index].pages.count > 1 else {
                    return nil
                }

                if let pageIndex = notebooks[index].pages.firstIndex(
                    where: { $0.id == page.id }
                ) {
                    notebooks[index].pages.remove(at: pageIndex)
                }

                notebooks[index].selectedPage = min(
                    newSelection,
                    notebooks[index].pages.count - 1
                )
            } else {
                let target = min(
                    removeIndex,
                    notebooks[index].pages.count
                )

                notebooks[index].pages.insert(page, at: target)

                notebooks[index].selectedPage = min(
                    previousSelection,
                    notebooks[index].pages.count - 1
                )
            }

            markChanged()
            saveNow()

            return page.id
        }
    }

    // MARK: - Page Management

    func selectPage(_ pageID: UUID, in notebookID: UUID) {
        guard let notebookIndex = notebookIndex(for: notebookID),
              let pageIndex = notebooks[notebookIndex]
                .pages.firstIndex(where: { $0.id == pageID }),
              notebooks[notebookIndex].selectedPage != pageIndex else {
            return
        }

        notebooks[notebookIndex].selectedPage = pageIndex
        markChanged()
    }

    /// Compatibility with the original view.
    func selectPage(_ index: Int) {
        let notebook = book

        guard notebook.pages.indices.contains(index) else {
            return
        }

        selectPage(
            notebook.pages[index].id,
            in: notebook.id
        )
    }

    /// Appends a page.
    ///
    /// `recordHistory` is true only for the manual Add Page command;
    /// automatic page creation must not fill the undo stack.
    @discardableResult
    func addPage(
        to notebookID: UUID,
        recordHistory: Bool = false
    ) -> UUID? {
        guard let index = notebookIndex(for: notebookID) else {
            return nil
        }

        let page = NotePage()
        let previousSelection = notebooks[index].selectedPage

        notebooks[index].pages.append(page)

        let newSelection = notebooks[index].pages.count - 1
        notebooks[index].selectedPage = newSelection

        if recordHistory {
            record(
                .pageAdded(
                    page: page,
                    index: newSelection,
                    previousSelection: previousSelection,
                    newSelection: newSelection
                ),
                in: notebookID
            )
        }

        markChanged()
        saveNow()

        return page.id
    }

    /// Inserts a blank page before an existing page.
    ///
    /// Orientation and paper live on the notebook, so the new page inherits
    /// both without copying anything. In a PDF notebook the inserted page
    /// is blank: only imported pages carry a background.
    @discardableResult
    func insertPage(before pageID: UUID, in notebookID: UUID) -> UUID? {
        insertBlankPage(relativeTo: pageID, offset: 0, in: notebookID)
    }

    /// Inserts a blank page after an existing page.
    @discardableResult
    func insertPage(after pageID: UUID, in notebookID: UUID) -> UUID? {
        insertBlankPage(relativeTo: pageID, offset: 1, in: notebookID)
    }

    private func insertBlankPage(
        relativeTo pageID: UUID,
        offset: Int,
        in notebookID: UUID
    ) -> UUID? {
        guard let index = notebookIndex(for: notebookID),
              let pageIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == pageID }
              ) else {
            return nil
        }

        return insertPage(
            NotePage(),
            at: pageIndex + offset,
            in: notebookID
        )
    }

    /// Copies a page, including its ink and its image placements.
    ///
    /// Image files are shared: the copy gets new image IDs, so moving or
    /// resizing a picture on one page leaves the other alone, but both
    /// records point at the same file on disk. An imported PDF's background
    /// reference is shared the same way, so a duplicated page shows the same
    /// document page and can be annotated independently.
    @discardableResult
    func duplicatePage(_ pageID: UUID, in notebookID: UUID) -> UUID? {
        guard let index = notebookIndex(for: notebookID),
              let pageIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == pageID }
              ) else {
            return nil
        }

        let source = notebooks[index].pages[pageIndex]

        let copy = NotePage(
            drawingData: source.drawingData,
            pdfBackground: source.pdfBackground,
            images: source.images.map { image in
                var duplicate = image
                duplicate.id = UUID()
                return duplicate
            }
        )

        return insertPage(copy, at: pageIndex + 1, in: notebookID)
    }

    /// Removes any page, not only the last one.
    ///
    /// The store enforces the minimum of one page, so the rule holds even
    /// without the disabled menu item. The removed page travels in the
    /// history entry, so Undo puts back its ink, images and PDF background
    /// exactly where they were.
    @discardableResult
    func deletePage(_ pageID: UUID, in notebookID: UUID) -> UUID? {
        guard let index = notebookIndex(for: notebookID),
              let pageIndex = notebooks[index].pages.firstIndex(
                where: { $0.id == pageID }
              ) else {
            return nil
        }

        guard notebooks[index].pages.count > 1 else {
            lastError = "A notebook must keep at least one page."
            return nil
        }

        let previousSelection = notebooks[index].selectedPage
        let page = notebooks[index].pages.remove(at: pageIndex)

        // Deleting a page above the selection shifts it up by one; deleting
        // the selected page leaves the selection on whatever followed it.
        let shifted = pageIndex < previousSelection
            ? previousSelection - 1
            : previousSelection

        let newSelection = min(
            max(0, shifted),
            notebooks[index].pages.count - 1
        )

        notebooks[index].selectedPage = newSelection

        record(
            .pageRemoved(
                page: page,
                index: pageIndex,
                previousSelection: previousSelection,
                newSelection: newSelection
            ),
            in: notebookID
        )

        markChanged()
        saveNow()

        return page.id
    }

    /// Moves a page in front of another page, keeping every page's own
    /// content and identity.
    @discardableResult
    func movePage(
        _ pageID: UUID,
        before targetPageID: UUID,
        in notebookID: UUID
    ) -> Bool {
        guard let index = notebookIndex(for: notebookID),
              pageID != targetPageID,
              let from = notebooks[index].pages.firstIndex(
                where: { $0.id == pageID }
              ),
              notebooks[index].pages.contains(
                where: { $0.id == targetPageID }
              ) else {
            return false
        }

        let previousSelection = notebooks[index].selectedPage

        let selectedID = notebooks[index].pages.indices
            .contains(previousSelection)
            ? notebooks[index].pages[previousSelection].id
            : nil

        let page = notebooks[index].pages.remove(at: from)

        // Re-find the target after the removal, so a page dragged onto its
        // neighbour lands where the reader dropped it.
        guard let target = notebooks[index].pages.firstIndex(
            where: { $0.id == targetPageID }
        ) else {
            notebooks[index].pages.insert(
                page,
                at: min(from, notebooks[index].pages.count)
            )
            return false
        }

        // Dropping a page where it already sits changes nothing.
        guard target != from else {
            notebooks[index].pages.insert(
                page,
                at: min(from, notebooks[index].pages.count)
            )
            return false
        }

        notebooks[index].pages.insert(page, at: target)

        // The selection follows the page that was selected, not the drag.
        let newSelection: Int

        if let selectedID,
           let selectionIndex = notebooks[index].pages.firstIndex(
               where: { $0.id == selectedID }
           ) {
            newSelection = selectionIndex
        } else {
            newSelection = min(
                max(0, previousSelection),
                notebooks[index].pages.count - 1
            )
        }

        notebooks[index].selectedPage = newSelection

        record(
            .pageMoved(
                pageID: pageID,
                fromIndex: from,
                toIndex: target,
                previousSelection: previousSelection,
                newSelection: newSelection
            ),
            in: notebookID
        )

        markChanged()
        saveNow()

        return true
    }

    /// Inserts a prepared page and records the insertion as one history
    /// step, selecting the new page.
    @discardableResult
    private func insertPage(
        _ page: NotePage,
        at index: Int,
        in notebookID: UUID
    ) -> UUID? {
        guard let notebookIndex = notebookIndex(for: notebookID) else {
            return nil
        }

        let target = min(max(0, index), notebooks[notebookIndex].pages.count)
        let previousSelection = notebooks[notebookIndex].selectedPage

        notebooks[notebookIndex].pages.insert(page, at: target)

        let newSelection = min(
            target,
            notebooks[notebookIndex].pages.count - 1
        )

        notebooks[notebookIndex].selectedPage = newSelection

        record(
            .pageAdded(
                page: page,
                index: target,
                previousSelection: previousSelection,
                newSelection: newSelection
            ),
            in: notebookID
        )

        markChanged()
        saveNow()

        return page.id
    }

    /// Compatibility with the original view.
    @discardableResult
    func addPage() -> UUID {
        // The library always contains at least one notebook.
        addPage(to: book.id) ?? currentPageID
    }

    // MARK: - Drawing Data

    func drawing(
        for pageID: UUID,
        in notebookID: UUID
    ) -> PKDrawing {
        guard let notebook = notebook(for: notebookID),
              let page = notebook.pages.first(
                where: { $0.id == pageID }
              ),
              !page.drawingData.isEmpty else {
            return PKDrawing()
        }

        do {
            return try PKDrawing(data: page.drawingData)
        } catch {
            lastError =
                "A saved page could not be read: " +
                error.localizedDescription

            return PKDrawing()
        }
    }

    func drawing(for pageID: UUID) -> PKDrawing {
        drawing(for: pageID, in: book.id)
    }

    func updateDrawing(
        _ drawing: PKDrawing,
        for pageID: UUID,
        in notebookID: UUID
    ) {
        guard let notebookIndex = notebookIndex(for: notebookID),
              let pageIndex = notebooks[notebookIndex]
                .pages.firstIndex(where: { $0.id == pageID }) else {
            return
        }

        let data = drawing.dataRepresentation()

        guard notebooks[notebookIndex]
            .pages[pageIndex]
            .drawingData != data else {
            return
        }

        notebooks[notebookIndex]
            .pages[pageIndex]
            .drawingData = data

        // Update memory immediately; delay only the disk write.
        markChanged()
    }

    /// Compatibility with the original canvas callback.
    func updateDrawing(
        _ drawing: PKDrawing,
        for pageID: UUID
    ) {
        updateDrawing(
            drawing,
            for: pageID,
            in: book.id
        )
    }

    func updateDrawing(_ drawing: PKDrawing) {
        updateDrawing(
            drawing,
            for: currentPageID,
            in: book.id
        )
    }

    // MARK: - Persistence

    private func markChanged() {
        hasUnsavedChanges = true

        pendingSave?.cancel()

        let work = DispatchWorkItem { [weak self] in
            self?.saveNow()
        }

        pendingSave = work

        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.6,
            execute: work
        )
    }

    /// Called after a canvas flush and when the app backgrounds.
    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil

        guard hasUnsavedChanges else {
            return
        }

        guard persistenceEnabled, let libraryURL else {
            lastError =
                "Notebook saving is unavailable. " +
                "Changes currently exist only in memory."
            return
        }

        do {
            let library = NotebookLibrary(
                notebooks: notebooks,
                selectedNotebookID: selectedNotebookID,
                folders: folders
            )

            let data = try JSONEncoder().encode(library)

            // Atomic writing avoids leaving a partially written file.
            try data.write(to: libraryURL, options: .atomic)

            hasUnsavedChanges = false

        } catch {
            lastError =
                "Could not save notebooks: " +
                error.localizedDescription
        }
    }

    func clearError() {
        lastError = nil
    }

    func reportError(_ message: String) {
        lastError = message
    }

    // MARK: - PDF Export

    /// The view must flush its live canvases before calling this.
    func exportNotebookPDF(
        bookID: UUID,
        options: PDFExportOptions = PDFExportOptions()
    ) -> URL? {
        guard let notebook = notebook(for: bookID) else {
            lastError = "The notebook could not be found."
            return nil
        }

        return makePDF(notebook: notebook, options: options)
    }

    private func makePDF(
        notebook: NoteBook,
        options: PDFExportOptions
    ) -> URL? {
        saveNow()

        // Export bitmaps are only needed while the PDF is written, and are
        // released however this export ends.
        defer { exportImageCache.removeAllObjects() }

        guard !notebook.pages.isEmpty else {
            lastError = "The notebook has no pages to export."
            return nil
        }

        let indices = options.resolvedIndices(
            pageCount: notebook.pages.count
        )

        guard !indices.isEmpty else {
            lastError = "The export has no pages to write."
            return nil
        }

        do {
            // Decode first. Do not quietly produce a blank PDF
            // when a page contains unreadable drawing data.
            let drawings: [PKDrawing] = try indices.map { index in
                let page = notebook.pages[index]

                if page.drawingData.isEmpty {
                    return PKDrawing()
                }

                return try PKDrawing(data: page.drawingData)
            }

            let drawingRect = CGRect(
                origin: .zero,
                size: notebook.orientation.drawingSize
            )

            let outputSize = options.paperSize.outputSize(
                for: notebook.orientation
            )

            let pdfRect = CGRect(origin: .zero, size: outputSize)

            // The notebook page is fitted inside the media, never stretched,
            // so a paper shape that differs keeps every stroke and image.
            let pageRect = Self.aspectFitRect(
                for: drawingRect.size,
                in: pdfRect
            )

            // Ink is rasterised at a print-appropriate resolution rather than
            // a fixed 3×: 300 dpi across the media, and never above the old
            // 3×, so a larger paper does not cost more memory.
            let targetPixels =
                max(outputSize.width, outputSize.height) / 72 * 300

            let inkScale = min(
                3,
                max(
                    1,
                    targetPixels
                        / max(drawingRect.width, drawingRect.height, 1)
                )
            )

            let renderer = UIGraphicsPDFRenderer(bounds: pdfRect)

            let lightTraits = UITraitCollection(userInterfaceStyle: .light)
            var pdfData = Data()

            lightTraits.performAsCurrent {
                pdfData = renderer.pdfData { context in
                    for (offset, drawing) in drawings.enumerated() {
                        let page = notebook.pages[indices[offset]]

                        context.beginPage()

                        let cg = context.cgContext
                        cg.saveGState()

                        // Margins on paper sizes that are not the
                        // notebook's own shape stay plain white.
                        cg.setFillColor(UIColor.white.cgColor)
                        cg.fill(pdfRect)

                        // Paper and ink share one coordinate system; the
                        // page is placed into the fitted rectangle first.
                        cg.translateBy(x: pageRect.minX, y: pageRect.minY)
                        cg.scaleBy(
                            x: pageRect.width / drawingRect.width,
                            y: pageRect.height / drawingRect.height
                        )

                        cg.clip(to: drawingRect)

                        drawPaper(
                            notebook.paper,
                            in: drawingRect,
                            context: cg
                        )

                        // Imported PDF pages sit between paper and ink.
                        if let background = page.pdfBackground {

                            drawPDFPage(
                                background,
                                in: drawingRect,
                                context: cg
                            )
                        }

                        // Page images sit above the paper and PDF page
                        // and below the ink, matching the screen.
                        drawPageImages(
                            page.images,
                            pageSize: drawingRect.size,
                            in: cg
                        )

                        if !drawing.strokes.isEmpty || !drawing.bounds.isEmpty {
                            // Render the whole page rather than cropping
                            // to ink bounds and reconstructing its position.
                            let image = drawing.image(
                                from: drawingRect,
                                scale: inkScale
                            )

                            image.draw(in: drawingRect)
                        }

                        cg.restoreGState()
                    }
                }
            }

            let forbidden = CharacterSet(
                charactersIn: "/\\:?%*|\"<>"
            ).union(.controlCharacters)

            let cleanedTitle = notebook.title
                .components(separatedBy: forbidden)
                .joined(separator: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let filenameTitle = cleanedTitle.isEmpty
                ? "Notebook"
                : String(cleanedTitle.prefix(80))

            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "\(filenameTitle)-\(UUID().uuidString).pdf"
                )

            try pdfData.write(to: url, options: .atomic)

            return url

        } catch {
            lastError =
                "PDF export failed: " +
                error.localizedDescription

            return nil
        }
    }

    /// Draws page images at their saved placements.
    ///
    /// Each bitmap is aspect-fitted inside its saved frame, exactly as the
    /// screen does, so an export never stretches or crops a picture.
    /// Drawing straight into the PDF context keeps transparency intact.
    private func drawPageImages(
        _ images: [PageImage],
        pageSize: CGSize,
        in context: CGContext
    ) {
        for image in images {
            guard let bitmap = pageImageForExport(
                named: image.fileName
            ) else {
                continue
            }

            let target = Self.aspectFitRect(
                for: bitmap.size,
                in: image.frame(in: pageSize)
            )

            context.saveGState()
            bitmap.draw(in: target)
            context.restoreGState()
        }
    }

    /// Fits an image inside a frame without distortion.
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

    /// Draws an imported PDF page aspect-fitted inside `rect`.
    private func drawPDFPage(
        _ background: PDFPageBackground,
        in rect: CGRect,
        context: CGContext
    ) {
        guard let page = pdfPage(for: background) else {
            return
        }

        let pageSize = page.bounds(for: .cropBox).size

        guard pageSize.width > 0, pageSize.height > 0 else {
            return
        }

        // Match the on-screen fitting so ink lines up with the
        // exported document.
        let scale = min(
            rect.width / pageSize.width,
            rect.height / pageSize.height
        )

        let drawSize = CGSize(
            width: pageSize.width * scale,
            height: pageSize.height * scale
        )

        let originX = rect.midX - drawSize.width / 2
        let originY = rect.midY - drawSize.height / 2

        context.saveGState()

        // PDFKit draws in PDF coordinates (origin at the bottom left),
        // while this context is UIKit-style y-down.
        context.translateBy(
            x: originX,
            y: originY + drawSize.height
        )

        context.scaleBy(x: scale, y: -scale)

        page.draw(with: .cropBox, to: context)

        context.restoreGState()
    }

    private func drawPaper(
        _ paper: PaperStyle,
        in rect: CGRect,
        context: CGContext
    ) {
        context.setFillColor(UIColor.white.cgColor)
        context.fill(rect)

        guard paper != .blank else {
            return
        }

        context.setStrokeColor(
            UIColor(
                red: 0.82,
                green: 0.86,
                blue: 0.91,
                alpha: 1
            ).cgColor
        )

        context.setLineWidth(1.2)

        let spacing: CGFloat = 48

        var y = spacing

        while y < rect.height {
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(
                to: CGPoint(x: rect.width, y: y)
            )

            y += spacing
        }

        if paper == .grid {
            var x = spacing

            while x < rect.width {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(
                    to: CGPoint(x: x, y: rect.height)
                )

                x += spacing
            }
        }

        context.strokePath()
    }

    // MARK: - Errors

    private enum StoreError: LocalizedError {
        case storageUnavailable

        var errorDescription: String? {
            switch self {
            case .storageUnavailable:
                return "The storage location is unavailable."
            }
        }
    }
}
