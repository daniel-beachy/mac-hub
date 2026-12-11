import Foundation

/// The alerts folder. Jobs drop `*.json` files in it; Mac Hub reads each one, then moves
/// it to `sent/`, or to `rejected/` with a `.reason.txt` beside it. Nothing is deleted.
public struct AlertInbox: Sendable {
    public let folder: URL
    public var sentFolder: URL { folder.appending(path: "sent", directoryHint: .isDirectory) }
    public var rejectedFolder: URL { folder.appending(path: "rejected", directoryHint: .isDirectory) }

    /// A file that doesn't parse yet may still be being written; it gets this long to finish.
    public static let settleTime: TimeInterval = 5

    public init(folder: URL) {
        self.folder = folder
    }

    public func ensureFolders() throws {
        for url in [folder, sentFolder, rejectedFolder] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    /// Files waiting in the folder, oldest first. Hidden files and `.tmp` files (a job
    /// still writing) are skipped, as are the `sent` and `rejected` folders.
    public func pending() -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .filter { $0.pathExtension.lowercased() != "tmp" }
            .sorted { Self.created($0) < Self.created($1) }
    }

    public enum Outcome: Equatable, Sendable {
        case ready(Alert, written: Date)
        /// Doesn't parse yet, but it's new enough that the job may still be writing it.
        case wait
        case reject(String)
    }

    public func read(_ url: URL, now: Date = Date()) -> Outcome {
        guard url.pathExtension.lowercased() == "json" else {
            return .reject("Only .json files are read from the alerts folder.")
        }
        let written = Self.modified(url)
        do {
            let data = try Data(contentsOf: url)
            return .ready(try AlertFormat.parse(data), written: Self.created(url))
        } catch let error as AlertError {
            // Half-written JSON doesn't parse; complete but wrong JSON is rejected at once.
            if error == .notJSON, now.timeIntervalSince(written) < Self.settleTime { return .wait }
            return .reject(error.description)
        } catch {
            return .reject("Couldn't read the file: \(error.localizedDescription)")
        }
    }

    public enum Destination: Sendable { case sent, rejected }

    /// Moves a processed file out of the way, named so the folder sorts by time.
    /// Returns where it went.
    @discardableResult
    public func archive(_ url: URL, to destination: Destination, reason: String? = nil, now: Date = Date()) throws -> URL {
        let target = destination == .sent ? sentFolder : rejectedFolder
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let base = "\(Self.stamp(now)) \(url.deletingPathExtension().lastPathComponent)"
        let ext = url.pathExtension
        var dest = target.appending(path: ext.isEmpty ? base : "\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = target.appending(path: ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        try FileManager.default.moveItem(at: url, to: dest)
        if let reason {
            let note = dest.deletingPathExtension().appendingPathExtension("reason.txt")
            try? Data((reason + "\n").utf8).write(to: note)
        }
        return dest
    }

    /// Writes an alert the safe way: to a `.tmp` file first, then renamed, so Mac Hub
    /// never reads half a file. Returns the file's path.
    @discardableResult
    public func write(_ alert: Alert) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let slug = Self.slug(alert.source ?? alert.title)
        // No time stamp here: the move to sent/ adds one.
        let name = "\(slug)-\(UUID().uuidString.prefix(6).lowercased())"
        let temp = folder.appending(path: "\(name).tmp")
        let final = folder.appending(path: "\(name).json")
        try AlertFormat.encode(alert).write(to: temp)
        try FileManager.default.moveItem(at: temp, to: final)
        return final
    }

    // MARK: Helpers

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return f.string(from: date)
    }

    static func slug(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let words = text.lowercased().components(separatedBy: allowed.inverted).filter { !$0.isEmpty }
        let slug = words.joined(separator: "-")
        return slug.isEmpty ? "alert" : String(slug.prefix(40))
    }

    static func created(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? modified(url)
    }

    static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
