import Foundation
import MassKillGuardInterface
import os
import TestingSupport

/// Stands in for the extension, at a service that only this test knows.
final class FakeExtension: NSObject, NSXPCListenerDelegate, GuardServiceProtocol, Sendable {
    /// A request that needs the password, with the authorization that came along.
    enum ReceivedRequest: Equatable, Sendable {
        case allowNextKill(seconds: Int, authorization: Data)
        case pause(seconds: Int, authorization: Data)
        case apply(GuardConfiguration, authorization: Data)
    }

    private struct State: Sendable {
        var status: GuardStatus
        var isAnswering: Bool
        /// A question that is thrown away would tell the app that no answer comes.
        var questions: [@Sendable (Data) -> Void] = []
        var isAskingForPassword = false
        /// What waits for the password. Gets why it is not done, if it is not.
        var requests: [@Sendable (GuardServiceError?) -> Void] = []
    }

    let requests = Recorder<ReceivedRequest>()

    /// What the app has answered to events.
    let answers = Recorder<Bool>()
    private let state: OSAllocatedUnfairLock<State>
    /// Every connection that was ever opened.
    private let connections = OSAllocatedUnfairLock(uncheckedState: [NSXPCConnection]())
    private nonisolated(unsafe) let listener = NSXPCListener.anonymous()

    /// - Parameter isAnswering: When this is false, whoever connects has to wait
    ///   until `answer()`, as after a crash.
    init(status: GuardStatus = .fixture(), isAnswering: Bool = true) {
        state = OSAllocatedUnfairLock(initialState: State(status: status, isAnswering: isAnswering))
        super.init()
        listener.delegate = self
        listener.resume()
    }

    deinit {
        listener.invalidate()
    }

    /// Opens a connection for an app.
    func connection() -> NSXPCConnection {
        NSXPCConnection(listenerEndpoint: listener.endpoint)
    }

    /// Opens a connection to an extension that does not exist.
    static func missingConnection() -> NSXPCConnection {
        NSXPCConnection(machServiceName: "com.JH.MassKillGuard.NobodyOffersThis", options: .privileged)
    }

    /// Answers all who have waited, and everybody from now on.
    func answer() {
        let (questions, status) = state.withLock { state in
            defer { state.questions = [] }
            state.isAnswering = true
            return (state.questions, state.status)
        }
        questions.forEach { $0(Self.encode(status)) }
    }

    /// Lets every request wait from now on, as while the password dialog is open.
    func askForPassword() {
        state.withLock { $0.isAskingForPassword = true }
    }

    /// Closes the password dialog of all requests that wait.
    ///
    /// - Parameter failure: `nil` when the password was right.
    func finishRequests(with failure: GuardServiceError? = nil) {
        let requests = state.withLock { state in
            defer { state.requests = [] }
            return state.requests
        }
        requests.forEach { $0(failure) }
    }

    /// Ends all connections, as a crash does.
    func crash() {
        listener.invalidate()
        connections.withLockUnchecked { $0 }.forEach { $0.invalidate() }
    }

    /// How many connections were ever opened.
    var connectionCount: Int {
        connections.withLock { $0.count }
    }

    /// Tells whoever is connected about a status, whatever it is.
    func push(_ status: GuardStatus) throws {
        let data = try GuardService.encode(status)
        observers.forEach { $0.statusDidChange(data) }
    }

    func push(_ event: LoggedEvent, shouldNotify: Bool = true) throws {
        let data = try GuardService.encode(event)
        observers.forEach { observer in
            observer.eventDidOccur(data, shouldNotify: shouldNotify) { [answers] in answers.add($0) }
        }
    }

    private var observers: [any GuardObserverProtocol] {
        connections.withLockUnchecked { $0 }.compactMap { $0.remoteObjectProxyWithErrorHandler { _ in } as? any GuardObserverProtocol }
    }

    // MARK: - The service

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: (any GuardServiceProtocol).self)
        connection.exportedObject = self
        connection.remoteObjectInterface = NSXPCInterface(with: (any GuardObserverProtocol).self)
        connections.withLockUnchecked { $0.append(connection) }
        connection.resume()
        return true
    }

    func status(reply: @escaping @Sendable (Data) -> Void) {
        let status: GuardStatus? = state.withLock { state in
            guard state.isAnswering else {
                state.questions.append(reply)
                return nil
            }
            return state.status
        }
        if let status {
            reply(Self.encode(status))
        }
    }

    private static func encode(_ status: GuardStatus) -> Data {
        (try? GuardService.encode(status)) ?? Data()
    }

    func resume(reply: @escaping @Sendable ((any Error)?) -> Void) {
        reply(GuardServiceError(.failed, "The disk is full.").transferable)
    }

    func allowNextKill(within seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {
        take(in: .allowNextKill(seconds: seconds, authorization: authorization), reply: reply) { status in
            status.nextKillAllowedUntil = ModelFixture.start + Double(seconds)
        }
    }

    func pause(for seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {
        take(in: .pause(seconds: seconds, authorization: authorization), reply: reply) { status in
            status.pausedUntil = ModelFixture.start + Double(seconds)
        }
    }

    func apply(_ configuration: Data, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {
        guard let configuration = try? GuardService.decode(GuardConfiguration.self, from: configuration) else {
            reply(GuardServiceError(.invalidRequest, "The settings cannot be understood.").transferable)
            return
        }
        take(in: .apply(configuration, authorization: authorization), reply: reply) { $0.configuration = configuration }
    }

    /// - Parameter change: What the request does once the password was right. Nobody
    ///   is told but whoever asks for the status.
    private func take(
        in request: ReceivedRequest, reply: @escaping @Sendable ((any Error)?) -> Void,
        change: @escaping @Sendable (inout GuardStatus) -> Void
    ) {
        requests.add(request)
        let finish: @Sendable (GuardServiceError?) -> Void = { [state] failure in
            if failure == nil {
                state.withLock { state in
                    change(&state.status)
                    state.status.revision += 1
                }
            }
            reply(failure?.transferable)
        }
        let isWaiting = state.withLock { state in
            if state.isAskingForPassword {
                state.requests.append(finish)
            }
            return state.isAskingForPassword
        }
        if !isWaiting {
            finish(nil)
        }
    }
}

extension GuardStatus {
    static func fixture(
        build: String = "2026.1224.2105", mode: GuardConfiguration.SignalMode = .enforce, problem: String? = nil,
        pausedUntil: Date? = nil, nextKillAllowedUntil: Date? = nil, revision: Int = 1
    ) -> GuardStatus {
        var configuration = GuardConfiguration()
        configuration.signalMode = mode
        return GuardStatus(
            build: build, startDate: Date(timeIntervalSince1970: 0), configuration: configuration, configurationProblem: problem,
            pausedUntil: pausedUntil, nextKillAllowedUntil: nextKillAllowedUntil, revision: revision
        )
    }
}

extension LoggedEvent {
    static func fixture(_ number: Int = 1, outcome: Outcome = .stopped) -> LoggedEvent {
        LoggedEvent(
            date: Date(timeIntervalSince1970: Double(number)), layer: .launch, outcome: outcome, reason: "many",
            commandLine: ["pkill", "-f", "a\(number)"], user: 501, workingDirectory: nil, herdrPane: nil, ancestors: [],
            programs: ["/usr/bin/a": 2]
        )
    }
}
