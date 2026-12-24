//
//  main.swift
//  PixelDancerPowerHelperDaemon
//
//  Privileged LaunchDaemon: runs as root, listens on a Mach service, exposes
//  the PowerHelperProtocol XPC interface. The sandboxed PixelDancer.app
//  connects by Mach service name and invokes pmset on our behalf.
//
//  Started by launchd via the embedded plist (installed via SMAppService by
//  the user-facing PixelDancerPowerHelper.app on first launch).
//

import Foundation
import IOKit.ps
import notify
import PowerHelperShared

// /var/db survives a reboot, as `disablesleep` does, and only root can write there.
let sleepOverride = SleepOverride(
    marker: URL(fileURLWithPath: "/var/db/\(kPixelDancerPowerHelperMachServiceName).sleep-override")
)
sleepOverride.recoverFromCrash()

// The signal and power handlers run off the main thread: Process.waitUntilExit
// spins the run loop there, and a nested handler would wait on the lock forever.
signal(SIGTERM, SIG_IGN)
let terminationSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
terminationSource.setEventHandler { sleepOverride.shutDown() }
terminationSource.resume()

var powerSourceToken: Int32 = 0
notify_register_dispatch(kIOPSNotifyAnyPowerSource, &powerSourceToken, .global()) { _ in
    sleepOverride.powerSourceChanged()
}

// Read once at start: after an update the Info.plist on disk is newer than this process.
let daemonName = pixelDancerPowerHelperDaemonName(
    build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
)

let delegate = XPCListenerDelegate {
    PowerHelperService(sleepOverride: sleepOverride, daemonName: daemonName)
}
let listener = NSXPCListener(machServiceName: kPixelDancerPowerHelperMachServiceName)
listener.setConnectionCodeSigningRequirement(CodeRequirement.daemonCallers)
listener.delegate = delegate
listener.resume()

logger.info("\(daemonName, privacy: .public) listening on \(kPixelDancerPowerHelperMachServiceName, privacy: .public)")

// Park the daemon main thread. launchd keeps the process alive; the XPC
// listener handles all real work on its own queues.
RunLoop.main.run()
