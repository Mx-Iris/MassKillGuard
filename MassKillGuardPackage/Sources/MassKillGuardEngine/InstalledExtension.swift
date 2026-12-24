import Dispatch
public import Foundation
import MassKillGuardInterface
import os

/// Tells whether the system extension guards this Mac.
public enum InstalledExtension {
    /// What came of asking for the status.
    enum Answer: Equatable {
        case isAtWork
        /// Somebody is there but says nothing, or has just crashed.
        case isSilent
        case isMissing
    }

    /// Asks the extension itself, at the service that the system keeps for it.
    ///
    /// Only root can offer a service there, so nobody else can pretend to be the
    /// extension and keep the guard from starting. The files of a guard say
    /// nothing: they are left behind, and the command line has the same.
    ///
    /// The system keeps the service while it starts the extension again after a
    /// crash, so one that does not answer in time counts as well.
    ///
    /// - Parameter answerTime: How many seconds to wait at most. When there is no
    ///   extension this returns at once.
    public static func isAtWork(answerTime: TimeInterval = 15) -> Bool {
        let connection = NSXPCConnection(machServiceName: GuardService.name, options: .privileged)
        return ask(connection, answerTime: answerTime) != .isMissing
    }

    /// - Parameter connection: One that was not used yet. It is ended.
    static func ask(_ connection: NSXPCConnection, answerTime: TimeInterval) -> Answer {
        let answer = OSAllocatedUnfairLock(initialState: Answer.isSilent)
        let isAnswered = DispatchSemaphore(value: 0)
        let finish: @Sendable (Answer) -> Void = { result in
            answer.withLock { $0 = result }
            isAnswered.signal()
        }
        connection.remoteObjectInterface = NSXPCInterface(with: (any GuardServiceProtocol).self)
        connection.resume()
        defer { connection.invalidate() }
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            // Only a service that does not exist makes the connection invalid.
            // One that ends meanwhile interrupts it.
            finish((error as? CocoaError)?.code == .xpcConnectionInvalid ? .isMissing : .isSilent)
        }
        (proxy as? any GuardServiceProtocol)?.status { _ in finish(.isAtWork) }
        guard isAnswered.wait(timeout: .now() + answerTime) == .success else {
            return .isSilent
        }
        return answer.withLock { $0 }
    }
}
