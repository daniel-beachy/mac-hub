import Foundation

/// A scheduled task as the Claude app stores it in its `scheduled-tasks.json`.
/// The format is undocumented, so everything is read defensively.
public struct ClaudeTask: Equatable, Sendable {
    public var id: String
    public var name: String
    public var cron: String?
    public var fireAt: Date?
    public var enabled: Bool
    public var lastRunAt: Date?
    /// The schedule slot the last run was for, which is earlier than `lastRunAt` by the app's jitter.
    public var lastScheduledFor: Date?
    public var createdAt: Date?

    public init(id: String, name: String, cron: String? = nil, fireAt: Date? = nil, enabled: Bool = true,
                lastRunAt: Date? = nil, lastScheduledFor: Date? = nil, createdAt: Date? = nil) {
        self.id = id; self.name = name; self.cron = cron; self.fireAt = fireAt; self.enabled = enabled
        self.lastRunAt = lastRunAt; self.lastScheduledFor = lastScheduledFor; self.createdAt = createdAt
    }

    public var isRecurring: Bool { cron != nil }
}

/// One run of a scheduled task: the session record the Claude app keeps for it.
public struct ClaudeRun: Equatable, Sendable {
    public var sessionID: String
    public var taskID: String
    public var started: Date
    public var lastActivity: Date?
    public var lastTurnEnded: Date?
    public var completedTurns: Int
    public var errorAt: Date?
    /// The error the app showed, such as "You've hit your weekly limit · resets 9am (America/Los_Angeles)".
    public var error: String?

    public init(sessionID: String, taskID: String, started: Date, lastActivity: Date? = nil,
                lastTurnEnded: Date? = nil, completedTurns: Int = 0, errorAt: Date? = nil, error: String? = nil) {
        self.sessionID = sessionID; self.taskID = taskID; self.started = started; self.lastActivity = lastActivity
        self.lastTurnEnded = lastTurnEnded; self.completedTurns = completedTurns; self.errorAt = errorAt
        self.error = error
    }

    /// Opens the run in the Claude app.
    public var link: URL? { URL(string: "claude://claude.ai/epitaxy/\(sessionID)") }

    /// The last turn ended in an error (a turn that finished after the error doesn't count).
    public var endedInError: Bool {
        guard let errorAt else { return false }
        return errorAt >= (lastTurnEnded ?? errorAt).addingTimeInterval(-5)
    }

    /// The usage limit the run hit, such as "weekly usage limit (resets 9am)", or nil
    /// when the error was something else. Reads the app's wording: "You've hit your
    /// weekly limit · resets 9am (America/Los_Angeles)", "…your 5-hour limit…".
    public var usageLimit: String? {
        guard let error, let hit = error.range(of: "hit your "),
              let limit = error.range(of: " limit", range: hit.upperBound..<error.endIndex) else { return nil }
        let which = String(error[hit.upperBound..<limit.lowerBound])
        guard !which.isEmpty, which.count <= 30 else { return nil }
        var text = "\(which) usage limit"
        if let resets = error.range(of: "resets ") {
            let rest = error[resets.upperBound...]
            let end = rest.firstIndex { "(.".contains($0) } ?? rest.endIndex
            let when = rest[..<end].trimmingCharacters(in: .whitespaces)
            if !when.isEmpty { text += " (resets \(when))" }
        }
        return text
    }
}

public enum ClaudeFiles {
    public struct FormatError: Error, CustomStringConvertible {
        public let description: String
    }

    public static func parseTasks(_ data: Data) throws -> [ClaudeTask] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FormatError(description: "the file isn't the JSON object it used to be")
        }
        guard let list = root["scheduledTasks"] as? [[String: Any]] else {
            throw FormatError(description: "it has no scheduledTasks list any more")
        }
        return list.compactMap { entry in
            guard let id = entry["id"] as? String else { return nil }
            let cron = (entry["cronExpression"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ClaudeTask(
                id: id,
                name: (entry["displayName"] as? String) ?? id,
                cron: cron,
                fireAt: date(entry["fireAt"]),
                enabled: (entry["enabled"] as? Bool) ?? true,
                lastRunAt: date(entry["lastRunAt"]),
                lastScheduledFor: date(entry["lastScheduledFor"]),
                createdAt: date(entry["createdAt"]))
        }
    }

    /// A session record, or nil when it isn't a scheduled run.
    public static func parseRun(_ data: Data, sessionID: String) -> ClaudeRun? {
        // Most sessions aren't scheduled runs; skip them without parsing.
        guard data.range(of: Data("scheduledTaskId".utf8)) != nil,
              let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let taskID = entry["scheduledTaskId"] as? String,
              let started = date(entry["createdAt"]) else { return nil }
        return ClaudeRun(
            sessionID: (entry["sessionId"] as? String) ?? sessionID,
            taskID: taskID,
            started: started,
            lastActivity: date(entry["lastActivityAt"]),
            lastTurnEnded: date(entry["lastTurnEdgeAt"]),
            completedTurns: (entry["completedTurns"] as? Int) ?? 0,
            errorAt: date(entry["errorAt"]),
            error: (entry["error"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Milliseconds or seconds since 1970, or an ISO 8601 string.
    static func date(_ value: Any?) -> Date? {
        if let number = value as? Double {
            return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number)
        }
        if let number = value as? Int { return date(Double(number)) }
        guard let text = value as? String else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
