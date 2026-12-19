import AppKit
import SwiftUI

/// The panel shown when the menu bar item is clicked.
/// Phase 1: usage and footer only. Current session and settings come later.
struct MenuContentView: View {
    let store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Usage").font(.headline)

            UsageRow(title: "Session (5h)", window: store.fiveHour) { resetsAt in
                Text("resets in \(Text(resetsAt, style: .relative))")
            }
            UsageRow(title: "Weekly", window: store.sevenDay) { resetsAt in
                Text("resets \(resetsAt, format: .dateTime.weekday(.abbreviated).hour().minute())")
            }

            if let message = store.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if store.lastSuccess == nil {
                Text("Loading…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                if let lastSuccess = store.lastSuccess {
                    Text("Updated \(lastSuccess, format: .dateTime.hour().minute())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") { store.refreshIfStale() }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding()
        .frame(width: 300)
        .onAppear { store.refreshIfStale() }
    }
}

private struct UsageRow<ResetText: View>: View {
    let title: String
    let window: UsageWindow?
    @ViewBuilder let resetText: (Date) -> ResetText

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(percentText).monospacedDigit()
            }
            ProgressView(value: min(max(window?.percent ?? 0, 0), 100), total: 100)
                .tint(.green)
            if let resetsAt = window?.resetsAt {
                resetText(resetsAt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var percentText: String {
        guard let percent = window?.percent else { return "–" }
        return "\(Int(percent.rounded()))%"
    }
}
