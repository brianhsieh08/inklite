import SwiftUI
import PhotosUI
import PencilKit
import UIKit

struct NotebookView: View {
    @EnvironmentObject private var store: NotebookStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    let bookID: UUID

    @StateObject private var canvasController =
        NotebookCanvasController()

    // Tool preferences are global and persisted, so a preferred pen and
    // highlighter follow the reader between notebooks and across launches.
    // Only tokens are stored, and every reader below falls back to a
    // default when the stored value is missing or no longer recognised.
    @AppStorage(ToolPreferenceKey.tool)
    private var storedTool = DrawingTool.pen.rawValue

    @AppStorage(ToolPreferenceKey.penColor)
    private var storedPenColor = InkChoice.preset(.black).token

    @AppStorage(ToolPreferenceKey.penThickness)
    private var storedPenThickness = PenThickness.medium.rawValue

    @AppStorage(ToolPreferenceKey.highlighterColor)
    private var storedHighlighterColor = InkChoice.preset(.yellow).token

    @AppStorage(ToolPreferenceKey.recentInkColors)
    private var storedRecentInkColors = ""

    @AppStorage(ToolPreferenceKey.highlighterThickness)
    private var storedHighlighterThickness =
        HighlighterThickness.medium.rawValue

    @AppStorage(ToolPreferenceKey.eraserMode)
    private var storedEraserMode = EraserMode.stroke.rawValue

    @AppStorage(ToolPreferenceKey.eraserSize)
    private var storedEraserSize = EraserSize.medium.rawValue

    private var tool: DrawingTool {
        get { DrawingTool(rawValue: storedTool) ?? .pen }
        nonmutating set { storedTool = newValue.rawValue }
    }

    private var penColor: InkChoice {
        get { InkChoice.stored(storedPenColor, fallback: .preset(.black)) }
        nonmutating set { storedPenColor = newValue.token }
    }

    private var highlighterColor: InkChoice {
        get { InkChoice.stored(storedHighlighterColor, fallback: .preset(.yellow)) }
        nonmutating set { storedHighlighterColor = newValue.token }
    }

    /// Custom colours kept for quick reuse, newest first.
    private var recentInkColors: [InkRGBA] {
        RecentInkColors.decode(storedRecentInkColors)
    }

    private var penThickness: PenThickness {
        get { PenThickness(rawValue: storedPenThickness) ?? .medium }
        nonmutating set { storedPenThickness = newValue.rawValue }
    }

    private var highlighterThickness: HighlighterThickness {
        get {
            HighlighterThickness(rawValue: storedHighlighterThickness)
                ?? .medium
        }
        nonmutating set { storedHighlighterThickness = newValue.rawValue }
    }

    private var eraserMode: EraserMode {
        get { EraserMode(rawValue: storedEraserMode) ?? .stroke }
        nonmutating set { storedEraserMode = newValue.rawValue }
    }

    private var eraserSize: EraserSize {
        get { EraserSize(rawValue: storedEraserSize) ?? .medium }
        nonmutating set { storedEraserSize = newValue.rawValue }
    }

    @State private var shareItem: ShareItem?
    @State private var scrollRequest: NotebookScrollRequest?
    @State private var isPageNavigationPresented = false
    @State private var isCustomColorPresented = false
    @State private var isExportOptionsPresented = false
    @State private var pendingShareItem: ShareItem?

    @State private var photoSelection: PhotosPickerItem?
    @State private var isPhotoPickerPresented = false
    @State private var isCameraPresented = false
    @State private var selectedImageID: UUID?

    /// The palette shared by the pen and the highlighter, in a fixed order.
    private let colors = InkColor.allCases

    private var notebook: NoteBook? {
        store.notebook(for: bookID)
    }

    /// The appearance the app is currently showing.
    private var pageAppearance: PageAppearance {
        PageAppearance(colorScheme: colorScheme)
    }

    private var paperBinding: Binding<PaperStyle> {
        Binding(
            get: {
                store.notebook(for: bookID)?.paper ?? .ruled
            },
            set: { paper in
                store.setPaper(paper, for: bookID)
            }
        )
    }

