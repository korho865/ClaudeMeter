import Foundation
import Testing
@testable import ClaudeMeter

/// The store's decisions: menu bar state, fallback, backoff, manual-fetch gating,
/// staleness and HTTP status mapping.
struct UsagePolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Menu bar state

    private func state(
        _ limit: BarLimit = .session,
        percent: Double? = nil,
        context: Double? = nil,
        error: UsageError? = nil,
        fallback: Bool = false,
        dimmed: Bool = false
    ) -> MenuBarState {
        UsagePolicy.menuBarState(for: limit, percent: percent, contextPercent: context,
                                 error: error, isUsingFallback: fallback, isDimmed: dimmed)
    }

    @Test func loadingBeforeFirstResult() {
        #expect(state() == .loading)
    }

    @Test func showsValueAndDimming() {
        #expect(state(percent: 42) == .value(42, dimmed: false))
        #expect(state(percent: 42, error: .offline, dimmed: true) == .value(42, dimmed: true))
    }

    @Test(arguments: [UsageError.noLogin, .accessDenied, .needsLogin, .formatChanged, .unexpectedStatus(404)])
    func errorsThatHideTheValue(_ error: UsageError) {
        #expect(state(percent: 42, error: error) == .unavailable)
    }

    @Test(arguments: [UsageError.rateLimited, .offline, .serverError(status: 503)])
    func errorsThatKeepTheLastValue(_ error: UsageError) {
        #expect(state(percent: 42, error: error, dimmed: true) == .value(42, dimmed: true))
        // No value yet: nothing to keep.
        #expect(state(error: error) == .unavailable)
    }

    @Test func fallbackValuesAreNotDimmedEvenWithErrors() {
        #expect(state(percent: 14, error: .needsLogin, fallback: true, dimmed: true) == .value(14, dimmed: false))
        #expect(state(.weekly, percent: nil, error: .offline, fallback: true) == .unavailable)
    }

    @Test func contextIgnoresAPIErrors() {
        #expect(state(.context, percent: 42, context: 70, error: .needsLogin, dimmed: true) == .value(70, dimmed: false))
        #expect(state(.context, percent: 42, context: nil) == .unavailable)
    }

    // MARK: Backoff

    @Test func backoffDoublesUpToThirtyMinutes() {
        #expect(UsagePolicy.nextBackoff(afterInterval: 5) == 10)
        #expect(UsagePolicy.nextBackoff(afterInterval: 10) == 20)
        #expect(UsagePolicy.nextBackoff(afterInterval: 20) == 30)
        #expect(UsagePolicy.nextBackoff(afterInterval: 30) == 30)
    }

    // MARK: Manual fetch (panel open / Refresh)

    @Test func manualFetchCooldown() {
        #expect(UsagePolicy.canFetchManually(lastAttempt: nil, backoffMinutes: nil, now: now))
        #expect(!UsagePolicy.canFetchManually(lastAttempt: now.addingTimeInterval(-30), backoffMinutes: nil, now: now))
        #expect(!UsagePolicy.canFetchManually(lastAttempt: now.addingTimeInterval(-60), backoffMinutes: nil, now: now))
        #expect(UsagePolicy.canFetchManually(lastAttempt: now.addingTimeInterval(-61), backoffMinutes: nil, now: now))
    }

    @Test func manualFetchWaitsOutTheRateLimitBackoff() {
        // 5 minutes after a 429 with a 10 min backoff: still blocked, even though > 60 s.
        #expect(!UsagePolicy.canFetchManually(lastAttempt: now.addingTimeInterval(-5 * 60), backoffMinutes: 10, now: now))
        #expect(UsagePolicy.canFetchManually(lastAttempt: now.addingTimeInterval(-10 * 60), backoffMinutes: 10, now: now))
    }

    // MARK: Staleness

    @Test func staleAfterTwiceTheRefreshInterval() {
        #expect(!UsagePolicy.isStale(lastSuccess: nil, refreshMinutes: 5, now: now))
        #expect(!UsagePolicy.isStale(lastSuccess: now.addingTimeInterval(-10 * 60), refreshMinutes: 5, now: now))
        #expect(UsagePolicy.isStale(lastSuccess: now.addingTimeInterval(-10 * 60 - 1), refreshMinutes: 5, now: now))
    }

    // MARK: HTTP status

    @Test(arguments: [
        (401, UsageError.needsLogin),
        (429, .rateLimited),
        (500, .serverError(status: 500)),
        (503, .serverError(status: 503)),
        (403, .unexpectedStatus(403)),
        (404, .unexpectedStatus(404)),
        (302, .unexpectedStatus(302)),
    ])
    func statusCodeMapping(_ status: Int, _ expected: UsageError) {
        #expect(UsageAPI.error(forStatus: status) == expected)
    }

    // MARK: Percent text

    @Test func percentHelpers() {
        #expect(42.4.percentText == "42%")
        #expect(150.0.percentText == "100%")
        #expect((-3.0).percentText == "0%")
        #expect(Double?.none.percentText == "–")
        #expect(Double?.some(7.6).percentText == "8%")
    }
}
