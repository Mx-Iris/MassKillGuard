import FoundationToolbox
import os

/// What the user has chosen in a notification.
public enum NotificationResponse: Equatable, Sendable {
    /// - Parameter event: `nil` when the notification does not say which one it is
    ///   about.
    case showEvent(EventReference?)
    case allowNextKill

    /// - Parameter userInfo: What the notification has kept.
    public init(_ action: EventNotification.Action, userInfo: [AnyHashable: Any]) {
        self = switch action {
        case .show: .showEvent(EventReference(userInfo: userInfo))
        case .allowNextKill: .allowNextKill
        }
    }
}

/// Does what the user chooses in notifications, as soon as the app can.
///
/// A notification can be older than the app that runs. When the user clicks on it
/// and the app does not run, the system starts it and passes the click on right away.
@MainActor
@Loggable(subsystem: "local.mass-kill-guard")
public final class NotificationResponder {
    /// What a notification can lead to.
    public struct Actions {
        /// Opens the window with an event, or with all of them for `nil`.
        public var showEvent: (EventReference?) -> Void
        /// Opens the password dialog.
        public var allowNextKill: () -> Void

        public init(showEvent: @escaping (EventReference?) -> Void, allowNextKill: @escaping () -> Void) {
            self.showEvent = showEvent
            self.allowNextKill = allowNextKill
        }
    }

    /// `nil` until the app is ready.
    private var actions: Actions?
    /// What has come before that.
    private var earlyResponses: [NotificationResponse] = []

    public init() {}

    /// Call this when the interface is there. Whatever the user has chosen before is
    /// done now.
    public func start(with actions: Actions) {
        self.actions = actions
        let responses = earlyResponses
        earlyResponses = []
        for response in responses {
            respond(to: response)
        }
    }

    public func respond(to response: NotificationResponse) {
        guard let actions else {
            earlyResponses.append(response)
            return
        }
        switch response {
        case .showEvent(let event):
            #log(.default, "app: notification response=show")
            actions.showEvent(event)
        case .allowNextKill:
            #log(.default, "app: notification response=allow-next-kill")
            actions.allowNextKill()
        }
    }
}
