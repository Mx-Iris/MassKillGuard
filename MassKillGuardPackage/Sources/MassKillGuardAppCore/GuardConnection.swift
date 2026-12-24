public import Foundation
import FoundationToolbox
public import MassKillGuardInterface
import os

/// Keeps one connection to the extension, and opens another one whenever it has
/// ended.
@MainActor
@Loggable(subsystem: "local.mass-kill-guard")
public final class GuardConnection {
    /// What became known about the extension.
    public enum Change: Equatable, Sendable {
        /// What the guard does now. Within one connection this never goes back to
        /// an earlier status.
        case status(GuardStatus)
        /// The log can have events that nobody has read yet.
        case logHasChanged
        /// The extension does not answer. The system may be about to start it
        /// again.
        case lost
        /// The system knows no extension.
        case missing
    }

    /// Notifies the user, and then says whether that was done.
    public typealias Notify = @Sendable (LoggedEvent, _ reply: @escaping @Sendable (Bool) -> Void) -> Void

    /// What comes in on the queue of a connection.
    private enum Message: Sendable {
        case status(GuardStatus)
        case event
        /// - Parameter isInvalid: Whether the connection can never work, and not
        ///   only the process at its other end has gone.
        case end(isInvalid: Bool)
    }

    private enum Presence: String {
        case established
        case lost
        case missing
    }

    /// How long to wait before each new attempt. The last one repeats. The first
    /// ones follow each other closely, because an update is over in a few seconds.
    ///
    /// After a crash one attempt is enough: the system keeps the service, and the
    /// connection waits there until the extension has started again.
    static let retryTimes = [1, 1, 1, 1, 1, 2, 4, 8, 10].map { Duration.seconds($0) }
    /// How long an attempt can wait for an answer before another one replaces it.
    static let answerTime = Duration.seconds(30)

    /// Called with everything that becomes known.
    public var onChange: ((Change) -> Void)?

    private let clock: any Clock<Duration>
    private let notify: Notify
    private let openConnection: () -> NSXPCConnection

    private var isStarted = false
    private var connection: NSXPCConnection?
    /// Tells messages of this connection from those of an earlier one.
    private var connectionIdentifier = UUID()
    /// `nil` until the extension has answered on this connection. Numbers of
    /// different connections have nothing to do with each other.
    private var lastRevision: Int?
    /// How many connections have ended without an answer.
    private var failureCount = 0
    /// Ends the wait for an answer or for the next attempt.
    private var timer: Task<Void, Never>?
    /// The last thing that was logged.
    private var presence: Presence?

    /// - Parameters:
    ///   - clock: Goes on while the Mac sleeps by default, so that an attempt that
    ///     is due comes right after it wakes up.
    ///   - openConnection: Returns a connection that was not used yet.
    ///   - notify: Called on the queue of a connection with each event that the user
    ///     has to hear about. The extension tells nothing else until it has the
    ///     reply, and does it itself when that is false or takes too long.
    public init(
        clock: any Clock<Duration> = ContinuousClock(),
        openConnection: @escaping () -> NSXPCConnection = {
            NSXPCConnection(machServiceName: GuardService.name, options: .privileged)
        },
        notify: @escaping Notify = { _, reply in reply(false) }
    ) {
        self.clock = clock
        self.notify = notify
        self.openConnection = openConnection
    }

    public func start() {
        guard !isStarted else {
            return
        }
        isStarted = true
        connect()
    }

    /// Ends the connection. The extension goes on without the app.
    public func stop() {
        isStarted = false
        close()
        failureCount = 0
        presence = nil
    }

    /// Tries again at once instead of after a while. Call this when something has
    /// happened that can have brought the extension back.
    public func retryNow() {
        guard isStarted, connection == nil else {
            return
        }
        failureCount = 0
        connect()
    }

    // MARK: - Requests

    /// Ends a pause.
    public func resumeGuard() async throws(GuardServiceError) {
        try await send { service, reply in service.resume(reply: reply) }
    }

    /// Has the extension ask for the password and then do something. Returns once
    /// it is done and `onChange` has got the status that has come of it.
    ///
    /// - Parameter authorization: What a `RequestAuthorization` says. That has to
    ///   exist until this returns.
    /// - Throws: Also when the extension goes away meanwhile.
    func perform(_ request: GuardRequest, authorization: Data) async throws(GuardServiceError) {
        switch request {
        case .allowNextKill:
            try await send { service, reply in
                service.allowNextKill(within: GuardRequest.allowanceSeconds, authorization: authorization, reply: reply)
            }
        case .pause(let length):
            try await send { service, reply in
                service.pause(for: length.seconds, authorization: authorization, reply: reply)
            }
        case .apply(let configuration):
            guard let data = try? GuardService.encode(configuration) else {
                throw GuardServiceError(.invalidRequest, "These settings cannot be saved.")
            }
            try await send { service, reply in service.apply(data, authorization: authorization, reply: reply) }
        }
    }

