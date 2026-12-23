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
        let parent = snapshot[process].flatMap { snapshot[$0.parentIdentifier] }
        let family = Family(
            of: process, parent: parent?.identifier, isSameSession: parent?.session == snapshot[process]?.session
        )
        targets = picked.compactMap { target in
            guard target.canBeSignalled(by: user),
                  !family.contains(ancestors: snapshot.ancestors(of: target.identifier).map(\.identifier)) else {
                return nil
            }
            // A program that was replaced while it runs has no path any more,
            // but ending it does the same harm.
            let path = target.executablePath ?? FilePath(target.arguments.first ?? target.shortName)
            return policy.target(
                target.identifier, executablePath: path, arguments: target.arguments, herdrPane: target.herdrPane
            )
        }
        verdict = policy.verdict(ending: targets)
    }
}

/// The processes that belong to whoever sends a signal: what it started, and
/// what its parent started. Ending those is tidying up.
///
/// The parent only counts in the same session. The shell of a terminal leads a
/// session of its own; its parent is the terminal, which has also started all
/// the other shells with everything in them.
public struct Family: Sendable {
    private var heads: Set<ProcessIdentifier>

    /// - Parameters:
    ///   - sender: The process that sends the signal.
    ///   - parent: Its parent. `launchd` is everybody's parent in the end, so it
    ///     does not make a family.
    ///   - isSameSession: Whether both belong to the same session.
    public init(of sender: ProcessIdentifier, parent: ProcessIdentifier?, isSameSession: Bool) {
        heads = [sender]
        if let parent, parent.rawValue > 1, isSameSession {
            heads.insert(parent)
        }
    }

    /// Whether a process with these ancestors belongs to the family.
    public func contains(ancestors: some Sequence<ProcessIdentifier>) -> Bool {
        ancestors.contains(where: heads.contains)
    }
}
