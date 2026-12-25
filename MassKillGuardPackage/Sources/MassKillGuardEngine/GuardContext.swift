import Dispatch
import Foundation
import FoundationToolbox
import MassKillGuardCore
import MassKillGuardInterface
import os
import ProcessInformationCore

/// What both layers share.
@Loggable(subsystem: "local.mass-kill-guard")
final class GuardContext: Sendable {
    let configuration: ConfigurationStore
    let pass: Pass
    let pause: Pause
    let bursts = SignalBursts()

    private let log: EventLog
    private let passLock = OSAllocatedUnfairLock()
    /// What was spared because it is protected is another matter than too many
    /// programs, and both can come from one source at the same time.
    private let protectionNotificationLimit = NotificationLimit()
    private let massKillNotificationLimit = NotificationLimit()
    private let service: GuardServiceHost?
    private let notify: @Sendable (LoggedEvent) -> Void
    /// Everything that can wait until the decision is made, in order.
    private let reports = DispatchQueue(label: "MassKillGuard.reports")
    private let window = OSAllocatedUnfairLock(initialState: KillWindow())

    /// - Parameters:
    ///   - service: Tells apps about events, if there is one.
    ///   - notify: Tells the user about an event when no app does.
    init(
        paths: GuardPaths, configuration: ConfigurationStore, service: GuardServiceHost? = nil,
        notify: @escaping @Sendable (LoggedEvent) -> Void = { UserNotifier.notify(about: $0) }
    ) {
        self.configuration = configuration
        self.service = service
        self.notify = notify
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
        let notificationLimit = event.protectedProgramName == nil ? massKillNotificationLimit : protectionNotificationLimit
        reports.async { [log, service, notify] in
            log.append(event)
            // Decided here for both ways, so that one source is not mentioned by
            // an app and by the guard.
            let shouldNotify = event.outcome == .stopped && notificationLimit.allows(event.herdrPane ?? "\(source)")
            guard let service else {
                if shouldNotify {
                    notify(event)
                }
                return
            }
            service.deliver(event, shouldNotify: shouldNotify) { isNotified in
                guard shouldNotify else {
                    return
                }
                if isNotified {
                    // Scripts/check-app.zsh reads this. `UserNotifier` says the same
                    // of itself.
                    #log(.default, "guard: notification by=app command=\(event.shortCommand, privacy: .public)")
                } else {
                    notify(event)
                }
            }
        }
    }
}