    private func send(
        _ message: (any GuardServiceProtocol, @escaping @Sendable ((any Error)?) -> Void) -> Void
    ) async throws(GuardServiceError) {
        guard let connection, lastRevision != nil else {
            throw GuardServiceError(.unreachable, "The extension does not answer.")
        }
        // Either the reply or the error comes, also when the connection ends.
        let failure: GuardServiceError? = await withCheckedContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                continuation.resume(returning: Self.failure(withoutReply: error))
            }
            guard let service = proxy as? any GuardServiceProtocol else {
                continuation.resume(returning: GuardServiceError(.unreachable, "The extension does not answer."))
                return
            }
            message(service) { error in
                continuation.resume(returning: error.map { GuardServiceError(received: $0) })
            }
        }
        if let failure {
            throw failure
        }
        await refreshStatus()
    }

    /// What it means when a message was sent and no reply comes.
    private nonisolated static func failure(withoutReply error: any Error) -> GuardServiceError {
        let failure = GuardServiceError(received: error)
        guard failure.code == .unreachable else {
            return failure
        }
        // Nobody can close its password dialog.
        return GuardServiceError(
            .unreachable, "The extension went away before it has replied. A password dialog that is still open does nothing any more."
        )
    }

    /// Asks for the status once more, because the message about a change can come
    /// later than the reply to whoever has asked for it.
    private func refreshStatus() async {
        guard let connection else {
            return
        }
        let identifier = connectionIdentifier
        let status: GuardStatus? = await withCheckedContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in continuation.resume(returning: nil) }
            guard let service = proxy as? any GuardServiceProtocol else {
                continuation.resume(returning: nil)
                return
            }
            service.status { data in
                continuation.resume(returning: Observer.decode(GuardStatus.self, from: data))
            }
        }
        if let status {
            take(in: .status(status), from: identifier)
        }
    }

    // MARK: - One connection after the other

    private func connect() {
        close()
        let identifier = UUID()
        let connection = openConnection()
        let receive: @Sendable (Message) -> Void = { [weak self] message in
            // Tasks would not promise to keep the order.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.take(in: message, from: identifier) }
            }
        }
        connection.remoteObjectInterface = NSXPCInterface(with: (any GuardServiceProtocol).self)
        connection.exportedInterface = NSXPCInterface(with: (any GuardObserverProtocol).self)
        connection.exportedObject = Observer(notify: notify, receive: receive)
        connection.interruptionHandler = { @Sendable in receive(.end(isInvalid: false)) }
        connection.invalidationHandler = { @Sendable in receive(.end(isInvalid: true)) }
        self.connection = connection
        connectionIdentifier = identifier
        connection.resume()

        timer = after(Self.answerTime) { [weak self] in self?.connectionHasEnded(isInvalid: false) }
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
            receive(.end(isInvalid: (error as? CocoaError)?.code == .xpcConnectionInvalid))
        }
        (proxy as? any GuardServiceProtocol)?.status { data in
            if let status = Observer.decode(GuardStatus.self, from: data) {
                receive(.status(status))
            }
        }
    }

    /// Forgets the connection, so that nothing that still comes from it counts.
    private func close() {
        timer?.cancel()
        timer = nil
        connectionIdentifier = UUID()
        lastRevision = nil
        connection?.invalidate()
        connection = nil
    }

    private func take(in message: Message, from identifier: UUID) {
        guard identifier == connectionIdentifier else {
            return
        }
        switch message {
        case .status(let status):
            // The answer to a question and a change can overtake each other.
            if status.revision >= lastRevision ?? .min {
                if lastRevision == nil {
                    timer?.cancel()
                    timer = nil
                    note(.established)
                }
                lastRevision = status.revision
                onChange?(.status(status))
            }
            // Even the same status can mean that an event was missed.
            onChange?(.logHasChanged)
        case .event:
            onChange?(.logHasChanged)
        case .end(let isInvalid):
            connectionHasEnded(isInvalid: isInvalid)
        }
    }

    private func connectionHasEnded(isInvalid: Bool) {
        let hasAnswered = lastRevision != nil
        close()
        // What has answered is there, or was until just now.
        let isMissing = isInvalid && !hasAnswered
        failureCount = hasAnswered ? 0 : failureCount
        timer = after(Self.retryTimes[min(failureCount, Self.retryTimes.count - 1)]) { [weak self] in self?.connect() }
        failureCount += 1
        note(isMissing ? .missing : .lost)
        onChange?(isMissing ? .missing : .lost)
    }

    private func note(_ presence: Presence) {
        if presence != self.presence {
            self.presence = presence
            // Scripts/check-app.zsh reads this.
            #log(.default, "app: connection=\(presence.rawValue, privacy: .public)")
        }
    }

    private func after(_ duration: Duration, _ action: @escaping () -> Void) -> Task<Void, Never> {
        Task { [clock] in
            try? await clock.sleep(for: duration)
            if !Task.isCancelled {
                action()
            }
        }
    }

    /// What the extension talks to, on the queue of the connection.
    @Loggable(subsystem: "local.mass-kill-guard")
    private final class Observer: NSObject, GuardObserverProtocol, Sendable {
        private let notify: Notify
        private let receive: @Sendable (Message) -> Void

        init(notify: @escaping Notify, receive: @escaping @Sendable (Message) -> Void) {
            self.notify = notify
            self.receive = receive
        }

        func eventDidOccur(_ event: Data, shouldNotify: Bool, reply: @escaping @Sendable (Bool) -> Void) {
            // The log has it already, so nobody has to wait for the answer.
            defer { receive(.event) }
            guard let event = Self.decode(LoggedEvent.self, from: event) else {
                reply(false)
                return
            }
            // Scripts/check-app.zsh reads this.
            #log(.default, """
            app: event outcome=\(event.outcome.rawValue, privacy: .public) \
            command=\(event.shortCommand, privacy: .public)
            """)
            if shouldNotify {
                notify(event, reply)
            } else {
                reply(false)
            }
        }

        func statusDidChange(_ status: Data) {
            if let status = Self.decode(GuardStatus.self, from: status) {
                receive(.status(status))
            }
        }

        static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) -> Value? {
            do {
                return try GuardService.decode(type, from: data)
            } catch {
                #log(.error, "cannot understand the extension: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
    }
}
