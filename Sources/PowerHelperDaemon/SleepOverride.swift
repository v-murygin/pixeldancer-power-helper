//
//  SleepOverride.swift
//  PixelDancerPowerHelperDaemon
//
//  Owns `disablesleep`. The setting survives this process and a reboot, so
//  the daemon turns it off when the last client that asked for it is gone,
//  when launchd stops the daemon, and at the next start after a crash.
//

import Foundation

final class SleepOverride {

    enum OverrideError: LocalizedError {
        case batteryLow

        var errorDescription: String? {
            "The battery is at \(PowerSource.criticalPercent) percent or less."
        }
    }

    /// Exists while `disablesleep` is on because of this daemon. Without it the
    /// setting was made by the user, and only an explicit request changes it.
    private let marker: URL
    private let pmset: Pmset
    private let powerSource: () -> PowerSource

    /// Guards `leases`, the marker and every pmset call.
    private let lock = NSLock()
    private var leases = SleepLeases()

    init(marker: URL, pmset: Pmset = .system, powerSource: @escaping () -> PowerSource = PowerSource.current) {
        self.marker = marker
        self.pmset = pmset
        self.powerSource = powerSource
    }

    func status() throws -> SleepStatus {
        try lock.withLock { try pmset.sleepStatus() }
    }

    func enable(for client: UUID) throws {
        try lock.withLock {
            guard !powerSource().isCriticallyLow else { throw OverrideError.batteryLow }
            if try !pmset.sleepStatus().isDisabled {
                // Marker first, so a crash between the two steps is cleaned up as well.
                try Data().write(to: marker)
                do {
                    try pmset.setSleepDisabled(true)
                } catch {
                    clearOwnOverride()
                    throw error
                }
            }
            leases.add(client)
        }
    }

    /// Ends the client's lease. A client without one asks for normal sleep
    /// outright, whoever turned it off.
    func disable(for client: UUID) throws {
        try lock.withLock {
            switch leases.release(client) {
            case .stillHeldByOthers:
                return
            case .last:
                guard hasOwnOverride else { return }
            case .notHeld:
                leases.removeAll()
            }
            try restoreNormalSleep()
        }
    }

    func connectionClosed(_ client: UUID) {
        lock.withLock {
            if case .last = leases.release(client) { clearOwnOverride() }
        }
    }

    /// Ends the override on a critically low battery. With no lease left it
    /// also retries a clear that failed before.
    func powerSourceChanged() {
        lock.withLock {
            guard hasOwnOverride, leases.isEmpty || powerSource().isCriticallyLow else { return }
            leases.removeAll()
            clearOwnOverride()
        }
    }

    /// Clears what an earlier run of the daemon left behind.
    func recoverFromCrash() {
        lock.withLock { clearOwnOverride() }
    }

    /// Clears the override and exits. The lock stays taken, so no client can
    /// turn the override on again in between.
    func shutDown() -> Never {
        lock.lock()
        clearOwnOverride()
        exit(0)
    }

    // MARK: - Call with the lock held

    private var hasOwnOverride: Bool {
        FileManager.default.fileExists(atPath: marker.path)
    }

    private func clearOwnOverride() {
        guard hasOwnOverride else { return }
        do {
            try restoreNormalSleep()
            logger.info("sleep override cleared")
        } catch {
            logger.error("could not clear the sleep override: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func restoreNormalSleep() throws {
        try pmset.setSleepDisabled(false)
        if hasOwnOverride { try FileManager.default.removeItem(at: marker) }
    }
}
