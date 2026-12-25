import Darwin
import Foundation
import MassKillGuardCore
import ProcessInformationCore
import System

/// An app that does nothing, with a program for its main process and one for a
/// helper.
///
/// What runs has no parent but `launchd`, so that it is nobody's own, and the
/// helper is not a child of the main process either.
private struct SampleApp {
    enum Part: String, CaseIterable {
        case main = "MacOS"
        case helper = "Helpers"
    }

    /// Tells it apart from everything else that runs.
    let mark = String(UUID().uuidString.prefix(6))

    private let directory: String

    /// - Parameter directory: Where the app is.
    init(in directory: String = workspace.path) throws {
        self.directory = directory
        for part in Part.allCases {
            let program = URL(filePath: self.program(part))
            try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(filePath: CommandLine.arguments[0]), to: program)
        }
    }

    var name: String {
        "Sample \(mark)"
    }

    var path: String {
        "\(directory)/\(name).app"
    }

    /// The name that `killall` and `pkill -x` know a program by.
    func programName(_ part: Part) -> String {
        "\(part)-\(mark)"
    }

    func program(_ part: Part) -> String {
        "\(path)/Contents/\(part.rawValue)/\(programName(part))"
    }

    /// The standard rules, with this app as the only one that is protected.
    func protectingPolicy(_ scope: ProtectedApp.Scope = .mainProcess) -> KillPolicy {
        KillPolicy(protectedApps: [ProtectedApp(path: FilePath(path), scope: scope)])
    }

    /// Starts one of the programs.
    ///
    /// - Parameter name: What its own arguments say that it is called.
    func start(_ part: Part, calledAs name: String? = nil) throws -> pid_t {
        let program = program(part)
        // The shell ends at once and leaves its child to launchd.
        let output = try shell("exec -a '\(name ?? program)' '\(program)' target > /dev/null 2>&1 < /dev/null & echo $!").output
        guard let identifier = pid_t(output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw CheckFailure("\(program) did not start: \(output)")
        }
        let process = ProcessIdentifier(rawValue: identifier)
        func isReady() -> Bool {
            (try? process.executablePath())?.string == program && process.currentParent() == .launchd
        }
        for _ in 0 ..< 100 where !isReady() {
            usleep(20000)
        }
        try expect(isReady(), "\(program) did not start")
        return identifier
    }

    /// Ends the rest with a signal the guard does not care about.
    func end() {
        for process in (try? ProcessSnapshot.current())?.processes.map(\.self) ?? []
            where process.executablePath?.string.hasPrefix(path + "/") == true {
            kill(process.identifier.rawValue, SIGUSR1)
        }
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// Whether a process is still there after it had a moment to end.
private func isRunning(_ process: pid_t) -> Bool {
    usleep(200_000)
    return kill(process, 0) == 0
}

/// Expects a command to say that a signal was not allowed. Its status does not
/// tell: the `kill` of the shell is content when one of several got through.
private func expectRefused(_ script: String) throws {
    let result = try shell(script)
    try expect(result.output.contains("Operation not permitted"), "\(script) ended with \(result.status): \(result.output)")
}

private func outcomes(of events: [[String: Any]]) -> [String?] {
    events.map { $0["outcome"] as? String }
}

/// Expects an event to say that an app was spared, and nothing about others.
private func expectIsAbout(_ app: SampleApp, _ event: [String: Any]?, layer: String = "signal", processCount: Int = 1) throws {
    try expectEqual(event?["outcome"] as? String, "stopped", "the outcome in the log")
    try expectEqual(event?["layer"] as? String, layer, "the layer in the log")
    try expectEqual(event?["reason"] as? String, "protectedProgram(\(app.path))", "the reason in the log")
    try expectEqual(event?["programs"] as? [String: Int], [app.path: processCount], "programs in the log")
}

let protectionChecks: [Check] = [
    Check(name: "protection: a kill does not reach a protected app, although signals are only recorded") { program in
        let app = try SampleApp()
        defer { app.end() }
        let main = try app.start(.main)
        let guardian = try Guard(program: program, policy: app.protectingPolicy())
        try expectRefused("kill \(main)")
        try expectRefused("/bin/kill -9 \(main)")
        try expect(isRunning(main), "the app has ended")
        try expectIsAbout(app, guardian.events(atLeast: 1).first)
        let status = try guardian.command("status").output
        try expect(status.contains("signals: observing, except to what is protected\n"), "status says \(status)")
    },
    Check(name: "protection: the helpers of an app can be ended, unless all of it is protected") { program in
        let app = try SampleApp()
        defer { app.end() }
        let (main, first) = try (app.start(.main), app.start(.helper))
        let guardian = try Guard(program: program, policy: app.protectingPolicy())
        try expectEqual(shell("kill \(first)").status, 0, "ending the helper")
        try expect(!isRunning(first), "the helper still runs")
        // It would be logged a moment later.
        sleep(2)
        try expectEqual(guardian.events().count, 0, "events about the helper")

        let second = try app.start(.helper)
        try guardian.apply(app.protectingPolicy(.allProcesses))
        try expectRefused("kill \(second)")
        try expectRefused("kill \(main)")
        try expect(isRunning(second) && isRunning(main), "a process of the app has ended")
        try expectEqual(guardian.events(atLeast: 1).first?["outcome"] as? String, "stopped", "the outcome in the log")
    },
    Check(name: "protection: pkill and killall do not start when they would hit a protected app") { program in
        let app = try SampleApp()
        defer { app.end() }
        let (main, helper) = try (app.start(.main), app.start(.helper))
        let guardian = try Guard(program: program, policy: app.protectingPolicy())
        try expect(run("/usr/bin/pkill", "-f", app.mark).wasKilled, "pkill was not stopped")
        try expect(run("/usr/bin/killall", app.programName(.main)).wasKilled, "killall was not stopped")
        try expect(isRunning(main) && isRunning(helper), "a process of the app has ended")
        let events = try guardian.events(atLeast: 2)
        // What it would have ended together with the app is a part of it.
        try expectIsAbout(app, events[0], layer: "launch", processCount: 2)
        try expectIsAbout(app, events[1], layer: "launch")

        try expectEqual(run("/usr/bin/killall", app.programName(.helper)).status, 0, "killall for the helper")
        try expect(!isRunning(helper), "the helper still runs")
        try expect(isRunning(main), "the app has ended")
        withExtendedLifetime(guardian) {}
    },
    Check(name: "protection: a kill does not reach a command that should never end") { program in
        let app = try SampleApp()
        defer { app.end() }
        // Both run the same program, and only one goes by the name.
        let server = try app.start(.main, calledAs: "/opt/sample/sample-server")
        let other = try app.start(.main)
        let guardian = try Guard(program: program, policy: KillPolicy(protectedCommands: [["sample-server", "target"]]))
        try expectEqual(shell("kill \(other)").status, 0, "ending the other one")
        try expectRefused("kill \(server)")
        try expect(isRunning(server), "the command has ended")
        try expect(!isRunning(other), "the other one still runs")
        try expectIsAbout(app, guardian.events(atLeast: 1).first)
    },
    Check(name: "protection: allowing lets one kill of a protected app through, although signals are only recorded") { program in
        let app = try SampleApp()
        defer { app.end() }
        let guardian = try Guard(program: program, policy: app.protectingPolicy())
        let first = try app.start(.main)
        try expectEqual(guardian.command("allow").status, 0, "allow")
        try expectEqual(shell("kill \(first)").status, 0, "the allowed kill")
        try expect(!isRunning(first), "the app still runs")
        // What comes at once would belong to the same kill.
        sleep(2)
        let second = try app.start(.main)
        try expectRefused("kill \(second)")
        try expect(isRunning(second), "the app has ended without a permission")
        try expectEqual(outcomes(of: guardian.events(atLeast: 2)), ["allowed", "stopped"], "the log")
    },
    Check(name: "protection: during a pause a protected app can be ended, and that uses up no permission") { program in
        let app = try SampleApp()
        defer { app.end() }
        let guardian = try Guard(program: program, policy: app.protectingPolicy())
        let first = try app.start(.main)
        try expectEqual(guardian.command("allow").status, 0, "allow")
        try expectEqual(guardian.command("pause").status, 0, "pause")
        try expectEqual(shell("kill \(first)").status, 0, "a kill during the pause")
        try expect(!isRunning(first), "the app still runs")
        // Otherwise the log could have the entries in another order.
        sleep(2)
        try expectEqual(guardian.command("resume").status, 0, "resume")
        let second = try app.start(.main)
        try expectEqual(shell("kill \(second)").status, 0, "the allowed kill")
        sleep(2)
        let third = try app.start(.main)
        try expectRefused("kill \(third)")
        try expect(isRunning(third), "the app has ended after the pause")
        try expectEqual(outcomes(of: guardian.events(atLeast: 3)), ["paused", "allowed", "stopped"], "the log")
    },
    Check(name: "protection: the main process of an app can end its other processes, and nobody else can") { program in
        let app = try SampleApp()
        defer { app.end() }
        let guardian = try Guard(program: program, policy: app.protectingPolicy(.allProcesses), enforcesSignals: true)
        let (first, second) = try (app.start(.helper), app.start(.helper))
        try expectEqual(run(app.program(.main), "end", "\(first)").status, 0, "the main process ends a helper")
        try expect(!isRunning(first), "the helper still runs")
        sleep(2)
        try expectEqual(guardian.events().count, 0, "events about the main process")
        try expectEqual(run(app.program(.helper), "end", "\(second)").status, EPERM, "a helper ends another one")
        try expect(isRunning(second), "a helper was ended by another one")
        try expectIsAbout(app, guardian.events(atLeast: 1).first)
    },
    Check(name: "protection: the main process of an app cannot end a protected app inside of it") { program in
        let outer = try SampleApp()
        defer { outer.end() }
        let inner = try SampleApp(in: "\(outer.path)/Contents/Applications")
        let (innerMain, outerHelper) = try (inner.start(.main), outer.start(.helper))
        let policy = KillPolicy(protectedApps: [
            ProtectedApp(path: FilePath(outer.path), scope: .allProcesses), ProtectedApp(path: FilePath(inner.path)),
        ])
        let guardian = try Guard(program: program, policy: policy, enforcesSignals: true)
        try expectEqual(run(outer.program(.main), "end", "\(outerHelper)").status, 0, "the outer app ends its helper")
        try expect(!isRunning(outerHelper), "the helper still runs")
        try expectEqual(run(outer.program(.main), "end", "\(innerMain)").status, EPERM, "the outer app ends the one inside")
        try expect(isRunning(innerMain), "the app inside has ended")
        let events = try guardian.events(atLeast: 1)
        try expectEqual(outcomes(of: events), ["stopped"], "the log")
        try expectEqual(events.first?["reason"] as? String, "protectedProgram(\(inner.path))", "the reason in the log")
    },
    Check(name: "protection: what the main process of an app ends still counts") { program in
        let app = try SampleApp()
        defer { app.end() }
        let guardian = try Guard(program: program, policy: app.protectingPolicy(.allProcesses), enforcesSignals: true)
        let helper = try app.start(.helper)
        let targets = try Targets(programCount: 8, count: 8)
        defer { try? targets.end() }
        let others = try targets.alive().map(\.identifier.rawValue)
        try expectEqual(run(app.program(.main), arguments: ["end"] + ([helper] + others).map { "\($0)" }).status, EPERM, "the last error")
        // The helper is the first of the four programs that end before it is too
        // much.
        try expect(!isRunning(helper), "the helper still runs")
        try expectEqual(targets.survivors().count, 5, "survivors")
        try expectEqual(outcomes(of: guardian.events(atLeast: 1)), ["stopped"], "the log")
    },
    Check(name: "protection: of several processes in one kill only the protected one is spared") { program in
        for enforcesSignals in [false, true] {
            let app = try SampleApp()
            defer { app.end() }
            let main = try app.start(.main)
            // One more program would be too much.
            let targets = try Targets(programCount: 4, count: 4)
            defer { try? targets.end() }
            let guardian = try Guard(program: program, policy: app.protectingPolicy(), enforcesSignals: enforcesSignals)
            let others = try targets.alive().map { "\($0.identifier)" }.joined(separator: " ")
            try expectRefused("kill \(main) \(others)")
            try expectEqual(targets.survivors().count, 0, "survivors besides the app")
            try expect(isRunning(main), "the app has ended")
            try expectIsAbout(app, guardian.events(atLeast: 1).first)
        }
    },
    Check(name: "protection: the log tells a spared app from what was only recorded") { program in
        let app = try SampleApp()
        defer { app.end() }
        let main = try app.start(.main)
        let targets = try Targets(programCount: 8, count: 16)
        defer { try? targets.end() }
        let guardian = try Guard(program: program, policy: app.protectingPolicy())
        var processes = try targets.alive().map(\.identifier.rawValue)
        processes.insert(main, at: 12)
        try shell("for p in \(processes.map { "\($0)" }.joined(separator: " ")); do kill $p; done")
        try expectEqual(targets.survivors().count, 0, "survivors besides the app")
        try expect(isRunning(main), "the app has ended")
        // Which of them comes first depends on when each was quiet.
        let events = try guardian.events(atLeast: 2)
        try expectEqual(outcomes(of: events).compactMap(\.self).sorted(), ["observed", "stopped"], "the log")
        try expectIsAbout(app, events.first { $0["outcome"] as? String == "stopped" })
        let recorded = events.first { $0["outcome"] as? String == "observed" }?["programs"] as? [String: Int] ?? [:]
        try expect(recorded.count == 8 && recorded[app.path] == nil, "recorded programs: \(recorded)")
    },
    Check(name: "protection: an app that was replaced while it is open is still protected") { program in
        let app = try SampleApp()
        defer { app.end() }
        let main = try app.start(.main)
        // It runs from another place after this, where `end` does not look.
        defer { kill(main, SIGUSR1) }
        let guardian = try Guard(program: program, policy: app.protectingPolicy())
        let earlierPath = "\(workspace.path)/Earlier \(app.mark).app"
        defer { try? FileManager.default.removeItem(atPath: earlierPath) }
        try FileManager.default.moveItem(atPath: app.path, toPath: earlierPath)
        try FileManager.default.copyItem(atPath: earlierPath, toPath: app.path)
        let path = try ProcessIdentifier(rawValue: main).executablePath().string
        try expect(path.hasPrefix(earlierPath + "/"), "the system tells \(path) for the old process")

        try expectRefused("kill \(main)")
        try expect(run("/usr/bin/killall", app.programName(.main)).wasKilled, "killall was not stopped")
        try expect(isRunning(main), "the app has ended")
        let events = try guardian.events(atLeast: 2)
        try expectEqual(outcomes(of: events), ["stopped", "stopped"], "the log")
        for event in events {
            try expectEqual(event["reason"] as? String, "protectedProgram(\(app.path))", "the reason in the log")
        }
    },
    Check(name: "protection: check says which app a command would be denied for") { program in
        let app = try SampleApp()
        defer { app.end() }
        let main = try app.start(.main)
        let guardian = try Guard(program: program, policy: app.protectingPolicy())
        // Everything after the name of the tool belongs to its command.
        let output = try run(program, "check", "--root", guardian.root.path, "killall", app.programName(.main)).output
        let lines = "would be denied: ends 1 processes of 1 programs\nbecause this is protected: \(app.path)\n"
        try expect(output.hasPrefix(lines), "check says \(output)")
        try expect(isRunning(main), "check has ended the app")
    },
    Check(name: "protection: status lists the protected apps") { program in
        let (first, second) = try (SampleApp(), SampleApp())
        defer {
            first.end()
            second.end()
        }
        let guardian = try Guard(program: program, policy: KillPolicy(protectedApps: [
            ProtectedApp(path: FilePath(first.path)), ProtectedApp(path: FilePath(second.path), scope: .allProcesses),
            ProtectedApp(path: FilePath("\(workspace.path)/Gone.app")),
        ]))
        let status = try guardian.command("status").output
        let line = "protected apps: \(first.name), \(second.name) (all processes), Gone (not there any more)\n"
        try expect(status.contains(line), "status says \(status)")
        try guardian.apply(KillPolicy())
        try expect(!guardian.command("status").output.contains("protected apps"), "status still lists apps")
    },
]
