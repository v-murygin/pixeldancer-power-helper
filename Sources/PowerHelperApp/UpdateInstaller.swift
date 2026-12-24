//
//  UpdateInstaller.swift
//  PixelDancer Power Helper
//
//  Full-loop inline updater. Because the Helper GUI is not sandboxed it can:
//
//    1. Download the new DMG via URLSession.
//    2. Mount it silently with `hdiutil attach -nobrowse`.
//    3. Verify the new .app against `CodeRequirement.helperUpdate` (our
//       bundle identifier, signed with our Developer ID) and refuse a
//       version that is not newer than this one.
//    4. Atomically replace `/Applications/PixelDancer Power Helper.app`
//       (copy to a hidden temp dir next to it, swap, trash the old bundle).
//    5. Unmount the DMG and relaunch the new app, then quit ourselves.
//
//  The daemon (root LaunchDaemon) keeps running with its old binary in
//  memory. The relaunched app notices that and registers the service again,
//  see `ContentView.replaceStaleDaemon()`.
//

import AppKit
import Foundation
import PowerHelperShared

@MainActor
@Observable
final class UpdateInstaller {

    enum State: Equatable, Sendable {
        case idle
        case downloading(progress: Double)
        case installing       // mounting / verifying / swapping
        case relaunching
        case failed(String)
    }

    enum InstallError: LocalizedError {
        case mountFailed(String)
        case appNotFound
        case signatureInvalid(String)
        case notNewer(installed: String, offered: String)
        case replaceFailed(String)
        case relaunchFailed(String)

        var errorDescription: String? {
            switch self {
            case .mountFailed(let detail):
                return "Couldn't mount the DMG. \(detail)"
            case .appNotFound:
                return "Couldn't find PixelDancer Power Helper.app inside the DMG."
            case .signatureInvalid(let detail):
                return "New build's signature didn't verify. \(detail)"
            case .notNewer(let installed, let offered):
                return "Refusing to install v\(offered): it is not newer than the installed v\(installed)."
            case .replaceFailed(let detail):
                return "Couldn't replace the installed app. \(detail)"
            case .relaunchFailed(let detail):
                return "Update installed but relaunch failed. \(detail)"
            }
        }
    }

    private(set) var state: State = .idle

    private var task: URLSessionDownloadTask?

    /// Where the installed Helper lives. Hardcoded — DMG bundles the .app
    /// at the root and points users at /Applications, so this is also where
    /// the previous version is.
    nonisolated static let installedAppPath = "/Applications/PixelDancer Power Helper.app"

    func cancel() {
        task?.cancel()
        task = nil
        state = .idle
    }

    /// One-shot: download, verify, swap, relaunch.
    func downloadAndInstall(dmgURL: URL) {
        cancel()
        state = .downloading(progress: 0)

        let download = URLSession.shared.downloadTask(with: dmgURL) { [weak self] tmp, response, error in
            // URLSession deletes the file when this handler returns, so it has
            // to move here and not after the hop to the main actor.
            let download = Result { try Self.stageDownload(at: tmp, response: response, error: error) }
            Task { @MainActor in
                guard let self else { return }
                switch download {
                case .success(let dmgURL):
                    await self.runInstall(dmgURL: dmgURL)
                case .failure(let error):
                    self.state = .failed("Download failed: \(error.localizedDescription)")
                }
            }
        }

        let observation = download.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            Task { @MainActor in
                guard let self else { return }
                if case .downloading = self.state {
                    self.state = .downloading(progress: progress.fractionCompleted)
                }
            }
        }
        objc_setAssociatedObject(
            download,
            Unmanaged.passUnretained(self).toOpaque(),
            observation,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )

