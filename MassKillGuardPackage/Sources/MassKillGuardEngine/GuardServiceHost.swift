import Dispatch
import Foundation
import FoundationToolbox
import MassKillGuardInterface
import os

/// How many apps can be connected. Everybody can connect, and nobody must be
/// able to fill the memory of the guard that way.
struct ConnectionLimits: Sendable {
    /// An app needs one. The others are for a second copy of it, and for those
    /// that have just crashed or hang.
    var perUser = 8
    /// So many that a single user cannot keep the others away.
    var total = 64

    /// - Parameter users: Who has the connections that there are.
    func allowsConnection(of user: uid_t, besides users: [uid_t]) -> Bool {
        users.count < total && users.count { $0 == user } < perUser
    }
}

/// Lets apps connect, and tells them what happens.
@Loggable(subsystem: "local.mass-kill-guard")
final class GuardServiceHost: NSObject, NSXPCListenerDelegate, Sendable {
    /// An app that is connected. A connection can be used from any thread.
    ///
    /// Messages to an app that takes none would pile up in the guard, so it gets
    /// none as long as it has not answered an event.
    private final class Peer: @unchecked Sendable {
        private struct EventState {
            var isUnanswered = false
            /// Whether something else has happened since then.
            var hasMissedSomething = false
        }

        let connection: NSXPCConnection
        /// Who runs the app.
        let user: uid_t
        private let eventState = OSAllocatedUnfairLock(initialState: EventState())

        init(connection: NSXPCConnection) {
            self.connection = connection
            user = connection.effectiveUserIdentifier
        }

        var isBusy: Bool {
            eventState.withLock { $0.isUnanswered }
        }

        /// Sends an event, unless there is an earlier one without an answer.
        ///
        /// - Parameters:
        ///   - onAnswer: Called with whether the app has notified the user. At
        ///     once when it does not get the event.
        ///   - onRecovery: Called when the app has answered but has missed
        ///     something meanwhile.
        func send(
            event: Data, shouldNotify: Bool, onAnswer: @escaping @Sendable (Bool) -> Void, onRecovery: @escaping @Sendable () -> Void
        ) {
            let isFree = eventState.withLock { state in
                guard !state.isUnanswered else {
                    state.hasMissedSomething = true
                    return false
                }
                state.isUnanswered = true
                return true
            }
            guard isFree else {
                onAnswer(false)
                return
            }
            let finish: @Sendable (Bool) -> Void = { [self] isNotified in
                onAnswer(isNotified)
                let hasMissedSomething = eventState.withLock { state in
                    defer { state = EventState() }
                    return state.hasMissedSomething
                }
                if hasMissedSomething {
                    onRecovery()
                }
            }
            guard let receiver = observer(onFailure: { finish(false) }) else {
                finish(false)
                return
            }
            receiver.eventDidOccur(event, shouldNotify: shouldNotify, reply: finish)
        }

        /// Sends a status, unless there is an event without an answer. The app
        /// then gets the status it has when it answers.
        func send(status: Data) {
            let isFree = eventState.withLock { state in
                state.hasMissedSomething = state.isUnanswered
                return !state.isUnanswered
            }
            if isFree {
                // An app that has just gone away needs no status.
                observer(onFailure: {})?.statusDidChange(status)
            }
        }

        /// - Parameter onFailure: Called instead of the reply when the app cannot
        ///   be reached, or goes away before it replies.
        private func observer(onFailure: @escaping @Sendable () -> Void) -> (any GuardObserverProtocol)? {
            connection.remoteObjectProxyWithErrorHandler { _ in onFailure() } as? any GuardObserverProtocol
        }
    }

    /// Takes the requests of one app.
    private final class RequestReceiver: NSObject, GuardServiceProtocol, Sendable {
        private let origin: RequestOrigin
        private let requestHandler: GuardRequestHandler
        private let monitor: StatusMonitor

        init(origin: RequestOrigin, requestHandler: GuardRequestHandler, monitor: StatusMonitor) {
            self.origin = origin
            self.requestHandler = requestHandler
            self.monitor = monitor
        }

        func status(reply: @escaping @Sendable (Data) -> Void) {
            monitor.withCurrentStatus { status in
                reply((try? GuardService.encode(status)) ?? Data())
            }
        }

        func resume(reply: @escaping @Sendable ((any Error)?) -> Void) {
            requestHandler.resume(reply: reply)
        }

