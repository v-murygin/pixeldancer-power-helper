//
//  Pmset.swift
//  PixelDancerPowerHelperDaemon
//

import Foundation

/// The two things the daemon does with `/usr/bin/pmset`. A value of closures,
/// so the tests can run without root and without touching the real setting.
struct Pmset {

    var sleepStatus: () throws -> SleepStatus
    var setSleepDisabled: (Bool) throws -> Void

    static let system = Pmset(
        sleepStatus: { SleepStatus(pmsetOutput: try run("/usr/bin/pmset", ["-g"])) },
        setSleepDisabled: { _ = try run("/usr/bin/pmset", ["-a", "disablesleep", $0 ? "1" : "0"]) }
    )

    /// Full path and fixed arguments: no shell, nothing taken from a client.
    static func run(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // Read before waiting: a full pipe blocks the child, which then never exits.
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CommandError(path: path, status: process.terminationStatus, output: output)
        }
        return output
    }

    struct CommandError: LocalizedError {
        let path: String
        let status: Int32
        let output: String

        var errorDescription: String? { "\(path) exited \(status): \(output)" }
    }
}

/// The `SleepDisabled` line of `pmset -g`. Without one, sleep is not disabled.
struct SleepStatus {

    let isDisabled: Bool
    let line: String

    init(pmsetOutput: String) {
        for line in pmsetOutput.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.first?.lowercased() == "sleepdisabled" {
                self.line = line.trimmingCharacters(in: .whitespaces)
                isDisabled = fields.last == "1"
                return
            }
        }
        line = ""
        isDisabled = false
    }
}
