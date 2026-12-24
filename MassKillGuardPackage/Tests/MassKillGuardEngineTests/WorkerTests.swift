@testable import MassKillGuardEngine
import Testing

@Suite("Workers")
struct WorkerTests {
    @Test("a process that the guard starts to look at a command is one")
    func worker() {
        #expect(GuardEngine.isWorker(arguments: ["/Library/PrivilegedHelperTools/local.mass-kill-guard", "evaluate"]))
    }

    @Test("every other process goes on as usual", arguments: [
        [], ["evaluate"], ["mass-kill-guard"], ["mass-kill-guard", "daemon"], ["mass-kill-guard", "evaluate", "--help"],
        ["mass-kill-guard", "check", "evaluate"],
    ] as [[String]])
    func others(arguments: [String]) {
        #expect(!GuardEngine.isWorker(arguments: arguments))
    }
}
