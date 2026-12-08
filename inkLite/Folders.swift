import SwiftUI

// MARK: - Folder Tile

/// A folder in the Home grid, styled to sit beside the notebook tiles.
struct FolderTile: View {
    let folder: NotebookFolder
    let notebookCount: Int

    private var countDescription: String {
        notebookCount == 1 ? "1 notebook" : "\(notebookCount) notebooks"
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color.blue.opacity(0.10))
                    .frame(height: 120)

                Image(systemName: "folder.fill")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
            }

            VStack(spacing: 4) {
                Text(folder.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                Text(countDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(folder.name), \(countDescription)")
        .accessibilityHint(
            "Opens folder. Touch and hold for rename and delete options."
        )
    }
}

// MARK: - Move Menu

/// The "Move to Folder" submenu shared by the library and folder grids.
struct NotebookMoveMenu: View {
    @EnvironmentObject private var store: NotebookStore

    let notebook: NoteBook
    let onMove: (UUID?) -> Void

    var body: some View {
        Menu {
            Button {
                onMove(nil)
            } label: {
                if notebook.folderID == nil {
                    Label("My Notebooks", systemImage: "checkmark")
                } else {
                    Text("My Notebooks")
                }
            }

            Divider()

            if store.folders.isEmpty {
                Text("No folders yet")
            } else {
                ForEach(store.folders) { folder in
                    Button {
                        onMove(folder.id)
                    } label: {
                        if notebook.folderID == folder.id {
                            Label(folder.name, systemImage: "checkmark")
                        } else {
                            Text(folder.name)
                        }
                    }
                }
            }
        } label: {
            Label("Move to Folder", systemImage: "folder")
        }
    }
}

// MARK: - Folder View

/// The notebooks inside one folder, using the same tiles as the library.
struct FolderView: View {
    @EnvironmentObject private var store: NotebookStore
    @Environment(\.colorScheme) private var colorScheme

    let folderID: UUID

    @State private var showingNewNotebook = false

    @State private var showingRenameNotebook = false
    @State private var notebookToRenameID: UUID?
    @State private var renamedNotebookName = ""

    @State private var showingDeleteConfirmation = false
    @State private var notebookToDeleteID: UUID?
    @State private var notebookToDeleteTitle = ""

    private let columns = [
        GridItem(.adaptive(minimum: 145), spacing: 18)
    ]

    private var folder: NotebookFolder? {
        store.folder(for: folderID)
    }

    private var notebooks: [NoteBook] {
        store.notebooksInFolder(folderID)
    }

    var body: some View {
        ScrollView {
            if notebooks.isEmpty {
                ContentUnavailableView(
                    "Empty Folder",
                    systemImage: "folder",
                    description: Text(
                        "Create a notebook here with the plus button, or " +
                        "move one in from My Notebooks."
                    )
                )
                .padding(.top, 48)
            } else {
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(notebooks) { notebook in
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
                                Label("Rename", systemImage: "pencil")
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
                                Label("Delete", systemImage: "trash")
                            }
                            .disabled(store.notebooks.count <= 1)
                        }
                    }
                }
                .padding()
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(folder?.name ?? "Folder")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingNewNotebook = true
                } label: {
                    Image(systemName: "plus")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Create notebook in this folder")
            }
        }
        .sheet(isPresented: $showingNewNotebook) {
            NewNotebookSheet { title, orientation in
                store.createNotebook(
                    title: title,
                    orientation: orientation,
                    folderID: folderID
                )
            }
        }
        .alert(
            "Rename Notebook",
            isPresented: $showingRenameNotebook
        ) {
            TextField("Notebook name", text: $renamedNotebookName)

            Button("Cancel", role: .cancel) {
                resetRenameState()
            }

            Button("Save") {
                if let id = notebookToRenameID {
                    store.renameNotebook(id, to: renamedNotebookName)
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
    }

    private func resetRenameState() {
        notebookToRenameID = nil
        renamedNotebookName = ""
    }

    private func resetDeleteState() {
        notebookToDeleteID = nil
        notebookToDeleteTitle = ""
    }
}
