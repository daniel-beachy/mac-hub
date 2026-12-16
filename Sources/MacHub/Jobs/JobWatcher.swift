import AlertKit
import AppKit
import JobKit
import KeepAwakeKit
import os
import RecorderKit

/// Checks every background job against the jobs list every few minutes, and drops an
/// alert in the alerts folder when one turns bad (then at most once a day while it stays bad).
@MainActor
final class JobWatcher {
    static let jobsFileKey = "jobsFile"
    static let interval: TimeInterval = 5 * 60
    static let claudeBundleID = "com.anthropic.claudefordesktop"
    static var memoryURL: URL { Paths.dataFolder.appending(path: "jobs-state.json") }
    /// More alerts than this from one check become a single alert.
    static let groupAbove = 3

    private let log = Logger(subsystem: MacHubIDs.logSubsystem, category: "jobs")
    private let recorder: Recorder
    private let inbox: AlertInbox
    private let probe = JobProbe()
    private var memory = JobMemory()
    private var timer: Timer?
    private var awakeSince = Date()
    private var checking = false
    private(set) var started = false
    private(set) var verdicts: [JobVerdict] = []
    private(set) var listProblems: [String] = []
    private(set) var lastCheck: Date?
    var onChange: (() -> Void)?

    init(recorder: Recorder, inbox: AlertInbox) {
        self.recorder = recorder
        self.inbox = inbox
    }

    /// The jobs list, a Markdown file. Kept in the app's settings, never in the repo:
    ///
    ///     defaults write io.github.daniel-beachy.machub jobsFile "~/path/to/jobs.md"
    var jobsFile: URL? {
        get { Self.configuredJobsFile }
        set {
            let domain = MacHubIDs.bundleID as CFString
            let value = newValue.map { ($0.path as NSString).abbreviatingWithTildeInPath as CFString }
            CFPreferencesSetAppValue(Self.jobsFileKey as CFString, value, domain)
            CFPreferencesAppSynchronize(domain)
            checkNow()
        }
    }

    static var configuredJobsFile: URL? {
        let domain = MacHubIDs.bundleID as CFString
        CFPreferencesAppSynchronize(domain)
        guard let path = CFPreferencesCopyAppValue(jobsFileKey as CFString, domain) as? String,
              !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    func start() {
        guard !started else { return }
        started = true
        loadMemory()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.jobs.checkNow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard let jobs = (NSApp.delegate as? AppDelegate)?.jobs else { return }
                jobs.awakeSince = Date()
                DispatchQueue.main.asyncAfter(deadline: .now() + 60) { jobs.checkNow() }
            }
        }
        // Give launchd and the Claude app a moment after login before the first look.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.checkNow() }
    }

    func checkNow() {
        guard started, !checking else { return }
        checking = true
        probe.gather(jobsFile: jobsFile, awakeSince: awakeSince) { [weak self] result in
            self?.finish(result)
        }
    }

    private func finish(_ result: JobProbe.Result) {
        checking = false
        lastCheck = result.snapshot.now
        var snap = result.snapshot
        snap.claudeAppRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.claudeBundleID).isEmpty
        if let name = snap.timeMachine?.driveName {
            let seen = recorder.driveSeen(name)
            snap.timeMachine?.driveMountedSince = seen.mountedSince
            snap.timeMachine?.driveLastSeen = seen.lastSeen
        }
        listProblems = [result.listProblem].compactMap { $0 } + (result.list?.problems ?? [])
        guard let list = result.list else {
            verdicts = []
            onChange?()
            return
        }
        verdicts = JobHealth.evaluate(list, snap)
        let before = memory
        let changes = memory.update(with: verdicts, now: snap.now)
        if memory != before { saveMemory() }
        act(on: changes)
        log.info("Checked \(self.verdicts.count) jobs: \(self.badCount) need a look")
        onChange?()
    }

    var badCount: Int { verdicts.filter { $0.state == .bad }.count }

    // MARK: Telling Dan

    private func act(on changes: [JobMemory.Change]) {
        var alerts: [(JobVerdict, Bool)] = []  // (verdict, still bad)
        for change in changes {
            switch change {
            case .turnedBad(let verdict):
                alerts.append((verdict, false))
                recorder.note(.job, "Job needs a look: \(verdict.name). \(verdict.problems.joined(separator: " "))",
                              ["job": .string(verdict.name), "problems": .list(verdict.problems)])
            case .stillBad(let verdict):
                alerts.append((verdict, true))
            case .recovered(let verdict):
                recorder.note(.job, "Job back to normal: \(verdict.name)", ["job": .string(verdict.name)])
            case .vanished(let key):
                recorder.note(.job, "No longer watched: \(key)", ["job": .string(key)])
            }
        }
        guard !alerts.isEmpty else { return }
        if alerts.count > Self.groupAbove {
            let names = alerts.map(\.0.name).joined(separator: ", ")
            send(Alert(title: "\(alerts.count) jobs need a look", summary: names,
                       link: jobsFile, source: "Job watcher", id: "jobs-several"))
        } else {
            for (verdict, still) in alerts {
                let title = still ? "\(verdict.name) still needs a look" : "\(verdict.name) needs a look"
                send(Alert(title: title, summary: verdict.problems.joined(separator: " "),
                           link: verdict.link ?? jobsFile, source: "Job watcher",
                           id: "job-" + verdict.key.lowercased().filter { $0.isLetter || $0.isNumber }))
            }
        }
    }

    private func send(_ alert: Alert) {
        var alert = alert
        alert.title = AlertFormat.clip(alert.title, AlertFormat.maxTitle)
        if let summary = alert.summary { alert.summary = AlertFormat.clip(summary, AlertFormat.maxSummary) }
        do { _ = try inbox.write(alert) }
        catch { log.error("Couldn't write a job alert: \(error.localizedDescription, privacy: .public)") }
    }

    // MARK: Memory

    private func loadMemory() {
        guard let data = try? Data(contentsOf: Self.memoryURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let saved = try? decoder.decode(JobMemory.self, from: data) { memory = saved }
    }

    private func saveMemory() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try encoder.encode(memory).write(to: Self.memoryURL, options: .atomic) }
        catch { log.error("Couldn't save the job memory: \(error.localizedDescription, privacy: .public)") }
    }
}
