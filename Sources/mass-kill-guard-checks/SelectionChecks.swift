import Darwin
import Foundation
import MassKillGuardCore
import ProcessInformationCore
import System

/// Compares the guard's idea of a command with what the real tools list.
let selectionChecks: [Check] = [
    Check(name: "check lists what pgrep and killall list") { program in
        let user = try shell("stat -f %Su /dev/console").output.trimmingCharacters(in: .whitespacesAndNewlines)
        let targets = try Targets(programCount: 3, count: 6)
        defer { try? targets.end() }
        let common = [
            ["a"], ["-f", "a"], ["-x", "launchd"], ["-x", "launch"], ["-i", "FINDER"], ["-f", "System"], ["-f", "^/System/"],
            ["-f", "cat"], ["-f", "cat", "-u", user, "-n"], ["-u", user], ["-U", user], ["-u", "root"], ["-u", "0,\(user)"],
            ["-u", user, "a"], ["-u", user, "-f", "System"], ["-U", "0", "-f", "libexec"], ["-G", "wheel"], ["-G", "staff", "d"],
            ["-P", "1"], ["-P", "1", "d$"], ["-P", "0"], ["-P", "1,2", "s"], ["-g", "1"], ["-g", "0"], ["-t", "-"], ["-t", "-", "d"],
            ["-v", "a"], ["-v", "-f", "a"], ["-v", "-u", "root"], ["-v", "-x", "launchd"], ["-v", "-P", "1"], ["-a", "-f", "a"],
            ["-fi", "SYSTEM"], ["-fx", "/sbin/launchd"], ["-xf", "launchd"], ["-ix", "FINDER"], ["d$"], ["^s"], ["^s", "d$"],
            ["[0-9]"], ["a|b"], ["(log|note)d"], ["-f", " -"], ["-f", "."], ["."], ["-u\(user)"], ["-f", "--", "-"],
            ["-l", "a"], ["-f", targets.pattern], ["-f", targets.pattern + "/target-1"], ["target-"], ["-x", "target-2"],
        ]
        let killall = [
            ["-m", "."], ["-m", "d$"], ["-m", "^target"], ["target-0"], ["target-0", "target-1"], ["-u", user, "-m", "."],
            ["-u", user], ["-u", "root", "-m", "s"], ["-e", "-u", "root", "-m", "."], ["-c", "launchd", "launchd"], ["launchd"],
            ["-9", "Finder"], ["Finder", "-9"],
        ]
        var differences: [String] = []
        for (tool, sets) in [("pkill", common), ("killall", killall)] {
            for arguments in sets {
                func list() throws -> Set<Int32> {
                    let output = tool == "pkill"
                        // -l of pgrep prints names too.
                        ? try run("/usr/bin/pgrep", arguments: arguments.filter { $0 != "-l" }).output
                        : try run("/usr/bin/killall", arguments: ["-s"] + arguments).output
                    return Set(output.split(separator: "\n").compactMap { $0.split(separator: " ").last.flatMap { Int32($0) } })
                }
                // Processes come and go, so look before and after.
                let before = try list()
                let listed = try run(program, arguments: ["check", "--list", tool] + arguments).output
                let after = try list()
                let own = Set(listed.split(separator: "\n").compactMap { Int32($0) })
                // The tools list themselves out, and the process that waits for
                // them, so only the ones both runs agree on count.
                let missing = before.intersection(after).subtracting(own)
                // A process that is gone again came and went in between.
                let additional = own.subtracting(before.union(after)).filter { kill($0, 0) == 0 }
                if !missing.isEmpty || !additional.isEmpty {
                    let names = try (missing.union(additional)).sorted().prefix(4).map { try run("/bin/ps", "-o", "pid=,comm=", "-p", "\($0)").output.trimmingCharacters(in: .whitespacesAndNewlines) }
                    differences.append("\(tool) \(arguments.joined(separator: " ")): missing \(missing.count), additional \(additional.count) \(names)")
                }
            }
        }
        print("      compared \(common.count + killall.count) command lines")
        try expect(differences.isEmpty, "\n        " + differences.joined(separator: "\n        "))
    },
]
