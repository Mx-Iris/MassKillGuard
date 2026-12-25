import EndpointSecurityEvents
import Foundation
import MassKillGuardCore
import MassKillGuardInterface
import os
import System

/// Decides about signals that end processes, whoever sends them.
struct SignalGuard: Sendable {
    let context: GuardContext

    func decide(_ request: EventMessage<SignalEvent>) async -> AuthorizationDecision {
        let sender = request.process
        let target = request.event.target
        guard DeadlySignal.numbers.contains(request.event.signal.rawValue),
              target.processIdentifier != sender.processIdentifier, target.processIdentifier != .launchd,
              !Self.isTrusted(sender.executable.path, isPlatformBinary: sender.isPlatformBinary),
              Self.mayEnd(target.auditToken, by: sender.auditToken) else {
            return .allow
        }
        let lineage = sender.processIdentifier.currentLineage()
        guard !target.processIdentifier.currentAncestors().contains(where: Set(lineage).contains) else {
            return .allow
        }

        let configuration = context.configuration.current
        let arguments = ProcessArguments(of: target.processIdentifier)
        var killTarget = configuration.policy.target(
            target.processIdentifier, executablePath: target.executable.path, arguments: arguments?.arguments ?? [],
            herdrPane: arguments?.environmentValue(named: "HERDR_PANE_ID")
        )
        // An app may end its own helpers. They still count like any other target.
        if configuration.policy.isInternalSignal(from: sender.executable.path, to: target.executable.path) {
            killTarget.protection = nil
        }
        // A service that starts a program for somebody is not behind what the
        // program does.
        let sources = [sender.processIdentifier] + lineage.dropFirst().filter { ancestor in
            (try? ancestor.executablePath()).map { !SystemService.contains($0) } ?? true
        }
        let (verdict, targets) = context.add(killTarget, from: sources, policy: configuration.policy)
        guard case .deny(let reason) = verdict else {
            return .allow
        }

        // Unlike a permission, a pause is not for one kill as a whole: what goes
        // on after its end is stopped.
        if context.pause.endDate() != nil {
            report(sender, sources: sources, targets: targets, reason: reason, outcome: .paused)
            return .allow
        }
        // The mode is there because a number can be wrong about a kill that is
        // meant. Somebody has named what is protected, so there is no doubt.
        let isEnforcing = configuration.signalMode == .enforce || killTarget.isProtected
        if isEnforcing {
            let (isAllowed, isFirst) = context.usePass(for: killTarget, from: sources, policy: configuration.policy)
            if isFirst {
                report(sender, sources: sources, targets: targets, reason: reason, outcome: .allowed)
            }
            if isAllowed {
                return .allow
            }
        }
        report(sender, sources: sources, targets: targets, reason: reason, outcome: isEnforcing ? .stopped : .observed)
        return isEnforcing ? .deny : .allow
    }

    /// Whether a program ends others as a part of its work, or because somebody
    /// has picked them on the screen.
    ///
    /// - Parameter isPlatformBinary: Whether the program is one of the system. The
    ///   path alone does not tell that.
    static func isTrusted(_ executablePath: FilePath, isPlatformBinary: Bool) -> Bool {
        isPlatformBinary && (SystemService.contains(executablePath) || ActivityMonitor.contains(executablePath))
    }

    /// Whether the kernel would let the signal through at all.
    private static func mayEnd(_ target: AuditToken, by sender: AuditToken) -> Bool {
        let user = sender.effectiveUserIdentifier
        return user == .root || user == target.realUserIdentifier || user == target.effectiveUserIdentifier
    }

    private func report(
        _ sender: SecurityProcess, sources: [ProcessIdentifier], targets: [KillTarget],
        reason: Verdict.Reason, outcome: LoggedEvent.Outcome
    ) {
        let source = sources.last ?? sender.processIdentifier
        let series = SignalBursts.Series(source: source, outcome: outcome, reason: reason)
        guard context.bursts.add(targets, to: series) else {
            return
        }
        let arguments = ProcessArguments(of: sender.processIdentifier)
        let ancestors = sender.processIdentifier.currentAncestors()
        let event = LoggedEvent(
            date: Date(), layer: .signal, outcome: outcome, reason: "\(reason)",
            commandLine: arguments?.arguments ?? [sender.executable.path.string],
            user: sender.auditToken.effectiveUserIdentifier.rawValue,
            workingDirectory: sender.processIdentifier.workingDirectory,
            herdrPane: arguments?.environmentValue(named: "HERDR_PANE_ID"),
            ancestors: ancestors.map { (try? $0.executablePath())?.string ?? "\($0)" }, programs: [:]
        )
        // The rest of the signals follows at once, so wait for them and report
        // everything together.
        Task { [context] in
            var event = event
            event.programs = await context.bursts.finish(series).countsByProgram
            context.report(event, source: source)
        }
    }
}

/// Collects the targets of sources that went too far until they are quiet.
///
/// A pause can end while a source goes on. What is stopped from then on is
/// collected separately: otherwise nobody would hear that anything was stopped.
/// So is what was spared because it is protected: that it still runs is not true
/// of everything else that the source aimed at.
final class SignalBursts: Sendable {
    /// Signals that make up one event.
    struct Series: Hashable {
        var source: ProcessIdentifier
        var outcome: LoggedEvent.Outcome
        var isAboutProtection: Bool

        init(source: ProcessIdentifier, outcome: LoggedEvent.Outcome, reason: Verdict.Reason) {
            self.source = source
            self.outcome = outcome
            isAboutProtection = if case .protectedProgram = reason { true } else { false }
        }
    }

    private struct Burst {
        var targets: Set<KillTarget>
        let startTime = ContinuousClock.now
        var lastTime: ContinuousClock.Instant
    }

    private let bursts = OSAllocatedUnfairLock(initialState: [Series: Burst]())
    private let quietTime = Duration.seconds(1)
    /// A source that never gives up is reported all the same, again and again.
    private let longestTime = Duration.seconds(5)

    /// - Returns: Whether this is the first of a series.
    func add(_ targets: [KillTarget], to series: Series) -> Bool {
        bursts.withLock { bursts in
            let isFirst = bursts[series] == nil
            bursts[series, default: Burst(targets: [], lastTime: .now)].targets.formUnion(targets)
            bursts[series]?.lastTime = .now
            return isFirst
        }
    }

    /// Waits until the source is quiet and returns whom it aimed at.
    func finish(_ series: Series) async -> [KillTarget] {
        while true {
            try? await Task.sleep(for: quietTime / 2)
            let targets: [KillTarget]? = bursts.withLock { [quietTime, longestTime] bursts in
                guard let burst = bursts[series], burst.lastTime.duration(to: .now) < quietTime,
                      burst.startTime.duration(to: .now) < longestTime else {
                    return Array(bursts.removeValue(forKey: series)?.targets ?? [])
                }
                return nil
            }
            if let targets {
                return targets
            }
        }
    }
}

extension ProcessIdentifier {
    /// The directory the process works in.
    fileprivate var workingDirectory: String? {
        guard let information = try? information(.vnodePathInformation) else {
            return nil
        }
        let path = withUnsafeBytes(of: information.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }
}
