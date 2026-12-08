import SwiftUI
import UIKit

/// Stable keys for the drawing toolbar's global preferences.
///
/// These are ordinary user defaults keys, read through `@AppStorage` by the
/// notebook editor. They are not per notebook: a preferred pen and
/// highlighter should follow the reader between notebooks and across
/// launches.
enum ToolPreferenceKey {
    static let tool = "InkLite.drawing.tool"
    static let penColor = "InkLite.drawing.penColor"
    static let penThickness = "InkLite.drawing.penThickness"
    static let highlighterColor = "InkLite.drawing.highlighterColor"
    static let highlighterThickness = "InkLite.drawing.highlighterThickness"
    static let eraserMode = "InkLite.drawing.eraserMode"
    static let eraserSize = "InkLite.drawing.eraserSize"
    static let recentInkColors = "InkLite.drawing.recentInkColors"
}

/// The ink palette shared by the pen and the highlighter.
///
/// Only the short token (`"black"`, `"yellow"`, …) is ever stored. A colour
/// object is never serialised, so storage stays readable and cannot break
/// when a system colour changes; an unknown token falls back to the
/// caller's default instead of losing the rest of the preferences.
enum InkColor: String, CaseIterable, Identifiable {
    case black
    case red
    case blue
    case green
    case orange
    case yellow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .black:
            return "Black"
        case .red:
            return "Red"
        case .blue:
            return "Blue"
        case .green:
            return "Green"
        case .orange:
            return "Orange"
        case .yellow:
            return "Yellow"
        }
    }

    var color: UIColor {
        switch self {
        case .black:
            return .black
        case .red:
            return .red
        case .blue:
            return .blue
        case .green:
            return .green
        case .orange:
            return .orange
        case .yellow:
            return .systemYellow
        }
    }

}

// MARK: - Custom Colours

/// A colour as four numbers, which is the only form custom ink is ever
/// stored in.
///
/// Components are rounded when written, so the same colour always produces
/// the same token and repeats in the recent list collapse to one entry.
struct InkRGBA: Hashable, Codable, Identifiable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    var id: String { token }

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
        self.alpha = min(max(alpha, 0), 1)
    }

    /// Reads a concrete colour, resolved against light, so a dynamic system
    /// colour becomes the value the palette shows.
    init(_ color: UIColor) {
        let resolved = color.resolvedColor(
            with: UITraitCollection(userInterfaceStyle: .light)
        )

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1

        guard resolved.getRed(
            &red,
            green: &green,
            blue: &blue,
            alpha: &alpha
        ) else {
            self.init(red: 0, green: 0, blue: 0)
            return
        }

        self.init(
            red: Double(red),
            green: Double(green),
            blue: Double(blue),
            alpha: Double(alpha)
        )
    }

    var uiColor: UIColor {
        UIColor(
            red: red,
            green: green,
            blue: blue,
            alpha: alpha
        )
    }

    /// The stored form: `custom:r,g,b,a` with four decimals.
    var token: String {
        String(
            format: "custom:%.4f,%.4f,%.4f,%.4f",
            red,
            green,
            blue,
            alpha
        )
    }

    static func parse(token: String) -> InkRGBA? {
        let prefix = "custom:"

        guard token.hasPrefix(prefix) else {
            return nil
        }

        let parts = token.dropFirst(prefix.count).split(separator: ",")

        guard parts.count == 4,
              let red = Double(parts[0]),
              let green = Double(parts[1]),
              let blue = Double(parts[2]),
              let alpha = Double(parts[3]) else {
            return nil
        }

        return InkRGBA(
            red: red,
            green: green,
            blue: blue,
            alpha: alpha
        )
    }
}

/// What a tool is inking with: one of the fixed presets, or a custom colour.
///
/// Stored as one short token, so a custom colour never depends on a `UIColor`
/// archive and a preset keeps its readable name.
enum InkChoice: Hashable {
    case preset(InkColor)
    case custom(InkRGBA)

    var color: UIColor {
        switch self {
        case .preset(let preset):
            return preset.color
        case .custom(let components):
            return components.uiColor
        }
    }

    var isCustom: Bool {
        if case .custom = self {
            return true
        }

        return false
    }

    /// The colour as numbers, for seeding the picker.
    var components: InkRGBA {
        switch self {
        case .preset(let preset):
            return InkRGBA(preset.color)
        case .custom(let components):
            return components
        }
    }

    var token: String {
        switch self {
        case .preset(let preset):
            return "preset:\(preset.rawValue)"
        case .custom(let components):
            return components.token
        }
    }

    /// Resolves a stored token.
    ///
    /// Older builds stored a bare preset name such as `"black"`; that form
    /// is still read. Anything unreadable falls back instead of failing, so
    /// one bad value cannot cost the reader the rest of the palette.
    static func stored(
        _ token: String,
        fallback: InkChoice
    ) -> InkChoice {
        let trimmed = token.trimmingCharacters(in: .whitespaces)

        guard !trimmed.isEmpty else {
            return fallback
        }

        if trimmed.hasPrefix("custom:") {
            return InkRGBA.parse(token: trimmed)
                .map { .custom($0) } ?? fallback
        }

        let name = trimmed.hasPrefix("preset:")
            ? String(trimmed.dropFirst("preset:".count))
            : trimmed

        guard let preset = InkColor(rawValue: name) else {
            return fallback
        }

        return .preset(preset)
    }
}

// MARK: - Recent Custom Colours

/// The short list of custom colours kept for quick reuse.
///
/// One small string, newest first, shared by the pen and the highlighter so
/// a colour only has to be mixed once.
enum RecentInkColors {
    static let limit = 6

    static func decode(_ stored: String) -> [InkRGBA] {
        stored
            .split(separator: "|")
            .compactMap { InkRGBA.parse(token: String($0)) }
    }

    static func encode(_ colors: [InkRGBA]) -> String {
        colors.prefix(limit).map(\.token).joined(separator: "|")
    }

    /// Puts a colour at the front, without duplicates, capped to the limit.
    static func adding(
        _ color: InkRGBA,
        to existing: [InkRGBA]
    ) -> [InkRGBA] {
        var result = existing.filter { $0.token != color.token }

        result.insert(color, at: 0)

        return Array(result.prefix(limit))
    }
}
