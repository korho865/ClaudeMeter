import Foundation
import Observation

/// `@AppStorage` keys and defaults, shared by the views and the store.
nonisolated enum SettingsKey {
    static let barLimit = "barLimit"
    static let showPercent = "showPercent"
    static let refreshMinutes = "refreshMinutes"
    static let yellowAt = "yellowAt"
    static let redAt = "redAt"

    static let defaultBarLimit = BarLimit.session
    static let defaultShowPercent = true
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

/// What the menu bar item draws.
nonisolated enum MenuBarState: Equatable, Sendable {
    case loading
    case unavailable
    case value(Double, dimmed: Bool)
}

// MARK: - Policy (pure, tested)

/// The store's decisions, kept free of the Keychain, network, clock and
/// UserDefaults so they can be unit tested.
nonisolated enum UsagePolicy {
    /// Panel open / Refresh don't fetch more often than this.
    static let manualCooldown: TimeInterval = 60
    static let maxBackoffMinutes = 30

    /// Wait after another HTTP 429: double the current interval, up to 30 min.
    static func nextBackoff(afterInterval minutes: Int) -> Int {
        min(maxBackoffMinutes, minutes * 2)
    }

    /// Whether a manual fetch may run now. The endpoint is rate-limited and shared
    /// with Claude Code's own `/usage`, so this respects both the 60 s cooldown and,
    /// while rate limited, the full backoff wait.
    static func canFetchManually(lastAttempt: Date?, backoffMinutes: Int?, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        let elapsed = now.timeIntervalSince(lastAttempt)
        if let backoffMinutes, elapsed < Double(backoffMinutes * 60) { return false }
        return elapsed > manualCooldown
    }

    /// No successful update for more than 2× the refresh interval.
    static func isStale(lastSuccess: Date?, refreshMinutes: Int, now: Date) -> Bool {
        guard let lastSuccess else { return false }
        return now.timeIntervalSince(lastSuccess) > Double(refreshMinutes * 60 * 2)
    }

    /// - Parameters:
    ///   - percent: the selected limit's value (already from the fallback if that's in use).
    ///   - contextPercent: the active CLI session's context %, if any.
    static func menuBarState(
        for limit: BarLimit,
        percent: Double?,
        contextPercent: Double?,
        error: UsageError?,
        isUsingFallback: Bool,
        isDimmed: Bool
    ) -> MenuBarState {
        // Context comes only from the status line, so API errors don't affect it.
        if limit == .context {
            return contextPercent.map { .value($0, dimmed: false) } ?? .unavailable
        }
        if isUsingFallback {
            return percent.map { .value($0, dimmed: false) } ?? .unavailable
        }
        if let error, error.hidesValue { return .unavailable }
        if let percent { return .value(percent, dimmed: isDimmed) }
        return error == nil ? .loading : .unavailable
    }
}

// MARK: - Store

/// App state: the last good usage values, the current error, and the polling loops.
@Observable
@MainActor
final class UsageStore {
    private(set) var fiveHour: UsageWindow?
    private(set) var sevenDay: UsageWindow?
    private(set) var lastSuccess: Date?
    private(set) var lastAttempt: Date?
    private(set) var isFetching = false
    private(set) var error: UsageError?
    /// Set while rate limited; doubles on each 429, up to 30 min.
    private(set) var backoffMinutes: Int?
    /// Latest Claude Code status line data (Source B), fresh or not.
    private(set) var status: StatusBridge.Snapshot?
    /// Time-based flags are stored, not computed, because `@Observable` can't watch
    /// the clock. The 15 s timer updates them so the menu bar redraws on change.
    private(set) var isSessionActive = false
    private(set) var isStale = false

    @ObservationIgnored private var cachedToken: KeychainTokens.Token?
    /// A token the API answered 401 for. Skipped until Claude Code writes a new one.
    @ObservationIgnored private var rejectedToken: String?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?

    /// How often the local status file is re-read. No network involved.
    private static let statusInterval: Duration = .seconds(15)

    /// Unit tests run inside the app. Never read the Keychain or call the API then.
    nonisolated static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init(startsAutomatically: Bool = !UsageStore.isRunningTests) {
        guard startsAutomatically else { return }
        startPolling()
        startWatchingStatus()
    }

    // MARK: Derived state

    var refreshMinutes: Int {
        let value = UserDefaults.standard.integer(forKey: SettingsKey.refreshMinutes)
        return SettingsKey.refreshChoices.contains(value) ? value : SettingsKey.defaultRefreshMinutes
    }

    var currentIntervalMinutes: Int { backoffMinutes ?? refreshMinutes }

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
        let (session, weekly) = isUsingFallback
            ? (activeSession?.fiveHour, activeSession?.sevenDay)
            : (fiveHour, sevenDay)
        switch limit {
        case .session: return session
        case .weekly: return weekly
        case .context: return nil
        }
    }

    func menuBarState(for limit: BarLimit) -> MenuBarState {
        UsagePolicy.menuBarState(
            for: limit,
            percent: window(for: limit)?.percent,
            contextPercent: activeSession?.contextPercent,
            error: error,
            isUsingFallback: isUsingFallback,
            isDimmed: isDimmed
        )
    }

    /// Time-based; views that show it should redraw periodically.
    func canRefreshNow(at now: Date = .now) -> Bool {
        UsagePolicy.canFetchManually(lastAttempt: lastAttempt, backoffMinutes: backoffMinutes, now: now)
    }

    var errorMessage: String? {
        switch error {
        case nil: nil
        case .noLogin: "Claude Code login not found. Sign in to Claude Code first."
        case .accessDenied: "Keychain access denied. Allow ClaudeMeter in Keychain Access."
        case .needsLogin: "Open Claude Code to refresh login."
        case .rateLimited: "Rate limited, retrying in \(currentIntervalMinutes) min"
        case .offline: "Can't reach Anthropic. Retrying."
        case .serverError(let status): "Anthropic is having problems (HTTP \(status)). Retrying."
        case .unexpectedStatus(let status): "Anthropic answered HTTP \(status). The usage endpoint may have changed."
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

    /// Re-reads the status file every 15 s so the context % in the menu bar follows
    /// the CLI closely, and updates the time-based flags. Never calls the API.
    private func startWatchingStatus() {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.readStatus()
                self?.updateStaleness()
                try? await Task.sleep(for: Self.statusInterval)
            }
        }
    }

    /// For panel open and the Refresh button. The status file is local, so it's
    /// always re-read; the API only if `canRefreshNow()` allows it.
    func refreshIfAllowed() {
        readStatus()
        updateStaleness()
        guard canRefreshNow() else { return }
        Task { await fetch() }
    }

    private func updateStaleness() {
        let stale = UsagePolicy.isStale(lastSuccess: lastSuccess, refreshMinutes: refreshMinutes, now: .now)
        if stale != isStale { isStale = stale }
    }

    // MARK: Fetching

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
        defer {
            isFetching = false
            updateStaleness()
        }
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
                backoffMinutes = UsagePolicy.nextBackoff(afterInterval: currentIntervalMinutes)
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
