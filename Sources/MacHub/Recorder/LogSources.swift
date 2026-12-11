import Foundation
import KeepAwakeKit
import OSLog
import RecorderKit

/// Slow, file-based sources. Everything here is safe to call off the main thread.
enum LogSources {
    // MARK: Unified log

    /// powerd's sleep and wake lines and Mac Hub's own lines since `start`.
    static func unifiedLog(since start: Date) throws -> [LogLine] {
        let store = try OSLogStore.local()
        let position = store.position(date: start)
        let predicate = NSPredicate(
            format: "(subsystem == %@ AND category == %@) OR subsystem == %@",
            "com.apple.powerd", "sleepWake", MacHubIDs.logSubsystem)
        var lines: [LogLine] = []
        for entry in try store.getEntries(at: position, matching: predicate) {
            guard let log = entry as? OSLogEntryLog, log.date > start else { continue }
            lines.append(LogLine(at: log.date, process: log.process, subsystem: log.subsystem,
                                 category: log.category, message: log.composedMessage))
        }
        return lines
    }

    // MARK: powerd's own log files

    static let powerLogFolder = URL(fileURLWithPath: "/var/log/powermanagement")

    /// Keeps an LZFSE-compressed copy of each of powerd's daily log files (macOS
    /// deletes them after about a week). Today's file is copied again whenever it grew.
    /// Returns the names written.
    @discardableResult
    static func archivePowerLogs(into folder: URL) throws -> [String] {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [String] = []
        let files = try fm.contentsOfDirectory(at: powerLogFolder, includingPropertiesForKeys: [.contentModificationDateKey])
        for file in files where file.pathExtension == "asl" {
            let dest = folder.appendingPathComponent(file.lastPathComponent + ".lzfse")
            let sourceDate = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let destDate = (try? dest.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let destDate, let sourceDate, destDate >= sourceDate { continue }
            let data = try Data(contentsOf: file)
            let compressed = try (data as NSData).compressed(using: .lzfse) as Data
            try compressed.write(to: dest, options: .atomic)
            written.append(file.lastPathComponent)
        }
        return written
    }

    // MARK: Diagnostic reports

    static let reportFolders = [
        URL(fileURLWithPath: "/Library/Logs/DiagnosticReports"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports"),
    ]

    struct Report {
        let url: URL
        let date: Date
        var name: String { url.lastPathComponent }
        var isPanic: Bool { name.lowercased().contains("panic") }
        var isShutdownStall: Bool {
            let n = name.lowercased()
            return n.contains("shutdown_stall") || n.contains("shutdownstall")
        }
    }

    static func reports(newerThan date: Date) -> [Report] {
        reportFolders.flatMap { folder -> [Report] in
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .isRegularFileKey])) ?? []
            return files.compactMap { url in
                let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true, let modified = values?.creationDate ?? values?.contentModificationDate,
                      modified > date else { return nil }
                return Report(url: url, date: modified)
            }
        }.sorted { $0.date < $1.date }
    }

    /// Mac Hub's own copy, since macOS prunes these.
    static func keepCopy(of report: Report, in folder: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(report.name)
        guard !fm.fileExists(atPath: dest.path) else { return }
        try? fm.copyItem(at: report.url, to: dest)
    }

    // MARK: Installs

    struct Install {
        let date: Date
        let name: String
        let version: String?
        let process: String?
        var label: String { [name, version].compactMap { $0 }.joined(separator: " ") }
    }

    static func installs(newerThan date: Date) -> [Install] {
        let url = URL(fileURLWithPath: "/Library/Receipts/InstallHistory.plist")
        guard let data = try? Data(contentsOf: url),
              let items = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
        else { return [] }
        return items.compactMap { item in
            guard let when = item["date"] as? Date, when > date else { return nil }
            return Install(date: when, name: item["displayName"] as? String ?? "?",
                           version: (item["displayVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                           process: item["processName"] as? String)
        }
    }
}
