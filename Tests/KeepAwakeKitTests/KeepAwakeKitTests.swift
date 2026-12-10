import Foundation
import Testing
@testable import KeepAwakeKit

@Suite struct PolicyTests {
    @Test func holdsOnPowerWhenOn() {
        #expect(KeepAwakePolicy.decide(enabled: true, power: .ac, thermal: .nominal) == .hold)
        #expect(KeepAwakePolicy.decide(enabled: true, power: .ac, thermal: .fair) == .hold)
    }

    @Test func releasesWhenSwitchedOff() {
        #expect(KeepAwakePolicy.decide(enabled: false, power: .ac, thermal: .nominal) == .release(.switchedOff))
    }

    @Test func releasesOnBatteryAndUnknownPower() {
        #expect(KeepAwakePolicy.decide(enabled: true, power: .battery, thermal: .nominal) == .release(.onBattery))
        #expect(KeepAwakePolicy.decide(enabled: true, power: .unknown, thermal: .nominal) == .release(.unknownPower))
    }

    @Test func releasesWhenHot() {
        #expect(KeepAwakePolicy.decide(enabled: true, power: .ac, thermal: .serious) == .release(.tooHot))
        #expect(KeepAwakePolicy.decide(enabled: true, power: .ac, thermal: .critical) == .release(.tooHot))
    }

    @Test func switchOffWinsOverEverything() {
        #expect(KeepAwakePolicy.decide(enabled: false, power: .battery, thermal: .critical) == .release(.switchedOff))
    }
}

@Suite struct HealthTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func state(holding: Bool, power: PowerSource = .ac, enabled: Bool = true,
               thermal: ThermalLevel = .nominal, age: TimeInterval = 10) -> HelperState {
        HelperState(version: "test", pid: 42, startedAt: now.addingTimeInterval(-3600),
                    updatedAt: now.addingTimeInterval(-age), enabled: enabled, power: power,
                    lidClosed: false, thermal: thermal, holding: holding,
                    releaseReason: holding ? nil : .onBattery, lastChangeAt: now)
    }

    @Test func healthyHolding() {
        let h = HelperHealthCheck.evaluate(state: state(holding: true), now: now, lastWake: nil,
                                           processAlive: true, systemSeesHold: true)
        #expect(h == .healthy(holding: true))
    }

    @Test func healthyStandingByOnBattery() {
        let h = HelperHealthCheck.evaluate(state: state(holding: false, power: .battery), now: now,
                                           lastWake: nil, processAlive: true, systemSeesHold: false)
        #expect(h == .healthy(holding: false))
    }

    @Test func notRunningWithoutStateOrProcess() {
        #expect(HelperHealthCheck.evaluate(state: nil, now: now, lastWake: nil,
                                           processAlive: true, systemSeesHold: true) == .notRunning)
        #expect(HelperHealthCheck.evaluate(state: state(holding: true), now: now, lastWake: nil,
                                           processAlive: false, systemSeesHold: true) == .notRunning)
    }

    @Test func staleHeartbeatIsNotResponding() {
        let h = HelperHealthCheck.evaluate(state: state(holding: true, age: 600), now: now,
                                           lastWake: now.addingTimeInterval(-3600),
                                           processAlive: true, systemSeesHold: true)
        #expect(h == .notResponding)
    }

    @Test func staleHeartbeatRightAfterWakeIsForgiven() {
        let h = HelperHealthCheck.evaluate(state: state(holding: true, age: 600), now: now,
                                           lastWake: now.addingTimeInterval(-20),
                                           processAlive: true, systemSeesHold: true)
        #expect(h == .healthy(holding: true))
    }

    @Test func claimedHoldThatMacOSDoesNotSee() {
        let h = HelperHealthCheck.evaluate(state: state(holding: true), now: now, lastWake: nil,
                                           processAlive: true, systemSeesHold: false)
        #expect(h == .holdMissing)
    }

    @Test func notHoldingWhenItShould() {
        let h = HelperHealthCheck.evaluate(state: state(holding: false, power: .ac), now: now, lastWake: nil,
                                           processAlive: true, systemSeesHold: false)
        #expect(h == .holdMismatch)
    }

    @Test func holdingWhenItShouldNot() {
        let h = HelperHealthCheck.evaluate(state: state(holding: true, power: .battery), now: now, lastWake: nil,
                                           processAlive: true, systemSeesHold: true)
        #expect(h == .holdMismatch)
    }
}

@Suite struct StateFileTests {
    @Test func roundTrips() throws {
        let original = HelperState(version: "0.1.0", pid: 123, startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                   updatedAt: Date(timeIntervalSince1970: 1_800_000_030), enabled: true,
                                   power: .ac, lidClosed: true, thermal: .fair, holding: true,
                                   releaseReason: nil, lastChangeAt: Date(timeIntervalSince1970: 1_800_000_010))
        let decoded = try HelperStateFile.decode(HelperStateFile.encode(original))
        #expect(decoded == original)
    }
}
