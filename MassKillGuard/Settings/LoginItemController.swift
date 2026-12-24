import MassKillGuardApp
import os
import ServiceManagement

/// Has the system open the app when the user logs in.
@Loggable(subsystem: "local.mass-kill-guard")
final class LoginItemController {
    private let settingsModel: SettingsModel

    init(settingsModel: SettingsModel) {
        self.settingsModel = settingsModel
    }

    /// Looks again. The user can change it in System Settings at any time.
    func refresh() {
        let loginItem: SettingsModel.LoginItem = switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        // It also says that it finds nothing when nobody has asked for it yet.
        case .notRegistered, .notFound: .off
        @unknown default: .off
        }
        if loginItem != settingsModel.loginItem {
            settingsModel.loginItem = loginItem
        }
    }

    /// - Throws: What the system says, unless it leaves the decision to the user.
    func setOpensAtLogin(_ opensAtLogin: Bool) throws {
        defer { refresh() }
        do {
            if opensAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            #log(.error, "cannot change the login item: \(error as NSError, privacy: .public)")
            // The window shows where the user can allow it.
            guard SMAppService.mainApp.status != .requiresApproval else {
                return
            }
            throw error
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
