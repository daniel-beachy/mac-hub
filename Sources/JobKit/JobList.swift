import Foundation

/// One thing Mac Hub can check about a job, written in the jobs list as a code span in
/// the "Mac Hub checks" column:
///
///     `launchd com.example.backup`           loaded, and its last run exited cleanly
///     `launchd com.example.helper running`   also running right now (KeepAlive jobs)
///     `claude brain-follow-up`               a Claude scheduled task ran when its schedule said
///     `fresh "~/Library/Logs/backup.log" 2d` a file, or the newest file in a folder, changed within 2 days
///     `status inbox-pull 2h`                 the job's own status file says it didn't fail, and is under 2 h old
///     `backup "~/Backups/vault" 2d`          a backup folder's newest copy is under 2 days old and not under half the size of the one before
///     `timemachine 2d 7d`                    Time Machine finished a backup within 2 days when its drive was there, and its drive was connected within 7 days
public enum JobCheck: Hashable, Sendable {
    case launchd(label: String, alwaysRunning: Bool)
    case claude(taskID: String)
    case fresh(path: String, within: TimeInterval)
    case status(name: String, within: TimeInterval?)
    case backup(folder: String, within: TimeInterval)
    case timeMachine(backupWithin: TimeInterval, driveWithin: TimeInterval)

    /// The launchd label or Claude task this check is about, used to match running jobs to rows.
    public var watchedID: WatchedID? {
        switch self {
        case .launchd(let label, _): .launchd(label)
        case .claude(let id): .claude(id)
        default: nil
        }
    }
}

/// A job as macOS or the Claude app knows it.
public enum WatchedID: Hashable, Sendable {
    case launchd(String)
    case claude(String)
}

/// A row of the jobs list.
public struct ListedJob: Equatable, Sendable {
    public var name: String
    public var checks: [JobCheck]
    /// Checks in the row that couldn't be read, already worded for the menu.
    public var problems: [String]
    public var line: Int
}

/// The jobs list (`jobs.md`): a Markdown file people and agents edit by hand.
/// Rows under a "Running now" heading are watched; checks under a "Not watched" heading
/// name jobs that run on their own but are left alone on purpose. Other sections are ignored.
public struct JobList: Equatable, Sendable {
    public var jobs: [ListedJob] = []
    public var notWatched: Set<WatchedID> = []
    /// Problems with the file as a whole, such as a watched table without a "Mac Hub checks" column.
    public var problems: [String] = []

    public init() {}

    public var listedIDs: Set<WatchedID> {
        Set(jobs.flatMap { $0.checks.compactMap(\.watchedID) })
    }

