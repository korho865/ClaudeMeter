import Foundation
import Testing
@testable import ClaudeMeter

/// Source B fixtures. Shape matches a real CLI payload; values are made up.
struct StatusDecodingTests {
    private let fullPayload = """
    {
      "session_id": "00000000-0000-0000-0000-000000000000",
      "model": {"id": "claude-opus-5-5", "display_name": "Opus 5.5"},
      "workspace": {"current_dir": "/Users/someone/Projects/Demo", "project_dir": "/Users/someone/Projects/Demo",
                    "added_dirs": [], "repo": {"host": "github.com", "owner": "someone", "name": "Demo"}},
      "cwd": "/Users/someone",
      "context_window": {"total_input_tokens": 1000, "context_window_size": 200000,
                         "current_usage": {"input_tokens": 10}, "used_percentage": 42, "remaining_percentage": 58},
      "rate_limits": {"five_hour": {"used_percentage": 14, "resets_at": 1797711600},
                      "seven_day": {"used_percentage": 9.5, "resets_at": 1797724800}},
      "cost": {"total_cost_usd": 0.5}
    }
    """

    @Test func decodesFullPayload() throws {
        let payload = try #require(StatusBridge.decode(Data(fullPayload.utf8)))
        #expect(payload.modelName == "Opus 5.5")
        #expect(payload.currentDir == "/Users/someone/Projects/Demo")   // workspace wins over cwd
        #expect(payload.projectName == "Demo")
        #expect(payload.contextPercent == 42)
        #expect(payload.fiveHour?.percent == 14)
        #expect(payload.fiveHour?.resetsAt == Date(timeIntervalSince1970: 1_797_711_600))
        #expect(payload.sevenDay?.percent == 9.5)
        #expect(payload.hasRateLimits)
    }

    @Test func decodesPayloadWithoutRateLimits() throws {
        let json = #"{"model": {"display_name": "Sonnet 5.5"}, "cwd": "/tmp/work", "context_window": {"used_percentage": null}}"#
        let payload = try #require(StatusBridge.decode(Data(json.utf8)))
        #expect(payload.modelName == "Sonnet 5.5")
        #expect(payload.projectName == "work")   // falls back to cwd
        #expect(payload.contextPercent == nil)
        #expect(!payload.hasRateLimits)
    }

    @Test func decodesEmptyObject() throws {
        let payload = try #require(StatusBridge.decode(Data("{}".utf8)))
        #expect(payload.modelName == nil)
        #expect(payload.projectName == nil)
        #expect(payload.contextPercent == nil)
        #expect(!payload.hasRateLimits)
    }

    @Test func rejectsNonObject() {
        #expect(StatusBridge.decode(Data("not json".utf8)) == nil)
        #expect(StatusBridge.decode(Data("[]".utf8)) == nil)
    }

    @Test func readsFileAndFreshness() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-meter-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(StatusBridge.read(from: url) == nil)   // missing file

        try Data(fullPayload.utf8).write(to: url)
        let snapshot = try #require(StatusBridge.read(from: url))
        #expect(snapshot.payload.modelName == "Opus 5.5")
        #expect(snapshot.isFresh(now: snapshot.modifiedAt.addingTimeInterval(9 * 60)))
        #expect(!snapshot.isFresh(now: snapshot.modifiedAt.addingTimeInterval(11 * 60)))
    }
}
