import Dispatch
import Foundation
import MassKillGuardCore
import MassKillGuardInterface
import os
import ProcessInformationCore

/// What both layers share.
final class GuardContext: Sendable {
    let configuration: ConfigurationStore
    let pass: Pass
    let pause: Pause
    let bursts = SignalBursts()

    private let log: EventLog
    private let passLock = OSAllocatedUnfairLock()
    private let notifier = UserNotifier()
    /// Everything that can wait until the decision is made, in order.
    private let reports = DispatchQueue(label: "MassKillGuard.reports")
    private let window = OSAllocatedUnfairLock(initialState: KillWindow())

    init(paths: GuardPaths) {
        configuration = ConfigurationStore(url: paths.configuration)
        pass = Pass(url: paths.pass)
        pause = Pause(url: paths.pause)
        log = EventLog(url: paths.log)
    }

    private static var now: Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }

    /// Puts a signal down to its sources and decides about it.
    func add(
        _ target: KillTarget, from sources: [ProcessIdentifier], policy: KillPolicy
    ) -> (verdict: Verdict, targets: [KillTarget]) {
        window.withLock { $0.verdict(adding: target, from: sources, at: Self.now, policy: policy) }
    }

    /// Uses up a permission for signals that go too far.
    ///
    /// Several signals can find out at the same time that they are too many.
    /// One of them gets the permission, and the others belong to the same kill.
    ///
    /// - Returns: Whether the signal may go ahead, and whether it is the one that
    ///   has used the permission.
    func usePass(for target: KillTarget, from sources: [ProcessIdentifier], policy: KillPolicy) -> (isAllowed: Bool, isFirst: Bool) {
        passLock.withLock {
            if add(target, from: sources, policy: policy).verdict == .allow {
                return (true, false)
            }
            guard pass.use() else {
                return (false, false)
            }
            for source in sources {
                window.withLock { $0.exempt(source, at: Self.now, hasBegun: true) }
            }
            return (true, true)
        }
    }

    /// Lets all signals of a process through until it is quiet.
    func exempt(_ source: ProcessIdentifier) {
        window.withLock { $0.exempt(source, at: Self.now) }
    }

    /// Writes an event down, and tells the user when something was stopped.
    /// Returns at once: whoever caused the event waits for the decision.
    func report(_ event: LoggedEvent, source: ProcessIdentifier) {
        reports.async { [log, notifier] in
            log.append(event)
            if event.outcome == .stopped {
                notifier.notify(about: event, source: event.herdrPane ?? "\(source)")
            }
        }
    }
}