    public static func parse(_ text: String) -> JobList {
        var list = JobList()
        enum Section { case watched, notWatched, other }
        var section = Section.other
        var header: [String]?
        var checksColumn: Int?
        var lines = text.components(separatedBy: "\n")
        lines = lines.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }

        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                let title = line.dropFirst(3).lowercased()
                section = title.contains("not watched") ? .notWatched
                    : title.contains("running") ? .watched : .other
                header = nil
                checksColumn = nil
                continue
            }
            switch section {
            case .other:
                continue
            case .notWatched:
                for span in codeSpans(line) {
                    if let id = (try? parseCheck(span))?.watchedID { list.notWatched.insert(id) }
                }
            case .watched:
                guard line.hasPrefix("|") else { header = nil; checksColumn = nil; continue }
                let cells = tableCells(line)
                if header == nil {
                    header = cells
                    checksColumn = cells.firstIndex { $0.lowercased().contains("mac hub") }
                    if checksColumn == nil {
                        list.problems.append("The table on line \(index + 1) has no \"Mac Hub checks\" column, so its jobs aren't checked.")
                    }
                    continue
                }
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }  // the |---| row
                guard let name = cells.first.map(displayName), !name.isEmpty else { continue }
                var job = ListedJob(name: name, checks: [], problems: [], line: index + 1)
                if let column = checksColumn, column < cells.count {
                    for span in codeSpans(cells[column]) {
                        do { job.checks.append(try parseCheck(span)) }
                        catch { job.problems.append("Couldn't read the check `\(span)`: \(error).") }
                    }
                }
                list.jobs.append(job)
            }
        }
        return list
    }

    // MARK: Pieces

    struct CheckError: Error, CustomStringConvertible {
        let description: String
    }

    static func parseCheck(_ text: String) throws -> JobCheck {
        let words = tokens(text)
        guard let kind = words.first?.lowercased() else { throw CheckError(description: "it's empty") }
        let args = Array(words.dropFirst())
        switch kind {
        case "launchd":
            guard (1...2).contains(args.count) else { throw CheckError(description: "write `launchd <label>` or `launchd <label> running`") }
            if args.count == 2, args[1].lowercased() != "running" {
                throw CheckError(description: "the only word allowed after the label is `running`")
            }
            return .launchd(label: args[0], alwaysRunning: args.count == 2)
        case "claude":
            guard args.count == 1 else { throw CheckError(description: "write `claude <task id>`") }
            return .claude(taskID: args[0])
        case "fresh":
            guard args.count == 2, let age = parseAge(args[1]) else {
                throw CheckError(description: "write `fresh <path> <age>`, such as `fresh \"~/Library/Logs/x.log\" 2d`")
            }
            return .fresh(path: args[0], within: age)
        case "status":
            guard (1...2).contains(args.count) else { throw CheckError(description: "write `status <name>` or `status <name> <age>`") }
            var age: TimeInterval?
            if args.count == 2 {
                guard let parsed = parseAge(args[1]) else { throw CheckError(description: "\(args[1]) isn't an age like 30m, 6h or 2d") }
                age = parsed
            }
            guard !args[0].contains("/"), !args[0].hasPrefix(".") else {
                throw CheckError(description: "a status name is a plain word, the file name without .json")
            }
            return .status(name: args[0], within: age)
        case "backup":
            guard args.count == 2, let age = parseAge(args[1]) else {
                throw CheckError(description: "write `backup <folder> <age>`, such as `backup \"~/Backups/vault\" 2d`")
            }
            return .backup(folder: args[0], within: age)
        case "timemachine":
            let ages = args.map(parseAge)
            guard args.count <= 2, !ages.contains(where: { $0 == nil }) else {
                throw CheckError(description: "write `timemachine`, or `timemachine <backup age> <drive age>` such as `timemachine 2d 7d`")
            }
            return .timeMachine(backupWithin: ages.first.flatMap { $0 } ?? 2 * 86400,
                                driveWithin: ages.count > 1 ? ages[1]! : 7 * 86400)
        default:
            throw CheckError(description: "it should start with launchd, claude, fresh, status, backup or timemachine")
        }
    }

    /// "30m", "6h", "2d" or "1w".
    public static func parseAge(_ text: String) -> TimeInterval? {
        guard let unit = text.last, let number = Double(text.dropLast()), number > 0 else { return nil }
        switch unit {
        case "m": return number * 60
        case "h": return number * 3600
        case "d": return number * 86400
        case "w": return number * 7 * 86400
        default: return nil
        }
    }

    /// Words split on spaces, with "double quotes" around words that contain spaces.
    static func tokens(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quoted = false
        var hasWord = false
        for char in text {
            if char == "\"" { quoted.toggle(); hasWord = true; continue }
            if char.isWhitespace && !quoted {
                if hasWord { words.append(current); current = ""; hasWord = false }
                continue
            }
            current.append(char)
            hasWord = true
        }
        if hasWord { words.append(current) }
        return words
    }

    /// The text inside each `code span` of a line.
    static func codeSpans(_ text: String) -> [String] {
        let parts = text.components(separatedBy: "`")
        guard parts.count >= 3 else { return [] }
        return stride(from: 1, to: parts.count - 1, by: 2).map { parts[$0].trimmingCharacters(in: .whitespaces) }
    }

    /// A table row's cells, without the outer pipes. `\|` stays inside its cell.
    static func tableCells(_ line: String) -> [String] {
        var body = line.trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") && !body.hasSuffix("\\|") { body.removeLast() }
        let marker = "\u{0}"
        return body.replacingOccurrences(of: "\\|", with: marker)
            .components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: marker, with: "|").trimmingCharacters(in: .whitespaces) }
    }

    /// "Vault backup (`com.example.backup`, …)" reads as "Vault backup".
    static func displayName(_ cell: String) -> String {
        var name = cell
        if let paren = name.range(of: " (") { name = String(name[..<paren.lowerBound]) }
        return name.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}
