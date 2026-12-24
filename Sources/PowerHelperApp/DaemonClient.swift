//
//  DaemonClient.swift
//  PixelDancerPowerHelper GUI
//
//  One short XPC connection per question to the daemon. The window never
//  enables the override, so its connections hold nothing open.
//

import Foundation
import PowerHelperShared

enum DaemonClient {

    struct Status: Sendable {
        let protocolVersion: Int
        let name: String
        let isSleepDisabled: Bool
    }

    /// `nil` when the daemon does not answer.
    static func status() async -> Status? {
        await ask { daemon, answer in
            daemon.ping { version, name in
                daemon.currentStatus { isSleepDisabled, _ in
                    answer(Status(protocolVersion: version, name: name, isSleepDisabled: isSleepDisabled))
                }
            }
        }
    }

    /// Returns whether the daemon confirmed that normal sleep is back.
    static func restoreNormalSleep() async -> Bool {
        await ask { daemon, answer in
            daemon.disableSleepOverride { ok, _ in answer(ok) }
        } ?? false
    }

    /// XPC may call the reply, the error handler or, with a stuck daemon,
    /// neither. The first of answer, error and timeout wins.
    private static func ask<Answer: Sendable>(
        _ question: (PowerHelperProtocol, @escaping @Sendable (Answer) -> Void) -> Void
    ) async -> Answer? {
        let (answers, continuation) = AsyncStream.makeStream(of: Answer.self)
        let connection = NSXPCConnection(
            machServiceName: kPixelDancerPowerHelperMachServiceName,
            options: .privileged
        )
        connection.remoteObjectInterface = NSXPCInterface(with: PowerHelperProtocol.self)
        connection.resume()
        defer { connection.invalidate() }

        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in continuation.finish() }
        guard let daemon = proxy as? PowerHelperProtocol else { return nil }
        question(daemon) { continuation.yield($0) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { continuation.finish() }

        return await answers.first { _ in true }
    }
}
