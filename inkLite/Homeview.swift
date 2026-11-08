//
//  Homeview.swift
//  MyApp
//
//  Created by Brian hsieh on 2026/11/7.
//

import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: NotebookStore

    @State private var showingNewNotebook = false
    @State private var newNotebookName = ""
    @State private var newNotebookOrientation: PageOrientation = .landscape

    private let columns = [
        GridItem(.adaptive(minimum: 145), spacing: 18)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(store.notebooks) { notebook in
                        NavigationLink {
                            NotebookView(bookID: notebook.id)
                        } label: {
                            NotebookTile(notebook: notebook)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                newNotebookName = notebook.title
                                // Rename handling can be added here.
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }

                            Button(role: .destructive) {
                                store.deleteNotebook(notebook.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .disabled(store.notebooks.count <= 1)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("My Notebooks")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingNewNotebook = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingNewNotebook) {
                NavigationStack {
                    Form {
                        Section("Notebook name") {
                            TextField("Notebook name", text: $newNotebookName)
                        }

                        Section("Page orientation") {
                            Picker(
                                "Orientation",
                                selection: $newNotebookOrientation
                            ) {
                                Text("Portrait")
                                    .tag(PageOrientation.portrait)

                                Text("Landscape")
                                    .tag(PageOrientation.landscape)
                            }
                            .pickerStyle(.inline)
                        }
                    }
                    .navigationTitle("New Notebook")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") {
                                showingNewNotebook = false
                                newNotebookName = ""
                            }
                        }

                        ToolbarItem(placement: .confirmationAction) {
                            Button("Create") {
                                store.createNotebook(
                                    orientation: newNotebookOrientation
                                )

                                let createdID = store.book.id

                                store.renameNotebook(
                                    createdID,
                                    to: newNotebookName.isEmpty
                                        ? "New notebook"
                                        : newNotebookName
                                )

                                newNotebookName = ""
                                newNotebookOrientation = .landscape
                                showingNewNotebook = false
                            }
                        }
                    }
                }
                .presentationDetents([.medium])
                }
        }
    }
}

struct NotebookTile: View {
    let notebook: NoteBook

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color.blue.opacity(0.10))
                    .frame(height: 110)

                Image(systemName: "book.closed.fill")
                    .font(.system(size: 43))
                    .foregroundStyle(.blue)
            }

            VStack(spacing: 4) {
                Text(notebook.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(notebook.pages.count) pages")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }
}
