import Foundation
import PowerHelperShared
import Security
import Testing
@testable import PowerHelperDaemon

@Suite(.timeLimit(.minutes(1)))
struct CallerCheckTests {

    @Test(arguments: [
        CodeRequirement.daemonCallers,
        CodeRequirement.helperUpdate,
        CodeRequirement.app("com.vm.PixelDancer.direct", signedBy: .developerID),
    ])
    func requirementIsValid(_ text: String) {
        var requirement: SecRequirement?
        #expect(SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess)
    }

    /// The test process is not one of the accepted apps.
    @Test func daemonRequirementRejectsOtherProcesses() async {
        #expect(await pingAnswer(requirement: CodeRequirement.daemonCallers) == nil)
    }

    /// Shows that the rejection above comes from the requirement.
    @Test func sameListenerAnswersWhenTheRequirementMatches() async throws {
        #expect(await pingAnswer(requirement: try ownDesignatedRequirement()) == "test-daemon")
    }

    /// The path a quit or crashed client takes: no disable call, the connection just goes.
    @Test func closingTheConnectionEndsTheOverride() async throws {
        let (writes, record) = AsyncStream.makeStream(of: Bool.self)
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sleepOverride = SleepOverride(
            marker: marker,
            pmset: Pmset(sleepStatus: { SleepStatus(pmsetOutput: "") }, setSleepDisabled: { record.yield($0) })
        )
        let delegate = XPCListenerDelegate {
            PowerHelperService(sleepOverride: sleepOverride, daemonName: "test-daemon")
        }
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        defer { listener.invalidate() }

        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: PowerHelperProtocol.self)
        connection.resume()
        let enabled = await withCheckedContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                continuation.resume(returning: false)
            } as? PowerHelperProtocol
            proxy?.enableSleepOverride { ok, _ in continuation.resume(returning: ok) }
        }
        #expect(enabled)
        connection.invalidate()

        var received: [Bool] = []
        for await value in writes {
            received.append(value)
            if received.count == 2 { break }
        }
        #expect(received == [true, false])
        withExtendedLifetime(delegate) {}
    }

    private func pingAnswer(requirement: String) async -> String? {
        let sleepOverride = SleepOverride(
            marker: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            pmset: Pmset(sleepStatus: { SleepStatus(pmsetOutput: "") }, setSleepDisabled: { _ in })
        )
        let delegate = XPCListenerDelegate {
            PowerHelperService(sleepOverride: sleepOverride, daemonName: "test-daemon")
        }
        let listener = NSXPCListener.anonymous()
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = delegate
        listener.resume()

        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: PowerHelperProtocol.self)
        connection.resume()
        defer {
            connection.invalidate()
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }

        return await withCheckedContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                continuation.resume(returning: nil)
            } as? PowerHelperProtocol
            proxy?.ping { _, name in continuation.resume(returning: name) }
        }
    }

    private func ownDesignatedRequirement() throws -> String {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        SecCodeCopySelf([], &code)
        SecCodeCopyStaticCode(try #require(code), [], &staticCode)
        SecCodeCopyDesignatedRequirement(try #require(staticCode), [], &requirement)
        SecRequirementCopyString(try #require(requirement), [], &text)
        return try #require(text) as String
    }
}
