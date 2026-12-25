import Darwin
@testable import MassKillGuardCore
import ProcessInformationCore
import System
import TestingSupport
import Testing

@Suite("What is too much")
struct KillPolicyTests {
    private let policy = KillPolicy()

    @Test("everything in an app is one program, everything else its executable", arguments: [
        ("/Applications/Xcode.app/Contents/MacOS/Xcode", "/Applications/Xcode.app"),
        ("/Applications/Xcode.app/Contents/Applications/Instruments.app/Contents/MacOS/Instruments", "/Applications/Xcode.app"),
        ("/usr/bin/tail", "/usr/bin/tail"),
        ("/opt/my.app.tools/bin/x", "/opt/my.app.tools/bin/x"),
    ] as [(FilePath, FilePath)])
    func programs(executable: FilePath, program: FilePath) {
        #expect(ProgramIdentity(executablePath: executable).path == program)
    }

    @Test("any number of processes of a few programs may end")
    func fewPrograms() {
        let compilers = (0 ..< 100).map { KillTarget.fixture(ProcessIdentifier(rawValue: 100 + $0), "/usr/bin/swift-frontend") }
        let others = (0 ..< 3).map { KillTarget.fixture(ProcessIdentifier(rawValue: 300 + $0), FilePath("/usr/bin/tool-\($0)")) }
        #expect(policy.verdict(ending: compilers + others) == .allow)
        #expect(policy.verdict(ending: []) == .allow)
    }

    @Test("five different programs are too many")
    func manyPrograms() {
        let targets = (0 ..< 5).map { KillTarget.fixture(ProcessIdentifier(rawValue: 100 + $0), FilePath("/usr/bin/tool-\($0)")) }
        #expect(policy.verdict(ending: targets) == .deny(.manyPrograms(5)))
        #expect(policy.verdict(ending: targets.dropLast()) == .allow)
    }

    private func target(_ identifier: ProcessIdentifier, _ arguments: String..., pane: String? = nil) -> KillTarget {
        policy.target(identifier, executablePath: "/opt/bin/any", arguments: arguments, herdrPane: pane)
    }

    @Test("one conversation with an agent may end, two may not")
    func agentSessions() {
        let first = target(10, "/Users/someone/.local/bin/claude", "--resume", pane: "w1:p1")
        let sameSession = target(11, "claude", pane: "w1:p1")
        let second = target(12, "codex", pane: "w1:p2")
        #expect(policy.verdict(ending: [first, sameSession]) == .allow)
        #expect(policy.verdict(ending: [first, second]) == .deny(.severalAgentSessions(2)))
        // Without herdr every agent is a conversation of its own.
        #expect(policy.verdict(ending: [target(13, "claude"), target(14, "claude")]) == .deny(.severalAgentSessions(2)))
        #expect(policy.verdict(ending: [target(15, "claudette"), target(16, "claudette")]) == .allow)
    }

    @Test("a limit of zero turns a rule off")
    func disabledRules() {
        let policy = KillPolicy(programLimit: 0, agentSessionLimit: 0)
        let targets = (0 ..< 50).map { KillTarget.fixture(ProcessIdentifier(rawValue: 100 + $0), FilePath("/usr/bin/tool-\($0)")) }
        #expect(policy.verdict(ending: targets) == .allow)
        #expect(policy.verdict(ending: []) == .allow)
    }

    @Test("the server of herdr holds all sessions, a client does not")
    func herdrServer() {
        #expect(policy.verdict(ending: [target(10, "/opt/homebrew/bin/herdr", "server")]) != .allow)
        #expect(policy.verdict(ending: [target(10, "herdr")]) == .allow)
    }

    // MARK: - Protected apps

    private let xcode: FilePath = "/Applications/Xcode.app/Contents/MacOS/Xcode"
    private let compiler: FilePath = "/Applications/Xcode.app/Contents/Developer/usr/bin/swift-frontend"

    private func verdict(ending executablePaths: FilePath..., under policy: KillPolicy) -> Verdict {
        policy.verdict(ending: executablePaths.enumerated().map { index, path in
            policy.target(ProcessIdentifier(rawValue: pid_t(100 + index)), executablePath: path, arguments: [path.string], herdrPane: nil)
        })
    }

