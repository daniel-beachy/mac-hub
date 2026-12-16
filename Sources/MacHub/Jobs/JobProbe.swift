import Foundation
import JobKit
import KeepAwakeKit
import ServiceManagement

/// Gathers the facts the job watcher judges: the jobs list, launchd's view of each job,
/// the Claude app's scheduled tasks and runs, file ages and status files.
/// Works on its own queue, so a slow disk never holds up the menu.
final class JobProbe: @unchecked Sendable {
    struct Result: Sendable {
        var list: JobList?
        var listProblem: String?
        var snapshot: JobSnapshot
    }

    static let statusFolder = Paths.dataFolder.appending(path: "status", directoryHint: .isDirectory)
    private let queue = DispatchQueue(label: "machub.jobs", qos: .utility)
    /// Session records only change while a run is going, so each is read once per change.
    private var runCache: [String: (modified: Date, run: ClaudeRun?)] = [:]

    func gather(jobsFile: URL?, awakeSince: Date, then done: @escaping @MainActor @Sendable (Result) -> Void) {
        queue.async {
            let result = self.gather(jobsFile: jobsFile, awakeSince: awakeSince)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
        }
    }

    private func gather(jobsFile: URL?, awakeSince: Date) -> Result {
        var result = Result(snapshot: JobSnapshot(now: Date(), awakeSince: awakeSince))
        if let jobsFile {
            do { result.list = JobList.parse(try String(contentsOf: jobsFile, encoding: .utf8)) }
            catch { result.listProblem = "Can't read the jobs list (\(jobsFile.lastPathComponent)): \(error.localizedDescription)" }
        } else {
            result.listProblem = "No jobs list chosen yet."
        }
        let checks = result.list?.jobs.flatMap(\.checks) ?? []
        result.snapshot.installed = installedJobs()
        result.snapshot.launchd = launchdJobs(checks: checks, installed: result.snapshot.installed)
        readClaude(into: &result.snapshot)
        for case .fresh(let path, _) in checks {
            let expanded = (path as NSString).expandingTildeInPath
            result.snapshot.files[expanded] = Self.age(of: expanded)
        }
        for case .status(let name, _) in checks {
            result.snapshot.statuses[name] = Self.status(name)
        }
        for case .backup(let folder, _) in checks {
            let expanded = (folder as NSString).expandingTildeInPath
            result.snapshot.backupFolders[expanded] = Self.backupFolder(expanded)
        }
        if checks.contains(where: { if case .timeMachine = $0 { true } else { false } }) {
            result.snapshot.timeMachine = Self.timeMachine()
        }
        return result
    }

    // MARK: launchd

    static var plistFolders: [URL] {
        [FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents"),
         URL(fileURLWithPath: "/Library/LaunchAgents"),
         URL(fileURLWithPath: "/Library/LaunchDaemons")]
    }

