import Foundation
import Observation

/// `@AppStorage` keys and defaults, shared by the views and the store.
nonisolated enum SettingsKey {
    static let barLimit = "barLimit"
    static let showPercent = "showPercent"
    static let refreshMinutes = "refreshMinutes"
    static let yellowAt = "yellowAt"
    static let redAt = "redAt"

    static let refreshChoices = [2, 5, 10]
    static let defaultRefreshMinutes = 5
    static let defaultYellowAt = 60
    static let defaultRedAt = 85
}

/// What the menu bar shows: one of the usage limits, or the CLI session's context window.
nonisolated enum BarLimit: String, CaseIterable, Identifiable, Sendable {
    case session
    case weekly
    case context

    var id: Self { self }

    var title: String {
        switch self {
        case .session: "Session"
        case .weekly: "Weekly"
        case .context: "Context"
        }
    }
}

/// App state: the last good usage values, the current error, and the polling loop.
@Observable
@MainActor
final class UsageStore {
    private(set) var fiveHour: UsageWindow?
    private(set) var sevenDay: UsageWindow?
    private(set) var lastSuccess: Date?
    private(set) var error: UsageError?
    /// Set while rate limited; doubles on each 429, up to 30 min.
    private(set) var backoffMinutes: Int?
    /// Latest Claude Code status line data (Source B), fresh or not.
    private(set) var status: StatusBridge.Snapshot?
    /// Whether `status` is fresh (written in the last 10 min). Stored, not computed,
    /// so the menu bar redraws when a session goes stale.
    private(set) var isSessionActive = false

    @ObservationIgnored private var isFetching = false
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private var cachedToken: KeychainTokens.Token?
    /// A token the API answered 401 for. Skipped until Claude Code writes a new one.
    @ObservationIgnored private var rejectedToken: String?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?

    /// How often the local status file is re-read. No network involved.
    private static let statusInterval: Duration = .seconds(15)

    init() {
        startPolling()
        startWatchingStatus()
    }

    // MARK: Derived state

    var refreshMinutes: Int {
        let value = UserDefaults.standard.integer(forKey: SettingsKey.refreshMinutes)
        return SettingsKey.refreshChoices.contains(value) ? value : SettingsKey.defaultRefreshMinutes
    }

    var currentIntervalMinutes: Int { backoffMinutes ?? refreshMinutes }

    /// No successful update for more than 2× the refresh interval.
    var isStale: Bool {
        guard let lastSuccess else { return false }
        return Date.now.timeIntervalSince(lastSuccess) > Double(refreshMinutes * 60 * 2)
    }

    /// The status line payload, only while Claude Code wrote it in the last 10 min.
    var activeSession: StatusPayload? {
        guard isSessionActive, let status else { return nil }
        return status.payload
    }

    /// True when Source A has failed and the limits come from the status line instead.
    var isUsingFallback: Bool {
        error != nil && activeSession?.hasRateLimits == true
    }

    /// Last good values are shown dimmed while there's an error or they're old,
    /// unless fresh fallback values are shown instead.
    var isDimmed: Bool { (error != nil || isStale) && !isUsingFallback }

    /// The usage window for a limit; `nil` for `.context`, which isn't a usage limit.
    func window(for limit: BarLimit) -> UsageWindow? {
        if isUsingFallback, let session = activeSession {
            switch limit {
            case .session: return session.fiveHour
            case .weekly: return session.sevenDay
            case .context: return nil
            }
        }
        switch limit {
        case .session: return fiveHour
        case .weekly: return sevenDay
        case .context: return nil
        }
    }

    func menuBarState(for limit: BarLimit) -> MenuBarLabel.State {
        // Context comes only from the status line, so API errors don't affect it.
        if limit == .context {
            guard let percent = activeSession?.contextPercent else { return .unavailable }
            return .value(percent, dimmed: false)
        }
        if isUsingFallback {
            guard let percent = window(for: limit)?.percent else { return .unavailable }
            return .value(percent, dimmed: false)
        }
        if let error, error.hidesValue { return .unavailable }
        if let percent = window(for: limit)?.percent {
            return .value(percent, dimmed: isDimmed)
        }
        return error == nil ? .loading : .unavailable
    }

