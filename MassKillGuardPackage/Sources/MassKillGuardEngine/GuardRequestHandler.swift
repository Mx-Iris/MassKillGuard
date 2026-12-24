import Foundation
import MassKillGuardCore
import MassKillGuardInterface
import os

/// Does what apps ask for.
///
/// Everybody can connect, so nothing that comes in is to be trusted: it is
/// looked at first, then the password is asked for, and only then a file is
/// written.
final class GuardRequestHandler: NSObject, GuardServiceProtocol, Sendable {
    /// Settings with more bytes than this are nobody's settings.
    private static let largestConfiguration = 100_000

    private let configuration: ConfigurationStore
    private let passFile: Pass
    private let pauseFile: Pause
    private let gate: any AuthorizationVerifying
    private let build: String
    private let startDate = Date()
    private let isAskingForPassword = OSAllocatedUnfairLock(initialState: false)

    init(paths: GuardPaths, configuration: ConfigurationStore, build: String, gate: any AuthorizationVerifying) {
        self.configuration = configuration
        self.build = build
        self.gate = gate
        passFile = Pass(url: paths.pass)
        pauseFile = Pause(url: paths.pause)
    }

    var currentStatus: GuardStatus {
        GuardStatus(
            build: build, startDate: startDate, configuration: configuration.current, configurationProblem: configuration.problem,
            pausedUntil: pauseFile.endDate(), nextKillAllowedUntil: passFile.endDate()
        )
    }

    // MARK: - What everybody may

    func status(reply: @escaping @Sendable (Data) -> Void) {
        reply((try? GuardService.encode(currentStatus)) ?? Data())
    }

    func resume(reply: @escaping @Sendable ((any Error)?) -> Void) {
        do {
            try pauseFile.end()
            reply(nil)
        } catch {
            reply(Self.transferable(error))
        }
    }

    // MARK: - What needs the password

    func allowNextKill(within seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {
        guard 1 ... Int(Pass.longest) ~= seconds else {
            reply(GuardServiceError(.invalidRequest, "A permission can last from 1 to \(Int(Pass.longest)) seconds.").transferable)
            return
        }
        let prompt = "This lets one mass kill go ahead within \(Self.describe(seconds))."
        change(authorization, prompt: prompt, reply: reply) { [passFile] in
            try passFile.grant(until: Date(timeIntervalSinceNow: Double(seconds)))
        }
    }

    func pause(for seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {
        guard 1 ... Int(Pause.longest) ~= seconds else {
            reply(GuardServiceError(.invalidRequest, "A pause can last from 1 to \(Int(Pause.longest)) seconds.").transferable)
            return
        }
        change(authorization, prompt: "No mass kill is stopped for \(Self.describe(seconds)).", reply: reply) { [pauseFile] in
            try pauseFile.begin(until: Date(timeIntervalSinceNow: Double(seconds)))
        }
    }

    func apply(_ configuration: Data, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {
        guard configuration.count <= Self.largestConfiguration,
              let settings = try? GuardService.decode(GuardConfiguration.self, from: configuration) else {
            reply(GuardServiceError(.invalidRequest, "The settings cannot be understood.").transferable)
            return
        }
        if let problem = settings.problem {
            reply(GuardServiceError(.invalidRequest, problem).transferable)
            return
        }
        // Writing would fail too, but nobody should enter a password for that.
        if let problem = self.configuration.problem {
            reply(GuardServiceError(.failed, "Correct the file or delete it first. \(problem)").transferable)
            return
        }
        let prompt = Self.describeChanges(from: self.configuration.current, to: settings)
        change(authorization, prompt: prompt, reply: reply) { [store = self.configuration] in
            try store.update { $0 = settings }
        }
    }

    /// Asks for the password and then writes something.
    ///
    /// The user may take minutes, so this has a thread of its own. Meanwhile
    /// other requests that need the password are turned down: the system shows
    /// one dialog after the other, and whoever sees the second one cannot know
    /// where it comes from.
    private func change(
        _ authorization: Data, prompt: String, reply: @escaping @Sendable ((any Error)?) -> Void,
        write: @escaping @Sendable () throws -> Void
    ) {
        let isFree = isAskingForPassword.withLock { isAsking in
            defer { isAsking = true }
            return !isAsking
        }
        guard isFree else {
            reply(GuardServiceError(.busy, "Another request waits for the password already.").transferable)
            return
        }
        Thread.detachNewThread { [self] in
            var failure: NSError?
            do {
                try gate.verify(authorization, prompt: prompt, allowsInteraction: true)
                try write()
            } catch {
                failure = Self.transferable(error)
            }
            isAskingForPassword.withLock { $0 = false }
            reply(failure)
        }
    }

    // MARK: - Texts

    private static func transferable(_ error: any Error) -> NSError {
        let error = error as? GuardServiceError
            ?? GuardServiceError(.failed, (error as? InvalidConfiguration)?.description ?? error.localizedDescription)
        return error.transferable
    }

    private static func describe(_ seconds: Int) -> String {
        // The whole app is in English.
        let style = Duration.UnitsFormatStyle.units(allowed: [.hours, .minutes, .seconds], width: .wide)
        return Duration.seconds(seconds).formatted(style.locale(Locale(identifier: "en_US")))
    }

    /// What the settings turn into. The app that asks could show anything, so
    /// whoever enters the password reads it here.
    private static func describeChanges(from old: GuardConfiguration, to new: GuardConfiguration) -> String {
        func limit(_ number: Int, _ unit: String) -> String {
            number == 0 ? "no limit for \(unit)" : "stop at \(number) \(unit)"
        }
        let changes: [String?] = [
            old.signalMode == new.signalMode ? nil : new.signalMode == .enforce ? "stop other signals too" : "only record other signals",
            old.policy.programLimit == new.policy.programLimit ? nil : limit(new.policy.programLimit, "programs"),
            old.policy.agentSessionLimit == new.policy.agentSessionLimit ? nil : limit(new.policy.agentSessionLimit, "agent sessions"),
            old.policy.windowSeconds == new.policy.windowSeconds ? nil : "count signals within \(new.policy.windowSeconds) seconds",
            old.policy.agentProgramNames == new.policy.agentProgramNames ? nil : "other names of agents",
            old.policy.protectedCommands == new.policy.protectedCommands ? nil : "other protected commands",
        ]
        let text = changes.compactMap(\.self).joined(separator: ", ")
        return "This changes the settings: \(text.isEmpty ? "nothing is different" : text)."
    }
}
