import SwiftUI

/// Asks for a new notebook's name and page orientation.
///
/// The same sheet creates notebooks in the root library and inside a
/// folder, so both places offer the same choices.
struct NewNotebookSheet: View {
    let onCreate: (String, PageOrientation) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var orientation: PageOrientation = .landscape

    var body: some View {
        NavigationStack {
            Form {
                Section("Notebook name") {
                    TextField("New notebook", text: $name)
                        .textInputAutocapitalization(.sentences)
                        .submitLabel(.done)
                }

                Section("Page orientation") {
                    Picker(
                        "Orientation",
                        selection: $orientation
                    ) {
                        ForEach(PageOrientation.allCases) { option in
                            Text(option.title)
                                .tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    // The section header already names the setting; the
                    // inline picker would otherwise draw the label as an
                    // extra, unselectable row.
                    .labelsHidden()
                }

                Section {
                    Text(
                        "Use Apple Pencil to write. " +
                        "Use one finger to scroll and two fingers to zoom."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("New Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCreate(name, orientation)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