    @Test("one protected app among the targets is too much, whatever else there is")
    func protectedApp() {
        let policy = KillPolicy(protectedApps: [ProtectedApp(path: "/Applications/Xcode.app")])
        let denied = Verdict.deny(.protectedProgram(ProgramIdentity(executablePath: xcode)))
        #expect(verdict(ending: xcode, under: policy) == denied)
        #expect(verdict(ending: "/usr/bin/tail", compiler, xcode, under: policy) == denied)
        #expect(verdict(ending: "/usr/bin/tail", compiler, under: policy) == .allow)
        #expect(verdict(ending: xcode, under: KillPolicy()) == .allow)
    }

    @Test("the other processes of an app are only protected when that is asked for")
    func scopeOfProtectedApp() {
        let policy = KillPolicy(protectedApps: [ProtectedApp(path: "/Applications/Xcode.app", scope: .allProcesses)])
        #expect(verdict(ending: compiler, under: policy) != .allow)
        #expect(verdict(ending: "/Applications/Xcode-26.6.0.app/Contents/MacOS/Xcode", under: policy) == .allow)
    }

    @Test("an app inside of another one is named itself")
    func nameOfNestedApp() {
        let simulator: FilePath = "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app"
        let executable: FilePath = "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator"
        let policy = KillPolicy(protectedApps: [ProtectedApp(path: simulator)])
        guard case .deny(.protectedProgram(let program)) = verdict(ending: executable, under: policy) else {
            Issue.record("the app inside is not protected")
            return
        }
        #expect(program.path == simulator)
    }

    @Test("when an app and the one around it are both protected, the inner one is named")
    func innermostApp() {
        let simulator: FilePath = "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app"
        let executable: FilePath = "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator"
        let (outer, inner) = (ProtectedApp(path: "/Applications/Xcode.app", scope: .allProcesses), ProtectedApp(path: simulator))
        for apps in [[outer, inner], [inner, outer]] {
            let target = KillPolicy(protectedApps: apps).target(100, executablePath: executable, arguments: [], herdrPane: nil)
            #expect(target.protection?.path == simulator)
        }
    }
}

@Suite("What a command would do")
struct KillPlanTests {
    private func plan(_ others: [RunningProcess], user: UInt32 = 501, policy: KillPolicy = KillPolicy()) throws -> KillPlan {
        let snapshot = ProcessSnapshot([
            .fixture(1, "/sbin/launchd", parent: 0, user: 0),
            .fixture(10, "claude", pane: "w1:p1"),
            .fixture(11, "/bin/zsh", "-c", "script", parent: 10, user: user),
            .fixture(12, "pkill", parent: 11, user: user),
        ] + others)
        let command = try #require(KillCommand(tool: .pkill, arguments: ["-f", "tool"]))
        return try #require(KillPlan(command, runBy: 12, in: snapshot, policy: policy))
    }

    private func tools(parent: ProcessIdentifier, user: UInt32 = 501) -> [RunningProcess] {
        (0 ..< 8).map { .fixture(ProcessIdentifier(rawValue: 100 + $0), "/usr/bin/tool-\($0)", parent: parent, user: user) }
    }

    @Test("ending many programs of others is denied")
    func strangers() throws {
        #expect(try plan(tools(parent: 1)).verdict == .deny(.manyPrograms(8)))
    }

