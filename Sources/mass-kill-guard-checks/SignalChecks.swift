import Darwin
import Foundation
import MassKillGuardCore
import ProcessInformationCore
import System

/// Runs `script` against forty targets of eight programs and expects at most
/// four programs to lose anybody.
private func checkIsStopped(_ program: String, user: String? = nil, _ script: (Targets) -> String) throws {
    let guardian = try Guard(program: program, enforcesSignals: true)
    let targets = try Targets(programCount: 8, count: 40, user: user)
    defer { try? targets.end() }
    try shell(script(targets))
    let survivors = try targets.survivors()
    try expect(survivors.count >= 36, "only \(survivors.count) of 40 survived")
    let event = try guardian.events(atLeast: 1).last
    try expectEqual(event?["layer"] as? String, "signal", "the layer in the log")
    try expectEqual(event?["outcome"] as? String, "stopped", "the outcome in the log")
    print("      \(survivors.count) of 40 survived, the log names \((event?["programs"] as? [String: Int])?.count ?? 0) programs")
}

let signalChecks: [Check] = [
    Check(name: "a loop with the kill of the shell is stopped") { program in
        try checkIsStopped(program) { "for p in $(pgrep -f \($0.pattern)); do kill $p; done" }
    },
    Check(name: "a loop that starts a kill for each process is stopped") { program in
        try checkIsStopped(program) { "for p in $(pgrep -f \($0.pattern)); do /bin/kill -9 $p; done" }
    },
    Check(name: "xargs is stopped, also with several processes") { program in
        try checkIsStopped(program) { "pgrep -f \($0.pattern) | xargs kill" }
        try checkIsStopped(program) { "pgrep -f \($0.pattern) | xargs -n1 -P8 /bin/kill" }
    },
    Check(name: "another language is stopped") { program in
        try checkIsStopped(program) { "perl -e 'kill 9, $_ for split /\\s+/, `pgrep -f \($0.pattern)`'" }
    },
    Check(name: "ending everything of a user is stopped") { program in
        try checkIsStopped(program, user: "nobody") { _ in "sudo -n -u nobody /bin/kill -TERM -1" }
    },
    Check(name: "a script can end what it has started") { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        let targets = try Targets(programCount: 8, count: 8)
        defer { try? targets.end() }
        let paths = try targets.alive().compactMap { $0.executablePath?.string }.sorted()
        let starts = paths.map { "\($0) target > /dev/null 2>&1 < /dev/null & children=\"$children $!\"" }.joined(separator: "\n")
        for ending in ["kill $children", "for p in $children; do /bin/kill $p; done"] {
            try shell("\(starts)\n sleep 0.3; \(ending); wait")
            try expectEqual(targets.survivors().count, 8, "processes after \(ending)")
        }
        try expectEqual(guardian.events().count, 0, "events")
    },
    Check(name: "observing writes down what enforcing would stop") { program in
        let guardian = try Guard(program: program)
        let targets = try Targets(programCount: 8, count: 40)
        try shell("for p in $(pgrep -f \(targets.pattern)); do kill $p; done")
        try expectEqual(targets.survivors().count, 0, "survivors")
        try expectEqual(guardian.events(atLeast: 1).map { $0["outcome"] as? String }, ["observed"], "the log")
        // The mode can change while the guard runs.
        try expectEqual(guardian.command("enforce").status, 0, "enforce")
        let more = try Targets(programCount: 8, count: 40)
        defer { try? more.end() }
        try shell("for p in $(pgrep -f \(more.pattern)); do kill $p; done")
        try expect(more.survivors().count >= 36, "enforcing had no effect")
        try expect(guardian.command("status").output.contains("signals: enforcing"), "status does not say so")
        try expect(guardian.command("log").output.contains("observed"), "the log does not show it")
    },
]