    private var showingError: Binding<Bool> {
        Binding(
            get: {
                store.lastError != nil
            },
            set: { isPresented in
                if !isPresented {
                    store.clearError()
                }
            }
        )
    }

    var body: some View {
        Group {
            if let notebook {
                NotebookDocumentView(
                    bookID: bookID,
                    pages: notebook.pages,
                    paper: notebook.paper,
                    pageAppearance: pageAppearance,
                    pageWidth: notebook.orientation.drawingSize.width,
                    pageHeight: notebook.orientation.drawingSize.height,
                    penColor: penColor.color,
                    highlighterColor: highlighterColor.color,
                    penWidth: penThickness.width,
                    highlighterWidth: highlighterThickness.width,
                    tool: tool,
                    eraserMode: eraserMode,
                    eraserSize: eraserSize,
                    scrollRequest: scrollRequest,
                    controller: canvasController,
                    pdfPageProvider: { background in
                        store.pdfPage(for: background)
                    },
                    imageProvider: { fileName in
                        store.pageImage(named: fileName)
                    },
                    selectedImageID: selectedImageID,
                    onImageSelected: { imageID in
                        if selectedImageID != imageID {
                            selectedImageID = imageID
                        }
                    },
                    onImagesChanged: { pageID, images in
                        store.updateImages(
                            images,
                            for: pageID,
                            in: bookID
                        )
                    },
                    onImageEditCommitted: { pageID, previousImages in
                        store.recordImageEdit(
                            pageID: pageID,
                            previousImages: previousImages,
                            in: bookID
                        )
                    },
                    onDrawingChanged: { drawing, pageID in
                        store.updateDrawing(
                            drawing,
                            for: pageID,
                            in: bookID
                        )
                    },
                    onDrawingEditCommitted: { pageID, previousData in
                        store.recordDrawingEdit(
                            pageID: pageID,
                            previousData: previousData,
                            in: bookID
                        )
                    },
                    onDrawingMoveCommitted: {
                        sourcePageID,
                        sourcePreviousData,
                        destinationPageID,
                        destinationPreviousData in

                        store.recordDrawingMove(
                            sourcePageID: sourcePageID,
                            sourcePreviousData: sourcePreviousData,
                            destinationPageID: destinationPageID,
                            destinationPreviousData: destinationPreviousData,
                            in: bookID
                        )
                    },
                    onPageSelected: { pageID in
                        store.selectPage(
                            pageID,
                            in: bookID
                        )
                    },
                    onAutoAddPage: {
                        store.addPage(to: bookID)
                    }
                )
                // Different notebooks must not share live canvases.
                .id(bookID)

            } else {
                VStack(spacing: 12) {
                    Image(systemName: "book.closed")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)

                    Text("Notebook unavailable")
                        .font(.headline)

                    Text("This notebook could not be found.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if notebook != nil {
                drawingToolbar
            }
        }
        .navigationTitle(notebook?.title ?? "Notebook")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                if notebook != nil {
                    Button {
                        undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(!store.canUndo(bookID))
                    .keyboardShortcut("z", modifiers: .command)
                    .accessibilityLabel("Undo")

                    Button {
                        redo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(!store.canRedo(bookID))
                    .keyboardShortcut(
                        "z",
                        modifiers: [.command, .shift]
                    )
                    .accessibilityLabel("Redo")
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                if let notebook {
                    Button {
                        openPageNavigation()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "rectangle.grid.2x2")
                                .font(.system(size: 15))

                            Text(
                                "\(notebook.selectedPage + 1)" +
                                "/\(notebook.pages.count)"
                            )
                            .font(.system(size: 15, weight: .medium))
                            .monospacedDigit()
                        }
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Pages")
                    .accessibilityValue(
                        "Page \(notebook.selectedPage + 1) of " +
                        "\(notebook.pages.count)"
                    )
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                if notebook != nil {
                    notebookMenu
                }
            }
        }
        .onAppear {
            store.selectNotebook(bookID)

            if scrollRequest == nil {
                scrollRequest = notebook?.selectedPageID.map {
                    NotebookScrollRequest(pageID: $0)
                }
            }
        }
        .onDisappear {
            flushAndSave()
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                flushAndSave()
            }
        }
        .onChange(of: pageAppearance) { _, _ in
            // Settle any in-flight edit before the pages are redrawn, so
            // the new appearance is derived from stored drawings.
            canvasController.flushDrawings()
        }
        .onChange(of: tool) { _, newTool in
            // Stroke selection and image editing never run together.
            if newTool == .select {
                selectedImageID = nil
            } else {
                canvasController.clearSelection()
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(url: item.url)
        }
        .sheet(isPresented: $isPageNavigationPresented) {
            pageNavigation
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isCustomColorPresented) {
            CustomInkColorView(
                initial: activeColor.components,
                toolTitle: tool == .highlighter
                    ? "Highlighter"
                    : "Pen",
                recent: recentInkColors,
                onUse: { components in
                    applyCustomColor(components)
                }
            )
        }
        .sheet(
            isPresented: $isExportOptionsPresented,
            onDismiss: presentPendingShare
        ) {
            exportOptionsView
        }
        .alert(
            "Notebook Error",
            isPresented: showingError
        ) {
            Button("OK", role: .cancel) {
                store.clearError()
            }
        } message: {
            Text(store.lastError ?? "An unexpected error occurred.")
        }
        .photosPicker(
            isPresented: $isPhotoPickerPresented,
            selection: $photoSelection,
            matching: .images
        )
        .onChange(of: photoSelection) { _, item in
            guard let item else {
                return
            }

            // Clear the binding so the same photo can be picked again.
            photoSelection = nil

            importPhoto(item)
        }
        .onChange(of: notebook?.selectedPageID) { _, _ in
            // A selection belongs to one page.
            selectedImageID = nil
        }
        .fullScreenCover(isPresented: $isCameraPresented) {
            CameraPicker { image in
                isCameraPresented = false

                if let image {
                    finishCameraCapture(image)
                }
            }
            .ignoresSafeArea()
        }
    }

    // MARK: - Page Management

    /// Inserts a blank page beside the page being read.
    ///
    /// Orientation and paper are notebook-level, so the new page inherits
    /// them without anything being copied into it.
    private func insertPage(before: Bool) {
        guard let pageID = notebook?.selectedPageID else {
            return
        }

        canvasController.flushDrawings()

        let newPageID = before
            ? store.insertPage(before: pageID, in: bookID)
            : store.insertPage(after: pageID, in: bookID)

        showPage(newPageID)
    }

    private func duplicateCurrentPage() {
        guard let pageID = notebook?.selectedPageID else {
            return
        }

        canvasController.flushDrawings()

        showPage(store.duplicatePage(pageID, in: bookID))
    }

    private func deleteCurrentPage() {
        guard let pageID = notebook?.selectedPageID else {
            return
        }

        canvasController.flushDrawings()

        store.deletePage(pageID, in: bookID)

        // The store has already chosen the page that takes its place.
        selectedImageID = nil
        showPage(store.notebook(for: bookID)?.selectedPageID)
    }

    private func showPage(_ pageID: UUID?) {
        guard let pageID else {
            return
        }

        scrollRequest = NotebookScrollRequest(pageID: pageID)
    }

    /// Changes the page shape for the whole notebook.
    ///
    /// Every page's ink and images are re-laid out into the new coordinate
    /// space, so any stroke selection (and its rectangles) no longer
    /// applies and the viewport starts again from the selected page.
    private func changeOrientation(to orientation: PageOrientation) {
        guard let notebook, notebook.orientation != orientation else {
            return
        }

        canvasController.flushDrawings()
        canvasController.clearSelection()
        selectedImageID = nil

        guard store.setOrientation(orientation, for: bookID) else {
            return
        }

        showPage(store.notebook(for: bookID)?.selectedPageID)
    }

    // MARK: - Page Navigation

    private var pageNavigation: some View {
        PageNavigationView(
            pages: notebook?.pages ?? [],
            paper: notebook?.paper ?? .ruled,
            appearance: pageAppearance,
            selectedPageID: notebook?.selectedPageID,
            pageSize: notebook?.orientation.drawingSize
                ?? PageOrientation.landscape.drawingSize,
            imageProvider: { fileName in
                store.pageImage(named: fileName)
            },
            pdfPageProvider: { background in
                store.pdfPage(for: background)
            },
            onSelect: { pageID in
                goToPage(pageID)
            },
            onMove: { draggedPageID, targetPageID in
                store.movePage(
                    draggedPageID,
                    before: targetPageID,
                    in: bookID
                )

                // The pages moved under the viewport, so bring the page the
                // reader was on back under it.
                showPage(store.notebook(for: bookID)?.selectedPageID)
            }
        )
    }

    /// Opens the page grid with the newest ink already in the model, so the
    /// thumbnails cannot show a page without the stroke just drawn.
    private func openPageNavigation() {
        canvasController.flushDrawings()
        isPageNavigationPresented = true
    }

    /// Applies a custom colour to the tool the swatch row is following, and
    /// remembers it for reuse.
    private func applyCustomColor(_ components: InkRGBA) {
        if tool == .highlighter {
            highlighterColor = .custom(components)
        } else {
            penColor = .custom(components)

            // Eraser and select have no colour of their own, so choosing
            // one hands the pen back, exactly as a preset swatch does.
            if tool == .eraser || tool == .select {
                tool = .pen
            }
        }

        storedRecentInkColors = RecentInkColors.encode(
            RecentInkColors.adding(components, to: recentInkColors)
        )
    }

    private func goToPage(_ pageID: UUID) {
        canvasController.flushDrawings()

        // Keep the saved selection in step with the jump even if the scroll
        // callback is delayed by the sheet dismissing.
        store.selectPage(pageID, in: bookID)
        canvasController.scrollToPage(pageID)

        // An image selection belongs to the page it was made on.
        selectedImageID = nil
    }

    // MARK: - Image Import

    private func importPhoto(_ item: PhotosPickerItem) {
        guard let pageID = notebook?.selectedPageID else {
            return
        }

        Task {
            guard let data = try? await item.loadTransferable(
                type: Data.self
            ) else {
                store.reportError("That photo could not be read.")
                return
            }

            insertImage(data: data, into: pageID)
        }
    }

    private func takePhoto() {
        guard ImageImporter.isCameraAvailable else {
            store.reportError(
                "This device has no camera available."
            )
            return
        }

        Task {
            guard await ImageImporter.requestCameraAccess() else {
                store.reportError(
                    "Camera access is off. Allow camera access in " +
                    "Settings to take photos."
                )
                return
            }

            isCameraPresented = true
        }
    }

    private func finishCameraCapture(_ image: UIImage) {
        guard let pageID = notebook?.selectedPageID else {
            return
        }

        guard let data = ImageImporter.jpegData(from: image) else {
            store.reportError("The photo could not be saved.")
            return
        }

        insertImage(data: data, into: pageID)
    }

    /// Stores the image beside the library and selects it on the page.
    private func insertImage(data: Data, into pageID: UUID) {
        guard let pageImage = store.importPageImage(
            data: data,
            into: pageID,
            in: bookID
        ) else {
            return
        }

        selectedImageID = pageImage.id
    }

    // MARK: - Notebook Menu

    private var notebookMenu: some View {
        Menu {
            Button {
                // Preserve current strokes before changing the document.
                canvasController.flushDrawings()

                if let newPageID = store.addPage(
                    to: bookID,
                    recordHistory: true
                ) {
                    scrollRequest = NotebookScrollRequest(
                        pageID: newPageID
                    )
                }
            } label: {
                Label("Add Page", systemImage: "doc.badge.plus")
            }

            Button {
                insertPage(before: true)
            } label: {
                Label("Insert Page Before", systemImage: "arrow.up.doc")
            }

            Button {
                insertPage(before: false)
            } label: {
                Label("Insert Page After", systemImage: "arrow.down.doc")
            }

            Button {
                duplicateCurrentPage()
            } label: {
                Label("Duplicate Page", systemImage: "doc.on.doc")
            }

            // Deleting a page is undoable, so it needs no confirmation.
            Button(role: .destructive) {
                deleteCurrentPage()
            } label: {
                Label("Delete Page", systemImage: "doc.badge.minus")
            }
            .disabled((notebook?.pages.count ?? 1) <= 1)

            Menu {
                Button {
                    isPhotoPickerPresented = true
                } label: {
                    Label(
                        "Photo Library",
                        systemImage: "photo.on.rectangle"
                    )
                }

                Button {
                    takePhoto()
                } label: {
                    Label("Take Photo", systemImage: "camera")
                }
                .disabled(!ImageImporter.isCameraAvailable)
            } label: {
                Label("Insert Image", systemImage: "photo.badge.plus")
            }

            Menu {
                Picker("Paper", selection: paperBinding) {
                    ForEach(PaperStyle.allCases) { style in
                        Text(style.title)
                            .tag(style)
                    }
                }
            } label: {
                Label("Paper", systemImage: "rectangle")
            }

            Menu {
                Section("All pages") {
                    ForEach(PageOrientation.allCases) { option in
                        Button {
                            changeOrientation(to: option)
                        } label: {
                            if notebook?.orientation == option {
                                Label(
                                    option.title,
                                    systemImage: "checkmark"
                                )
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                }
            } label: {
                Label(
                    "Orientation",
                    systemImage: "rectangle.portrait.and.arrow.right"
                )
            }

            Divider()

            Button {
                showExportOptions()
            } label: {
                Label(
                    "Export PDF",
                    systemImage: "square.and.arrow.up"
                )
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Notebook options")
    }

    // MARK: - Drawing Toolbar

    private var drawingToolbar: some View {
        // Allows the toolbar to remain usable in a narrow iPad window.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(colors) { option in
                    colorButton(option)
                }

                customColorButton()

                Divider()
                    .frame(height: 28)
                    .padding(.horizontal, 4)

                penControls

                highlighterControls

                eraserControls

                toolButton(
                    .select,
                    systemImage: "cursorarrow",
                    label: "Select"
                )

                if canvasController.hasSelection {
                    Button(role: .destructive) {
                        canvasController.deleteSelectedStrokes()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 20))
                            .foregroundStyle(Color.red)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete selected strokes")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.regularMaterial)
    }

    /// The colour the swatches follow: the active tool's own colour.
    ///
    /// Eraser and select keep the pen's colour, so the row does not jump
    /// around while those tools are in use.
    private var activeColor: InkChoice {
        tool == .highlighter ? highlighterColor : penColor
    }

    private func colorButton(
        _ option: InkColor
    ) -> some View {
        let isSelected = activeColor == .preset(option)

        // A dark page inks black as white, so the swatch shows the colour
        // the pen actually puts on the page.
        let displayedColor = pageAppearance.mapped(option.color)

        return Button {
            // Each tool keeps its own colour, so a highlight colour never
            // overwrites the pen's.
            if tool == .highlighter {
                highlighterColor = .preset(option)
            } else {
                penColor = .preset(option)

                // Eraser and select have no colour of their own, so
                // choosing one hands the pen back.
                if tool == .eraser || tool == .select {
                    tool = .pen
                }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(Color(uiColor: displayedColor))
                    .frame(width: 26, height: 26)

                if isSelected {
                    Circle()
                        .stroke(Color.primary, lineWidth: 2)
                        .frame(width: 34, height: 34)

                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(
                            Self.isLight(displayedColor)
                                ? Color.black
                                : Color.white
                        )
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.title) color")
        .accessibilityValue(
            isSelected ? "Selected" : "Not selected"
        )
    }

    /// The one extra swatch: a way into the colour picker, and afterwards a
    /// reminder of the custom colour the active tool is using.
    ///
    /// It takes no more room than a preset swatch, so the row keeps its
    /// length and nothing else in the toolbar moves.
    private func customColorButton() -> some View {
        let current = activeColor
        let isSelected = current.isCustom
        let displayedColor = pageAppearance.mapped(current.color)

        return Button {
            isCustomColorPresented = true
        } label: {
            ZStack {
                if current.isCustom {
                    Circle()
                        .fill(Color(uiColor: displayedColor))
                        .frame(width: 26, height: 26)
                } else {
                    Circle()
                        .fill(
                            AngularGradient(
                                colors: [
                                    .red, .orange, .yellow,
                                    .green, .cyan, .blue,
                                    .purple, .red
                                ],
                                center: .center
                            )
                        )
                        .frame(width: 26, height: 26)
                        .overlay {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                }

                if isSelected {
                    Circle()
                        .stroke(Color.primary, lineWidth: 2)
                        .frame(width: 34, height: 34)

                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(
                            Self.isLight(displayedColor)
                                ? Color.black
                                : Color.white
                        )
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Custom color")
        .accessibilityValue(
            isSelected ? "Selected" : "Not selected"
        )
    }

    /// Whether a swatch needs a dark mark on top of it.
    private static func isLight(_ color: UIColor) -> Bool {
        let resolved = color.resolvedColor(
            with: UITraitCollection(userInterfaceStyle: .light)
        )

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0

        guard resolved.getRed(
            &red,
            green: &green,
            blue: &blue,
            alpha: &alpha
        ) else {
            return false
        }

        return 0.299 * red + 0.587 * green + 0.114 * blue > 0.6
    }

    private func toolButton(
        _ tool: DrawingTool,
        systemImage: String,
        label: String
    ) -> some View {
        let isActive = self.tool == tool

        return Button {
            self.tool = tool
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 20))
                .foregroundStyle(
                    isActive ? Color.blue : Color.primary
                )
                .frame(width: 44, height: 44)
                .background {
                    if isActive {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.blue.opacity(0.12))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isActive ? "Selected" : "Not selected")
    }

    /// The chevron that opens a tool's options.
    ///
    /// Pen, highlighter, and eraser share it, so every dropdown looks and
    /// behaves the same way.
    private func optionsMenu<MenuContent: View>(
        label: String,
        value: String,
        @ViewBuilder content: () -> MenuContent
    ) -> some View {
        Menu {
            content()
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    private var penControls: some View {
        HStack(spacing: 0) {
            toolButton(
                .pen,
                systemImage: "pencil.tip",
                label: "Pen"
            )

            optionsMenu(
                label: "Pen options",
                value: "\(penThickness.title) pen"
            ) {
                Section("Thickness") {
                    ForEach(PenThickness.allCases) { thickness in
                        Button {
                            penThickness = thickness
                            tool = .pen
                        } label: {
                            if penThickness == thickness {
                                Label(
                                    thickness.title,
                                    systemImage: "checkmark"
                                )
                            } else {
                                Text(thickness.title)
                            }
                        }
                    }
                }
            }
        }
    }

    private var highlighterControls: some View {
        HStack(spacing: 0) {
            toolButton(
                .highlighter,
                systemImage: "highlighter",
                label: "Highlighter"
            )

            optionsMenu(
                label: "Highlighter options",
                value: "\(highlighterThickness.title) highlighter"
            ) {
                Section("Thickness") {
                    ForEach(
                        HighlighterThickness.allCases
                    ) { thickness in
                        Button {
                            highlighterThickness = thickness
                            tool = .highlighter
                        } label: {
                            if highlighterThickness == thickness {
                                Label(
                                    thickness.title,
                                    systemImage: "checkmark"
                                )
                            } else {
                                Text(thickness.title)
                            }
                        }
                    }
                }
            }
        }
    }

    private var eraserControls: some View {
        HStack(spacing: 0) {
            toolButton(
                .eraser,
                systemImage: "eraser",
                label: "Eraser"
            )

            eraserOptions
        }
    }

    private var eraserOptions: some View {
        optionsMenu(
            label: "Eraser options",
            value: "\(eraserMode.title) eraser, \(eraserSize.title)"
        ) {
            Section("Mode") {
                ForEach(EraserMode.allCases) { mode in
                    Button {
                        eraserMode = mode
                        tool = .eraser
                    } label: {
                        if eraserMode == mode {
                            Label(
                                mode.title,
                                systemImage: "checkmark"
                            )
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            }

            Section("Size") {
                ForEach(EraserSize.allCases) { size in
                    Button {
                        eraserSize = size
                        tool = .eraser
                    } label: {
                        if eraserSize == size {
                            Label(
                                size.title,
                                systemImage: "checkmark"
                            )
                        } else {
                            Text(size.title)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Undo and Redo

    private func undo() {
        // Publish and record finished strokes before popping history, so a
        // stroke drawn moments ago is never lost.
        canvasController.flushDrawings()

        // A live selection would point at stale stroke indices.
        canvasController.clearSelection()

        guard let pageID = store.undo(in: bookID) else {
            return
        }

        applyRestoredDrawing(for: pageID)
    }

    private func redo() {
        canvasController.flushDrawings()
        canvasController.clearSelection()

        guard let pageID = store.redo(in: bookID) else {
            return
        }

        applyRestoredDrawing(for: pageID)
    }

    /// Shows a restored page, navigating only when it is off screen.
    ///
    /// A drawing undo changes ink on the page the reader is looking at, so
    /// it must leave the scroll position and zoom exactly where they are.
    /// A structural undo, such as a deleted page coming back, restores a
    /// page that may be out of view, so that case still navigates to it.
    private func applyRestoredDrawing(for pageID: UUID) {
        let isVisible = canvasController.isPageVisible(pageID)

        showStoredDrawing(for: pageID)

        if !isVisible {
            scrollRequest = NotebookScrollRequest(pageID: pageID)
        }

        // History may have removed the image that was being edited.
        if let selectedImageID,
           let page = store.notebook(for: bookID)?.pages.first(
               where: { $0.id == pageID }
           ),
           !page.images.contains(where: { $0.id == selectedImageID }) {
            self.selectedImageID = nil
        }
    }

    /// Pushes a restored page straight into the live canvas.
    ///
    /// Undo and redo must not depend on the next SwiftUI update or on a
    /// PencilKit tool session that may never have reported its end.
    private func showStoredDrawing(for pageID: UUID) {
        guard let page = store.notebook(for: bookID)?.pages.first(
            where: { $0.id == pageID }
        ) else {
            return
        }

        canvasController.reloadDrawing(page.drawingData, for: pageID)
    }

    // MARK: - Saving and Export

    private func flushAndSave() {
        canvasController.flushDrawings()
        store.saveNow()
    }

    private var exportOptionsView: some View {
        Group {
            if let notebook {
                PDFExportView(
                    pageCount: notebook.pages.count,
                    currentPageIndex: notebook.selectedPage,
                    orientation: notebook.orientation,
                    onExport: { options in
                        exportPDF(options: options)
                    }
                )
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Opens the export sheet with the newest ink already in the store, so
    /// the result matches what is on screen.
    private func showExportOptions() {
        flushAndSave()
        isExportOptionsPresented = true
    }

    private func exportPDF(options: PDFExportOptions) {
        // Flush is synchronous: drawing callbacks update the store
        // before the exporter takes its notebook snapshot.
        flushAndSave()

        guard let url = store.exportNotebookPDF(
            bookID: bookID,
            options: options
        ) else {
            // The store supplies the error shown by the alert.
            return
        }

        pendingShareItem = ShareItem(url: url)
    }

    /// The share sheet is presented after the export sheet has closed, so
    /// the two presentations cannot collide.
    private func presentPendingShare() {
        guard let item = pendingShareItem else {
            return
        }

        pendingShareItem = nil
        shareItem = item
    }
}

// MARK: - PDF Sharing

struct ShareItem: Identifiable {
    let url: URL

    var id: String {
        url.absoluteString
    }
}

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
    ) {
        // No update is required for a fixed exported file.
    }
}
