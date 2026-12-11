import Foundation
import IOKit
import IOKit.pwr_mgt

/// Sleep and wake from IOKit, plus every message from the power-management root
/// domain (lid, dark wake and full wake changes). It never blocks or vetoes sleep:
/// each sleep question is answered at once.
@MainActor
final class SystemPowerWatcher {
    enum Event {
        case willSleep
        case willPowerOn
        case hasPoweredOn
        case rootDomainMessage
    }

    var onEvent: ((Event) -> Void)?

    private var rootPort: io_connect_t = 0
    private var powerNotifier: io_object_t = 0
    private var powerPort: IONotificationPortRef?
    private var interestPort: IONotificationPortRef?
    private var interestNotifier: io_object_t = 0

    // iokit_common_msg values; the C macros don't import into Swift.
    private static let canSystemSleep: UInt32 = 0xE000_0270
    private static let systemWillSleep: UInt32 = 0xE000_0280
    private static let systemHasPoweredOn: UInt32 = 0xE000_0300
    private static let systemWillPowerOn: UInt32 = 0xE000_0320

    func start() {
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        rootPort = IORegisterForSystemPower(refcon, &powerPort, { refcon, _, messageType, argument in
            guard let refcon else { return }
            let watcher = Unmanaged<SystemPowerWatcher>.fromOpaque(refcon).takeUnretainedValue()
            let notificationID = Int(bitPattern: argument)
            MainActor.assumeIsolated { watcher.handleSystemPower(messageType, notificationID) }
        }, &powerNotifier)
        if rootPort != 0, let powerPort {
            CFRunLoopAddSource(CFRunLoopGetMain(),
                               IONotificationPortGetRunLoopSource(powerPort).takeUnretainedValue(), .commonModes)
        }

        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        defer { IOObjectRelease(root) }
        interestPort = port
        IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { refcon, _, _, _ in
            guard let refcon else { return }
            let watcher = Unmanaged<SystemPowerWatcher>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.onEvent?(.rootDomainMessage) }
        }, refcon, &interestNotifier)
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(),
                           .commonModes)
    }

    private func handleSystemPower(_ message: UInt32, _ notificationID: Int) {
        switch message {
        case Self.canSystemSleep:
            IOAllowPowerChange(rootPort, notificationID)
        case Self.systemWillSleep:
            onEvent?(.willSleep)
            IOAllowPowerChange(rootPort, notificationID)
        case Self.systemWillPowerOn:
            onEvent?(.willPowerOn)
        case Self.systemHasPoweredOn:
            onEvent?(.hasPoweredOn)
        default:
            break
        }
    }
}
