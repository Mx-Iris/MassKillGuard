import Darwin
import Foundation

/// The outcomes in the log, once there are at least `count`.
private func outcomes(of guardian: Guard, atLeast count: Int) throws -> [String?] {
    try guardian.events(atLeast: count).map { $0["outcome"] as? String }
}

/// How many mass kills during a pause `status` counts. It looks at a whole week,
/// not only at what this guard has done.
private func pausedCount(in status: String) -> Int? {
    status.firstMatch(of: /(\d+) during a pause/).flatMap { Int($0.1) }
}

let pauseChecks: [Check] = [
    Check(name: "during a pause a pkill goes ahead, is logged once, and uses up no permission") { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        guard let earlierCount = try pausedCount(in: guardian.command("status").output) else {
            throw CheckFailure("status does not count what happened during a pause")
        }
        try expectEqual(guardian.command("allow").status, 0, "allow")
        try expectEqual(guardian.command("pause").status, 0, "pause")
        let first = try Targets(programCount: 6, count: 12)
        try expectEqual(run("/usr/bin/pkill", "-f", first.pattern).status, 0, "pkill during the pause")
        try expectEqual(first.survivors().count, 0, "survivors of the pause")
        // Its signals would be reported later than its launch.
        sleep(2)
        try expectEqual(outcomes(of: guardian, atLeast: 1), ["paused"], "the log")
        let status = try guardian.command("status").output
        try expect(status.contains("paused until") && pausedCount(in: status) == earlierCount + 1, "status says \(status)")
        try expect(guardian.command("log").output.contains("paused"), "the log does not show it")

        try expectEqual(guardian.command("resume").status, 0, "resume")
        try expect(!guardian.command("status").output.contains("paused until"), "status still shows the pause")
        let second = try Targets(programCount: 6, count: 12)
        try expectEqual(run("/usr/bin/pkill", "-f", second.pattern).status, 0, "the allowed pkill")
        let third = try Targets(programCount: 6, count: 12)
        defer { try? third.end() }
        try expect(run("/usr/bin/pkill", "-f", third.pattern).wasKilled, "a pkill after resuming was not stopped")
        try expectEqual(third.survivors().count, 12, "survivors after resuming")
        try expectEqual(outcomes(of: guardian, atLeast: 3), ["paused", "allowed", "stopped"], "the log")
    },
    Check(name: "after a pause has run out a pkill is stopped again") { program in
        let guardian = try Guard(program: program)
        let first = try Targets(programCount: 6, count: 12)
        let second = try Targets(programCount: 6, count: 12)
        defer { try? second.end() }
        try expectEqual(guardian.command("pause", "--for", "3").status, 0, "pause")
        try expectEqual(run("/usr/bin/pkill", "-f", first.pattern).status, 0, "pkill during the pause")
        sleep(3)
        try expect(run("/usr/bin/pkill", "-f", second.pattern).wasKilled, "a pkill after the pause was not stopped")
        try expectEqual(second.survivors().count, 12, "survivors")
        try expectEqual(outcomes(of: guardian, atLeast: 2), ["paused", "stopped"], "the log")
    },
    Check(name: "a pkill that has started during a pause can finish after it") { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        try expectEqual(guardian.command("pause", "--for", "2").status, 0, "pause")

        // It has been let through, but waits before it does anything.
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED))
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/pkill"), strdup("-f"), strdup(targets.pattern), nil]
        defer { arguments.forEach { free($0) } }
        var child: pid_t = 0
        try expectEqual(posix_spawn(&child, "/usr/bin/pkill", nil, &attributes, &arguments, nil), 0, "posix_spawn")
        sleep(2)
        let isOver = try !guardian.command("status").output.contains("paused until")
        let survivorCount = try targets.survivors().count
        kill(child, SIGCONT)
        var status: Int32 = 0
        waitpid(child, &status, 0)

        try expect(isOver, "the pause was not over yet")
        try expectEqual(survivorCount, 12, "survivors before it went on")
        try expectEqual(status, 0, "the status of pkill")
        try expectEqual(targets.survivors().count, 0, "survivors")
        try expectEqual(outcomes(of: guardian, atLeast: 1), ["paused"], "the log")
    },
    Check(name: "during a pause a loop with kill goes through and is logged once") { program in
        for enforcesSignals in [true, false] {
            let guardian = try Guard(program: program, enforcesSignals: enforcesSignals)
            let targets = try Targets(programCount: 8, count: 40)
            defer { try? targets.end() }
            try expectEqual(guardian.command("pause").status, 0, "pause")
            try shell("for p in $(pgrep -f \(targets.pattern)); do kill $p; done")
            try expectEqual(targets.survivors().count, 0, "survivors")
            // More than one entry would come within this time.
            sleep(2)
            let events = try guardian.events(atLeast: 1)
            try expectEqual(events.map { $0["outcome"] as? String }, ["paused"], "the log")
            try expectEqual(events[0]["layer"] as? String, "signal", "the layer in the log")
            try expectEqual((events[0]["programs"] as? [String: Int])?.count, 8, "programs in the log")
        }
    },
    Check(name: "a loop that outlasts a pause is stopped from then on, and the log has both") { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        let targets = try Targets(programCount: 8, count: 40)
        defer { try? targets.end() }
        try expectEqual(guardian.command("pause", "--for", "2").status, 0, "pause")
        try shell("for p in $(pgrep -f \(targets.pattern)); do kill $p; sleep 0.1; done")
        let survivorCount = try targets.survivors().count
        try expect(1 ..< 40 ~= survivorCount, "\(survivorCount) of 40 survived")
        // On a slow machine what was stopped can take a third entry.
        try expectEqual(Array(outcomes(of: guardian, atLeast: 2).prefix(2)), ["paused", "stopped"], "the log")
    },
    Check(name: "a pause goes on after the guard has crashed") { program in
        let guardian = try Guard(program: program)
        try expectEqual(guardian.command("pause").status, 0, "pause")
        try guardian.restart()
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        try expect(guardian.command("status").output.contains("paused until"), "status does not show the pause")
        try expectEqual(run("/usr/bin/pkill", "-f", targets.pattern).status, 0, "pkill after the restart")
        try expectEqual(targets.survivors().count, 0, "survivors")
        try expectEqual(outcomes(of: guardian, atLeast: 1), ["paused"], "the log")
    },
    Check(name: "only root can begin or end a pause, and an hour is the longest") { program in
        // Where the program is, an ordinary user may not be able to run it.
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let copy = workspace.appending(path: "mass-kill-guard").path
        try? FileManager.default.removeItem(atPath: copy)
        try FileManager.default.copyItem(atPath: program, toPath: copy)
        let guardian = try Guard(program: copy)
        func isPaused() throws -> Bool {
            try guardian.command("status").output.contains("paused until")
        }
        let attempt = try guardian.command("pause", user: "nobody")
        try expect(attempt.status != 0 && attempt.output.contains("needs root"), "an ordinary user got \(attempt)")
        for seconds in ["0", "3601"] {
            try expect(guardian.command("pause", "--for", seconds).status != 0, "a pause of \(seconds) seconds was accepted")
        }
        try expect(!isPaused(), "there is a pause")
        try expectEqual(guardian.command("pause", "--for", "3600").status, 0, "a pause of an hour")
        try expect(guardian.command("resume", user: "nobody").status != 0, "an ordinary user could resume")
        try expect(isPaused(), "the pause is gone")
    },
]
