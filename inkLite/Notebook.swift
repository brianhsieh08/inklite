
import Foundation
import SwiftUI

enum PageOrientation: String, Codable, CaseIterable, Identifiable {
    case portrait
    case landscape

    var id: String { rawValue }

    var aspectRatio: CGFloat {
        switch self {
        case .portrait: return 3.0 / 4.0
        case .landscape: return 4.0 / 3.0
        }
    }
}

struct NotePage: Identifiable, Codable, Hashable {
    var id = UUID()
    var drawingData = Data()
}

struct NoteBook: Identifiable, Codable, Hashable {
    var id = UUID()
    var title = "My notebook"
    var pages = [NotePage()]
    var selectedPage = 0
    var orientation: PageOrientation = .landscape

    enum CodingKeys: String, CodingKey {
        case id, title, pages, selectedPage, orientation
    }

    init(
        id: UUID = UUID(),
        title: String = "My notebook",
        pages: [NotePage] = [NotePage()],
        selectedPage: Int = 0,
        orientation: PageOrientation = .landscape
    ) {
        self.id = id
        self.title = title
        self.pages = pages.isEmpty ? [NotePage()] : pages
        self.selectedPage = min(
            max(0, selectedPage),
            self.pages.count - 1
        )
        self.orientation = orientation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(
            keyedBy: CodingKeys.self
        )

        id = try container.decodeIfPresent(
            UUID.self, forKey: .id
        ) ?? UUID()

        title = try container.decodeIfPresent(
            String.self, forKey: .title
        ) ?? "My notebook"

        pages = try container.decodeIfPresent(
            [NotePage].self, forKey: .pages
        ) ?? [NotePage()]

        if pages.isEmpty {
            pages = [NotePage()]
        }

        let savedPage = try container.decodeIfPresent(
            Int.self, forKey: .selectedPage
        ) ?? 0

        selectedPage = min(
            max(0, savedPage),
            pages.count - 1
        )

        orientation = try container.decodeIfPresent(
            PageOrientation.self,
            forKey: .orientation
        ) ?? .landscape
    }
}
