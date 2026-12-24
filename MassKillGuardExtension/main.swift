import Foundation
import FoundationToolbox
import MassKillGuardEngine
import MassKillGuardInterface
import os

GuardEngine.runWorkerIfNeeded()
ExtensionProgram.run()

/// The guard as a system extension. The system starts it with the Mac, and again
/// when it has ended.
@Loggable(subsystem: "local.mass-kill-guard")
private enum ExtensionProgram {
    static func run() -> Never {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        do {
            let listener = NSXPCListener(machServiceName: GuardService.name)
            let engine = try GuardEngine(paths: GuardPaths(), listener: listener, build: build)
            #log(.default, "extension \(build, privacy: .public) is at work")
            withExtendedLifetime(engine) { dispatchMain() }
        } catch {
            // Nobody sees an output of an extension.
            #log(.fault, "extension \(build, privacy: .public) cannot guard: \(error, privacy: .public)")
            exit(1)
        }
    }
}
