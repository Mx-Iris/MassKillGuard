import Foundation
import MassKillGuardApp
import UserNotifications

/// The notifications of the app: what they look like, and what a click on them does.
final class NotificationController: NSObject, UNUserNotificationCenterDelegate {
    private let responder: NotificationResponder

    /// - Parameter responder: Gets what the user chooses, from `activate()` on.
    init(responder: NotificationResponder) {
        self.responder = responder
        super.init()
    }

    /// Takes the clicks from now on. Call this before the app has finished launching:
    /// a click that has started the app comes right after that, and only once.
    func activate() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([Self.category])
    }

    /// Does what a click does.
    ///
    /// - Parameters:
    ///   - actionIdentifier: The raw value of an `EventNotification.Action`, or what
    ///     the system says when somebody clicks on the notification itself.
    ///   - userInfo: What the notification has kept.
    func respond(to actionIdentifier: String, userInfo: [AnyHashable: Any]) {
        if let response = Self.response(to: actionIdentifier, userInfo: userInfo) {
            responder.respond(to: response)
        }
    }

    /// - Returns: `nil` when there is nothing to do.
    private nonisolated static func response(to actionIdentifier: String, userInfo: [AnyHashable: Any]) -> NotificationResponse? {
        let action: EventNotification.Action? = actionIdentifier == UNNotificationDefaultActionIdentifier
            ? .show : EventNotification.Action(rawValue: actionIdentifier)
        return action.map { NotificationResponse($0, userInfo: userInfo) }
    }

    private static var category: UNNotificationCategory {
        let actions = EventNotification.Action.allCases.map { action in
            UNNotificationAction(identifier: action.rawValue, title: action.title, options: options(for: action))
        }
        return UNNotificationCategory(identifier: SystemNotificationDelivery.categoryIdentifier, actions: actions, intentIdentifiers: [])
    }

    private static func options(for action: EventNotification.Action) -> UNNotificationActionOptions {
        switch action {
        case .show: .foreground
        // The dialog belongs to the system, so the app stays where it is. Behind a
        // locked screen nobody would see the dialog.
        case .allowNextKill: .authenticationRequired
        }
    }

    // MARK: - What the system calls, on any thread

    /// Without this, nothing would show while a window of the app is in front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if let response = Self.response(
            to: response.actionIdentifier, userInfo: response.notification.request.content.userInfo
        ) {
            await responder.respond(to: response)
        }
    }
}

extension NotificationSettings {
    /// Reads what matters here of what the system says.
    nonisolated init(_ settings: UNNotificationSettings) {
        self.init(
            isAllowed: ![.denied, .notDetermined].contains(settings.authorizationStatus),
            showsBanners: settings.alertSetting == .enabled && settings.alertStyle != .none,
            isListed: settings.notificationCenterSetting == .enabled
        )
    }
}

/// Hands notifications to the system.
nonisolated struct SystemNotificationDelivery: NotificationDelivery {
    /// Brings the buttons.
    static let categoryIdentifier = "mass-kill"

    func settings() async -> NotificationSettings {
        NotificationSettings(await UNUserNotificationCenter.current().notificationSettings())
    }

    func deliver(_ notification: EventNotification) async throws {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.threadIdentifier = notification.groupIdentifier
        content.categoryIdentifier = Self.categoryIdentifier
        content.userInfo = notification.event.userInfo
        // An app can only play its own sounds and this one, not the sound that the
        // extension uses.
        content.sound = .default
        try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)
        )
    }

    func withdraw(_ identifier: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}
