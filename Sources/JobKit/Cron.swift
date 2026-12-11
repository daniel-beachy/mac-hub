import Foundation

/// A five-field cron schedule (minute hour day-of-month month day-of-week), read the way
/// the Claude app reads its scheduled tasks: local time, Sunday as 0 or 7, and when both
/// day fields are restricted a day matches if either does.
public struct CronSchedule: Equatable, Sendable {
    let minutes, hours, days, months, weekdays: Set<Int>
    let daysRestricted, weekdaysRestricted: Bool

    public struct ParseError: Error, CustomStringConvertible {
        public let description: String
    }

    public init(_ expression: String) throws {
        let fields = expression.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else { throw ParseError(description: "\"\(expression)\" doesn't have 5 fields") }
        minutes = try Self.field(fields[0], 0...59)
        hours = try Self.field(fields[1], 0...23)
        days = try Self.field(fields[2], 1...31)
        months = try Self.field(fields[3], 1...12, names: ["jan", "feb", "mar", "apr", "may", "jun",
                                                          "jul", "aug", "sep", "oct", "nov", "dec"], firstName: 1)
        var weekdays = try Self.field(fields[4], 0...7, names: ["sun", "mon", "tue", "wed", "thu", "fri", "sat"], firstName: 0)
        if weekdays.remove(7) != nil { weekdays.insert(0) }
        self.weekdays = weekdays
        daysRestricted = fields[2] != "*"
        weekdaysRestricted = fields[4] != "*"
    }

    /// The latest time at or before `date` that the schedule fires, looking back up to two years.
    public func previous(atOrBefore date: Date, calendar: Calendar = .current) -> Date? {
        let sortedHours = hours.sorted(by: >)
        let sortedMinutes = minutes.sorted(by: >)
        let today = calendar.startOfDay(for: date)
        for offset in 0..<800 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            guard matches(day: day, calendar: calendar) else { continue }
            for hour in sortedHours {
                for minute in sortedMinutes {
                    guard let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                          calendar.isDate(time, inSameDayAs: day) else { continue }
                    if time <= date { return time }
                }
            }
        }
        return nil
    }

    func matches(day: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.day, .month, .weekday], from: day)
        guard let dayOfMonth = parts.day, let month = parts.month, let weekday = parts.weekday,
              months.contains(month) else { return false }
        let dayOK = days.contains(dayOfMonth)
        let weekdayOK = weekdays.contains(weekday - 1)  // Calendar's Sunday is 1
        switch (daysRestricted, weekdaysRestricted) {
        case (true, true): return dayOK || weekdayOK
        case (true, false): return dayOK
        case (false, true): return weekdayOK
        case (false, false): return true
        }
    }

    static func field(_ text: String, _ range: ClosedRange<Int>, names: [String] = [], firstName: Int = 0) throws -> Set<Int> {
        func value(_ word: Substring) throws -> Int {
            if let number = Int(word) { return number }
            if let index = names.firstIndex(of: word.lowercased()) { return index + firstName }
            throw ParseError(description: "\"\(word)\" isn't a number")
        }
        var result = Set<Int>()
        for part in text.split(separator: ",") {
            let pieces = part.split(separator: "/", maxSplits: 1)
            var step = 1
            if pieces.count == 2 {
                guard let parsed = Int(pieces[1]), parsed > 0 else { throw ParseError(description: "bad step in \"\(part)\"") }
                step = parsed
            }
            let span: ClosedRange<Int>
            if pieces[0] == "*" {
                span = range
            } else if let dash = pieces[0].firstIndex(of: "-") {
                let low = try value(pieces[0][..<dash]), high = try value(pieces[0][pieces[0].index(after: dash)...])
                guard low <= high else { throw ParseError(description: "backwards range \"\(part)\"") }
                span = low...high
            } else {
                let single = try value(pieces[0])
                span = single...(pieces.count == 2 ? range.upperBound : single)
            }
            guard range.contains(span.lowerBound), range.contains(span.upperBound) else {
                throw ParseError(description: "\"\(part)\" is outside \(range.lowerBound)-\(range.upperBound)")
            }
            result.formUnion(stride(from: span.lowerBound, through: span.upperBound, by: step))
        }
        return result
    }
}