    /// Every third-party launch agent and daemon on disk, label to plist path.
    private func installedJobs() -> [String: String] {
        var found: [String: String] = [:]
        for folder in Self.plistFolders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "plist" {
                let plist = (try? Data(contentsOf: file))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                let label = (plist?["Label"] as? String) ?? file.deletingPathExtension().lastPathComponent
                guard !label.hasPrefix("com.apple.") else { continue }
                found[label] = file.path
            }
        }
        return found
    }

    private func launchdJobs(checks: [JobCheck], installed: [String: String]) -> [String: LaunchdJob] {
        var labels = Set(installed.keys)
        for case .launchd(let label, _) in checks { labels.insert(label) }
        var jobs: [String: LaunchdJob] = [:]
        for label in labels {
            let system = installed[label]?.hasPrefix("/Library/LaunchDaemons/") == true
            if let info = Self.launchdInfo(label, system: system) { jobs[label] = info }
        }
        return jobs
    }

    /// launchd's record of a loaded job. `SMJobCopyDictionary` is deprecated but still the
    /// only framework call that gives a job's last exit status (checked on macOS 26).
    private static func launchdInfo(_ label: String, system: Bool) -> LaunchdJob? {
        let domain = system ? kSMDomainSystemLaunchd : kSMDomainUserLaunchd
        guard let info = SMJobCopyDictionary(domain, label as CFString)?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return LaunchdJob(pid: (info["PID"] as? NSNumber)?.intValue,
                          lastExitStatus: (info["LastExitStatus"] as? NSNumber)?.intValue,
                          logPath: info["StandardOutPath"] as? String)
    }

    // MARK: Claude

    /// The Claude app keeps one folder per account; the live one has the newest task file.
    static func claudeFolder() -> URL? {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Claude/claude-code-sessions")
        let fm = FileManager.default
        var best: (URL, Date)?
        for account in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let file = org.appending(path: "scheduled-tasks.json")
                guard let date = modified(file) else { continue }
                if best == nil || date > best!.1 { best = (org, date) }
            }
        }
        return best?.0
    }

    private func readClaude(into snap: inout JobSnapshot) {
        guard let folder = Self.claudeFolder() else {
            snap.claudeProblem = "the Claude app's scheduled-tasks file wasn't found"
            return
        }
        do {
            snap.claudeTasks = try ClaudeFiles.parseTasks(Data(contentsOf: folder.appending(path: "scheduled-tasks.json")))
        } catch {
            snap.claudeProblem = (error as? ClaudeFiles.FormatError)?.description ?? error.localizedDescription
            return
        }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var seen = Set<String>()
        for file in files where file.pathExtension == "json" && file.lastPathComponent.hasPrefix("local_") {
            seen.insert(file.path)
            guard let date = Self.modified(file) else { continue }
            if let cached = runCache[file.path], cached.modified == date { continue }
            let run = (try? Data(contentsOf: file)).flatMap {
                ClaudeFiles.parseRun($0, sessionID: file.deletingPathExtension().lastPathComponent)
            }
            runCache[file.path] = (date, run)
        }
        runCache = runCache.filter { seen.contains($0.key) }
        for (_, entry) in runCache {
            guard let run = entry.run else { continue }
            if let newest = snap.claudeRuns[run.taskID], newest.started >= run.started { continue }
            snap.claudeRuns[run.taskID] = run
        }
    }

    // MARK: Files

    private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// A file's age, or for a folder, the age of the newest thing in it.
    static func age(of path: String) -> FileAge {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isFolder) else { return .missing }
        let url = URL(fileURLWithPath: path)
        do {
            if !isFolder.boolValue {
                guard let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                else { return .unreadable("no modification date") }
                return .modified(date)
            }
            let items = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey],
                                                   options: [.skipsHiddenFiles])
            let newest = items.compactMap(modified).max()
            return newest.map(FileAge.modified) ?? .missing
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    /// The copies in a backup folder: its files (not subfolders), newest two and how many.
    static func backupFolder(_ path: String) -> BackupFolder {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        do {
            let items = try FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            let copies = items.compactMap { url -> BackupCopy? in
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      let date = values.contentModificationDate else { return nil }
                return BackupCopy(name: url.lastPathComponent, modified: date, size: Int64(values.fileSize ?? 0))
            }.sorted { $0.modified > $1.modified }
            return .copies(newest: copies.first, previous: copies.dropFirst().first, count: copies.count)
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    /// Time Machine's settings file; readable without admin.
    static func timeMachine() -> TimeMachineFacts {
        let file = URL(fileURLWithPath: "/Library/Preferences/com.apple.TimeMachine.plist")
        guard FileManager.default.fileExists(atPath: file.path) else { return TimeMachineFacts(setUp: false) }
        do {
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
            guard let dict = plist as? [String: Any] else { return TimeMachineFacts(problem: "it isn't a dictionary") }
            return TimeMachineFacts.parse(dict)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            // macOS keeps this file behind Full Disk Access.
            return TimeMachineFacts(problem: TimeMachineFacts.needsFullDiskAccess)
        } catch {
            return TimeMachineFacts(problem: error.localizedDescription)
        }
    }

    static func status(_ name: String) -> StatusFile {
        let file = statusFolder.appending(path: "\(name).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        do { return .report(try JobStatusReport.parse(Data(contentsOf: file))) }
        catch { return .unreadable(String(describing: error).prefix(200).description) }
    }
}
