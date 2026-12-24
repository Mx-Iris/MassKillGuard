import Foundation
import FoundationToolbox
public import MassKillGuardInterface
import os

/// What the user lets the app do with notifications.
public struct NotificationSettings: Equatable, Sendable {
    /// Whether the app may notify at all.
    public var isAllowed: Bool
    /// Whether something comes up on the screen.
    public var showsBanners: Bool
    /// Whether Notification Center keeps it.
    public var isListed: Bool

    public init(isAllowed: Bool, showsBanners: Bool, isListed: Bool) {
        self.isAllowed = isAllowed
        self.showsBanners = showsBanners
        self.isListed = isListed
    }

    /// Whether the user can find a notification of the app anywhere.
    ///
    /// Somebody who has only turned off the banners wants to look it up later, so
    /// that is enough. With everything off, a notification would vanish without a
    /// trace, which is the same as not being allowed to send one.
    public var reachesUser: Bool {
        isAllowed && (showsBanners || isListed)
    }
}

/// Where notifications go: to the system, or in a test to nobody.
public protocol NotificationDelivery: Sendable {
    func settings() async -> NotificationSettings

    /// Returns once the system has taken the notification. Throws when it does not.
    func deliver(_ notification: EventNotification) async throws

    /// Takes a notification away again, whether it was delivered or not.
    func withdraw(_ identifier: String)
}

/// Tells the user about mass kills, and the extension whether that was done.
///
/// When the app does not do it, the extension does. So the answer is only yes once
/// the system has taken the notification.
///
/// All of this happens away from the main thread, which can be busy with a window
/// while the extension waits.
@Loggable(subsystem: "local.mass-kill-guard")
public final class EventNotifier: Sendable {
    /// How the attempt to notify somebody has ended.
    private enum Outcome: String {
        /// The system has it.
        case posted
        /// The user does not want notifications, or was not asked yet.
        case notAllowed = "not-allowed"
        /// The system does not take it.
        case failed
        /// The system has not answered in time.
        case late
    }

    /// One event, which gets exactly one answer.
    private final class Attempt: Sendable {
        private let command: String
        private let isAnswered = OSAllocatedUnfairLock(initialState: false)
        private let reply: @Sendable (Bool) -> Void

        init(command: String, reply: @escaping @Sendable (Bool) -> Void) {
            self.command = command
            self.reply = reply
        }

        var isOver: Bool {
            isAnswered.withLock { $0 }
        }

        /// Answers, unless that was done already.
        ///
        /// - Returns: Whether this was the answer.
        @discardableResult
        func end(_ outcome: Outcome) -> Bool {
            let isFirst = isAnswered.withLock { isAnswered in
                defer { isAnswered = true }
                return !isAnswered
            }
            if isFirst {
                // Before the answer, so that what the extension logs comes after it.
                EventNotifier.note(outcome, command: command)
                reply(outcome == .posted)
            }
            return isFirst
        }
    }

    /// How long the system can take. The extension waits a little longer, because
    /// its message and the answer have to get through as well.
    ///
    /// When the time is up the extension notifies the user, although the system may
    /// still come round to the notification of the app. It is withdrawn then, so at
    /// worst the user sees it for a moment. The other way round, with an answer that
    /// is only hoped for, the user might never hear of what was stopped.
    static let answerTime = Duration.seconds(GuardService.notificationAnswerTime - 0.8)

    private let delivery: any NotificationDelivery
    private let clock: any Clock<Duration>

    public init(delivery: any NotificationDelivery, clock: any Clock<Duration> = ContinuousClock()) {
        self.delivery = delivery
        self.clock = clock
    }

    /// Notifies the user. Returns at once.
    ///
    /// - Parameter reply: Called once, and soon, with whether the user was notified.
    public func notify(about event: LoggedEvent, reply: @escaping @Sendable (Bool) -> Void) {
        let attempt = Attempt(command: event.shortCommand, reply: reply)
        let notification = EventNotification(about: event)
        let timer = Task(priority: .userInitiated) { [clock, delivery] in
            try? await clock.sleep(for: Self.answerTime)
            if !Task.isCancelled, attempt.end(.late) {
                // It can be there already, and only the answer is missing.
                delivery.withdraw(notification.identifier)
            }
        }
        Task(priority: .userInitiated) { [delivery] in
            await Self.deliver(notification, to: delivery, attempt)
            timer.cancel()
        }
    }

    private static func deliver(_ notification: EventNotification, to delivery: any NotificationDelivery, _ attempt: Attempt) async {
        guard await delivery.settings().reachesUser else {
            attempt.end(.notAllowed)
            return
        }
        guard !attempt.isOver else {
            return
        }
        do {
            try await delivery.deliver(notification)
        } catch {
            #log(.error, "cannot notify: \(error.localizedDescription, privacy: .public)")
            attempt.end(.failed)
            return
        }
        if !attempt.end(.posted) {
            // The extension has done it meanwhile.
            delivery.withdraw(notification.identifier)
        }
    }

    private static func note(_ outcome: Outcome, command: String) {
        // Scripts/check-app.zsh reads this.
        #log(.default, "app: notification outcome=\(outcome.rawValue, privacy: .public) command=\(command, privacy: .public)")
    }
}
