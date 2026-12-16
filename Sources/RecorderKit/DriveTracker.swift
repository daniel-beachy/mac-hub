import Foundation

/// What Mac Hub knows about a volume or disk from DiskArbitration.
public struct DriveInfo: Sendable, Equatable {
    public var id: String              // BSD name, such as disk4s2
    public var name: String            // volume name, or the media name for a whole disk
    public var volumeUUID: String?
    public var isExternal: Bool
    public var isWholeDisk: Bool
    public var isVirtual: Bool         // disk images and the like
    public var protocolName: String?   // USB, Thunderbolt, ...
    public var sizeBytes: Int64?
    public var fileSystem: String?
    public var mountPath: String?

    public init(id: String, name: String, volumeUUID: String? = nil, isExternal: Bool = true,
                isWholeDisk: Bool = false, isVirtual: Bool = false, protocolName: String? = nil,
                sizeBytes: Int64? = nil, fileSystem: String? = nil, mountPath: String? = nil) {
        self.id = id
        self.name = name
        self.volumeUUID = volumeUUID
        self.isExternal = isExternal
        self.isWholeDisk = isWholeDisk
        self.isVirtual = isVirtual
        self.protocolName = protocolName
        self.sizeBytes = sizeBytes
        self.fileSystem = fileSystem
        self.mountPath = mountPath
    }
}

/// Turns raw DiskArbitration changes into plain events, and says whether a drive
/// was ejected cleanly, yanked, or unmounted by sleep or shutdown.
public struct DriveTracker: Sendable {
    public enum Change: Sendable, Equatable {
        case appeared(DriveInfo)
        case mounted(id: String, path: String)
        case unmounted(id: String)
        case disappeared(id: String)
    }

    /// What the rest of the Mac was doing around the change.
    public struct Context: Sendable {
        public var now: Date
        public var lastSleepAt: Date?
        public var lastWakeAt: Date?
        public var powerOffAt: Date?
        /// The screen is locked (a closed lid locks it). macOS won't connect a new
        /// accessory while it's locked.
        public var screenLocked: Bool

        /// Pass only real sleeps: in a dark wake drives stay mounted and in use.
        public init(now: Date = Date(), lastSleepAt: Date? = nil, lastWakeAt: Date? = nil, powerOffAt: Date? = nil,
                    screenLocked: Bool = false) {
            self.now = now
            self.lastSleepAt = lastSleepAt
            self.lastWakeAt = lastWakeAt
            self.powerOffAt = powerOffAt
            self.screenLocked = screenLocked
        }

        var asleepOrJustWoke: Bool {
            if let sleep = lastSleepAt, lastWakeAt.map({ $0 < sleep }) ?? true { return true }  // asleep now
            if let wake = lastWakeAt, now.timeIntervalSince(wake) < 120 { return true }
            if let sleep = lastSleepAt, now.timeIntervalSince(sleep) < 60 { return true }
            return false
        }

        var shuttingDown: Bool {
            powerOffAt.map { now.timeIntervalSince($0) < 300 } ?? false
        }
    }

    public struct Output: Sendable, Equatable {
        public var summary: String
        public var details: Details
        public var watched: Bool
    }

    /// Volume names (case-insensitive) that get flagged as watched.
    public var watchedNames: Set<String>
    private(set) var known: [String: DriveInfo] = [:]
    private(set) var unmountCause: [String: String] = [:]
    private(set) var appearedAt: [String: Date] = [:]

    /// A volume that comes and goes this fast, never mounted, while the screen is locked
    /// was turned away by macOS's accessory security.
    static let refusedWithin: TimeInterval = 5

    public init(watchedNames: [String] = []) {
        self.watchedNames = Set(watchedNames.map { $0.lowercased() })
    }

    public func isWatched(_ info: DriveInfo) -> Bool {
        watchedNames.contains(info.name.lowercased())
    }

    public var mountedExternalNames: [String] {
        known.values.filter { $0.isExternal && !$0.isVirtual && $0.mountPath != nil }.map(\.name).sorted()
    }

