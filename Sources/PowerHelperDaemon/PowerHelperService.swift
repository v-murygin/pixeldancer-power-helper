//
//  PowerHelperService.swift
//  PixelDancerPowerHelperDaemon
//
//  The XPC side: one service object per connection, so that the override
//  can end together with the connection that asked for it.
//

import Foundation
import os.log
import PowerHelperShared

let logger = Logger(subsystem: kPixelDancerPowerHelperMachServiceName, category: "main")

final class PowerHelperService: NSObject, PowerHelperProtocol {

    private let client = UUID()
    private let sleepOverride: SleepOverride
    private let daemonName: String

    init(sleepOverride: SleepOverride, daemonName: String) {
        self.sleepOverride = sleepOverride
        self.daemonName = daemonName
    }

    func ping(reply: @escaping (Int, String) -> Void) {
        reply(kPixelDancerPowerHelperProtocolVersion, daemonName)
    }

    func enableSleepOverride(reply: @escaping (Bool, String?) -> Void) {
        logger.info("enableSleepOverride()")
        perform(reply) { try sleepOverride.enable(for: client) }
    }

    func disableSleepOverride(reply: @escaping (Bool, String?) -> Void) {
        logger.info("disableSleepOverride()")
        perform(reply) { try sleepOverride.disable(for: client) }
    }

    func currentStatus(reply: @escaping (Bool, String) -> Void) {
        do {
            let status = try sleepOverride.status()
            reply(status.isDisabled, status.line)
        } catch {
            logger.error("currentStatus failed: \(error.localizedDescription, privacy: .public)")
            reply(false, error.localizedDescription)
        }
    }

    func connectionClosed() {
        sleepOverride.connectionClosed(client)
    }

    private func perform(_ reply: (Bool, String?) -> Void, _ action: () throws -> Void) {
        do {
            try action()
            reply(true, nil)
        } catch {
            logger.error("request failed: \(error.localizedDescription, privacy: .public)")
            reply(false, error.localizedDescription)
        }
    }
}

/// Exports a service for each connection. The caller check is the code signing
/// requirement set on the listener, which rejects other callers before this runs.
final class XPCListenerDelegate: NSObject, NSXPCListenerDelegate {

    private let makeService: () -> PowerHelperService

    init(makeService: @escaping () -> PowerHelperService) {
        self.makeService = makeService
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        let service = makeService()
        newConnection.exportedInterface = NSXPCInterface(with: PowerHelperProtocol.self)
        newConnection.exportedObject = service
        newConnection.invalidationHandler = { service.connectionClosed() }
        newConnection.resume()
        return true
    }
}
