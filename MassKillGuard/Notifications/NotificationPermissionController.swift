import MassKillGuardApp
import os
import UserNotifications

/// Finds out whether the app may show notifications, and asks for it.
@Loggable(subsystem: "local.mass-kill-guard")
final class NotificationPermissionController {
    private let setupModel: SetupModel

    init(setupModel: SetupModel) {
        self.setupModel = setupModel
    }

    /// Looks again. The user can change it in System Settings at any time.
    func refresh() {
        Task { await update() }
    }

    /// Has the system ask the user, which it only does once.
    func request() {
        Task {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                #log(.error, "cannot ask for notifications: \(error.localizedDescription, privacy: .public)")
            }
            await update()
        }
    }

    private func update() async {
        let permission: NotificationPermission = switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .undecided
        case .denied: .denied
        default: .allowed
        }
        if permission != setupModel.notificationPermission {
            setupModel.notificationPermission = permission
        }
    }
}
