public import ProcessInformationCore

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
        let family = Family(of: process, parent: snapshot[process]?.parentIdentifier)
        targets = picked.compactMap { target in
            guard target.canBeSignalled(by: user),
                  !family.contains(ancestors: snapshot.ancestors(of: target.identifier).map(\.identifier)),
                  let path = target.executablePath else {
                return nil
            }
            return policy.target(
                target.identifier, executablePath: path, arguments: target.arguments, herdrPane: target.herdrPane
            )
        }
        verdict = policy.verdict(ending: targets)
    }
}

/// The processes that belong to whoever sends a signal: what it started, and
/// what its parent started. Ending those is tidying up.
public struct Family: Sendable {
    private var heads: Set<ProcessIdentifier>

    /// - Parameter parent: The parent of the sender. `launchd` is everybody's
    ///   parent in the end, so it does not make a family.
    public init(of sender: ProcessIdentifier, parent: ProcessIdentifier?) {
        heads = [sender]
        if let parent, parent.rawValue > 1 {
            heads.insert(parent)
        }
    }

    /// Whether a process with these ancestors belongs to the family.
    public func contains(ancestors: some Sequence<ProcessIdentifier>) -> Bool {
        ancestors.contains(where: heads.contains)
    }
}
