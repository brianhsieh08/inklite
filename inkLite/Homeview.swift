import SwiftUI
import UniformTypeIdentifiers

/// A destination in the Home navigation stack.
enum HomeRoute: Hashable {
    case notebook(UUID)
    case folder(UUID)
}

struct HomeView: View {
    @EnvironmentObject private var store: NotebookStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var navigationPath = NavigationPath()
    @State private var showingPDFImporter = false

    @AppStorage(AppearancePreference.storageKey)
    private var appearanceRawValue =
        AppearancePreference.system.rawValue

    @State private var showingNewNotebook = false

    @State private var showingRenameNotebook = false
    @State private var notebookToRenameID: UUID?
    @State private var renamedNotebookName = ""

    @State private var showingDeleteConfirmation = false
    @State private var notebookToDeleteID: UUID?
    @State private var notebookToDeleteTitle = ""

    @State private var showingNewFolder = false
    @State private var newFolderName = ""

    @State private var showingRenameFolder = false
    @State private var folderToRenameID: UUID?
    @State private var renamedFolderName = ""

    @State private var showingDeleteFolderConfirmation = false
    @State private var folderToDeleteID: UUID?
    @State private var folderToDeleteName = ""
    @State private var folderToDeleteCount = 0

    private let columns = [
        GridItem(.adaptive(minimum: 145), spacing: 18)
    ]

    private var appearanceBinding: Binding<AppearancePreference> {
        Binding(
            get: {
                AppearancePreference(rawValue: appearanceRawValue)
                    ?? .system
            },
            set: { appearance in
                appearanceRawValue = appearance.rawValue
            }
        )
    }

    private var folderDeleteMessage: String {
        let name = "“\(folderToDeleteName)”"

        guard folderToDeleteCount > 0 else {
            return "\(name) is empty and will be removed."
        }

        let noun = folderToDeleteCount == 1 ? "notebook" : "notebooks"

        return "\(name) will be removed. Its \(folderToDeleteCount) " +
            "\(noun) will be moved back to My Notebooks, not deleted."
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !store.folders.isEmpty {
                        sectionHeader("Folders")

                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(store.folders) { folder in
                                NavigationLink(
                                    value: HomeRoute.folder(folder.id)
                                ) {
                                    FolderTile(
                                        folder: folder,
                                        notebookCount: store
                                            .notebookCount(
                                                inFolder: folder.id
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        folderToRenameID = folder.id
                                        renamedFolderName = folder.name
                                        showingRenameFolder = true
                                    } label: {
                                        Label(
                                            "Rename",
                                            systemImage: "pencil"
                                        )
                                    }

                                    Button(role: .destructive) {
                                        folderToDeleteID = folder.id
                                        folderToDeleteName = folder.name
                                        folderToDeleteCount = store
                                            .notebookCount(
                                                inFolder: folder.id
                                            )
                                        showingDeleteFolderConfirmation =
                                            true
                                    } label: {
                                        Label(
                                            "Delete",
                                            systemImage: "trash"
                                        )
                                    }
                                }
                            }
                        }
                        .padding(.horizontal)
                    }

                    if !store.folders.isEmpty,
                       !store.rootNotebooks.isEmpty {
                        sectionHeader("Notebooks")
                    }

                    LazyVGrid(columns: columns, spacing: 22) {
                        ForEach(store.rootNotebooks) { notebook in
                            NavigationLink(
                                value: HomeRoute.notebook(notebook.id)
                            ) {
                                NotebookTile(
                                    notebook: notebook,
                                    thumbnail: store.cover(
                                        for: notebook,
                                        appearance: PageAppearance(
                                            colorScheme: colorScheme
                                        )
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    notebookToRenameID = notebook.id
                                    renamedNotebookName = notebook.title
                                    showingRenameNotebook = true
                                } label: {
                                    Label(
                                        "Rename",
                                        systemImage: "pencil"
                                    )
                                }

                                NotebookMoveMenu(
                                    notebook: notebook
                                ) { destination in
                                    store.moveNotebook(
                                        notebook.id,
                                        to: destination
                                    )
                                }

                                Button(role: .destructive) {
                                    notebookToDeleteID = notebook.id
                                    notebookToDeleteTitle = notebook.title
                                    showingDeleteConfirmation = true
                                } label: {
                                    Label(
                                        "Delete",
                                        systemImage: "trash"
                                    )
                                }
                                .disabled(store.notebooks.count <= 1)
                            }
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("My Notebooks")
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .notebook(let notebookID):
                    NotebookView(bookID: notebookID)

                case .folder(let folderID):
                    FolderView(folderID: folderID)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker(
                            "Appearance",
                            selection: appearanceBinding
                        ) {
                            ForEach(AppearancePreference.allCases) { option in
                                Text(option.title)
                                    .tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: "circle.lefthalf.filled")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Appearance")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newFolderName = ""
                        showingNewFolder = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Create folder")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingPDFImporter = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Import PDF as notebook")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingNewNotebook = true
                    } label: {
                        Image(systemName: "plus")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Create notebook")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let error = store.lastError {
                    storageErrorBanner(error)
                }
            }
        }
        .sheet(isPresented: $showingNewNotebook) {
            NewNotebookSheet { title, orientation in
                store.createNotebook(
                    title: title,
                    orientation: orientation
                )
            }
        }
        .fileImporter(
            isPresented: $showingPDFImporter,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            importPDF(result)
        }
        .alert(
            "Rename Notebook",
            isPresented: $showingRenameNotebook
        ) {
            TextField(
                "Notebook name",
                text: $renamedNotebookName
            )

            Button("Cancel", role: .cancel) {
                resetRenameState()
            }

            Button("Save") {
                if let id = notebookToRenameID {
                    store.renameNotebook(
                        id,
                        to: renamedNotebookName
                    )
                }

                resetRenameState()
            }
            .disabled(
                renamedNotebookName
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty
            )
        } message: {
            Text("Enter a new name for this notebook.")
        }
        .alert(
            "Delete Notebook?",
            isPresented: $showingDeleteConfirmation
        ) {
            Button("Cancel", role: .cancel) {
                resetDeleteState()
            }

            Button("Delete", role: .destructive) {
                if let id = notebookToDeleteID {
                    store.deleteNotebook(id)
                }

                resetDeleteState()
            }
        } message: {
            Text(
                "Delete “\(notebookToDeleteTitle)” and all its pages? " +
                "This cannot be undone in the app."
            )
        }
        .alert("New Folder", isPresented: $showingNewFolder) {
            TextField("Folder name", text: $newFolderName)

            Button("Cancel", role: .cancel) {
                newFolderName = ""
            }

            Button("Create") {
                store.createFolder(named: newFolderName)
                newFolderName = ""
            }
            .disabled(
                newFolderName
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty
            )
        } message: {
            Text("Give the folder a name. You can move notebooks into it " +
                "from their menu.")
        }
        .alert(
            "Rename Folder",
            isPresented: $showingRenameFolder
        ) {
            TextField("Folder name", text: $renamedFolderName)

            Button("Cancel", role: .cancel) {
                resetFolderRenameState()
            }

            Button("Save") {
                if let id = folderToRenameID {
                    store.renameFolder(id, to: renamedFolderName)
                }

                resetFolderRenameState()
            }
            .disabled(
                renamedFolderName
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty
            )
        } message: {
            Text("Notebooks inside keep their place in this folder.")
        }
        .alert(
            "Delete Folder?",
            isPresented: $showingDeleteFolderConfirmation
        ) {
            Button("Cancel", role: .cancel) {
                resetFolderDeleteState()
            }

            Button("Delete", role: .destructive) {
                if let id = folderToDeleteID {
                    store.deleteFolder(id)
                }

                resetFolderDeleteState()
            }
        } message: {
            Text(folderDeleteMessage)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .padding(.horizontal)
    }

    // MARK: - PDF Import

    private func importPDF(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first,
                  let notebookID = store.importPDF(from: url) else {
                // The store supplies the error shown in the banner.
                return
            }

            navigationPath.append(HomeRoute.notebook(notebookID))

        case .failure(let error):
            store.reportError(
                "The PDF could not be opened: " +
                error.localizedDescription
            )
        }
    }

