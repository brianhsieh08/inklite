import SwiftUI
import UIKit

/// A small colour sheet for the ink palette.
///
/// It is not a settings screen: it mixes one colour for the tool that is
/// currently selected, and offers the colours the reader mixed before.
struct CustomInkColorView: View {
    let toolTitle: String
    let recent: [InkRGBA]
    let onUse: (InkRGBA) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var draft: InkRGBA

    init(
        initial: InkRGBA,
        toolTitle: String,
        recent: [InkRGBA],
        onUse: @escaping (InkRGBA) -> Void
    ) {
        self.toolTitle = toolTitle
        self.recent = recent
        self.onUse = onUse
        _draft = State(initialValue: initial)
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: {
                Color(uiColor: draft.uiColor)
            },
            set: { newValue in
                draft = InkRGBA(UIColor(newValue))
            }
        )
    }

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 10),
        count: 6
    )

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ColorPicker(
                        "Color",
                        selection: colorBinding,
                        supportsOpacity: false
                    )
                    .accessibilityLabel("Custom ink color")
                } header: {
                    Text(toolTitle)
                } footer: {
                    Text(
                        "This color is used by the " +
                        toolTitle.lowercased() +
                        " you have selected."
                    )
                }

                if !recent.isEmpty {
                    Section("Recent") {
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(recent) { components in
                                Button {
                                    onUse(components)
                                    dismiss()
                                } label: {
                                    Circle()
                                        .fill(
                                            Color(
                                                uiColor: components.uiColor
                                            )
                                        )
                                        .frame(width: 34, height: 34)
                                        .overlay {
                                            Circle()
                                                .strokeBorder(
                                                    components.token
                                                        == draft.token
                                                        ? Color.primary
                                                        : Color.primary
                                                            .opacity(0.15),
                                                    lineWidth: components
                                                        .token == draft.token
                                                        ? 2
                                                        : 1
                                                )
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(
                                    "Recent color \(recent.firstIndex(of: components).map { $0 + 1 } ?? 1)"
                                )
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Custom Color")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onUse(draft)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
