import Foundation

/// What the watcher remembers between checks (and restarts), so it alerts when a job
/// turns bad, reminds at most once a day while it stays bad, and is quiet otherwise.
public struct JobMemory: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var state: JobState
        public var since: Date
        public var lastAlert: Date?
    }

    public var entries: [String: Entry] = [:]

    public init() {}

    public enum Change: Equatable, Sendable {
        /// Was fine (or new), now bad: alert.
        case turnedBad(JobVerdict)
        /// Still bad, and the last alert was a day ago: remind.
        case stillBad(JobVerdict)
        /// Was bad, now fine or paused: record it, no alert.
        case recovered(JobVerdict)
        /// A job that was bad isn't in the list or on the Mac any more.
        case vanished(key: String)
    }

    public static let remindEvery: TimeInterval = 24 * 3600

    /// Folds in one check's verdicts and says what's worth telling. Unchecked verdicts
    /// change nothing, so a job keeps its last known state while it can't be judged.
    public mutating func update(with verdicts: [JobVerdict], now: Date) -> [Change] {
        var changes: [Change] = []
        var seen = Set<String>()
        for verdict in verdicts {
            seen.insert(verdict.key)
            guard verdict.state != .unchecked else { continue }
            let old = entries[verdict.key]
            switch (old?.state, verdict.state) {
            case (.bad, .bad):
                if let last = old?.lastAlert, now.timeIntervalSince(last) < Self.remindEvery { continue }
                entries[verdict.key]?.lastAlert = now
                changes.append(.stillBad(verdict))
            case (_, .bad):
                entries[verdict.key] = Entry(state: .bad, since: now, lastAlert: now)
                changes.append(.turnedBad(verdict))
            case (.bad, _):
                entries[verdict.key] = Entry(state: verdict.state, since: now, lastAlert: nil)
                changes.append(.recovered(verdict))
            default:
                if old?.state != verdict.state {
                    entries[verdict.key] = Entry(state: verdict.state, since: now, lastAlert: nil)
                }
            }
        }
        for (key, entry) in entries where !seen.contains(key) {
            entries[key] = nil
            if entry.state == .bad { changes.append(.vanished(key: key)) }
        }
        return changes
    }
}
