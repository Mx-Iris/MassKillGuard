public import ProcessInformationCore

/// The targets that each source of signals has hit recently.
///
/// Signals come one by one, so whether they are too much only shows when they
/// are put together. Once a source has gone too far, everything new it aims at
/// is spared until it has been quiet for the length of the window.
///
/// A protected target is judged alone. It is always spared, so it does not count
/// towards what its source has ended.
public struct KillWindow: Sendable {
    /// Who a signal is put down to: the process that sends it and those that
    /// led to it, because a loop may start new programs for each target.
    public typealias Source = ProcessIdentifier

    private struct Activity {
        var hits: [ProcessIdentifier: (target: KillTarget, time: Double)] = [:]
        var lastTime: Double
        var isOverLimit = false
        /// Whether everything is let through, and whether that has begun.
        var isExempt = false
        var hasBegun = false

        func isForgotten(at time: Double, windowSeconds: Double) -> Bool {
            // An exempt command may need a moment before its first signal.
            time - lastTime > (isExempt && !hasBegun ? max(windowSeconds, KillWindow.startTime) : windowSeconds)
        }
    }

    /// Seconds an exempt source has until its first signal.
    private static let startTime = 60.0

    private var activities: [Source: Activity] = [:]

    /// Creates a window without any signals.
    public init() {}

    /// The number of sources that are remembered.
    public var sourceCount: Int {
        activities.count
    }

    /// Adds a signal and decides about it.
    ///
    /// - Parameters:
    ///   - target: The process the signal is sent to.
    ///   - sources: Whom the signal is put down to.
    ///   - time: The current time in seconds.
    /// - Returns: The verdict, and all targets of the source that went too far,
    ///   including this one.
    public mutating func verdict(
        adding target: KillTarget, from sources: [Source], at time: Double, policy: KillPolicy
    ) -> (verdict: Verdict, targets: [KillTarget]) {
        activities = activities.filter { !$0.value.isForgotten(at: time, windowSeconds: policy.windowSeconds) }
        if sources.contains(where: { activities[$0]?.isExempt == true }) {
            for source in sources {
                activities[source]?.lastTime = time
                activities[source]?.hasBegun = true
            }
            return (.allow, [target])
        }
        // Not remembered: other signals of the source are none the worse for it.
        if let protection = target.protection {
            return (.deny(.protectedProgram(protection)), [target])
        }

        var result: (verdict: Verdict, targets: [KillTarget]) = (.allow, [target])
        for source in sources {
            var activity = activities[source] ?? Activity(lastTime: time)
            activity.lastTime = time
            defer { activities[source] = activity }
            // A second signal to the same process does no further harm.
            guard activity.hits[target.process] == nil else {
                continue
            }
            let recent = activity.hits.values.filter { time - $0.time <= policy.windowSeconds }.map(\.target)
            let verdict = policy.verdict(ending: recent + [target])
            if verdict != .allow || activity.isOverLimit {
                activity.isOverLimit = true
                if result.verdict == .allow {
                    result = (verdict == .allow ? .deny(.manyPrograms(policy.programLimit)) : verdict, recent + [target])
                }
            }
        }
        if result.verdict == .allow {
            for source in sources {
                activities[source]?.hits[target.process] = (target, time)
            }
        }
        return result
    }

    /// Lets everything from a source through until it has been quiet for the
    /// length of the window.
    ///
    /// - Parameter hasBegun: Whether it is sending signals already. Otherwise it
    ///   gets some time until the first one.
    public mutating func exempt(_ source: Source, at time: Double, hasBegun: Bool = false) {
        activities[source] = Activity(lastTime: time, isExempt: true, hasBegun: hasBegun)
    }
}