    /// Records the change and returns an event to store, or nil for changes not worth one
    /// (internal system volumes, and duplicates).
    public mutating func apply(_ change: Change, context: Context) -> Output? {
        switch change {
        case .appeared(let info):
            let isNew = known[info.id] == nil
            known[info.id] = info
            if isNew { appearedAt[info.id] = context.now }
            guard isNew, info.isExternal || info.isVirtual else { return nil }
            let what = info.isWholeDisk ? "Disk" : "Volume"
            return output(info, "\(what) appeared: \(label(info))", ["change": .string("appeared")])

        case .mounted(let id, let path):
            guard var info = known[id], info.mountPath != path else { return nil }
            info.mountPath = path
            known[id] = info
            unmountCause[id] = nil
            guard info.isExternal || info.isVirtual else { return nil }
            return output(info, "Mounted: \(info.name)", ["change": .string("mounted"), "path": .string(path)])

        case .unmounted(let id):
            guard var info = known[id], info.mountPath != nil else { return nil }
            info.mountPath = nil
            known[id] = info
            let cause = context.shuttingDown ? "shutdown" : context.asleepOrJustWoke ? "sleep" : "eject"
            unmountCause[id] = cause
            guard info.isExternal || info.isVirtual else { return nil }
            let text = switch cause {
            case "shutdown": "Unmounted by shutdown: \(info.name)"
            case "sleep": "Unmounted around sleep: \(info.name)"
            default: "Unmounted (ejected): \(info.name)"
            }
            return output(info, text, ["change": .string("unmounted"), "cause": .string(cause)])

        case .disappeared(let id):
            guard let info = known.removeValue(forKey: id) else { return nil }
            let cause = unmountCause.removeValue(forKey: id)
            let appeared = appearedAt.removeValue(forKey: id)
            guard info.isExternal || info.isVirtual else { return nil }
            let what = info.isWholeDisk ? "Disk" : "Volume"
            if info.isWholeDisk {
                return output(info, "\(what) removed: \(label(info))", ["change": .string("disappeared")])
            }
            let verdict: String
            let text: String
            if info.mountPath != nil {
                if context.shuttingDown {
                    verdict = "lost during shutdown"
                    text = "Disconnected during shutdown while mounted: \(info.name)"
                } else if context.asleepOrJustWoke {
                    verdict = "lost during sleep"
                    text = "Lost during sleep while still mounted: \(info.name)"
                } else {
                    verdict = "yanked"
                    text = "Yanked: \(info.name) disconnected while still mounted"
                }
            } else if cause == "eject" {
                verdict = "clean eject"
                text = "Removed after a clean eject: \(info.name)"
            } else if cause == nil, context.screenLocked, !info.isVirtual,
                      let appeared, context.now.timeIntervalSince(appeared) <= Self.refusedWithin {
                verdict = "not allowed while locked"
                text = "Not connected: \(info.name) (macOS doesn't connect new accessories while the Mac is locked)"
            } else if let cause {
                verdict = "removed after \(cause) unmount"
                text = "Removed after it was unmounted by \(cause): \(info.name)"
            } else {
                verdict = "removed while not mounted"
                text = "Removed: \(info.name) (it wasn't mounted)"
            }
            return output(info, text, ["change": .string("disappeared"), "verdict": .string(verdict)])
        }
    }

    private func label(_ info: DriveInfo) -> String {
        var bits = [info.name]
        var extra: [String] = []
        if let size = info.sizeBytes, size > 0 {
            extra.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if let proto = info.protocolName { extra.append(proto) }
        if info.isVirtual { extra.append("disk image") }
        if !extra.isEmpty { bits.append("(\(extra.joined(separator: ", ")))") }
        return bits.joined(separator: " ")
    }

    private func output(_ info: DriveInfo, _ summary: String, _ extra: Details) -> Output {
        let watched = isWatched(info)
        var details = extra
        details["id"] = .string(info.id)
        details["name"] = .string(info.name)
        details["external"] = .bool(info.isExternal)
        details["whole_disk"] = .bool(info.isWholeDisk)
        if info.isVirtual { details["virtual"] = .bool(true) }
        if let v = info.volumeUUID { details["volume_uuid"] = .string(v) }
        if let v = info.protocolName { details["protocol"] = .string(v) }
        if let v = info.sizeBytes { details["size_bytes"] = .number(Double(v)) }
        if let v = info.fileSystem { details["file_system"] = .string(v) }
        if watched { details["watched"] = .bool(true) }
        return Output(summary: watched ? "Watched drive. \(summary)" : summary, details: details, watched: watched)
    }
}
