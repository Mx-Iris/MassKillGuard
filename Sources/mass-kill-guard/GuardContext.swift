import Dispatch
import Foundation
import MassKillGuardCore
import os
import ProcessInformationCore

/// What both layers share.
final class GuardContext: Sendable {
    let configuration: ConfigurationStore
    let pass: Pass
    let bursts = SignalBursts()

    private let log: EventLog
    private let notifier = UserNotifier()
    /// Everything that can wait until the decision is made, in order.
    private let reports = DispatchQueue(label: "MassKillGuard.reports")
    private let window = OSAllocatedUnfairLock(initialState: KillWindow())

    init(paths: GuardPaths) {
        configuration = ConfigurationStore(url: paths.configuration)
        pass = Pass(url: paths.pass)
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

    /// Lets all signals of a process through until it is quiet.
    func exempt(_ source: ProcessIdentifier, hasBegun: Bool = false) {
        window.withLock { $0.exempt(source, at: Self.now, hasBegun: hasBegun) }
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

    /// Writes a line to the log of the service.
    func note(_ text: String) {
        reports.async {
            FileHandle.standardError.write(Data("\(Date().formatted(.iso8601)) \(text)\n".utf8))
        }
    }
}