    // MARK: - Storage Error

    private func storageErrorBanner(
        _ message: String
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Notebook Error")
                    .font(.headline)

                Text(message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Button {
                store.clearError()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss error")
        }
        .padding()
        .background(.regularMaterial)
    }

    // MARK: - Form State

    private func resetRenameState() {
        notebookToRenameID = nil
        renamedNotebookName = ""
    }

    private func resetDeleteState() {
        notebookToDeleteID = nil
        notebookToDeleteTitle = ""
    }

    private func resetFolderRenameState() {
        folderToRenameID = nil
        renamedFolderName = ""
    }

    private func resetFolderDeleteState() {
        folderToDeleteID = nil
        folderToDeleteName = ""
        folderToDeleteCount = 0
    }
}

// MARK: - Notebook Tile

struct NotebookTile: View {
    let notebook: NoteBook

    /// The page preview for this notebook, or nil when one cannot be built.
    let thumbnail: PageThumbnailRequest?

    private var pageCountDescription: String {
        notebook.pages.count == 1
            ? "1 page"
            : "\(notebook.pages.count) pages"
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color.blue.opacity(0.10))
                    .frame(height: 120)

                if let thumbnail {
                    PageThumbnailView(
                        request: thumbnail,
                        aspectRatio: thumbnail.pageSize.width
                            / max(thumbnail.pageSize.height, 1),
                        fallbackSymbol: "book.closed.fill"
                    )
                    .frame(height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .shadow(
                        color: Color.black.opacity(0.14),
                        radius: 3,
                        x: 0,
                        y: 1
                    )
                } else {
                    Image(systemName: "book.closed.fill")
                        .font(.system(size: 43))
                        .foregroundStyle(.blue)
                        .accessibilityHidden(true)
                }
            }

            VStack(spacing: 4) {
                Text(notebook.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                Text(pageCountDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(
                    "\(notebook.orientation.title) · " +
                    notebook.paper.title
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(notebook.title), \(pageCountDescription), " +
            "\(notebook.orientation.title), \(notebook.paper.title)"
        )
        .accessibilityHint(
            "Opens notebook. Touch and hold for rename and delete options."
        )
    }
}
