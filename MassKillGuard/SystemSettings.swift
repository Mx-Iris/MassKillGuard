import AppKit
import MassKillGuardApp

/// The pages of System Settings that the user needs.
enum SystemSettings {
    /// Opens the list of Endpoint Security extensions, where the user turns this
    /// one on.
    ///
    /// `sysextd` opens the same address when the user follows its own message about
    /// a blocked extension.
    static func openExtensions() {
        open(
            "x-apple.systempreferences:com.apple.ExtensionsPreferences"
                + "?extensionPointIdentifier=com.apple.system_extension.endpoint_security.extension-point",
            otherwise: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        )
    }

    /// Opens what this app may do with notifications.
    static func openNotifications() {
        let page = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        open("\(page)?id=\(Bundle.main.bundleIdentifier ?? "")", otherwise: page)
    }

    private static func open(_ address: String, otherwise alternative: String) {
        for address in [address, alternative] {
            if let url = URL(string: address), NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}
