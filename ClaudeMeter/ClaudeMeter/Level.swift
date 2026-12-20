import AppKit
import SwiftUI

/// Color by usage level: green below `yellowAt`, yellow below `redAt`, red at or above it.
nonisolated enum Level: Equatable, Sendable {
    case green
    case yellow
    case red

    init(percent: Double, yellowAt: Int, redAt: Int) {
        let clamped = min(max(percent, 0), 100)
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
