import Darwin
import Foundation
import MassKillGuardCore
import MassKillGuardEngine
import ProcessInformationCore
import System

/// Runs the checks and prints one line for each.
///
///     mass-kill-guard-checks <mass-kill-guard> [<part of a name>]
///     mass-kill-guard-checks --installed [<part of a name>]
///
/// The first form starts guards of its own, with files of their own. The second
/// one checks the system extension and the command line that are installed. It
/// uses their settings and puts them back afterwards.
///
/// They end processes for real, so this refuses to run outside a virtual
/// machine. A check that would end everything if the guard failed only runs
/// when the environment variable `ALLOWS_DANGEROUS_CHECKS` is set.
@main
struct MassKillGuardChecks {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let arguments = CommandLine.arguments
        if arguments.count == 2, arguments[1] == "target" {
            while true { pause() }
        }
        if arguments.count == 2, arguments[1] == "nothing" {
            exit(0)
        }
        if arguments.count > 2, arguments[1] == "end" {
            end(arguments.dropFirst(2).compactMap { pid_t($0) })
        }
        if arguments.count == 2, arguments[1] == "credential" {
            offerCredential()
        }
        if arguments.count == 4, arguments[1] == ServiceRequest.argument {
            ServiceRequest.send(arguments[2], authorization: arguments[3])
        }
        guard arguments.count >= 2, geteuid() == 0, isInVirtualMachine else {
            print("needs the path of mass-kill-guard or --installed, root, and a virtual machine")
            exit(2)
        }
        let program = InstalledGuard.isTested ? InstalledGuard.program : URL(filePath: arguments[1]).path
        guard InstalledExtension.isAtWork() == InstalledGuard.isTested else {
            print(InstalledGuard.isTested
                ? "the system extension is not at work, so there is nothing to check"
                : "the system extension is at work, so no other guard can start; check that one with --installed")
            exit(2)
        }
        endLeftovers()
        if InstalledGuard.isTested {
            do {
                try InstalledGuard.saveFiles()
            } catch {
                print("cannot save the settings: \(error)")
                exit(2)
            }
        }
        let filter = arguments.count > 2 ? arguments[2] : ""
        let allowsDanger = ProcessInfo.processInfo.environment["ALLOWS_DANGEROUS_CHECKS"] != nil
        let checks = selectionChecks + launchChecks + signalChecks + protectionChecks + pauseChecks
            + authorizationChecks + installedChecks
        let selected = checks.filter { filter.isEmpty || $0.name.contains(filter) }
        var passedCount = 0
        var failedCount = 0
        for check in selected {
            guard allowsDanger || !check.isDangerous else {
                print("SKIP  \(check.name)")
                continue
            }
            if let obstacle = check.obstacle {
                print("SKIP  \(check.name): \(obstacle)")
                continue
            }
            let start = Date()
            do {
                try check.body(program)
                passedCount += 1
                print("PASS  \(check.name) (\(Int(Date().timeIntervalSince(start) * 1000)) ms)")
            } catch {
                failedCount += 1
                print("FAIL  \(check.name): \(error)")
            }
        }
        try? FileManager.default.removeItem(at: workspace)
        if InstalledGuard.isTested {
            do {
                try InstalledGuard.restoreFiles()
            } catch {
                failedCount += 1
                print("FAIL  the settings are not put back: \(error)")
            }
        }
        print("\(passedCount) passed, \(failedCount) failed")
        exit(failedCount == 0 && passedCount > 0 ? 0 : 1)
    }

    /// Asks processes to end, for the checks in which it matters which program
    /// does that. The status is the last error, or 0.
    private static func end(_ processes: [pid_t]) -> Never {
        var status: Int32 = 0
        // Everything below that means more than one process.
        for process in processes where process > 1 && kill(process, SIGTERM) != 0 {
            status = errno
        }
        exit(status)
    }

    /// Ends what an interrupted run has left behind. A guard among it would
    /// still stop things.
    private static func endLeftovers() {
        for process in (try? ProcessSnapshot.current())?.processes.map(\.self) ?? [] where process.identifier != .current {
            let path = process.executablePath?.string ?? ""
            if path.contains("/mass-kill-guard-checks-") || path.hasSuffix("/mass-kill-guard-run/mass-kill-guard") {
                kill(process.identifier.rawValue, SIGUSR1)
            }
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: "/private/tmp")) ?? [] where name.hasPrefix("mass-kill-guard-checks-") {
            try? FileManager.default.removeItem(atPath: "/private/tmp/" + name)
        }
        usleep(300_000)
    }

    private static var isInVirtualMachine: Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 && value == 1
    }
}
