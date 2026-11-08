
import Foundation
import PencilKit
import UIKit
import SwiftUI
import Combine

private struct NotebookLibrary: Codable {
    var notebooks: [NoteBook]
    var selectedNotebookID: UUID?
}

@MainActor
final class NotebookStore: ObservableObject {

    @Published private(set) var notebooks: [NoteBook] = []
    @Published private(set) var selectedNotebookID: UUID?

    private let key = "InkLite.native.library.v2"
    private let oldKey = "InkLite.native.book.v1"

    // MARK: - Initialization

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let library = try? JSONDecoder().decode(
                NotebookLibrary.self,
                from: data
           ) {

            notebooks = library.notebooks.isEmpty
                ? [NoteBook()]
                : library.notebooks

            if let id = library.selectedNotebookID,
               notebooks.contains(where: { $0.id == id }) {
                selectedNotebookID = id
            } else {
                selectedNotebookID = notebooks[0].id
            }

        } else if let data = UserDefaults.standard.data(forKey: oldKey),
                  let oldBook = try? JSONDecoder().decode(
                    NoteBook.self,
                    from: data
                  ) {

            notebooks = [oldBook]
            selectedNotebookID = oldBook.id
            save()

        } else {
            let firstBook = NoteBook()
            notebooks = [firstBook]
            selectedNotebookID = firstBook.id
            save()
        }
    }

    // MARK: - Current Notebook

    private var selectedIndex: Int {
        notebooks.firstIndex {
            $0.id == selectedNotebookID
        } ?? 0
    }

    var book: NoteBook {
        notebooks[selectedIndex]
    }

    var currentPageID: UUID {
        book.pages[book.selectedPage].id
    }

    var drawing: PKDrawing {
        (try? PKDrawing(
            data: book.pages[book.selectedPage].drawingData
        )) ?? PKDrawing()
    }

    // MARK: - Notebook Management

    func createNotebook(
        orientation: PageOrientation = .landscape
    ) {
        let newBook = NoteBook(
            title: "New notebook",
            orientation: orientation
        )

        notebooks.append(newBook)
        selectedNotebookID = newBook.id

        save()
    }

    func selectNotebook(_ id: UUID) {
        guard notebooks.contains(where: { $0.id == id }) else {
            return
        }

        selectedNotebookID = id
        save()
    }

    func renameNotebook(_ id: UUID, to title: String) {
        let cleanTitle = title.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !cleanTitle.isEmpty,
              let index = notebooks.firstIndex(where: { $0.id == id })
        else {
            return
        }

        notebooks[index].title = cleanTitle
        save()
    }

    func deleteNotebook(_ id: UUID) {
        guard notebooks.count > 1,
              let index = notebooks.firstIndex(where: { $0.id == id })
        else {
            return
        }

        let wasSelected = selectedNotebookID == id

        notebooks.remove(at: index)

        if wasSelected {
            selectedNotebookID = notebooks[
                min(index, notebooks.count - 1)
            ].id
        }

        save()
    }

    // MARK: - Page Management

    func selectPage(_ index: Int) {
        guard book.pages.indices.contains(index),
              book.selectedPage != index
        else {
            return
        }

        notebooks[selectedIndex].selectedPage = index
        save()
    }

    func addPage() -> UUID {
        let newPage = NotePage()

        notebooks[selectedIndex].pages.append(newPage)

        notebooks[selectedIndex].selectedPage =
            notebooks[selectedIndex].pages.count - 1

        save()

        return newPage.id
    }

    func drawing(for pageID: UUID) -> PKDrawing {
        guard let page = book.pages.first(where: {
            $0.id == pageID
        }) else {
            return PKDrawing()
        }

        guard !page.drawingData.isEmpty else {
            return PKDrawing()
        }

        return (try? PKDrawing(data: page.drawingData)) ?? PKDrawing()
    }

    func updateDrawing(
        _ drawing: PKDrawing,
        for pageID: UUID
    ) {
        guard let index = notebooks[selectedIndex]
            .pages.firstIndex(where: { $0.id == pageID })
        else {
            return
        }

        notebooks[selectedIndex]
            .pages[index]
            .drawingData = drawing.dataRepresentation()

        save()
    }

    func updateDrawing(_ drawing: PKDrawing) {
        updateDrawing(drawing, for: currentPageID)
    }

    // MARK: - Persistence

    private func save() {
        let library = NotebookLibrary(
            notebooks: notebooks,
            selectedNotebookID: selectedNotebookID
        )

        guard let data = try? JSONEncoder().encode(library) else {
            print("InkLite: Failed to encode notebook library.")
            return
        }

        UserDefaults.standard.set(data, forKey: key)
    }

    // MARK: - PDF Export

    func exportNotebookPDF(paper: PaperStyle) -> URL? {
        let notebook = book

        guard !notebook.pages.isEmpty else {
            print("InkLite: Cannot export an empty notebook.")
            return nil
        }

        let drawingSize = CGSize(
            width: 760 * notebook.orientation.aspectRatio,
            height: 760
        )

        let pageRect: CGRect

        switch notebook.orientation {
        case .portrait:
            pageRect = CGRect(
                x: 0,
                y: 0,
                width: 612,
                height: 816
            )

        case .landscape:
            pageRect = CGRect(
                x: 0,
                y: 0,
                width: 816,
                height: 612
            )
        }

        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)

        let pdfData = renderer.pdfData { context in

            for (index, page) in notebook.pages.enumerated() {
                context.beginPage()

                // Background
                if paper == .blank {
                    UIColor.white.setFill()
                    context.cgContext.fill(pageRect)
                } else {
                    let background = paper.image
                    let backgroundRect = CGRect(
                        origin: .zero,
                        size: drawingSize
                    )

                    let backgroundImage = UIGraphicsImageRenderer(
                        size: drawingSize
                    ).image { imageContext in
                        UIColor.white.setFill()
                        imageContext.fill(backgroundRect)

                        background.draw(
                            in: backgroundRect
                        )
                    }

                    backgroundImage.draw(in: pageRect)
                }

                guard !page.drawingData.isEmpty else {
                    print("InkLite PDF: Page \(index + 1) has no drawing data.")
                    continue
                }

                do {
                    let drawing = try PKDrawing(
                        data: page.drawingData
                    )

                    let inkBounds = drawing.bounds

                    print(
                        "InkLite PDF: Page \(index + 1), " +
                        "\(drawing.strokes.count) strokes, " +
                        "bounds: \(inkBounds), " +
                        "bytes: \(page.drawingData.count)"
                    )

                    guard !drawing.strokes.isEmpty,
                          !inkBounds.isNull,
                          !inkBounds.isEmpty else {
                        continue
                    }

                    let pageDrawingRect = CGRect(
                        origin: .zero,
                        size: drawingSize
                    )

                    // Only render the part of the ink inside the page.
                    let visibleInkBounds = inkBounds.intersection(
                        pageDrawingRect
                    )

                    guard !visibleInkBounds.isNull,
                          !visibleInkBounds.isEmpty else {
                        print(
                            "InkLite PDF: Page \(index + 1) " +
                            "has no ink inside the page bounds."
                        )
                        continue
                    }

                    // Render using the actual ink coordinate bounds.
                    let inkImage = drawing.image(
                        from: visibleInkBounds,
                        scale: 3
                    )

                    // Map the original PencilKit coordinates onto the PDF.
                    let scaleX = pageRect.width / drawingSize.width
                    let scaleY = pageRect.height / drawingSize.height

                    let destinationRect = CGRect(
                        x: visibleInkBounds.minX * scaleX,
                        y: visibleInkBounds.minY * scaleY,
                        width: visibleInkBounds.width * scaleX,
                        height: visibleInkBounds.height * scaleY
                    )

                    inkImage.draw(in: destinationRect)

                } catch {
                    print(
                        "InkLite PDF: Failed to decode page " +
                        "\(index + 1): \(error)"
                    )
                }
            }
        }

        let safeTitle = notebook.title
            .replacingOccurrences(of: "/", with: "-")

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "\(safeTitle)-\(UUID().uuidString).pdf"
            )

        do {
            try pdfData.write(to: url)

            print(
                "InkLite: Successfully exported " +
                "\(notebook.pages.count) pages."
            )

            return url

        } catch {
            print("InkLite: PDF export failed: \(error)")
            return nil
        }
    }
}
