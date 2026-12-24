import Dispatch
import Foundation
import FoundationToolbox
import MassKillGuardInterface
import os

/// Lets apps connect, and tells them what happens.
@Loggable(subsystem: "local.mass-kill-guard")
final class GuardServiceHost: NSObject, NSXPCListenerDelegate, Sendable {
    /// An app that is connected. A connection can be used from any thread.
    private struct Peer: @unchecked Sendable {
        let connection: NSXPCConnection

        /// - Parameter onFailure: Called instead of the reply when the app cannot
        ///   be reached, or goes away before it replies.
        func observer(onFailure: @escaping @Sendable () -> Void) -> (any GuardObserverProtocol)? {
            connection.remoteObjectProxyWithErrorHandler { _ in onFailure() } as? any GuardObserverProtocol
        }
    }

    /// Only used to begin and to end.
    private nonisolated(unsafe) let serviceListener: NSXPCListener
    private let gate: any AuthorizationVerifying
    private let answerTime: TimeInterval
    private let requestHandler: GuardRequestHandler
    private let peers: OSAllocatedUnfairLock<[UUID: Peer]>
    private let monitor: StatusMonitor

    /// - Parameters:
    ///   - listener: Where apps connect. It must not have been resumed.
    ///   - build: What `GuardStatus.build` says.
    ///   - answerTime: Seconds an app has to say that it has notified the user.
    init(
        listener: NSXPCListener, paths: GuardPaths, configuration: ConfigurationStore, build: String,
        gate: any AuthorizationVerifying = AuthorizationGate(), answerTime: TimeInterval = 2
    ) {
        let requestHandler = GuardRequestHandler(paths: paths, configuration: configuration, build: build, gate: gate)
        let peers = OSAllocatedUnfairLock(initialState: [UUID: Peer]())
        serviceListener = listener
        self.gate = gate
        self.answerTime = answerTime
        self.requestHandler = requestHandler
        self.peers = peers
        monitor = StatusMonitor(
            directories: [paths.configuration, paths.pass].map { $0.deletingLastPathComponent() },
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
        connection.exportedInterface = NSXPCInterface(with: (any GuardServiceProtocol).self)
        connection.exportedObject = requestHandler
        connection.remoteObjectInterface = NSXPCInterface(with: (any GuardObserverProtocol).self)
        // Comes when the app closes the connection, and also when it crashes.
        connection.invalidationHandler = { [peers, monitor] in
            peers.withLock { _ = $0.removeValue(forKey: identifier) }
            monitor.listenerWasRemoved()
        }
        peers.withLock { $0[identifier] = peer }
        monitor.listenerWasAdded()
        connection.resume()
        return true
    }

    // MARK: - Telling the apps

    /// Sends an event to every app. Returns at once.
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
        let answers = Answers(count: peers.count, completion: completion)
        for peer in peers {
            guard let observer = peer.observer(onFailure: { answers.add(false) }) else {
                answers.add(false)
                continue
            }
            observer.eventDidOccur(data, shouldNotify: shouldNotify) { answers.add($0) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + answerTime) {
            answers.giveUp()
        }
    }

    private static func push(_ status: GuardStatus, to peers: [Peer]) {
        guard let data = try? GuardService.encode(status) else {
            return
        }
        for peer in peers {
            // An app that has just gone away needs no status.
            peer.observer(onFailure: {})?.statusDidChange(data)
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

        init(count: Int, completion: @escaping @Sendable (Bool) -> Void) {
            state = OSAllocatedUnfairLock(initialState: State(missingCount: count, completion: completion))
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
