import Foundation
import Testing
@testable import ClaudeMeter

/// Hook payload fixtures. Inputs follow the TodoWrite / TaskCreate / TaskUpdate tool
/// schemas; the exact `tool_response` shape is undocumented, so several are covered.
struct TaskBridgeTests {
    private func lines(_ events: [String]) -> Data {
        Data(events.joined(separator: "\n").utf8)
    }

    private func event(_ tool: String, input: String, response: String = "null") -> String {
        #"{"session_id":"s1","hook_event_name":"PostToolUse","tool_name":"\#(tool)","tool_input":\#(input),"tool_response":\#(response)}"#
    }

    @Test func todoWriteReplacesWholeList() throws {
        let data = lines([
            event("TodoWrite", input: #"{"todos":[{"content":"A","status":"pending","activeForm":"Doing A"}]}"#),
            event("TodoWrite", input: #"{"todos":[{"content":"A","status":"completed","activeForm":"Doing A"},{"content":"B","status":"in_progress","activeForm":"Doing B"},{"content":"C","status":"pending"}]}"#),
        ])
        let progress = try #require(TaskBridge.progress(fromJSONLines: data))
        #expect(progress == TaskProgress(completed: 1, total: 3, current: "Doing B"))
    }

    @Test func taskCreateAndUpdateWithoutResponseIDs() throws {
        // No usable response: IDs fall back to creation order "1", "2", "3".
        let data = lines([
            event("TaskCreate", input: #"{"subject":"Step one","description":"x"}"#),
            event("TaskCreate", input: #"{"subject":"Step two","description":"x","activeForm":"Doing two"}"#),
            event("TaskCreate", input: #"{"subject":"Step three","description":"x"}"#),
            event("TaskUpdate", input: #"{"taskId":"1","status":"completed"}"#),
            event("TaskUpdate", input: #"{"taskId":"2","status":"in_progress"}"#),
        ])
        let progress = try #require(TaskBridge.progress(fromJSONLines: data))
        #expect(progress == TaskProgress(completed: 1, total: 3, current: "Doing two"))
    }

    @Test(arguments: [
        #"{"task":{"id":"7","subject":"Only"}}"#,
        #"{"id":7}"#,
        #""Task #7 created successfully: Only""#,
        #"[{"type":"text","text":"Task #7 created successfully: Only"}]"#,
    ])
    func taskIDFromResponse(_ response: String) throws {
        let data = lines([
            event("TaskCreate", input: #"{"subject":"Only","description":"x"}"#, response: response),
            event("TaskUpdate", input: #"{"taskId":"7","status":"completed"}"#),
        ])
        let progress = try #require(TaskBridge.progress(fromJSONLines: data))
        #expect(progress == TaskProgress(completed: 1, total: 1, current: nil))
    }

    @Test func deletedTaskIsRemovedAndSubjectUpdates() throws {
        let data = lines([
            event("TaskCreate", input: #"{"subject":"Keep","description":"x"}"#),
            event("TaskCreate", input: #"{"subject":"Drop","description":"x"}"#),
            event("TaskUpdate", input: #"{"taskId":"2","status":"deleted"}"#),
            event("TaskUpdate", input: #"{"taskId":"1","subject":"Kept","status":"in_progress"}"#),
        ])
        let progress = try #require(TaskBridge.progress(fromJSONLines: data))
        #expect(progress == TaskProgress(completed: 0, total: 1, current: "Kept"))
    }

    @Test func unrecognizedDataGivesNil() {
        #expect(TaskBridge.progress(fromJSONLines: Data()) == nil)
        #expect(TaskBridge.progress(fromJSONLines: Data("not json\n{}\n[]".utf8)) == nil)
        #expect(TaskBridge.progress(fromJSONLines: lines([
            event("SomeOtherTool", input: #"{"todos":[{"content":"A","status":"pending"}]}"#),
            event("TodoWrite", input: #"{"items":"changed format"}"#),
            event("TaskUpdate", input: #"{"taskId":"99","status":"completed"}"#),   // unknown task
        ])) == nil)
    }

    @Test func halfWrittenLastLineIsSkipped() throws {
        let data = Data((event("TodoWrite", input: #"{"todos":[{"content":"A","status":"completed"}]}"#)
                         + "\n" + #"{"tool_name":"TodoWrite","tool_in"#).utf8)
        let progress = try #require(TaskBridge.progress(fromJSONLines: data))
        #expect(progress == TaskProgress(completed: 1, total: 1, current: nil))
    }

    @Test func readsSessionFileAndRejectsUnsafeIDs() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-meter-tasks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try lines([event("TodoWrite", input: #"{"todos":[{"content":"A","status":"pending"},{"content":"B","status":"completed"}]}"#)])
            .write(to: dir.appendingPathComponent("abc-123.jsonl"))

        #expect(TaskBridge.read(sessionID: "abc-123", in: dir) == TaskProgress(completed: 1, total: 2, current: nil))
        #expect(TaskBridge.read(sessionID: "missing", in: dir) == nil)
        #expect(TaskBridge.read(sessionID: nil, in: dir)?.total == 2)          // newest file
        #expect(TaskBridge.read(sessionID: "../abc-123", in: dir)?.total == 2) // unsafe ID → newest file, never a path
    }
}
