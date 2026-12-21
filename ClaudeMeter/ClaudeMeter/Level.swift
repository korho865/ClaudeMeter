import AppKit
import SwiftUI

/// Color by usage level: green below `yellowAt`, yellow below `redAt`, red at or above it.
nonisolated enum Level: Equatable, Sendable {
    case green
    case yellow
    case red

    init(percent: Double, yellowAt: Int, redAt: Int) {
        let clamped = percent.clampedPercent
        if clamped >= Double(redAt) {
            self = .red
        } else if clamped >= Double(yellowAt) {
            self = .yellow
        } else {
            self = .green
        }
    }

    var color: Color {
        switch self {
        case .green: .green
        case .yellow: .yellow
        case .red: .red
        }
    }

    /// For the menu bar image, which is drawn with AppKit.
    var nsColor: NSColor {
        switch self {
        case .green: .systemGreen
        case .yellow: .systemYellow
        case .red: .systemRed
        }
    }
}

// MARK: - Percent helpers

extension Double {
    /// The value clamped to 0–100.
    nonisolated var clampedPercent: Double { Swift.min(Swift.max(self, 0), 100) }

    /// The clamped value as whole-number text, e.g. `62%`.
    nonisolated var percentText: String { "\(Int(clampedPercent.rounded()))%" }
}

extension Optional<Double> {
    /// Like `Double.percentText`, or `–` when there's no value.
    nonisolated var percentText: String { map(\.percentText) ?? "–" }
}
