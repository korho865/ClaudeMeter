import Foundation

/// Progress through Claude Code's todo list, e.g. 3 of 7 done.
nonisolated struct TaskProgress: Equatable, Sendable {
    let completed: Int
    let total: Int
    /// The step being worked on now (its `activeForm` if given, else its title).
    let current: String?
}

/// Reads the files written by `scripts/claude-meter-tasks.sh` (a PostToolUse hook)
/// and replays the task tool calls into a list.
///
/// Two formats exist and both are handled:
/// - `TodoWrite` sends the whole list each time: `{"todos": [{"content", "status", "activeForm"}]}`.
/// - `TaskCreate` / `TaskUpdate` send one change each: `{"subject", "activeForm"}` and
///   `{"taskId", "status", "subject", "activeForm"}`. `status: "deleted"` removes a task.
/// Anything unrecognized is skipped; if nothing is recognized the result is `nil`.
nonisolated enum TaskBridge {
    static var directoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/claude-meter-tasks", isDirectory: true)
    }

    /// Progress for the given session, or for the most recently updated session file
    /// when no session ID is known.
    static func read(sessionID: String?, in directory: URL = directoryURL) -> TaskProgress? {
        let url: URL
        if let sessionID, isSafeFileName(sessionID) {
            url = directory.appendingPathComponent("\(sessionID).jsonl")
        } else if let newest = newestFile(in: directory) {
            url = newest
        } else {
            return nil
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return progress(fromJSONLines: data)
    }

    // MARK: Replay

    private struct Item {
        let id: String
        var title: String
        var activeForm: String?
        var status: String
    }

    static func progress(fromJSONLines data: Data) -> TaskProgress? {
        var items: [Item] = []
        var recognized = false
        var createdCount = 0

        for line in data.split(separator: UInt8(ascii: "\n")) {
            // A half-written last line just fails to parse and is skipped.
            guard let event = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let tool = event["tool_name"] as? String,
                  let input = event["tool_input"] as? [String: Any]
            else { continue }

            switch tool {
            case "TodoWrite":
                guard let todos = input["todos"] as? [[String: Any]] else { continue }
                items = todos.enumerated().compactMap { index, todo in
                    guard let title = todo["content"] as? String else { return nil }
                    return Item(id: String(index + 1), title: title,
                                activeForm: todo["activeForm"] as? String,
                                status: todo["status"] as? String ?? "pending")
                }
                recognized = true

            case "TaskCreate":
                guard let subject = input["subject"] as? String else { continue }
                createdCount += 1
                let id = taskID(in: event["tool_response"]) ?? String(createdCount)
                items.removeAll { $0.id == id }
                items.append(Item(id: id, title: subject,
                                  activeForm: input["activeForm"] as? String,
                                  status: "pending"))
                recognized = true

            case "TaskUpdate":
                guard let id = stringValue(input["taskId"]),
                      let index = items.firstIndex(where: { $0.id == id })
                else { continue }
                if let status = input["status"] as? String {
                    if status == "deleted" {
                        items.remove(at: index)
                        recognized = true
                        continue
                    }
                    items[index].status = status
                }
                if let subject = input["subject"] as? String { items[index].title = subject }
                if let activeForm = input["activeForm"] as? String { items[index].activeForm = activeForm }
                recognized = true

            default:
                continue
            }
        }

        guard recognized, !items.isEmpty else { return nil }
        let current = items.first { $0.status == "in_progress" }
        return TaskProgress(
            completed: items.filter { $0.status == "completed" }.count,
            total: items.count,
            current: current.map { $0.activeForm ?? $0.title }
        )
    }

    // MARK: Helpers

    /// The new task's ID from TaskCreate's response. Its exact shape isn't documented, so
    /// look for an `id` (top level or under `task`), then for "Task #N" in any text.
    private static func taskID(in response: Any?) -> String? {
        if let dict = response as? [String: Any] {
            if let id = stringValue(dict["id"]) ?? stringValue(dict["taskId"]) { return id }
            if let task = dict["task"] as? [String: Any], let id = stringValue(task["id"]) { return id }
            for value in dict.values {
                if let id = taskID(in: value) { return id }
            }
            return nil
        }
        if let array = response as? [Any] {
            return array.lazy.compactMap { taskID(in: $0) }.first
        }
        if let text = response as? String,
           let range = text.range(of: #"Task #(\d+)"#, options: .regularExpression) {
            return String(text[range].dropFirst("Task #".count))
        }
        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }

    /// Session IDs are UUIDs; refuse anything that could escape the directory.
    private static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func newestFile(in directory: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        return files
            .filter { $0.pathExtension == "jsonl" }
            .max { modificationDate($0) < modificationDate($1) }
    }

    private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }
}
