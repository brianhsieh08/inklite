
import SwiftUI
import PencilKit
import UIKit

struct NotebookView: View {
    @EnvironmentObject private var store: NotebookStore

    let bookID: UUID

    @State private var paper: PaperStyle = .ruled
    @State private var penColor: UIColor = .black
    @State private var penWidth: CGFloat = 4
    @State private var isErasing = false
    @State private var shareItem: ShareItem?
    @State private var scrollRequestID: UUID?

    private let pageHeight: CGFloat = 760

    private var pageWidth: CGFloat {
        pageHeight * store.book.orientation.aspectRatio
    }

    private struct PenColorOption: Identifiable {
        let name: String
        let color: UIColor

        var id: String { name }
    }

    private let colors: [PenColorOption] = [
        .init(name: "Black", color: .black),
        .init(name: "Red", color: .red),
        .init(name: "Blue", color: .blue),
        .init(name: "Green", color: .green),
        .init(name: "Orange", color: .orange)
    ]

    var body: some View {
        GeometryReader { geometry in
            NotebookDocumentView(
                pages: store.book.pages,
                paper: paper,
                pageWidth: pageWidth,
                pageHeight: pageHeight,
                viewportWidth: geometry.size.width,
                penColor: penColor,
                penWidth: penWidth,
                isErasing: isErasing,
                scrollToPageID: scrollRequestID,
                onDrawingChanged: { drawing, pageID in
                    store.updateDrawing(drawing, for: pageID)
                },
                onPageSelected: { pageID in
                    guard let index = store.book.pages.firstIndex(
                        where: { $0.id == pageID }
                    ) else {
                        return
                    }

                    store.selectPage(index)
                }
            )
            .frame(
                width: geometry.size.width,
                height: geometry.size.height
            )
        }
        .safeAreaInset(edge: .bottom) {
            drawingToolbar
        }
        .navigationTitle(store.book.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button {
                        let newID = store.addPage()
                        scrollRequestID = newID
                    } label: {
                        Label(
                            "Add Page",
                            systemImage: "doc.badge.plus"
                        )
                    }

                    Menu("Paper") {
                        Picker("Paper", selection: $paper) {
                            ForEach(PaperStyle.allCases) { style in
                                Text(style.rawValue.capitalized)
                                    .tag(style)
                            }
                        }
                    }

                    Button {
                        if let url = store.exportNotebookPDF(paper: paper) {
                            shareItem = ShareItem(url: url)
                        }
                    } label: {
                        Label(
                            "Export PDF",
                            systemImage: "square.and.arrow.up"
                        )
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            store.selectNotebook(bookID)

            guard store.book.pages.indices.contains(
                store.book.selectedPage
            ) else {
                return
            }

            scrollRequestID = store.book.pages[
                store.book.selectedPage
            ].id
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(url: item.url)
        }
    }

    // MARK: - Drawing Toolbar

    private var drawingToolbar: some View {
        HStack(spacing: 16) {
            ForEach(colors) { option in
                Button {
                    penColor = option.color
                    isErasing = false
                } label: {
                    Circle()
                        .fill(Color(uiColor: option.color))
                        .frame(width: 25, height: 25)
                        .overlay {
                            if penColor == option.color && !isErasing {
                                Circle()
                                    .stroke(Color.primary, lineWidth: 2)
                                    .padding(-4)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.name)
            }

            Divider()
                .frame(height: 28)

            Button {
                isErasing.toggle()
            } label: {
                Image(systemName: "eraser")
                    .font(.system(size: 20))
                    .foregroundStyle(isErasing ? .blue : .primary)
            }
            .accessibilityLabel("Eraser")

            Menu {
                Button("Thin") {
                    penWidth = 2
                }

                Button("Medium") {
                    penWidth = 4
                }

                Button("Thick") {
                    penWidth = 7
                }

                Button("Very thick") {
                    penWidth = 11
                }
            } label: {
                Image(systemName: "lineweight")
                    .font(.system(size: 20))
            }
            .disabled(isErasing)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }
}

// MARK: - PDF Sharing

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(
        context: Context
    ) -> UIActivityViewController {
        UIActivityViewController(
            activityItems: [url],
            applicationActivities: nil
        )
    }

    func updateUIViewController(
        _ controller: UIActivityViewController,
        context: Context
    ) {}
}

struct ShareItem: Identifiable {
    let url: URL

    var id: String {
        url.absoluteString
    }
}
