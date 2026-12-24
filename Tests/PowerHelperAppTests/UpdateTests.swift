import Foundation
import Testing
@testable import PowerHelperApp

struct UpdateTests {

    @Test(arguments: [("1.0.10", "1.0.11", true), ("1.0.11", "1.0.11", false), ("1.0.11", "1.0.9", false)])
    func onlyANewerVersionCounts(installed: String, offered: String, isUpdate: Bool) {
        #expect(UpdateChecker.isOlder(installed: installed, than: offered) == isUpdate)
    }

    @Test func downloadIsMovedBeforeTheHandlerReturns() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("dmg".utf8).write(to: tmp)
        let ok = HTTPURLResponse(url: tmp, statusCode: 200, httpVersion: nil, headerFields: nil)

        let staged = try UpdateInstaller.stageDownload(at: tmp, response: ok, error: nil)
        defer { try? FileManager.default.removeItem(at: staged) }
        #expect(try Data(contentsOf: staged) == Data("dmg".utf8))
        #expect(!FileManager.default.fileExists(atPath: tmp.path))
    }

    @Test func serverErrorIsNotStaged() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let notFound = HTTPURLResponse(url: tmp, statusCode: 404, httpVersion: nil, headerFields: nil)
        #expect(throws: URLError.self) {
            try UpdateInstaller.stageDownload(at: tmp, response: notFound, error: nil)
        }
    }

    /// An ad-hoc signature may claim our Team ID and bundle identifier.
    @Test func forgedAdHocSignatureIsRejected() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: macOS.appendingPathComponent("Fake").path)
        let info: NSDictionary = [
            "CFBundleIdentifier": "com.vm.PixelDancerPowerHelper",
            "CFBundleExecutable": "Fake",
            "CFBundlePackageType": "APPL",
        ]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))

        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["-f", "-s", "-", "--team-identifier", "S5W3985ZD8", app.path]
        try codesign.run()
        codesign.waitUntilExit()
        try #require(codesign.terminationStatus == 0)

        #expect(throws: UpdateInstaller.InstallError.self) {
            try UpdateInstaller.verifyCodeSignature(at: app)
        }
    }
}
