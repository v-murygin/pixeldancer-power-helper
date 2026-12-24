//
//  SleepLeases.swift
//  PixelDancerPowerHelperDaemon
//
//  Bookkeeping of the connections that asked for the sleep override.
//

import Foundation

struct SleepLeases {

    enum Release {
        case stillHeldByOthers
        case last
        case notHeld
    }

    private var holders: Set<UUID> = []

    var isEmpty: Bool { holders.isEmpty }

    mutating func add(_ client: UUID) {
        holders.insert(client)
    }

    mutating func release(_ client: UUID) -> Release {
        guard holders.remove(client) != nil else { return .notHeld }
        return holders.isEmpty ? .last : .stillHeldByOthers
    }

    mutating func removeAll() {
        holders.removeAll()
    }
}
