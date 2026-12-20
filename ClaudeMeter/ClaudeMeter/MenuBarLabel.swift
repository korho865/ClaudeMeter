import AppKit
import SwiftUI

/// The menu bar item: a small bar image plus an optional `62%`.
///
/// A `MenuBarExtra` label only renders simple `Image` and `Text` views, so the
/// bar is drawn into a non-template `NSImage` to keep its color.
struct MenuBarLabel: View {
    enum State: Equatable {
        case loading
        case unavailable
        case value(Double, dimmed: Bool)
    }

    let store: UsageStore

    @AppStorage(SettingsKey.barLimit) private var barLimit = BarLimit.session
    @AppStorage(SettingsKey.showPercent) private var showPercent = true
    @AppStorage(SettingsKey.yellowAt) private var yellowAt = SettingsKey.defaultYellowAt
    @AppStorage(SettingsKey.redAt) private var redAt = SettingsKey.defaultRedAt

    var body: some View {
        let state = store.menuBarState(for: barLimit)
        HStack(spacing: 4) {
            Image(nsImage: Self.barImage(for: state, yellowAt: yellowAt, redAt: redAt))
            if showPercent, let text = Self.text(for: state) {
                Text(text).monospacedDigit()
            }
        }
    }

    private static func text(for state: State) -> String? {
        switch state {
        case .loading: nil
        case .unavailable: "–"
        case .value(let percent, _): "\(Int(min(max(percent, 0), 100).rounded()))%"
        }
    }

    static func barImage(for state: State, yellowAt: Int, redAt: Int) -> NSImage {
        let percent: Double?
        let dimmed: Bool
        switch state {
        case .loading, .unavailable:
            percent = nil
            dimmed = false
        case .value(let value, let isDimmed):
            percent = min(max(value, 0), 100)
            dimmed = isDimmed
        }
        let fillColor = percent.map { Level(percent: $0, yellowAt: yellowAt, redAt: redAt).nsColor }

        let image = NSImage(size: NSSize(width: 32, height: 7), flipped: false) { rect in
            let alpha: CGFloat = dimmed ? 0.4 : 1

            // Outline. labelColor resolves against the menu bar's appearance at draw time.
            let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            outline.lineWidth = 1
            NSColor.labelColor.withAlphaComponent(0.55 * alpha).setStroke()
            outline.stroke()

            // Fill, at least as wide as it is tall so small values stay visible.
            if let percent, let fillColor, percent > 0 {
                var fill = rect.insetBy(dx: 1.5, dy: 1.5)
                fill.size.width = max(fill.height, fill.width * percent / 100)
                fillColor.withAlphaComponent(alpha).setFill()
                NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
