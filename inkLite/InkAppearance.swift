import SwiftUI
import UIKit
import PencilKit

/// The user's appearance choice.
///
/// It is independent of the iPadOS setting: System follows it, Light and
/// Dark override it.
enum AppearancePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    /// Shared by the app root and the settings menu.
    static let storageKey = "InkLite.appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system:
            return "System"
        case .light:
            return "Light"
        case .dark:
            return "Dark"
        }
    }

    /// nil lets iPadOS decide.
    var colorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}

/// How a page's paper and ink are drawn.
///
/// Dark mode is a viewing appearance only: the stored drawing always keeps
/// its original ink colours, and this type derives the on-screen copy.
enum PageAppearance: String {
    case light
    case dark

    init(colorScheme: ColorScheme) {
        self = colorScheme == .dark ? .dark : .light
    }

    /// The colour an ink is drawn with.
    ///
    /// Black becomes white and white becomes black on dark paper; every
    /// other ink keeps its colour. Alpha is carried across, so a
    /// highlighter stays translucent.
    func mapped(_ color: UIColor) -> UIColor {
        guard self == .dark else {
            return color
        }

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
            return color
        }

        if red <= 0.02, green <= 0.02, blue <= 0.02 {
            return UIColor(
                red: 1,
                green: 1,
                blue: 1,
                alpha: alpha
            )
        }

        if red >= 0.98, green >= 0.98, blue >= 0.98 {
            return UIColor(
                red: 0,
                green: 0,
                blue: 0,
                alpha: alpha
            )
        }

        return color
    }

    /// The drawing as it should appear.
    ///
    /// Only ink colours change: paths, transforms and masks are shared with
    /// the stored strokes, so no geometry is copied and the stored drawing
    /// is never rewritten. The mapping is its own inverse, which is what
    /// lets finished edits be converted back to their logical colours.
    func mapped(_ drawing: PKDrawing) -> PKDrawing {
        guard self == .dark, !drawing.strokes.isEmpty else {
            return drawing
        }

        var didChange = false

        let strokes = drawing.strokes.map { stroke -> PKStroke in
            let original = stroke.ink.color
            let color = mapped(original)

            guard !color.isEqual(original) else {
                return stroke
            }

            didChange = true

            return PKStroke(
                ink: PKInk(stroke.ink.inkType, color: color),
                path: stroke.path,
                transform: stroke.transform,
                mask: stroke.mask
            )
        }

        return didChange ? PKDrawing(strokes: strokes) : drawing
    }

    /// Paper and rule colours for this appearance.
    var paperColor: UIColor {
        self == .dark ? .black : .white
    }

    var ruleColor: UIColor {
        self == .dark
            ? UIColor(white: 0.32, alpha: 1)
            : UIColor(red: 0.82, green: 0.86, blue: 0.91, alpha: 1)
    }
}
