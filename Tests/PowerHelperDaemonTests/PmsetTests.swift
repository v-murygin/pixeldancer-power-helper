import Foundation
import IOKit.ps
import Testing
@testable import PowerHelperDaemon

struct PmsetTests {

    @Test(arguments: [
        ("System-wide power settings:\n SleepDisabled\t\t1\nCurrently in use:\n standby              1\n", true),
        ("System-wide power settings:\n SleepDisabled\t\t0\nCurrently in use:\n standby              1\n", false),
        ("Currently in use:\n standby              1\n sleep                1\n", false),
        ("", false),
    ])
    func readsSleepDisabledLine(output: String, isDisabled: Bool) {
        #expect(SleepStatus(pmsetOutput: output).isDisabled == isDisabled)
    }

    @Test func keepsTheRawLineForDiagnostics() {
        #expect(SleepStatus(pmsetOutput: "x\n SleepDisabled\t\t1\n").line == "SleepDisabled\t\t1")
    }

    @Test(.timeLimit(.minutes(1)))
    func outputLargerThanAPipeBufferDoesNotBlock() throws {
        let output = try Pmset.run("/usr/bin/seq", ["1", "100000"])
        #expect(output.hasSuffix("100000\n"))
    }

    @Test func nonZeroExitThrows() {
        #expect(throws: Pmset.CommandError.self) { try Pmset.run("/usr/bin/false", []) }
    }
}

struct PowerSourceTests {

    @Test(arguments: [
        (true, 5, true), (true, 0, true), (true, 6, false), (false, 3, false), (true, nil, false),
    ] as [(Bool, Int?, Bool)])
    func criticalOnlyOnBatteryAtFivePercentOrLess(onBattery: Bool, percent: Int?, isCritical: Bool) {
        #expect(PowerSource(isOnBattery: onBattery, batteryPercent: percent).isCriticallyLow == isCritical)
    }

    @Test func readsTheInternalBattery() {
        let source = PowerSource(providingType: "Battery Power", sources: [
            [kIOPSTypeKey: kIOPSUPSType, kIOPSCurrentCapacityKey: 90, kIOPSMaxCapacityKey: 100],
            [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: 250, kIOPSMaxCapacityKey: 5000],
        ])
        #expect(source.isOnBattery)
        #expect(source.batteryPercent == 5)
    }

    @Test func macWithoutBatteryIsNeverCritical() {
        #expect(!PowerSource(providingType: "AC Power", sources: []).isCriticallyLow)
    }
}