    var errorMessage: String? {
        switch error {
        case nil: nil
        case .noLogin: "Claude Code login not found. Sign in to Claude Code first."
        case .accessDenied: "Keychain access denied. Allow ClaudeMeter in Keychain Access."
        case .needsLogin: "Open Claude Code to refresh login."
        case .rateLimited: "Rate limited, retrying in \(currentIntervalMinutes) min"
        case .offline: "Can't reach Anthropic. Retrying."
        case .formatChanged: "Usage format changed. Update the app."
        }
    }

    // MARK: Polling

    /// Seconds until the next scheduled fetch, based on the last attempt.
    private var secondsUntilNextFetch: Double {
        guard let lastAttempt else { return 0 }
        let next = lastAttempt.addingTimeInterval(Double(currentIntervalMinutes * 60))
        return max(0, next.timeIntervalSinceNow)
    }

    /// (Re)starts the polling loop. Call again after the refresh interval changes;
    /// the next fetch is scheduled from the last attempt, so this never fetches early.
    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = self?.secondsUntilNextFetch else { return }
                if delay > 0 {
                    // Re-check after waking: a manual refresh may have moved the schedule.
                    try? await Task.sleep(for: .seconds(delay))
                    continue
                }
                await self?.fetch()
            }
        }
    }

    /// For panel open and the Refresh button: the endpoint is rate-limited and
    /// shared with Claude Code, so only fetch if the last try was over 60 s ago.
    /// The status file is local, so it's always re-read.
    func refreshIfStale() {
        readStatus()
        if let lastAttempt, Date.now.timeIntervalSince(lastAttempt) <= 60 { return }
        Task { await fetch() }
    }

    // MARK: Fetching

    /// Re-reads the status file every 15 s so the context % in the menu bar follows
    /// the CLI closely. Only touches a local file; never calls the API.
    private func startWatchingStatus() {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.readStatus()
                try? await Task.sleep(for: Self.statusInterval)
            }
        }
    }

    /// Reads Source B. Cheap: one small local file.
    func readStatus() {
        let snapshot = StatusBridge.read()
        if snapshot != status { status = snapshot }
        let active = snapshot?.isFresh() ?? false
        if active != isSessionActive { isSessionActive = active }
    }

    func fetch() async {
        guard !isFetching else { return }
        isFetching = true
        defer { isFetching = false }
        lastAttempt = .now
        readStatus()

        do {
            let token = try await currentToken()
            do {
                let usage = try await UsageAPI.fetch(token: token.accessToken)
                fiveHour = usage.fiveHour
                sevenDay = usage.sevenDay
                lastSuccess = .now
                error = nil
                backoffMinutes = nil
            } catch UsageError.needsLogin {
                // The server rejected this token; don't use it again.
                rejectedToken = token.accessToken
                cachedToken = nil
                throw UsageError.needsLogin
            }
        } catch let usageError as UsageError {
            if usageError == .rateLimited {
                backoffMinutes = min(30, currentIntervalMinutes * 2)
            }
            error = usageError
        } catch {
            self.error = .offline
        }
    }

    /// Uses the cached token while it's valid, so the Keychain is read only when needed.
    private func currentToken() async throws -> KeychainTokens.Token {
        if let cachedToken, cachedToken.expiresAt > .now, cachedToken.accessToken != rejectedToken {
            return cachedToken
        }
        cachedToken = nil
        let tokens = try await KeychainTokens.validTokens()
        guard let token = tokens.first(where: { $0.accessToken != rejectedToken }) else {
            throw UsageError.needsLogin
        }
        cachedToken = token
        return token
    }
}
