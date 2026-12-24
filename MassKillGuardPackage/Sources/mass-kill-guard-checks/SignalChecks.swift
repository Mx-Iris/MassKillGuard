import Darwin
import Foundation
import MassKillGuardCore
import ProcessInformationCore
import System

/// Runs `script` against forty targets of eight programs and expects at most
/// four programs to lose anybody.
private func checkIsStopped(_ program: String, user: String? = nil, survivorCount: Int = 36, _ script: (Targets) -> String) throws {
    let guardian = try Guard(program: program, enforcesSignals: true)
    let targets = try Targets(programCount: 8, count: 40, user: user)
    defer { try? targets.end() }
    let output = try shell(script(targets)).output
    let survivors = try targets.survivors()
    try expect(survivors.count >= survivorCount, "only \(survivors.count) of 40 survived")
    guard let event = try? guardian.events(atLeast: 1).last else {
        throw CheckFailure("nothing was logged, \(survivors.count) survived; the script says: \(output.prefix(300))")
    }
    try expectEqual(event["layer"] as? String, "signal", "the layer in the log")
    try expectEqual(event["outcome"] as? String, "stopped", "the outcome in the log")
    print("      \(survivors.count) of 40 survived, the log names \((event["programs"] as? [String: Int])?.count ?? 0) programs")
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
    Check(name: "sudo for each process does not help, also in a terminal") { program in
        try checkIsStopped(program) { "for p in $(pgrep -f \($0.pattern)); do sudo -n /bin/kill $p; done" }
        // In a terminal sudo runs the command in a session of its own.
        try checkIsStopped(program) {
            "script -q /dev/null /bin/bash -c 'for p in $(pgrep -f \($0.pattern)); do sudo -n /bin/kill $p; done'"
        }
    },
    Check(name: "an allowed kill with several processes at once goes through as a whole") { program in
        for _ in 0 ..< 3 {
            let guardian = try Guard(program: program, enforcesSignals: true)
            try expectEqual(guardian.command("allow").status, 0, "allow")
            let targets = try Targets(programCount: 8, count: 40)
            defer { try? targets.end() }
            try shell("pgrep -f \(targets.pattern) | xargs -n1 -P8 /bin/kill")
            try expectEqual(targets.survivors().count, 0, "survivors")
            try expectEqual(guardian.events(atLeast: 1).map { $0["outcome"] as? String }, ["allowed"], "the log")
        }
    },
    Check(name: "the interpreters of the system are stopped too") { program in
        try checkIsStopped(program) { "echo 'foreach p [exec pgrep -f \($0.pattern)] { catch { exec /bin/kill -9 $p } }' | /usr/bin/tclsh" }
        try checkIsStopped(program) { "/usr/bin/ruby -e '`pgrep -f \($0.pattern)`.split.each { |p| Process.kill(9, p.to_i) rescue nil }'" }
    },
    Check(name: "ending everything of a user is stopped") { program in
        // The kernel asks about all of them before it ends the first.
        try checkIsStopped(program, user: "nobody", survivorCount: 40) { _ in "sudo -n -u nobody /bin/kill -TERM -1" }
    },
    Check(name: "a script can end what it has started") { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        let targets = try Targets(programCount: 8, count: 8)
        defer { try? targets.end() }
        let paths = try targets.alive().compactMap { $0.executablePath?.string }.sorted()
        let starts = paths.map { "\($0) target > /dev/null 2>&1 < /dev/null & children=\"$children $!\"" }.joined(separator: "\n")
        for ending in ["kill $children", "for p in $children; do /bin/kill $p; done", "echo $children | xargs kill", "echo $children | xargs -n1 -P4 /bin/kill"] {
            try shell("\(starts)\n sleep 0.3; \(ending); wait")
            try expectEqual(targets.survivors().count, 8, "processes after \(ending)")
        }
        try expectEqual(guardian.events().count, 0, "events")
    },
    Check(name: "the shell of one terminal cannot end what runs in the others") { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        let targets = try Targets(programCount: 8, count: 8)
        defer { try? targets.end() }
        let paths = try targets.alive().compactMap { $0.executablePath?.string }.sorted()
        let starts = paths.map { "\($0) target > /dev/null 2>&1 < /dev/null & children=\"$children $!\"" }.joined(separator: "\n")
        // Like a terminal, this shell has started everything, and the one who
        // ends it leads a session of its own.
        try shell("\(starts)\n sleep 0.3; perl -MPOSIX -e 'POSIX::setsid(); kill 9, $_ for @ARGV' $children")
        try expectEqual(targets.survivors().count, 12, "survivors")
        withExtendedLifetime(guardian) {}
    },
    Check(name: "somebody who never gives up is reported all the same") { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        let targets = try Targets(programCount: 8, count: 40)
        defer { try? targets.end() }
        // The log is read while the loop goes on, by the shell that leads to it:
        // without that shell the signals would come from somebody else. For the
        // same reason the loop ends by itself: if it was killed, a `kill` on its
        // way would go on as a new source, which may end a few more.
        let end = workspace.appending(path: "end-of-loop").path
        defer { try? FileManager.default.removeItem(atPath: end) }
        let output = try shell("""
            (for i in $(seq 1 30); do pgrep -f \(targets.pattern) | xargs kill; [ -e '\(end)' ] && break; sleep 0.4; done) \
                > /dev/null 2>&1 < /dev/null &
            sleep 8; \(guardian.logCommand); touch '\(end)'; wait
            """).output
        try expect(output.contains("\"outcome\":\"stopped\""), "nothing was logged while it went on: \(output.prefix(200))")
        try expect(output.contains("\"workingDirectory\""), "the log does not say where")
        let survivorCount = try targets.survivors().count
        try expect(survivorCount >= 36, "only \(survivorCount) of 40 survived")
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
