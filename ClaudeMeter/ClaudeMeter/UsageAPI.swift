import Foundation
import Security

// MARK: - Models

/// One usage window (5-hour session or weekly) from `/api/oauth/usage`.
nonisolated struct UsageWindow: Decodable, Equatable, Sendable {
    let utilization: Double?
    let utilizationPrecise: Double?
    let resetsAt: Date?

    /// Percent used, 0–100. Prefers the one-decimal value.
    var percent: Double? { utilizationPrecise ?? utilization }

    init(utilization: Double?, utilizationPrecise: Double?, resetsAt: Date?) {
        self.utilization = utilization
        self.utilizationPrecise = utilizationPrecise
        self.resetsAt = resetsAt
    }

    private enum CodingKeys: String, CodingKey {
        case utilization
        case utilizationPrecise = "utilization_precise"
        case resetsAt = "resets_at"
    }

    // Lenient: a missing or mistyped field becomes nil instead of failing the whole decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        utilization = try? container.decodeIfPresent(Double.self, forKey: .utilization)
        utilizationPrecise = try? container.decodeIfPresent(Double.self, forKey: .utilizationPrecise)
        resetsAt = (try? container.decodeIfPresent(String.self, forKey: .resetsAt)).flatMap(ISODate.parse)
    }
}

/// The parts of the usage response that v1 uses. All other keys are ignored.
nonisolated struct UsageResponse: Decodable, Sendable {
    let fiveHour: UsageWindow?
    let sevenDay: UsageWindow?

    private enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fiveHour = try? container.decodeIfPresent(UsageWindow.self, forKey: .fiveHour)
        sevenDay = try? container.decodeIfPresent(UsageWindow.self, forKey: .sevenDay)
    }
}

/// Everything that can go wrong while getting usage data. Never carries the token.
nonisolated enum UsageError: Error, Equatable, Sendable {
    case noLogin
    case accessDenied
    case needsLogin
    case rateLimited
    /// No response at all: no connection, DNS failure, timeout.
    case offline
    /// HTTP 5xx: Anthropic's side is having problems.
    case serverError(status: Int)
    /// Any other unexpected HTTP status (403, 404, …). Most likely the undocumented
    /// endpoint changed or was removed.
    case unexpectedStatus(Int)
    case formatChanged

    /// Errors where the menu bar shows `–` instead of the last value.
    var hidesValue: Bool {
        switch self {
        case .noLogin, .accessDenied, .needsLogin, .unexpectedStatus, .formatChanged: true
        case .rateLimited, .offline, .serverError: false
        }
    }
}

// MARK: - Dates

nonisolated enum ISODate {
    /// Parses ISO 8601 with or without fractional seconds (any number of digits),
    /// e.g. `2026-12-19T20:20:00+00:00` and `2026-12-19T16:17:43.779755+00:00`.
    static func parse(_ string: String) -> Date? {
        // Drop the fractional part; sub-second precision doesn't matter here and
        // ISO8601DateFormatter is picky about the number of digits.
        let trimmed = string.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: trimmed)
    }
}

// MARK: - Keychain (read-only)

/// Reads Claude Code's OAuth tokens from the Keychain. Never writes, never refreshes.
nonisolated enum KeychainTokens {
    struct Token: Sendable {
        let accessToken: String
        let expiresAt: Date
    }

    /// Default config dir uses exactly this; custom config dirs add `-<8 hex>`.
    static let servicePrefix = "Claude Code-credentials"

    /// All non-expired tokens, latest `expiresAt` first.
    /// Runs off the main actor because the first read can block on a Keychain prompt.
    @concurrent
    static func validTokens(now: Date = .now) async throws -> [Token] {
        let services = try credentialServices()
        guard !services.isEmpty else { throw UsageError.noLogin }

        var tokens: [Token] = []
        var denied = false
        for service in services {
            switch readToken(service: service) {
            case .success(let token?): tokens.append(token)
            case .success(nil): break
            case .failure: denied = true
            }
        }

        let valid = tokens.filter { $0.expiresAt > now }.sorted { $0.expiresAt > $1.expiresAt }
        if !valid.isEmpty { return valid }
        if !tokens.isEmpty { throw UsageError.needsLogin }   // found some, all expired
        if denied { throw UsageError.accessDenied }
        throw UsageError.noLogin
    }

    /// Service names of all generic-password items that look like Claude Code credentials.
    /// Reading attributes only doesn't trigger a Keychain prompt.
    private static func credentialServices() throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            throw UsageError.accessDenied
        }
        let services = items
            .compactMap { $0[kSecAttrService as String] as? String }
            .filter { $0.hasPrefix(servicePrefix) }
        return Array(Set(services)).sorted()
    }

    private struct AccessDenied: Error {}

    /// `.success(nil)` means the item is gone or has no usable token.
    private static func readToken(service: String) -> Result<Token?, AccessDenied> {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return .success(nil) }
            return .success(parseCredentials(data))
        case errSecItemNotFound:
            return .success(nil)
        default:
            // errSecAuthFailed, errSecUserCanceled, errSecInteractionNotAllowed, …
            return .failure(AccessDenied())
        }
    }

    private struct Credentials: Decodable {
        struct OAuth: Decodable {
            let accessToken: String?
            let expiresAt: Double?   // milliseconds since epoch
        }
        let claudeAiOauth: OAuth?
    }

    static func parseCredentials(_ data: Data) -> Token? {
        guard let oauth = (try? JSONDecoder().decode(Credentials.self, from: data))?.claudeAiOauth,
              let accessToken = oauth.accessToken, !accessToken.isEmpty,
              let expiresAt = oauth.expiresAt
        else { return nil }
        return Token(accessToken: accessToken, expiresAt: Date(timeIntervalSince1970: expiresAt / 1000))
    }
}

// MARK: - Endpoint (undocumented)

nonisolated enum UsageAPI {
    // A constant, known-valid URL literal.
    static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func fetch(token: String) async throws -> UsageResponse {
        #if DEBUG
        // Debug builds only: launch with CLAUDEMETER_FAIL_API=1 to test the Source B
        // fallback. Fails before any request, so the token goes nowhere.
        if ProcessInfo.processInfo.environment["CLAUDEMETER_FAIL_API"] != nil {
            throw UsageError.offline
        }
        #endif

        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UsageError.offline
        }
        guard let http = response as? HTTPURLResponse else { throw UsageError.offline }

        switch http.statusCode {
        case 200: return try decode(data)
        default: throw error(forStatus: http.statusCode)
        }
    }

    /// Maps a non-200 HTTP status to an error. Pure, so it's testable.
    static func error(forStatus status: Int) -> UsageError {
        switch status {
        case 401: .needsLogin
        case 429: .rateLimited
        case 500...599: .serverError(status: status)
        default: .unexpectedStatus(status)
        }
    }

    /// Throws `.formatChanged` if the body isn't an object or has neither window.
    static func decode(_ data: Data) throws -> UsageResponse {
        guard let response = try? JSONDecoder().decode(UsageResponse.self, from: data),
              response.fiveHour != nil || response.sevenDay != nil
        else { throw UsageError.formatChanged }
        return response
    }
}
