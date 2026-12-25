import Foundation
import MassKillGuardInterface
import os

/// The app that a request comes from. One for each connection.
final class RequestOrigin: Sendable {
    private let hasLeft = OSAllocatedUnfairLock(initialState: false)

    /// Whether the connection has ended. It never comes back.
    var isGone: Bool {
        hasLeft.withLock { $0 }
    }

    fileprivate func leave() {
        hasLeft.withLock { $0 = true }
    }
}

/// Does what apps ask for, for all connections together.
///
/// Everybody can connect, so nothing that comes in is to be trusted: it is
/// looked at first, then the password is asked for, and only then a file is
/// written.
final class GuardRequestHandler: Sendable {
    /// Settings with more bytes than this are nobody's settings.
    private static let largestConfiguration = 100_000

    /// How many password dialogs can be open, with those that nobody waits for
    /// any more. Each of them has a thread, and whoever connects again and again
    /// must not get any number of them.
    static let dialogLimit = 5

    private struct PasswordState {
        /// Whose request waits for the password, if one does.
        var origin: RequestOrigin?
        var dialogCount = 0
    }

    private let configuration: ConfigurationStore
    private let passFile: Pass
    private let pauseFile: Pause
    private let gate: any AuthorizationVerifying
    private let build: String
    private let startDate = Date()
    private let passwordState = OSAllocatedUnfairLock(initialState: PasswordState())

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

    /// Call this when the connection of an app has ended. A request of it that
    /// waits for the password comes to nothing, and others can ask from now on.
    func originHasGone(_ origin: RequestOrigin) {
        // In this order, so that a request that comes at the same time either
        // sees that the app is gone or is found here.
        origin.leave()
        passwordState.withLock { state in
            if state.origin === origin {
                state.origin = nil
            }
        }
    }

    // MARK: - What everybody may

    func resume(reply: @escaping @Sendable ((any Error)?) -> Void) {
        do {
            try pauseFile.end()
            reply(nil)
        } catch {
            reply(Self.transferable(error))
        }
    }

    // MARK: - What needs the password

    func allowNextKill(
        within seconds: Int, authorization: Data, from origin: RequestOrigin, reply: @escaping @Sendable ((any Error)?) -> Void
    ) {
        guard 1 ... Int(Pass.longest) ~= seconds else {
            reply(GuardServiceError(.invalidRequest, "A permission can last from 1 to \(Int(Pass.longest)) seconds.").transferable)
            return
        }
        let prompt = "This lets one mass kill go ahead within \(Self.describe(seconds)), or one kill of what is protected."
        change(authorization, prompt: prompt, from: origin, reply: reply) { [passFile] in
            try passFile.grant(until: Date(timeIntervalSinceNow: Double(seconds)))
        }
    }

    func pause(
        for seconds: Int, authorization: Data, from origin: RequestOrigin, reply: @escaping @Sendable ((any Error)?) -> Void
    ) {
        guard 1 ... Int(Pause.longest) ~= seconds else {
            reply(GuardServiceError(.invalidRequest, "A pause can last from 1 to \(Int(Pause.longest)) seconds.").transferable)
            return
        }
        let prompt = "No kill is stopped for \(Self.describe(seconds)), not even of what is protected."
        change(authorization, prompt: prompt, from: origin, reply: reply) { [pauseFile] in
            try pauseFile.begin(until: Date(timeIntervalSinceNow: Double(seconds)))
        }
    }

    func apply(
        _ configuration: Data, authorization: Data, from origin: RequestOrigin, reply: @escaping @Sendable ((any Error)?) -> Void
    ) {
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
        let described = self.configuration.current
        let prompt = SettingsChange(old: described, new: settings).description
        change(authorization, prompt: prompt, from: origin, reply: reply) { [store = self.configuration] in
            try store.update { current in
                // Otherwise this would undo what nobody was told about.
                guard current == described else {
                    throw GuardServiceError(
                        .failed, "The settings have changed while the password was entered, so they stay as they are now. Try again."
                    )
                }
                current = settings
            }
        }
    }

    /// Asks for the password and then writes something.
    ///
    /// The user may take minutes, so this has a thread of its own. Meanwhile
    /// other requests that need the password are turned down: the system shows
    /// one dialog after the other, and whoever sees the second one cannot know
    /// where it comes from.
    ///
    /// That ends when the app that has asked goes away. There is no way to close
    /// its dialog, so it can still be open when the next request brings up
    /// another one. A password that is entered in the old one does nothing.
    private func change(
        _ authorization: Data, prompt: String, from origin: RequestOrigin, reply: @escaping @Sendable ((any Error)?) -> Void,
        write: @escaping @Sendable () throws -> Void
    ) {
        let isFree = passwordState.withLock { state in
            guard state.origin == nil, state.dialogCount < Self.dialogLimit, !origin.isGone else {
                return false
            }
            state.origin = origin
            state.dialogCount += 1
            return true
        }
        guard isFree else {
            reply(GuardServiceError(.busy, "Another request waits for the password already.").transferable)
            return
        }
        Thread.detachNewThread { [self] in
            let verification = Result { try gate.verify(authorization, prompt: prompt, allowsInteraction: true) }
            let isWaiting = passwordState.withLock { state in
                state.dialogCount -= 1
                return state.origin === origin
            }
            var failure: NSError?
            do {
                try verification.get()
                guard isWaiting else {
                    throw GuardServiceError(.cancelled, "The app that has asked for this is gone.")
                }
                try write()
            } catch {
                failure = Self.transferable(error)
            }
            passwordState.withLock { state in
                // By now it can be the request of another app.
                if state.origin === origin {
                    state.origin = nil
                }
            }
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
}
