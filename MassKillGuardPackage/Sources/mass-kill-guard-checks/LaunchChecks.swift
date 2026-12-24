import Darwin
import Foundation
import MassKillGuardCore
import ProcessInformationCore
import System

let launchChecks: [Check] = [
    Check(name: "a pkill that hits six programs does not start, and nobody ends") { program in
        let guardian = try Guard(program: program)
        let targets = try Targets(programCount: 6, count: 60)
        defer { try? targets.end() }
        let result = try run("/usr/bin/pkill", "-f", targets.pattern)
        try expect(result.wasKilled, "pkill ended with \(result.status)")
        try expectEqual(targets.survivors().count, 60, "survivors")
        let event = try guardian.events(atLeast: 1).last
        try expectEqual(event?["outcome"] as? String, "stopped", "the outcome in the log")
        try expectEqual((event?["programs"] as? [String: Int])?.count, 6, "programs in the log")
        try expectEqual(event?["commandLine"] as? [String], ["/usr/bin/pkill", "-f", targets.pattern], "the command in the log")
    },
    Check(name: "a killall that hits six programs does not start") { program in
        let guardian = try Guard(program: program)
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        let result = try run("/usr/bin/killall", arguments: ["-9"] + (0 ..< 6).map { "target-\($0)" })
        try expect(result.wasKilled, "killall ended with \(result.status)")
        try expectEqual(targets.survivors().count, 12, "survivors")
        withExtendedLifetime(guardian) {}
    },
    Check(name: "forty processes of one program can be ended") { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        for (tool, arguments) in [("pkill", ["-f"]), ("killall", [])] {
            let targets = try Targets(programCount: 1, count: 40)
            try expectEqual(run("/usr/bin/\(tool)", arguments: arguments + [tool == "pkill" ? targets.pattern : "target-0"]).status, 0, tool)
            try expectEqual(targets.survivors().count, 0, "survivors of \(tool)")
        }
        try expectEqual(guardian.events().count, 0, "events")
    },
    Check(name: "several conversations with agents are spared, one is not") { program in
        let guardian = try Guard(program: program)
        // The name a program is given makes it an agent.
        func agents(_ panes: [String]) throws -> Targets {
            let targets = try Targets(programCount: 1, count: 1)
            let path = try targets.alive()[0].executablePath?.string ?? ""
            for pane in panes {
                try shell("HERDR_PANE_ID=\(pane) bash -c '(exec -a claude \(path) target > /dev/null 2>&1 < /dev/null &)'")
            }
            usleep(200_000)
            try expectEqual(targets.alive().count, panes.count + 1, "agents that started")
            return targets
        }
        let two = try agents(["w1:p1", "w1:p2"])
        try expect(run("/usr/bin/pkill", "-x", "claude").wasKilled, "two conversations could be ended")
        try expectEqual(two.survivors().count, 3, "survivors of two conversations")
        try two.end()
        usleep(200_000)
        let one = try agents(["w1:p1", "w1:p1"])
        try expectEqual(run("/usr/bin/pkill", "-x", "claude").status, 0, "ending one conversation")
        try expectEqual(one.survivors().count, 1, "survivors of one conversation")
        try one.end()
        withExtendedLifetime(guardian) {}
    },
    Check(name: "pgrep and harmless commands are left alone") { program in
        let guardian = try Guard(program: program)
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        try expectEqual(run("/usr/bin/pgrep", "-f", targets.pattern).output.split(separator: "\n").count, 12, "listed by pgrep")
        try expectEqual(run("/usr/bin/pkill", "-WINCH", "-f", targets.pattern).status, 0, "a harmless signal")
        try expectEqual(run("/usr/bin/pkill", "-n", "-f", targets.pattern).status, 0, "ending the newest")
        try expectEqual(targets.survivors().count, 11, "survivors")
        withExtendedLifetime(guardian) {}
    },
    Check(
        name: "without the guard everything goes ahead",
        subject: .ownGuard(because: "the system starts the extension again within seconds")
    ) { program in
        let guardian = try Guard(program: program)
        guardian.crash()
        let targets = try Targets(programCount: 6, count: 12)
        try expectEqual(run("/usr/bin/pkill", "-f", targets.pattern).status, 0, "pkill")
        try expectEqual(targets.survivors().count, 0, "survivors")
    },
    Check(name: "allowing lets exactly one mass kill through") { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        try expect(guardian.command("allow", user: "nobody").status != 0, "an ordinary user could allow")
        let first = try Targets(programCount: 8, count: 40)
        try expectEqual(guardian.command("allow").status, 0, "allow")
        try expectEqual(run("/usr/bin/pkill", "-f", first.pattern).status, 0, "the allowed pkill")
        try expectEqual(first.survivors().count, 0, "survivors of the allowed pkill")
        let second = try Targets(programCount: 8, count: 40)
        defer { try? second.end() }
        try expect(run("/usr/bin/pkill", "-f", second.pattern).wasKilled, "a second pkill was allowed")
        try expectEqual(second.survivors().count, 40, "survivors of the second pkill")
        try expectEqual(guardian.events(atLeast: 2).map { $0["outcome"] as? String }, ["allowed", "stopped"], "the log")

        // The same for a loop: it goes through as a whole, the next one does not.
        let third = try Targets(programCount: 8, count: 40)
        try expectEqual(guardian.command("allow").status, 0, "allow")
        try shell("for p in $(pgrep -f \(third.pattern)); do kill $p; done")
        try expectEqual(third.survivors().count, 0, "survivors of the allowed loop")
        sleep(2)
        try shell("for p in $(pgrep -f \(second.pattern)); do kill $p; done")
        try expect(second.survivors().count >= 36, "a second loop was allowed")
    },
    Check(name: "an expired permission is none") { program in
        let guardian = try Guard(program: program)
        try expectEqual(guardian.command("allow", "--for", "1").status, 0, "allow")
        sleep(2)
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        try expect(run("/usr/bin/pkill", "-f", targets.pattern).wasKilled, "the permission was still good")
    },
    Check(name: "patterns that take gigabytes or hours do not hold up anybody else") { program in
        let guardian = try Guard(program: program)
        let long = String(repeating: "a", count: 200_000)
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        // Too much memory, too much for an estimate, and too much time.
        let patterns = [
            "((((a{255}){255}){255}){255})", String(repeating: "(", count: 4000) + "a" + String(repeating: ")", count: 4000) + "{255}",
            "[[:alpha:][]((((a{255}){255}){255}){255})[]]", "((a?){50}){9}b",
        ]
        // They are ended soon: the real pkill would go on with them.
        try shell("sleep 30 \(long) & " + patterns.map { "perl -e 'alarm 9; exec @ARGV' /usr/bin/pkill -f '\($0)' &" }.joined(separator: " ") + " true")
        let start = Date()
        for index in 0 ..< 10 {
            // A program that was never started before, so that the guard is asked.
            let path = workspace.appending(path: "fresh-\(index)").path
            try FileManager.default.copyItem(atPath: CommandLine.arguments[0], toPath: path)
            _ = try run(path, "nothing")
            usleep(300_000)
        }
        let time = Date().timeIntervalSince(start)
        try expect(time < 8, "ten launches took \(time) seconds")
        sleep(8)
        // And it still does its work.
        try expect(run("/usr/bin/pkill", "-f", targets.pattern).wasKilled, "pkill was not stopped afterwards")
        let memory = try guardian.memory()
        try expect(memory < 200_000_000, "the guard uses \(memory) bytes")
    },
    Check(name: "the user is told once about each source") { program in
        try expect(shell("stat -f %Su /dev/console").output != "root\n", "nobody is logged in")
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        // Quotes and backslashes must not become a part of the script: it would
        // not run, and nothing would be shown. So this one has a guard of its
        // own and comes first.
        let awkwardPattern = targets.pattern + #"|"x\\" & quit"#
        for patterns in [[awkwardPattern], [targets.pattern, targets.pattern]] {
            // The notification of an earlier check may still be on its way.
            sleep(3)
            let start = try shell("date '+%Y-%m-%d %H:%M:%S'").output.trimmingCharacters(in: .newlines)
            let guardian = try Guard(program: program, knowsNoSources: true)
            for pattern in patterns {
                try expect(run("/usr/bin/pkill", "-f", pattern).wasKilled, "pkill \(pattern) was not stopped")
            }
            sleep(4)
            let entries = try run(
                "/usr/bin/log", "show", "--start", start, "--style", "compact",
                // The app does it when it is connected and may, and otherwise the
                // guard, which does not have a name of its own there.
                "--predicate", "process == \"usernoted\" AND eventMessage BEGINSWITH \"Presenting\" "
                    + "AND (eventMessage CONTAINS \"ScriptEditor2\" OR eventMessage CONTAINS \"app:\\\"com.JH.MassKillGuard\\\"\")"
            ).output.split(separator: "\n").filter { $0.contains("Presenting") }
            try expectEqual(entries.count, 1, "notifications about \(patterns)")
            withExtendedLifetime(guardian) {}
        }
    },
    Check(name: "programs that were replaced while they run are spared too") { program in
        let guardian = try Guard(program: program)
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        try targets.deletePrograms()
        try expect(run("/usr/bin/pkill", "-f", targets.pattern).wasKilled, "pkill was not stopped")
        try expectEqual(targets.alive().count, 12, "survivors")
        withExtendedLifetime(guardian) {}
    },
    Check(
        name: "starting programs takes as long as before",
        subject: .ownGuard(because: "this compares with a Mac without a guard")
    ) { program in
        func launchTime() -> Double {
            // The fastest of several rounds is the least disturbed one.
            (0 ..< 6).map { _ in
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0 ..< 200 {
                    var child: pid_t = 0
                    var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
                    posix_spawn(&child, "/usr/bin/true", nil, nil, &arguments, nil)
                    waitpid(child, nil, 0)
                    free(arguments[0])
                }
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 200_000
            }.min() ?? 0
        }
        let before = launchTime()
        let guardian = try Guard(program: program)
        let after = launchTime()
        print("      one launch takes \(Int(before)) µs without and \(Int(after)) µs with the guard")
        try expect(after < before * 1.1, "launches take \(after / before) times as long")
        withExtendedLifetime(guardian) {}
    },
    Check(name: "the command of the accident ends nothing", isDangerous: true) { program in
        let user = try shell("stat -f %Su /dev/console").output.trimmingCharacters(in: .whitespacesAndNewlines)
        try expect(user != "root" && !user.isEmpty, "nobody is logged in")
        func applications() throws -> Set<String> {
            // Services of the system come and go by themselves, and the user
            // could not end them anyway.
            try Set(run("/bin/ps", "-x", "-U", user, "-o", "pid=,comm=").output.split(separator: "\n").map(String.init)
                .filter { $0.contains(".app/") || $0.hasSuffix("sh") })
        }
        let guardian = try Guard(program: program)
        let before = try applications()
        let result = try run("/usr/bin/sudo", "-n", "-u", user, "/usr/bin/pkill", "-f", "cat", "-u", user, "-n")
        try expectEqual(result.status, 128 + SIGKILL, "pkill")
        sleep(1)
        // Widgets and helpers end by themselves now and then.
        let missing = try before.subtracting(applications())
        try expect(missing.count <= before.count / 10, "gone: \(missing)")
        try expect(!missing.contains { $0.hasSuffix("/Finder") || $0.hasSuffix("/Dock") }, "gone: \(missing)")
        let event = try guardian.events(atLeast: 1).last
        let programs = event?["programs"] as? [String: Int] ?? [:]
        print("      it would have ended \(programs.values.reduce(0, +)) processes of \(programs.count) programs")
    },
]
