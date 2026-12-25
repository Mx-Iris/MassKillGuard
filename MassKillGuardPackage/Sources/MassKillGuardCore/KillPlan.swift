public import ProcessInformationCore
import System

/// What a `pkill` or `killall` is about to do.
public struct KillPlan: Sendable {
    /// The processes it would really end, apart from the family of the
    /// command.
    public var targets: [KillTarget]

    /// Whether that may go ahead.
    public var verdict: Verdict

    /// Works out what `command` does when `process` runs it.
    ///
    /// - Returns: `nil` when the command would give up by itself.
    public init?(_ command: KillCommand, runBy process: ProcessIdentifier, in snapshot: ProcessSnapshot, policy: KillPolicy) {
        guard let picked = command.selection.processes(in: snapshot, pickedBy: process) else {
            return nil
        }
        let user = snapshot[process]?.effectiveUser ?? .root
        let family = Set(snapshot.lineage(of: process))
        let protectedAppIndex = ProtectedAppIndex(policy.protectedApps)
        targets = picked.compactMap { target in
            guard target.canBeSignalled(by: user),
                  !snapshot.ancestors(of: target.identifier).contains(where: { family.contains($0.identifier) }) else {
                return nil
            }
            // A program that was replaced while it runs has no path any more,
            // but ending it does the same harm.
            let path = target.executablePath ?? FilePath(target.arguments.first ?? target.shortName)
            return policy.target(
                target.identifier, executablePath: path, arguments: target.arguments, herdrPane: target.herdrPane,
                protectedAppIndex: protectedAppIndex
            )
        }
        verdict = policy.verdict(ending: targets)
    }
}

