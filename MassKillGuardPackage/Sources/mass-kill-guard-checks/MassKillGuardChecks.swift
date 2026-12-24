import Darwin
import Foundation
import MassKillGuardCore
import ProcessInformationCore
import System

/// Runs the checks and prints one line for each.
///
///     mass-kill-guard-checks <mass-kill-guard> [<part of a name>]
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
        if arguments.count == 2, arguments[1] == "credential" {
            offerCredential()
        }
        guard arguments.count >= 2, geteuid() == 0, isInVirtualMachine else {
            print("needs the path of mass-kill-guard, root, and a virtual machine")
            exit(2)
        }
        endLeftovers()
        let filter = arguments.count > 2 ? arguments[2] : ""
        let allowsDanger = ProcessInfo.processInfo.environment["ALLOWS_DANGEROUS_CHECKS"] != nil
        let checks = selectionChecks + launchChecks + signalChecks + pauseChecks + authorizationChecks
        let selected = checks.filter { filter.isEmpty || $0.name.contains(filter) }
        var passedCount = 0
        var failedCount = 0
        for check in selected {
            guard allowsDanger || !check.isDangerous else {
                print("SKIP  \(check.name)")
                continue
            }
            let start = Date()
            do {
                try check.body(URL(filePath: arguments[1]).path)
                passedCount += 1
                print("PASS  \(check.name) (\(Int(Date().timeIntervalSince(start) * 1000)) ms)")
            } catch {
                failedCount += 1
                print("FAIL  \(check.name): \(error)")
            }
        }
        try? FileManager.default.removeItem(at: workspace)
        print("\(passedCount) passed, \(failedCount) failed")
        exit(failedCount == 0 && passedCount > 0 ? 0 : 1)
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