        task = download
        download.resume()
    }

    nonisolated static func stageDownload(at tmp: URL?, response: URLResponse?, error: Error?) throws -> URL {
        if let error { throw error }
        guard let tmp, (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let dmgURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PixelDancerPowerHelper-\(UUID().uuidString).dmg")
        try FileManager.default.moveItem(at: tmp, to: dmgURL)
        return dmgURL
    }

    private func runInstall(dmgURL: URL) async {
        state = .installing

        // Heavy lifting off the main actor so the UI keeps redrawing the
        // "Installing…" indicator.
        let result: Result<Void, Error> = await Task.detached {
            do {
                let mountPoint = try Self.mountDMG(at: dmgURL)
                defer {
                    _ = try? Self.unmountDMG(at: mountPoint)
                    try? FileManager.default.removeItem(at: dmgURL)
                }

                let newAppURL = try Self.findApp(in: mountPoint)
                try Self.verifyCodeSignature(at: newAppURL)
                try Self.verifyIsNewer(newAppURL)
                try Self.replaceInstalledApp(with: newAppURL)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .failure(let error):
            state = .failed(error.localizedDescription)
        case .success:
            state = .relaunching
            do {
                try await relaunchInstalledApp()
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - DMG handling

    nonisolated private static func mountDMG(at dmgURL: URL) throws -> URL {
        let mountPoint = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerHelperUpdate-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let result = try runCommand("/usr/bin/hdiutil", [
            "attach", "-nobrowse", "-readonly",
            "-mountpoint", mountPoint.path,
            dmgURL.path
        ])
        if result.status != 0 {
            throw InstallError.mountFailed(result.stderr.isEmpty ? "exit \(result.status)" : result.stderr)
        }
        return mountPoint
    }

    nonisolated private static func unmountDMG(at mountPoint: URL) throws {
        _ = try runCommand("/usr/bin/hdiutil", ["detach", "-force", mountPoint.path])
        try? FileManager.default.removeItem(at: mountPoint)
    }

    nonisolated private static func findApp(in mountPoint: URL) throws -> URL {
        let contents = try FileManager.default.contentsOfDirectory(
            at: mountPoint,
            includingPropertiesForKeys: nil
        )
        if let app = contents.first(where: {
            $0.pathExtension == "app" && $0.lastPathComponent.contains("Power Helper")
        }) {
            return app
        }
        throw InstallError.appNotFound
    }

    // MARK: - Update checks

    /// The Team ID that `codesign -d` prints is not proof: an ad-hoc signature
    /// can carry any value. The requirement checks the certificates.
    nonisolated static func verifyCodeSignature(at appURL: URL) throws {
        let result = try runCommand("/usr/bin/codesign", [
            "--verify", "--deep", "--strict", "-R", "=\(CodeRequirement.helperUpdate)", appURL.path
        ])
        if result.status != 0 {
            throw InstallError.signatureInvalid(result.stderr.isEmpty ? "exit \(result.status)" : result.stderr)
        }
    }

    /// An old release is signed correctly too, so the signature alone would
    /// let a replaced download bring back fixed bugs.
    nonisolated private static func verifyIsNewer(_ newAppURL: URL) throws {
        let key = "CFBundleShortVersionString"
        let installed = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "0.0.0"
        let offered = Bundle(url: newAppURL)?.object(forInfoDictionaryKey: key) as? String ?? "0.0.0"
        guard UpdateChecker.isOlder(installed: installed, than: offered) else {
            throw InstallError.notNewer(installed: installed, offered: offered)
        }
    }

    // MARK: - Install swap

    nonisolated private static func replaceInstalledApp(with newAppURL: URL) throws {
        let installed = URL(fileURLWithPath: installedAppPath)
        let parent = installed.deletingLastPathComponent()
        let suffix = UUID().uuidString.prefix(8)
        let stagedNew = parent.appendingPathComponent(".PixelDancer-Power-Helper.new-\(suffix).app")
        let backup = parent.appendingPathComponent(".PixelDancer-Power-Helper.old-\(suffix).app")

        // 1. Copy the new bundle from the DMG into /Applications under a
        //    hidden name. Copy (not move) — DMG mount is read-only.
        try? FileManager.default.removeItem(at: stagedNew)
        do {
            try FileManager.default.copyItem(at: newAppURL, to: stagedNew)
        } catch {
            throw InstallError.replaceFailed("copy into Applications: \(error.localizedDescription)")
        }

        // 2. Move the old bundle aside (if present).
        let existed = FileManager.default.fileExists(atPath: installed.path)
        if existed {
            do {
                try FileManager.default.moveItem(at: installed, to: backup)
            } catch {
                try? FileManager.default.removeItem(at: stagedNew)
                throw InstallError.replaceFailed("backup current app: \(error.localizedDescription)")
            }
        }

        // 3. Promote the new bundle into place.
        do {
            try FileManager.default.moveItem(at: stagedNew, to: installed)
        } catch {
            // Roll back: put the old one back, drop the staged copy.
            if existed {
                try? FileManager.default.moveItem(at: backup, to: installed)
            }
            try? FileManager.default.removeItem(at: stagedNew)
            throw InstallError.replaceFailed("promote new app: \(error.localizedDescription)")
        }

        // 4. Trash the previous bundle. We don't wait or error on this —
        //    if it sticks around as `.PixelDancer-Power-Helper.old-…app`
        //    Finder cleans it up later, and macOS won't launch a hidden
        //    bundle accidentally.
        if existed {
            try? FileManager.default.removeItem(at: backup)
        }
    }

    // MARK: - Relaunch

    private func relaunchInstalledApp() async throws {
        let installed = URL(fileURLWithPath: Self.installedAppPath)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false

        do {
            _ = try await NSWorkspace.shared.openApplication(at: installed, configuration: config)
        } catch {
            throw InstallError.relaunchFailed(error.localizedDescription)
        }

        // Give the new instance one runloop tick to come up, then bow out.
        // Quitting earlier sometimes races and macOS marks the new launch
        // as a "duplicate instance was already running" no-op.
        try? await Task.sleep(for: .milliseconds(800))
        NSApp.terminate(nil)
    }

    // MARK: - Process helper

    nonisolated private struct CommandResult: Sendable {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    nonisolated private static func runCommand(_ path: String, _ args: [String]) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        process.waitUntilExit()

        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return CommandResult(status: process.terminationStatus, stdout: out, stderr: err)
    }
}
