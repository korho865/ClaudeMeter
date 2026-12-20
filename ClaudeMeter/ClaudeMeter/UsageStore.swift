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

/// Which limit the menu bar shows.
nonisolated enum BarLimit: String, CaseIterable, Identifiable, Sendable {
    case session
    case weekly

    var id: Self { self }

    var title: String {
        switch self {
        case .session: "Session"
        case .weekly: "Weekly"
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

    @ObservationIgnored private var isFetching = false
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private var cachedToken: KeychainTokens.Token?
    /// A token the API answered 401 for. Skipped until Claude Code writes a new one.
    @ObservationIgnored private var rejectedToken: String?
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    init() {
        startPolling()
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

    /// Last good values are shown dimmed while there's an error or they're old.
    var isDimmed: Bool { error != nil || isStale }

    func window(for limit: BarLimit) -> UsageWindow? {
        switch limit {
        case .session: fiveHour
        case .weekly: sevenDay
        }
    }

    func menuBarState(for limit: BarLimit) -> MenuBarLabel.State {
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
    func refreshIfStale() {
        if let lastAttempt, Date.now.timeIntervalSince(lastAttempt) <= 60 { return }
        Task { await fetch() }
    }

    // MARK: Fetching

    func fetch() async {
        guard !isFetching else { return }
        isFetching = true
        defer { isFetching = false }
        lastAttempt = .now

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
