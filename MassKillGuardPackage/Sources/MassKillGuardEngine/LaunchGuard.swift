import EndpointSecurityEvents
import Foundation
import FoundationToolbox
import os
import MassKillGuardCore
import MassKillGuardInterface
import System

/// Decides whether `pkill` and `killall` may start.
@Loggable(subsystem: "local.mass-kill-guard")
struct LaunchGuard: Sendable {
    let context: GuardContext

    func decide(_ request: EventMessage<ExecEvent>) async -> AuthorizationDecision {
        let event = request.event
        guard let tool = Self.tool(startedBy: event) else {
            // The system remembers this per file and does not ask again.
            return Self.isToolFile(event.target.executable.path) ? .allow : .allow(cachesResult: true)
        }
        let arguments = event.arguments
        guard let command = KillCommand(tool: tool, arguments: Array(arguments.dropFirst())),
              DeadlySignal.numbers.contains(command.signalNumber) else {
            return .allow
        }
        let process = event.target.processIdentifier
        // When something cannot be worked out the command runs. The signals
        // are still looked at one by one.
        let request = Evaluation.Request(
            tool: tool.rawValue, arguments: Array(arguments.dropFirst()), process: process.rawValue,
            policy: context.configuration.current.policy
        )
        guard let answer = await EvaluationWorker.evaluate(request) else {
            // Whoever runs the command chooses how long it is.
            #log(.error, "cannot tell whom this would end: \(arguments.joined(separator: " ").prefix(500), privacy: .public)")
            return .allow
        }
        guard let reason = answer.reason else {
            return .allow
        }

        let isAllowed = context.pass.use()
        if isAllowed {
            context.exempt(process)
        }
        let logged = LoggedEvent(
            date: Date(), layer: .launch, outcome: isAllowed ? .allowed : .stopped, reason: reason,
            commandLine: arguments, user: event.target.auditToken.effectiveUserIdentifier.rawValue,
            workingDirectory: event.workingDirectory?.path.string,
            herdrPane: event.environmentValue(named: "HERDR_PANE_ID"),
            ancestors: answer.ancestors, programs: answer.programs
        )
        context.report(logged, source: answer.parent.map(ProcessIdentifier.init(rawValue:)) ?? process)
        return isAllowed ? .allow : .deny
    }

    /// `pgrep` is the same file as `pkill`, and either name can stand for it.
    private static func isToolFile(_ path: FilePath) -> Bool {
        ["/usr/bin/pkill", "/usr/bin/pgrep", "/usr/bin/killall"].contains(path.string)
    }

    private static func tool(startedBy event: ExecEvent) -> KillCommand.Tool? {
        let path = event.target.executable.path
        guard isToolFile(path) else {
            return nil
        }
        guard path.lastComponent != "killall" else {
            return .killall
        }
        // The file decides by the name it is called with what it is.
        let name = event.arguments.first.flatMap { FilePath($0).lastComponent }
        return name == "pgrep" ? nil : .pkill
    }
}

extension [KillTarget] {
    var countsByProgram: [String: Int] {
        Dictionary(map { ($0.program.description, 1) }, uniquingKeysWith: +)
    }
}