    @Test("a single protected app among a few others is too much")
    func protectedApp() throws {
        let app = RunningProcess.fixture(50, "/Applications/Some tool.app/Contents/MacOS/Some tool")
        let others = Array(tools(parent: 1).prefix(2))
        let policy = KillPolicy(protectedApps: [ProtectedApp(path: "/Applications/Some tool.app")])
        #expect(try plan(others + [app], policy: policy).verdict
            == .deny(.protectedProgram(ProgramIdentity(executablePath: "/Applications/Some tool.app/Contents/MacOS/Some tool"))))
        #expect(try plan(others, policy: policy).verdict == .allow)
        #expect(try plan(others + [app]).verdict == .allow)
    }

    @Test("ending what the same shell has started is tidying up")
    func family() throws {
        #expect(try plan(tools(parent: 11)).verdict == .allow)
        // Also what those have started.
        let make = RunningProcess.fixture(50, "/usr/bin/make", parent: 11)
        #expect(try plan([make] + tools(parent: 50)).targets.isEmpty)
        // Also what others in the same session have started.
        #expect(try plan(tools(parent: 10)).verdict == .allow)
    }

    @Test("a lineage ends with the session, but goes on behind sudo")
    func lineage() {
        let snapshot = ProcessSnapshot([
            .fixture(1, "/sbin/launchd", parent: 0, session: 1),
            .fixture(10, "herdr", "server", session: 10),
            .fixture(11, "-zsh", path: "/bin/zsh", parent: 10, session: 11),
            .fixture(12, "sudo", path: "/usr/bin/sudo", parent: 11, session: 11),
            // In a terminal sudo watches the command from a session of its own.
            .fixture(13, "sudo", path: "/usr/bin/sudo", parent: 12, session: 13),
            .fixture(14, "/bin/kill", parent: 13, session: 13),
        ])
        #expect(snapshot.lineage(of: 14) == [14, 13, 12, 11])
        #expect(snapshot.lineage(of: 11) == [11])
        #expect(snapshot.lineage(of: 10) == [10])
        #expect(snapshot.lineage(of: 99) == [99])
    }

    @Test("a program that was replaced while it runs still counts")
    func replacedPrograms() throws {
        var server = RunningProcess.fixture(50, "/opt/homebrew/bin/herdr", "server", "tool")
        server.executablePath = nil
        #expect(try plan([server]).verdict != .allow)
        let others = tools(parent: 1).map { tool in
            var tool = tool
            tool.executablePath = nil
            return tool
        }
        #expect(try plan(others).verdict == .deny(.manyPrograms(8)))
    }

    @Test("the parent of a shell somebody types in is not family")
    func interactiveShell() throws {
        let snapshot = ProcessSnapshot([
            .fixture(1, "/sbin/launchd", parent: 0, user: 0),
            .fixture(10, "herdr", "server"),
            // Runs in the place of the shell of a pane, and leads its session.
            .fixture(12, "pkill", parent: 10, session: 12),
        ] + tools(parent: 10))
        let command = try #require(KillCommand(tool: .pkill, arguments: ["-f", "tool"]))
        let plan = try #require(KillPlan(command, runBy: 12, in: snapshot, policy: KillPolicy()))
        #expect(plan.verdict == .deny(.manyPrograms(8)))
    }

    @Test("the oldest process alone is spared when it is the server of herdr")
    func oldestServer() throws {
        let snapshot = ProcessSnapshot([
            .fixture(1, "/sbin/launchd", parent: 0, user: 0), .fixture(12, "pkill", startTime: 9),
            .fixture(50, "/opt/homebrew/bin/herdr", "server", startTime: 1), .fixture(51, "/opt/homebrew/bin/herdr", startTime: 2),
        ])
        func verdict(_ arguments: String...) throws -> Verdict {
            let command = try #require(KillCommand(tool: .pkill, arguments: arguments))
            return try #require(KillPlan(command, runBy: 12, in: snapshot, policy: KillPolicy())).verdict
        }
        #expect(try verdict("-o", "herdr") != .allow)
        #expect(try verdict("-n", "herdr") == .allow)
    }

    @Test("launchd does not count, because nobody can end it")
    func launchd() throws {
        let four = Array(tools(parent: 1, user: 502).prefix(4))
        let snapshot = ProcessSnapshot([.fixture(1, "/sbin/launchd", parent: 0, user: 0), .fixture(12, "killall", user: 0)] + four)
        let command = try #require(KillCommand(tool: .killall, arguments: ["-m", "tool|launchd"]))
        #expect(KillPlan(command, runBy: 12, in: snapshot, policy: KillPolicy())?.verdict == .allow)
    }

    @Test("processes that the user cannot end do not count")
    func otherUsers() throws {
        #expect(try plan(tools(parent: 1, user: 0)).targets.isEmpty)
        #expect(try plan(tools(parent: 1, user: 502), user: 0).verdict == .deny(.manyPrograms(8)))
    }
}

extension RunningProcess {
    fileprivate static func fixture(_ identifier: ProcessIdentifier, _ program: String, pane: String) -> RunningProcess {
        .fixture(identifier, program, herdrPane: pane)
    }
}
