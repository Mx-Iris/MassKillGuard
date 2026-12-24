import ArgumentParser
import MassKillGuardEngine

/// Does the work of a worker, which the guard starts as `mass-kill-guard evaluate`.
struct Evaluate: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: Evaluation.argument,
        abstract: "Works out what a command would do. The guard starts this.", shouldDisplay: false
    )

    func run() throws {
        do {
            try Evaluation.answerRequest()
        } catch is Evaluation.Failure {
            throw ExitCode(1)
        }
    }
}
