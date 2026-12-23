import EndpointSecurityEvents
import Foundation
import MassKillGuardCore
import os
import System

/// Decides about signals that end processes, whoever sends them.
struct SignalGuard: Sendable {
    let context: GuardContext

    func decide(_ request: EventMessage<SignalEvent>) async -> AuthorizationDecision {
        let sender = request.process
        let target = request.event.target
        guard DeadlySignal.numbers.contains(request.event.signal.rawValue),
              target.processIdentifier != sender.processIdentifier,
              !(sender.isPlatformBinary && SystemService.contains(sender.executable.path)),
              Self.mayEnd(target.auditToken, by: sender.auditToken) else {
            return .allow
        }
        // The parent only has a part in it within the same session: the shell of
        // a terminal has its own, and its parent holds all other shells too.
        let parent = sender.parentAuditToken.map(\.processIdentifier).flatMap { parent in
            parent.isInSession(of: sender.processIdentifier) ? parent : nil
        }
        guard !Family(of: sender.processIdentifier, parent: parent, isSameSession: true)
            .contains(ancestors: target.processIdentifier.currentAncestors()) else {
            return .allow
        }

        let configuration = context.configuration.current
        let arguments = ProcessArguments(of: target.processIdentifier)
        let killTarget = configuration.policy.target(
            target.processIdentifier, executablePath: target.executable.path, arguments: arguments?.arguments ?? [],
            herdrPane: arguments?.environmentValue(named: "HERDR_PANE_ID")
        )
        // A service that starts a program for somebody is not behind what the
        // program does.
        let sources = [sender.processIdentifier] + [parent].compactMap(\.self).filter { parent in
            parent.rawValue > 1 && (try? parent.executablePath()).map { !SystemService.contains($0) } ?? false
        }
        let (verdict, targets) = context.add(killTarget, from: sources, policy: configuration.policy)
        guard case .deny(let reason) = verdict else {
            return .allow
        }

        let isEnforcing = configuration.signalMode == .enforce
        if isEnforcing, context.pass.use() {
            sources.forEach(context.exempt)
            report(sender, sources: sources, targets: targets, reason: reason, outcome: .allowed)
            return .allow
        }
        report(sender, sources: sources, targets: targets, reason: reason, outcome: isEnforcing ? .stopped : .observed)
        return isEnforcing ? .deny : .allow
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
        guard context.bursts.add(targets, from: source) else {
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
            event.programs = await context.bursts.finish(source).countsByProgram
            context.report(event, source: source)
        }
    }
}

/// Collects the targets of sources that went too far until they are quiet.
final class SignalBursts: Sendable {
    private struct Burst {
        var targets: Set<KillTarget>
        let startTime = ContinuousClock.now
        var lastTime: ContinuousClock.Instant
    }

    private let bursts = OSAllocatedUnfairLock(initialState: [ProcessIdentifier: Burst]())
    private let quietTime = Duration.seconds(1)
    /// A source that never gives up is reported all the same, again and again.
    private let longestTime = Duration.seconds(5)

    /// - Returns: Whether this is the first of a series.
    func add(_ targets: [KillTarget], from source: ProcessIdentifier) -> Bool {
        bursts.withLock { bursts in
            let isFirst = bursts[source] == nil
            bursts[source, default: Burst(targets: [], lastTime: .now)].targets.formUnion(targets)
            bursts[source]?.lastTime = .now
            return isFirst
        }
    }

    /// Waits until the source is quiet and returns whom it aimed at.
    func finish(_ source: ProcessIdentifier) async -> [KillTarget] {
        while true {
            try? await Task.sleep(for: quietTime / 2)
            let targets: [KillTarget]? = bursts.withLock { [quietTime, longestTime] bursts in
                guard let burst = bursts[source], burst.lastTime.duration(to: .now) < quietTime,
                      burst.startTime.duration(to: .now) < longestTime else {
                    return Array(bursts.removeValue(forKey: source)?.targets ?? [])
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
