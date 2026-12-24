import Foundation
import MassKillGuardAppCore
import os
import TestingSupport

/// Stands in for the notification center of the system.
final class FakeNotificationDelivery: NotificationDelivery {
    /// What the system seems to do with a notification.
    enum Behavior {
        case takesIt
        case refuses
        /// It does not answer until `answer()`.
        case hangs
    }

    struct Refusal: Error {}

    private struct State {
        var isAnswering: Bool
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    /// What the system was asked to show.
    let requests = Recorder<EventNotification>()
    /// What was taken away again.
    let withdrawals = Recorder<String>()
    private let currentSettings: NotificationSettings
    private let hangsWithSettings: Bool
    private let behavior: Behavior
    private let state: OSAllocatedUnfairLock<State>

    /// - Parameter hangsWithSettings: Whether the system does not even say until
    ///   `answer()` what the user allows.
    init(
        settings: NotificationSettings = NotificationSettings(isAllowed: true, showsBanners: true, isListed: true),
        hangsWithSettings: Bool = false, _ behavior: Behavior = .takesIt
    ) {
        currentSettings = settings
        self.hangsWithSettings = hangsWithSettings
        self.behavior = behavior
        state = OSAllocatedUnfairLock(initialState: State(isAnswering: false))
    }

    /// How many are waiting for an answer of the system.
    var waitingCount: Int {
        state.withLock { $0.waiters.count }
    }

    /// Answers all who have waited, and everybody from now on.
    func answer() {
        let waiters = state.withLock { state in
            defer { state.waiters = [] }
            state.isAnswering = true
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }

    private func waitForAnswer() async {
        await withCheckedContinuation { continuation in
            let isAnswering = state.withLock { state in
                if !state.isAnswering {
                    state.waiters.append(continuation)
                }
                return state.isAnswering
            }
            if isAnswering {
                continuation.resume()
            }
        }
    }

    // MARK: - The notification center

    func settings() async -> NotificationSettings {
        if hangsWithSettings {
            await waitForAnswer()
        }
        return currentSettings
    }

    func deliver(_ notification: EventNotification) async throws {
        requests.add(notification)
        switch behavior {
        case .takesIt: break
        case .refuses: throw Refusal()
        case .hangs: await waitForAnswer()
        }
    }

    func withdraw(_ identifier: String) {
        withdrawals.add(identifier)
    }
}
