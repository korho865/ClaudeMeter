import AppKit
import ServiceManagement
import SwiftUI

/// The panel shown when the menu bar item is clicked.
struct MenuContentView: View {
    let store: UsageStore

    @AppStorage(SettingsKey.yellowAt) private var yellowAt = SettingsKey.defaultYellowAt
    @AppStorage(SettingsKey.redAt) private var redAt = SettingsKey.defaultRedAt

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Usage").font(.headline)

            Group {
                UsageRow(title: "Session (5h)", window: store.window(for: .session), yellowAt: yellowAt, redAt: redAt) { resetsAt in
                    Text("resets in \(Text(resetsAt, style: .relative))")
                }
                UsageRow(title: "Weekly", window: store.window(for: .weekly), yellowAt: yellowAt, redAt: redAt) { resetsAt in
                    Text("resets \(resetsAt, format: .dateTime.weekday(.abbreviated).hour().minute())")
                }
            }
            .opacity(store.isDimmed ? 0.5 : 1)

            if store.isUsingFallback {
                Text("from Claude Code status line")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            CurrentSessionSection(status: store.status, yellowAt: yellowAt, redAt: redAt)

            Divider()

            SettingsSection(store: store)

            InfoSection()

            if let message = store.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if store.lastSuccess == nil {
                Text("Loading…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Footer(store: store)
        }
        .padding()
        .frame(width: 300)
        .onAppear { store.refreshIfAllowed() }
    }
}

// MARK: - Footer

private struct Footer: View {
    let store: UsageStore

    var body: some View {
        // Redraws every 5 s so the Refresh button re-enables once the cooldown ends.
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let canRefresh = store.canRefreshNow(at: context.date)
            HStack {
                if let lastSuccess = store.lastSuccess {
                    Text("Updated \(lastSuccess, format: .dateTime.hour().minute())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if store.isFetching {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Refreshing")
                } else {
                    Button("Refresh") { store.refreshIfAllowed() }
                        .disabled(!canRefresh)
                        .help(canRefresh
                              ? "Fetch usage from Anthropic now"
                              : "Just updated. To protect the shared rate limit, refresh is available again shortly.")
                }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
    }
}

// MARK: - Usage row

private struct UsageRow<ResetText: View>: View {
    let title: String
    let window: UsageWindow?
    let yellowAt: Int
    let redAt: Int
    @ViewBuilder let resetText: (Date) -> ResetText

    var body: some View {
        let percent = (window?.percent ?? 0).clampedPercent
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(window?.percent.percentText ?? "–").monospacedDigit()
            }
            ProgressView(value: percent, total: 100)
                .tint(Level(percent: percent, yellowAt: yellowAt, redAt: redAt).color)
            if let resetsAt = window?.resetsAt {
                resetText(resetsAt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Current session (Source B)

private struct CurrentSessionSection: View {
    let status: StatusBridge.Snapshot?
    let yellowAt: Int
    let redAt: Int

    var body: some View {
        // Re-evaluates freshness and "updated … ago" while the panel stays open.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 4) {
                Text("Current session").font(.headline)

                if let status, status.isFresh(now: context.date) {
                    let payload = status.payload
                    let percent = (payload.contextPercent ?? 0).clampedPercent
                    HStack {
                        Text("Context")
                        Spacer()
                        Text(payload.contextPercent.percentText)
                            .monospacedDigit()
                    }
                    ProgressView(value: percent, total: 100)
                        .tint(Level(percent: percent, yellowAt: yellowAt, redAt: redAt).color)
                    Text([payload.modelName, payload.projectName].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("updated \(status.modifiedAt, format: .relative(presentation: .named))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No active Claude Code session")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Disclosure header

/// A DisclosureGroup label that fills the whole row, so clicking anywhere on
/// the title line opens or closes the section, not just the arrow.
private struct DisclosureHeader: View {
    let title: String
    @Binding var isExpanded: Bool

    var body: some View {
        Text(title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
            }
            .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Info

private struct InfoSection: View {
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Text("Current session works only with the Claude Code CLI (claude in Terminal). The Claude desktop app and Xcode's Claude integration don't run the status line, so their sessions don't appear there. The usage limits above include all of them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
        } label: {
            DisclosureHeader(title: "Info", isExpanded: $isExpanded)
        }
    }
}

// MARK: - Settings

private struct SettingsSection: View {
    let store: UsageStore

    @AppStorage(SettingsKey.barLimit) private var barLimit = SettingsKey.defaultBarLimit
    @AppStorage(SettingsKey.showPercent) private var showPercent = SettingsKey.defaultShowPercent
    @AppStorage(SettingsKey.refreshMinutes) private var refreshMinutes = SettingsKey.defaultRefreshMinutes
    @AppStorage(SettingsKey.yellowAt) private var yellowAt = SettingsKey.defaultYellowAt
    @AppStorage(SettingsKey.redAt) private var redAt = SettingsKey.defaultRedAt

    @State private var isExpanded = false
    /// Mirrors `SMAppService.mainApp.status`; never stored by the app itself.
    @State private var launchAtLogin = false
    @State private var loginItemNote: String?

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                // Title on its own line so three segments fit the 300 pt panel.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Menu bar shows")
                    Picker("Menu bar shows", selection: $barLimit) {
                        ForEach(BarLimit.allCases) { limit in
                            Text(limit.title).tag(limit)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if barLimit == .context {
                        Text("Context of the active Claude Code CLI session. Shows – when there's none.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Toggle("Show percentage", isOn: $showPercent)

                Picker("Refresh every", selection: $refreshMinutes) {
                    ForEach(SettingsKey.refreshChoices, id: \.self) { minutes in
                        Text("\(minutes) min").tag(minutes)
                    }
                }

                // Ranges keep yellowAt < redAt. The max/min guards stop a range
                // from ever being inverted, even with odd stored values.
                Stepper("Yellow at \(yellowAt)%", value: $yellowAt, in: 5...max(5, redAt - 5), step: 5)
                Stepper("Red at \(redAt)%", value: $redAt, in: min(100, yellowAt + 5)...100, step: 5)

                Toggle("Launch at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                if let loginItemNote {
                    Text(loginItemNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 6)
        } label: {
            DisclosureHeader(title: "Settings", isExpanded: $isExpanded)
        }
        .onAppear(perform: readLoginItemStatus)
        .onChange(of: refreshMinutes) {
            // Reschedule the poll loop for the new interval.
            store.startPolling()
        }
    }

    private func readLoginItemStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        loginItemNote = status == .requiresApproval
            ? "Approve ClaudeMeter in System Settings › General › Login Items."
            : nil
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            readLoginItemStatus()
        } catch {
            readLoginItemStatus()
            loginItemNote = "Couldn't change launch at login: \(error.localizedDescription)"
        }
    }
}