        func allowNextKill(within seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {
            requestHandler.allowNextKill(within: seconds, authorization: authorization, from: origin, reply: reply)
        }

        func pause(for seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {
            requestHandler.pause(for: seconds, authorization: authorization, from: origin, reply: reply)
        }

        func apply(_ configuration: Data, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {
            requestHandler.apply(configuration, authorization: authorization, from: origin, reply: reply)
        }
    }

    /// Only used to begin and to end.
    private nonisolated(unsafe) let serviceListener: NSXPCListener
    private let gate: any AuthorizationVerifying
    private let answerTime: TimeInterval
    private let limits: ConnectionLimits
    private let consoleUser: @Sendable () -> uid_t?
    private let requestHandler: GuardRequestHandler
    private let peers: OSAllocatedUnfairLock<[UUID: Peer]>
    private let monitor: StatusMonitor

    /// - Parameters:
    ///   - listener: Where apps connect. It must not have been resumed.
    ///   - build: What `GuardStatus.build` says.
    ///   - answerTime: Seconds an app has to say that it has notified the user.
    ///   - consoleUser: Returns who is at the screen, if anybody is.
    init(
        listener: NSXPCListener, paths: GuardPaths, configuration: ConfigurationStore, build: String,
        gate: any AuthorizationVerifying = AuthorizationGate(), answerTime: TimeInterval = GuardService.notificationAnswerTime,
        limits: ConnectionLimits = ConnectionLimits(), consoleUser: @escaping @Sendable () -> uid_t? = { ConsoleUser.identifier }
    ) {
        let requestHandler = GuardRequestHandler(paths: paths, configuration: configuration, build: build, gate: gate)
        let peers = OSAllocatedUnfairLock(initialState: [UUID: Peer]())
        serviceListener = listener
        self.gate = gate
        self.answerTime = answerTime
        self.limits = limits
        self.consoleUser = consoleUser
        self.requestHandler = requestHandler
        self.peers = peers
        monitor = StatusMonitor(
            // People edit the settings, maybe in place. The other files are only
            // ever replaced.
            files: [paths.configuration] + [paths.configuration, paths.pass].map { $0.deletingLastPathComponent() },
            isNeeded: { !peers.withLock { $0.isEmpty } },
            currentStatus: { requestHandler.currentStatus },
            onChange: { status in GuardServiceHost.push(status, to: peers.withLock { Array($0.values) }) }
        )
        super.init()
    }

    /// How many apps are connected.
    var peerCount: Int {
        peers.withLock { $0.count }
    }

    /// How many of them have not answered an event.
    var busyPeerCount: Int {
        peers.withLock { Array($0.values) }.count(where: \.isBusy)
    }

    /// Starts to accept connections.
    func resume() {
        do {
            try gate.register()
        } catch {
            // It is tried again with each request, and none succeeds without.
            #log(.error, "cannot register the right: \(error.localizedDescription, privacy: .public)")
        }
        serviceListener.delegate = self
        serviceListener.resume()
    }

    /// Ends all connections and accepts no more.
    func invalidate() {
        serviceListener.invalidate()
        for peer in peers.withLock({ Array($0.values) }) {
            peer.connection.invalidate()
        }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let identifier = UUID()
        let peer = Peer(connection: connection)
        let origin = RequestOrigin()
        connection.exportedInterface = NSXPCInterface(with: (any GuardServiceProtocol).self)
        connection.exportedObject = RequestReceiver(origin: origin, requestHandler: requestHandler, monitor: monitor)
        connection.remoteObjectInterface = NSXPCInterface(with: (any GuardObserverProtocol).self)
        // Comes when the app closes the connection, and also when it crashes.
        connection.invalidationHandler = { [peers, requestHandler, monitor] in
            peers.withLock { _ = $0.removeValue(forKey: identifier) }
            requestHandler.originHasGone(origin)
            monitor.listenerWasRemoved()
        }
        let isAccepted = peers.withLock { [limits] peers in
            guard limits.allowsConnection(of: peer.user, besides: peers.values.map(\.user)) else {
                return false
            }
            peers[identifier] = peer
            return true
        }
        guard isAccepted else {
            #log(.error, "too many connections, another one of user \(peer.user, privacy: .public) is refused")
            return false
        }
        monitor.listenerWasAdded()
        connection.resume()
        return true
    }

    // MARK: - Telling the apps

    /// Sends an event to every app that has answered the one before. Returns at
    /// once.
    ///
    /// Only an app of the user at the screen can notify anybody, so the others
    /// are not asked to, and what they say does not count.
    ///
    /// - Parameters:
    ///   - shouldNotify: Whether the user has to hear about the event.
    ///   - completion: Called once with whether an app has notified the user: as
    ///     soon as one says so, when none of them will, or after the answer time.
    func deliver(_ event: LoggedEvent, shouldNotify: Bool, completion: @escaping @Sendable (_ isNotified: Bool) -> Void) {
        let peers = self.peers.withLock { Array($0.values) }
        guard !peers.isEmpty, let data = try? GuardService.encode(event) else {
            completion(false)
            return
        }
        let user = shouldNotify ? consoleUser() : nil
        let answers = Answers(count: peers.count { $0.user == user }, completion: completion)
        for peer in peers {
            let isAsked = peer.user == user
            peer.send(event: data, shouldNotify: isAsked) { isNotified in
                if isAsked {
                    answers.add(isNotified)
                }
            } onRecovery: { [monitor] in
                monitor.withCurrentStatus { GuardServiceHost.push($0, to: [peer]) }
            }
        }
        if answers.isWaiting {
            DispatchQueue.global().asyncAfter(deadline: .now() + answerTime) {
                answers.giveUp()
            }
        }
    }

    private static func push(_ status: GuardStatus, to peers: [Peer]) {
        guard let data = try? GuardService.encode(status) else {
            return
        }
        for peer in peers {
            peer.send(status: data)
        }
    }

    /// Waits for the first app that has notified the user.
    private final class Answers: Sendable {
        private struct State {
            var missingCount: Int
            /// `nil` once it was called.
            var completion: (@Sendable (Bool) -> Void)?
        }

        private let state: OSAllocatedUnfairLock<State>

        /// - Parameter count: How many are asked. When nobody is, `completion` is
        ///   called at once.
        init(count: Int, completion: @escaping @Sendable (Bool) -> Void) {
            state = OSAllocatedUnfairLock(initialState: State(missingCount: count, completion: completion))
            if count == 0 {
                giveUp()
            }
        }

        var isWaiting: Bool {
            state.withLock { $0.completion != nil }
        }

        func add(_ isNotified: Bool) {
            let completion: (@Sendable (Bool) -> Void)? = state.withLock { state in
                state.missingCount -= 1
                return isNotified || state.missingCount == 0 ? state.completion.take() : nil
            }
            completion?(isNotified)
        }

        func giveUp() {
            let completion: (@Sendable (Bool) -> Void)? = state.withLock { $0.completion.take() }
            completion?(false)
        }
    }
}
