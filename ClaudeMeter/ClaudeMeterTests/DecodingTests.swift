import Foundation
import Testing
@testable import ClaudeMeter

/// Source A fixtures. All values are made up; no real tokens.
struct UsageDecodingTests {
    private static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }

    private let fullPayload = """
    {
      "five_hour": {"utilization": 43.0, "utilization_precise": 42.5, "resets_at": "2026-12-19T20:20:00+00:00",
                    "limit_dollars": null, "used_dollars": null, "remaining_dollars": null, "locked_reason": null},
      "seven_day": {"utilization": 17.0, "resets_at": "2026-12-22T13:00:00.779755+00:00"},
      "limits": [{"kind": "session", "group": "session", "percent": 43}],
      "some_new_key": {"nested": true},
      "other_null_key": null
    }
    """

    @Test func decodesFullPayload() throws {
        let response = try UsageAPI.decode(Data(fullPayload.utf8))
        #expect(response.fiveHour?.percent == 42.5)   // prefers utilization_precise
        #expect(response.fiveHour?.resetsAt == Self.utc(2026, 12, 19, 20, 20))
        #expect(response.sevenDay?.percent == 17.0)   // falls back to utilization
        #expect(response.sevenDay?.resetsAt == Self.utc(2026, 12, 22, 13, 0))
    }

    @Test func decodesPayloadMissingSevenDay() throws {
        let json = #"{"five_hour": {"utilization": 5, "resets_at": "2026-12-19T20:20:00+00:00"}, "seven_day": null}"#
        let response = try UsageAPI.decode(Data(json.utf8))
        #expect(response.fiveHour?.percent == 5)
        #expect(response.sevenDay == nil)
    }

    @Test func mistypedFieldBecomesNil() throws {
        let json = #"{"five_hour": {"utilization": "lots", "utilization_precise": 7.5, "resets_at": 12345}}"#
        let response = try UsageAPI.decode(Data(json.utf8))
        #expect(response.fiveHour?.percent == 7.5)
        #expect(response.fiveHour?.resetsAt == nil)
    }

    @Test(arguments: [
        "2026-12-19T16:17:43+00:00",
        "2026-12-19T16:17:43.779+00:00",
        "2026-12-19T16:17:43.779755+00:00",
        "2026-12-19T16:17:43Z",
    ])
    func parsesDatesWithAndWithoutFractionalSeconds(_ string: String) {
        #expect(ISODate.parse(string) == Self.utc(2026, 12, 19, 16, 17, 43))
    }

    @Test(arguments: ["[]", "{}", "not json", #"{"five_hour": 3}"#])
    func unrecognizedShapeThrowsFormatChanged(_ body: String) {
        #expect(throws: UsageError.formatChanged) {
            try UsageAPI.decode(Data(body.utf8))
        }
    }

    @Test func parsesCredentialsMilliseconds() throws {
        let json = #"{"claudeAiOauth": {"accessToken": "fake-token", "refreshToken": "x", "expiresAt": 1797711600000, "scopes": []}}"#
        let token = try #require(KeychainTokens.parseCredentials(Data(json.utf8)))
        #expect(token.accessToken == "fake-token")
        #expect(token.expiresAt == Date(timeIntervalSince1970: 1_797_711_600))
    }
}
