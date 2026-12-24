import Foundation
import Testing
@testable import PowerHelperDaemon

/// Runs the real bookkeeping against a pretend `disablesleep` setting.
final class SleepOverrideTests {

    private struct WriteFailure: Error {}

    private let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var isSleepDisabled = false
    private var writesFail = false
    private var power = PowerSource(isOnBattery: false, batteryPercent: 80)
    private lazy var sleepOverride = makeOverride()

    private let first = UUID()
    private let second = UUID()

    deinit {
        try? FileManager.default.removeItem(at: marker)
    }

    /// A second call stands for the daemon after a restart.
    private func makeOverride() -> SleepOverride {
        SleepOverride(
            marker: marker,
            pmset: Pmset(
                sleepStatus: { [unowned self] in SleepStatus(pmsetOutput: " SleepDisabled\t\t\(isSleepDisabled ? 1 : 0)") },
                setSleepDisabled: { [unowned self] in
                    if writesFail { throw WriteFailure() }
                    isSleepDisabled = $0
                }
            ),
            powerSource: { [unowned self] in power }
        )
    }

    private var markerExists: Bool { FileManager.default.fileExists(atPath: marker.path) }

    @Test func overrideEndsWithTheLastConnection() throws {
        try sleepOverride.enable(for: first)
        try sleepOverride.enable(for: second)

        sleepOverride.connectionClosed(first)
        #expect(isSleepDisabled)

        sleepOverride.connectionClosed(second)
        #expect(!isSleepDisabled)
        #expect(!markerExists)
    }

    @Test func connectionThatNeverEnabledDoesNotCount() throws {
        try sleepOverride.enable(for: first)
        sleepOverride.connectionClosed(second)
        #expect(isSleepDisabled)
    }

    @Test func disableKeepsTheOverrideForOtherHolders() throws {
        try sleepOverride.enable(for: first)
        try sleepOverride.enable(for: second)
        try sleepOverride.disable(for: first)
        #expect(isSleepDisabled)
        try sleepOverride.disable(for: second)
        #expect(!isSleepDisabled)
    }

    @Test func disableWithoutLeaseRestoresSleepOutright() throws {
        try sleepOverride.enable(for: first)
        try sleepOverride.disable(for: second)
        #expect(!isSleepDisabled)
        #expect(!markerExists)
    }

    @Test func valueSetByTheUserSurvivesASessionAndARestart() throws {
        isSleepDisabled = true
        try sleepOverride.enable(for: first)
        try sleepOverride.disable(for: first)
        #expect(isSleepDisabled)

        makeOverride().recoverFromCrash()
        #expect(isSleepDisabled)
    }

    @Test func valueSetByTheUserIsClearedOnExplicitRequest() throws {
        isSleepDisabled = true
        try sleepOverride.disable(for: first)
        #expect(!isSleepDisabled)
    }

    @Test func restartAfterACrashClearsOwnOverride() throws {
        try sleepOverride.enable(for: first)
        makeOverride().recoverFromCrash()
        #expect(!isSleepDisabled)
        #expect(!markerExists)
    }

    @Test func enableAppliesAgainAfterTheSettingWasReset() throws {
        try sleepOverride.enable(for: first)
        isSleepDisabled = false
        try sleepOverride.enable(for: first)
        #expect(isSleepDisabled)
    }

    @Test func criticalBatteryEndsTheOverride() throws {
        try sleepOverride.enable(for: first)
        power = PowerSource(isOnBattery: true, batteryPercent: 6)
        sleepOverride.powerSourceChanged()
        #expect(isSleepDisabled)

        power = PowerSource(isOnBattery: true, batteryPercent: 5)
        sleepOverride.powerSourceChanged()
        #expect(!isSleepDisabled)
        #expect(throws: SleepOverride.OverrideError.batteryLow) { try sleepOverride.enable(for: first) }
        #expect(!isSleepDisabled)
    }

    @Test func criticalBatteryLeavesAValueSetByTheUser() throws {
        isSleepDisabled = true
        try sleepOverride.enable(for: first)
        power = PowerSource(isOnBattery: true, batteryPercent: 3)
        sleepOverride.powerSourceChanged()
        #expect(isSleepDisabled)
    }

    @Test func failedClearIsRetriedOnTheNextPowerChange() throws {
        try sleepOverride.enable(for: first)
        writesFail = true
        sleepOverride.connectionClosed(first)
        #expect(isSleepDisabled)
        #expect(markerExists)

        writesFail = false
        sleepOverride.powerSourceChanged()
        #expect(!isSleepDisabled)
        #expect(!markerExists)
    }

    @Test func failedEnableIsReportedAndHoldsNoLease() {
        writesFail = true
        #expect(throws: WriteFailure.self) { try sleepOverride.enable(for: first) }
        writesFail = false
        sleepOverride.powerSourceChanged()
        #expect(!markerExists)
    }
}
