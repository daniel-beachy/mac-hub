import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

/// Read-only questions to macOS. No admin rights needed for any of them.
public enum SystemProbe {
    public static func powerSource() -> PowerSource {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        else { return .unknown }
        switch type {
        case "AC Power": return .ac
        case "Battery Power": return .battery
        default: return .unknown
        }
    }

    /// `AppleClamshellState` on the power-management root domain. Nil if unreadable.
    public static func lidClosed() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let value = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString,
                                                          kCFAllocatorDefault, 0)?.takeRetainedValue()
        else { return nil }
        return value as? Bool
    }

    public static func thermal() -> ThermalLevel {
        ThermalLevel(ProcessInfo.processInfo.thermalState)
    }

    /// Process ids that macOS lists as holding a `PreventSystemSleep` assertion.
    public static func pidsHoldingPreventSystemSleep() -> Set<Int32> {
        var ref: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&ref) == kIOReturnSuccess,
              let byPID = ref?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        else { return [] }
        var pids = Set<Int32>()
        for (pid, assertions) in byPID
        where assertions.contains(where: { ($0["AssertType"] as? String) == "PreventSystemSleep" }) {
            pids.insert(pid.int32Value)
        }
        return pids
    }

    /// The short name of a running process, or nil if there is none with that pid.
    public static func processName(pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }
}
