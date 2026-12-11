import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import KeepAwakeKit
import RecorderKit

/// Read-only questions the recorder asks macOS. None need admin rights.
enum RecorderProbes {
    // MARK: Power management root domain

    static func rootDomainProperty(_ key: String) -> Any? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// 15 is a full wake (screen and apps); 9 is a dark wake (CPU and network only).
    static func systemCapabilities() -> Int? {
        (rootDomainProperty("System Capabilities") as? NSNumber)?.intValue
    }

    static func capabilityName(_ value: Int?) -> String {
        guard let value else { return "unknown" }
        // kIOPMSystemCapabilityGraphics = 0x2
        return value & 0x2 != 0 ? "full wake" : "dark wake"
    }

    /// Why it last woke and slept, as the root domain reports it.
    static func wakeDetails() -> Details {
        var d: Details = [:]
        if let v = rootDomainProperty("Wake Reason") as? String { d["wake_reason"] = .string(v) }
        if let v = rootDomainProperty("Wake Type") as? String { d["wake_type"] = .string(v) }
        if let v = rootDomainProperty("Last Sleep Reason") as? String { d["last_sleep_reason"] = .string(v) }
        if let v = rootDomainProperty("SleepWakeUUID") as? String { d["sleep_wake_uuid"] = .string(v) }
        if let v = systemCapabilities() { d["capabilities"] = .number(Double(v)) }
        return d
    }

    // MARK: Battery and charger

    private static func smartBattery() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return [:] }
        return dict
    }

    /// Battery temperature in °C (the battery reports hundredths of a degree).
    static func batteryTemperature() -> Double? {
        (smartBattery()["Temperature"] as? NSNumber).map { $0.doubleValue / 100 }
    }

    static func batteryHealth() -> Details {
        let b = smartBattery()
        var d: Details = [:]
        for key in ["CycleCount", "DesignCapacity", "AppleRawMaxCapacity", "NominalChargeCapacity",
                    "MaxCapacity", "DesignCycleCount9C"] {
            if let n = b[key] as? NSNumber { d[key] = .number(n.doubleValue) }
        }
        return d
    }

    struct PowerReading {
        var source: PowerSource
        var charge: Int?
        var charging: Bool?
    }

    static func power() -> PowerReading {
        var reading = PowerReading(source: SystemProbe.powerSource())
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return reading }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            if let current = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 {
                reading.charge = current * 100 / max
            }
            reading.charging = d[kIOPSIsChargingKey] as? Bool
        }
        return reading
    }

    static func chargerDetails() -> Details {
        guard let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] else {
            return [:]
        }
        var d: Details = [:]
        if let w = adapter[kIOPSPowerAdapterWattsKey] as? Int { d["charger_watts"] = .number(Double(w)) }
        if let n = adapter["Name"] as? String { d["charger_name"] = .string(n) }
        if let m = adapter["Manufacturer"] as? String { d["charger_maker"] = .string(m) }
        if let v = adapter["AdapterVoltage"] as? Int { d["charger_millivolts"] = .number(Double(v)) }
        return d
    }

    // MARK: Who holds the Mac awake

    struct Holder: Hashable {
        let pid: Int32
        let process: String
        let type: String
        let name: String
        var line: String { "\(process): \(type) \"\(name)\"" }
    }

    static func assertionHolders() -> [Holder] {
        var ref: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&ref) == kIOReturnSuccess,
              let byPID = ref?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        var holders: [Holder] = []
        for (pid, list) in byPID {
            for a in list {
                let process = a["Process Name"] as? String
                    ?? SystemProbe.processName(pid: pid.int32Value) ?? "pid \(pid)"
                holders.append(Holder(pid: pid.int32Value, process: process,
                                      type: a["AssertType"] as? String ?? "?",
                                      name: a["AssertName"] as? String ?? ""))
            }
        }
        return holders.sorted { ($0.process, $0.type, $0.name) < ($1.process, $1.type, $1.name) }
    }

    // MARK: Boot

    /// Seconds since 1970 of this boot; also the boot's id in the database.
    static func bootTime() -> Int64? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return nil }
        return Int64(tv.tv_sec)
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func shutdownReason() -> String? {
        sysctlString("kern.shutdownreason")?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func model() -> String? { sysctlString("hw.model") }
}
