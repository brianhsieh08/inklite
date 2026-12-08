import UIKit

// MARK: - Shape Diagnostics

/// Temporary instrumentation for the shape-correction pipeline.
///
/// A shape only exists after an Apple Pencil pause, which happens on a
/// device and not in the simulator, so every stage reports itself twice: one
/// line on the debug console and the same line on a small HUD inside the
/// page being drawn on. Set `isEnabled` to false to remove the HUD and the
/// console traffic; the feature itself does not read either.
enum ShapeDiagnostics {

    /// Shows the on-page HUD and prints each stage.
    static let isEnabled = true

    /// Writes one stage to the debug console.
    static func console(_ message: String, pageID: UUID) {
        guard isEnabled else {
            return
        }

        let page = String(pageID.uuidString.prefix(4))

        print("[InkLite shape \(page)] \(message)")
    }
}

/// The on-page report of the shape pipeline.
///
/// It sits above the ink and takes no touches. Only the last few lines are
/// kept, so one iPad test shows which stage the pipeline reached and where
/// it stopped.
final class ShapeDiagnosticsView: UILabel {

    private static let lineLimit = 8

    private var lines: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)

        isHidden = !ShapeDiagnostics.isEnabled
        isUserInteractionEnabled = false
        backgroundColor = UIColor.black.withAlphaComponent(0.72)
        textColor = .white
        font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        numberOfLines = 0
        lineBreakMode = .byTruncatingTail
        textAlignment = .left
        clipsToBounds = true
        layer.cornerRadius = 4
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func report(_ line: String) {
        guard ShapeDiagnostics.isEnabled else {
            return
        }

        lines.append(line)

        if lines.count > Self.lineLimit {
            lines.removeFirst(lines.count - Self.lineLimit)
        }

        text = lines.joined(separator: "\n")
        isHidden = false
    }

    func clear() {
        lines.removeAll()
        text = nil
        isHidden = true
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.insetBy(dx: 5, dy: 4))
    }
}
