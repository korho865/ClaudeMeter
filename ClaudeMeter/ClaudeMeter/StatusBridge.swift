import Foundation

// MARK: - Payload (Source B)

/// The parts of Claude Code's status line JSON that the app uses.
/// Every field is optional and decoded leniently; all other keys are ignored.
nonisolated struct StatusPayload: Decodable, Equatable, Sendable {
    /// Used to find this session's todo steps file.
    let sessionID: String?
    let modelName: String?
    let currentDir: String?
    /// Measured against the auto-compact window. `null` early in a session.
    let contextPercent: Double?
    let fiveHour: UsageWindow?
    let sevenDay: UsageWindow?

    /// Last part of the working directory, e.g. `ClaudeMeter`.
    var projectName: String? {
        guard let currentDir, !currentDir.isEmpty else { return nil }
        return URL(fileURLWithPath: currentDir).lastPathComponent
    }

    var hasRateLimits: Bool { fiveHour != nil || sevenDay != nil }

    private enum Keys: String, CodingKey {
        case model, workspace, cwd
        case sessionID = "session_id"
        case contextWindow = "context_window"
        case rateLimits = "rate_limits"
        case displayName = "display_name"
        case currentDir = "current_dir"
        case usedPercentage = "used_percentage"
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case resetsAt = "resets_at"
    }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: Keys.self)

        sessionID = try? root.decodeIfPresent(String.self, forKey: .sessionID)

        let model = try? root.nestedContainer(keyedBy: Keys.self, forKey: .model)
        modelName = try? model?.decodeIfPresent(String.self, forKey: .displayName)

        let workspace = try? root.nestedContainer(keyedBy: Keys.self, forKey: .workspace)
        let workspaceDir = try? workspace?.decodeIfPresent(String.self, forKey: .currentDir)
        let cwd = try? root.decodeIfPresent(String.self, forKey: .cwd)
        currentDir = workspaceDir ?? cwd

        let context = try? root.nestedContainer(keyedBy: Keys.self, forKey: .contextWindow)
        contextPercent = try? context?.decodeIfPresent(Double.self, forKey: .usedPercentage)

        let limits = try? root.nestedContainer(keyedBy: Keys.self, forKey: .rateLimits)
        fiveHour = Self.window(in: limits, key: .fiveHour)
        sevenDay = Self.window(in: limits, key: .sevenDay)
    }

    /// A rate limit window as a `UsageWindow`. `resets_at` is Unix epoch seconds.
    private static func window(in limits: KeyedDecodingContainer<Keys>?, key: Keys) -> UsageWindow? {
        guard let container = try? limits?.nestedContainer(keyedBy: Keys.self, forKey: key),
              let percent = try? container.decodeIfPresent(Double.self, forKey: .usedPercentage)
        else { return nil }
        let resetsAt = (try? container.decodeIfPresent(Double.self, forKey: .resetsAt))
            .map { Date(timeIntervalSince1970: $0) }
        return UsageWindow(utilization: percent, utilizationPrecise: nil, resetsAt: resetsAt)
    }
}

// MARK: - File

/// Reads the file written by `scripts/claude-meter-statusline.sh`.
nonisolated enum StatusBridge {
    /// A decoded payload plus when Claude Code last wrote it.
    struct Snapshot: Equatable, Sendable {
        let payload: StatusPayload
        let modifiedAt: Date

        /// Older than 10 minutes means no active Claude Code session.
        func isFresh(now: Date = .now) -> Bool {
            now.timeIntervalSince(modifiedAt) <= StatusBridge.freshness
        }
    }

    static let freshness: TimeInterval = 10 * 60

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/claude-meter-status.json")
    }

    /// `nil` if the file is missing, unreadable or not a JSON object.
    static func read(from url: URL = fileURL) -> Snapshot? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modifiedAt = attributes[.modificationDate] as? Date,
              let data = try? Data(contentsOf: url),
              let payload = decode(data)
        else { return nil }
        return Snapshot(payload: payload, modifiedAt: modifiedAt)
    }

    static func decode(_ data: Data) -> StatusPayload? {
        try? JSONDecoder().decode(StatusPayload.self, from: data)
    }
}
