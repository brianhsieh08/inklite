import SwiftUI

/// A compact sheet that chooses paper size and which pages to write.
///
/// Defaults are the previous behaviour exactly: the notebook's own page
/// size and every page.
struct PDFExportView: View {
    let pageCount: Int
    let currentPageIndex: Int
    let orientation: PageOrientation
    let onExport: (PDFExportOptions) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var paperSize: PDFExportPaperSize = .notebook
    @State private var range: Range = .all
    @State private var chosenPages: Set<Int>

    private enum Range: String, CaseIterable, Identifiable {
        case all
        case current
        case choose

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all:
                return "All"
            case .current:
                return "Current"
            case .choose:
                return "Choose"
            }
        }
    }

    init(
        pageCount: Int,
        currentPageIndex: Int,
        orientation: PageOrientation,
        onExport: @escaping (PDFExportOptions) -> Void
    ) {
        self.pageCount = pageCount
        self.currentPageIndex = currentPageIndex
        self.orientation = orientation
        self.onExport = onExport

        _chosenPages = State(initialValue: [currentPageIndex])
    }

    private var selectedIndices: [Int] {
        switch range {
        case .all:
            return Array(0..<pageCount)
        case .current:
            return [currentPageIndex]
        case .choose:
            return chosenPages.sorted()
        }
    }

    private var summary: String {
        let count = selectedIndices.count
        let pages = count == 1 ? "1 page" : "\(count) pages"
        let size = "\(paperSize.title) " +
            (orientation == .portrait ? "portrait" : "landscape")

        return "Exports \(pages) · \(size). " +
            "Pages are fitted to the paper, never stretched."
    }

    private let chips = [
        GridItem(.adaptive(minimum: 44), spacing: 8)
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Paper size") {
                    Picker("Paper size", selection: $paperSize) {
                        ForEach(PDFExportPaperSize.allCases) { size in
                            Text(size.title)
                                .tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                Section {
                    Picker("Pages", selection: $range) {
                        ForEach(Range.allCases) { option in
                            Text(option.title)
                                .tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if range == .choose {
                        LazyVGrid(columns: chips, spacing: 8) {
                            ForEach(0..<pageCount, id: \.self) { index in
                                pageChip(index)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("Pages")
                } footer: {
                    Text(summary)
                }
            }
            .navigationTitle("Export PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") {
                        let options = PDFExportOptions(
                            paperSize: paperSize,
                            // "All" stays nil so the store exports whatever
                            // the notebook holds at the moment it writes.
                            pageIndices: range == .all
                                ? nil
                                : selectedIndices
                        )

                        onExport(options)
                        dismiss()
                    }
                    .disabled(selectedIndices.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func pageChip(_ index: Int) -> some View {
        let isChosen = chosenPages.contains(index)

        return Button {
            if isChosen {
                chosenPages.remove(index)
            } else {
                chosenPages.insert(index)
            }
        } label: {
            Text("\(index + 1)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(
                    isChosen ? Color.white : Color.primary
                )
                .frame(width: 44, height: 40)
                .background(
                    isChosen
                        ? Color.accentColor
                        : Color(uiColor: .tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 8)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityValue(isChosen ? "Selected" : "Not selected")
    }
}
