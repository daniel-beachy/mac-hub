import Foundation

/// Plain-text timeline for pasting into a Claude conversation.
public enum Timeline {
    public static func render(events: [RecordedEvent], logLines: [LogLine], heartbeats: [Heartbeat],
                              from start: Date, to end: Date, header: [String] = [],
                              timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func stamp(_ date: Date) -> String { formatter.string(from: date) }

        var lines = ["Mac Hub timeline, \(stamp(start)) to \(stamp(end)) (\(timeZone.identifier))"]
        lines += header
        lines.append(contentsOf: heatSummary(heartbeats))
        lines.append("")

        struct Row { let at: Date; let order: Int; let text: String }
        var rows: [Row] = events.map { e in
            var text = "\(e.kind.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0)) \(e.summary)"
            if e.kind == .assertions || e.kind == .boot, let list = e.details["holders"]?.string {
                text += " [\(list)]"
            }
            return Row(at: e.at, order: 0, text: text)
        }
        rows += logLines.map { l in
            Row(at: l.at, order: 1, text: "log          \(l.process): \(l.message)")
        }
        rows += gaps(heartbeats).map { Row(at: $0.start, order: 2, text: "gap          No heartbeat for \($0.minutes) min") }
        rows.sort { ($0.at, $0.order) < ($1.at, $1.order) }
        lines += rows.map { "\(stamp($0.at))  \($0.text)" }
        if rows.isEmpty { lines.append("(nothing recorded in this window)") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Stretches with no heartbeat longer than 3 minutes (asleep, hung or off).
    public static func gaps(_ beats: [Heartbeat], longerThan seconds: TimeInterval = 180) -> [(start: Date, minutes: Int)] {
        zip(beats, beats.dropFirst()).compactMap { a, b in
            let gap = b.at.timeIntervalSince(a.at)
            return gap > seconds ? (a.at, Int(gap / 60)) : nil
        }
    }

    static func heatSummary(_ beats: [Heartbeat]) -> [String] {
        let temps = beats.compactMap(\.batteryTempC)
        guard let low = temps.min(), let high = temps.max() else { return [] }
        let states = Dictionary(grouping: beats.compactMap(\.thermal), by: { $0 }).mapValues(\.count)
        let stateText = states.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value) min" }.joined(separator: ", ")
        return [String(format: "Battery temperature %.1f–%.1f °C; thermal state: %@", low, high, stateText)]
    }
}
