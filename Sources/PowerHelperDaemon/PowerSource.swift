//
//  PowerSource.swift
//  PixelDancerPowerHelperDaemon
//
//  With `disablesleep` on, macOS does not sleep on low battery either, so
//  the daemon has to give up the override before the battery runs out.
//

import Foundation
import IOKit.ps

struct PowerSource {

    static let criticalPercent = 5

    let isOnBattery: Bool
    let batteryPercent: Int?

    var isCriticallyLow: Bool {
        guard isOnBattery, let batteryPercent else { return false }
        return batteryPercent <= Self.criticalPercent
    }
}

extension PowerSource {

    /// - Parameters:
    ///   - providingType: result of `IOPSGetProvidingPowerSourceType`.
    ///   - sources: descriptions from `IOPSGetPowerSourceDescription`.
    init(providingType: String?, sources: [[String: Any]]) {
        isOnBattery = providingType == kIOPSBatteryPowerValue
        let battery = sources.first { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
        if let current = battery?[kIOPSCurrentCapacityKey] as? Int,
           let maximum = battery?[kIOPSMaxCapacityKey] as? Int, maximum > 0 {
            batteryPercent = current * 100 / maximum
        } else {
            batteryPercent = nil
        }
    }

    static func current() -> PowerSource {
        let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        return PowerSource(
            providingType: IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?,
            sources: sources.compactMap {
                IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
            }
        )
    }
}
