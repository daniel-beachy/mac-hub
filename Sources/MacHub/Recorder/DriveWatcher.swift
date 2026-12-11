import DiskArbitration
import Foundation
import RecorderKit

/// Watches disks and volumes through DiskArbitration. Observe-only: it registers no
/// approval callbacks, so it can never delay or block a mount, unmount or eject.
@MainActor
final class DriveWatcher {
    var onChange: ((DriveTracker.Change) -> Void)?
    private var session: DASession?

    func start() {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return }
        self.session = session
        let context = Unmanaged.passUnretained(self).toOpaque()

        DARegisterDiskAppearedCallback(session, nil, { disk, context in
            guard let context else { return }
            let watcher = Unmanaged<DriveWatcher>.fromOpaque(context).takeUnretainedValue()
            let info = DriveWatcher.info(for: disk)
            MainActor.assumeIsolated {
                if let info { watcher.onChange?(.appeared(info)) }
            }
        }, context)

        DARegisterDiskDisappearedCallback(session, nil, { disk, context in
            guard let context, let id = DriveWatcher.bsdName(disk) else { return }
            let watcher = Unmanaged<DriveWatcher>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.onChange?(.disappeared(id: id)) }
        }, context)

        let watchKeys = [kDADiskDescriptionVolumePathKey] as CFArray
        DARegisterDiskDescriptionChangedCallback(session, nil, watchKeys, { disk, _, context in
            guard let context, let id = DriveWatcher.bsdName(disk) else { return }
            let watcher = Unmanaged<DriveWatcher>.fromOpaque(context).takeUnretainedValue()
            let path = DriveWatcher.volumePath(disk)
            MainActor.assumeIsolated {
                if let path {
                    watcher.onChange?(.mounted(id: id, path: path))
                } else {
                    watcher.onChange?(.unmounted(id: id))
                }
            }
        }, context)

        DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    nonisolated static func bsdName(_ disk: DADisk) -> String? {
        DADiskGetBSDName(disk).map { String(cString: $0) }
    }

    nonisolated static func description(_ disk: DADisk) -> [String: Any] {
        (DADiskCopyDescription(disk) as? [String: Any]) ?? [:]
    }

    nonisolated static func volumePath(_ disk: DADisk) -> String? {
        (description(disk)[kDADiskDescriptionVolumePathKey as String] as? URL)?.path
    }

    nonisolated static func info(for disk: DADisk) -> DriveInfo? {
        guard let id = bsdName(disk) else { return nil }
        let d = description(disk)
        func string(_ key: CFString) -> String? { d[key as String] as? String }
        func bool(_ key: CFString) -> Bool? { (d[key as String] as? NSNumber)?.boolValue }

        let isWhole = bool(kDADiskDescriptionMediaWholeKey) ?? false
        let name = string(kDADiskDescriptionVolumeNameKey) ?? string(kDADiskDescriptionMediaNameKey) ?? id
        let proto = string(kDADiskDescriptionDeviceProtocolKey)
        let model = string(kDADiskDescriptionDeviceModelKey) ?? ""
        let isVirtual = proto == "Virtual Interface" || model.contains("Disk Image")
        let isInternal = bool(kDADiskDescriptionDeviceInternalKey) ?? true
        var uuid: String?
        if let value = d[kDADiskDescriptionVolumeUUIDKey as String] as CFTypeRef?,
           CFGetTypeID(value) == CFUUIDGetTypeID() {
            uuid = CFUUIDCreateString(kCFAllocatorDefault, (value as! CFUUID)) as String?
        }
        return DriveInfo(
            id: id, name: name, volumeUUID: uuid, isExternal: !isInternal && !isVirtual, isWholeDisk: isWhole,
            isVirtual: isVirtual, protocolName: proto,
            sizeBytes: (d[kDADiskDescriptionMediaSizeKey as String] as? NSNumber)?.int64Value,
            fileSystem: string(kDADiskDescriptionVolumeKindKey),
            mountPath: (d[kDADiskDescriptionVolumePathKey as String] as? URL)?.path)
    }
}
