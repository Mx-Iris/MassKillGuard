public import MassKillGuardCore
import System

/// How a verdict is explained to somebody at a terminal, in one line.
public enum VerdictText {
    /// Says why a kill is too much.
    ///
    /// - Parameter policy: The rules that led to the verdict.
    public static func explanation(of reason: Verdict.Reason, under policy: KillPolicy) -> String {
        switch reason {
        case .manyPrograms(let count): "because these are \(count) different programs, and \(policy.programLimit) are too many"
        case .severalAgentSessions(let count): "because \(count) agent sessions would end, and \(policy.agentSessionLimit) are too many"
        // Whoever makes an app chooses its name.
        case .protectedProgram(let program): "because this is protected: \(LoggedEvent.showingControlCharacters(in: program.path.string))"
        }
    }
}
