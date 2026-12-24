import AppKit
import MassKillGuardApp
import os

/// The window with the settings. It is always as large as what it shows.
@Loggable(subsystem: "local.mass-kill-guard")
final class SettingsWindowController: XiblessWindowController<NSWindow> {
    private let settingsViewController: SettingsViewController

    init(settingsModel: SettingsModel, actions: SettingsViewController.Actions) {
        settingsViewController = SettingsViewController(settingsModel: settingsModel, actions: actions)
        super.init(windowGenerator: NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false
        ))
        // There is only one, and it opens where it was.
        shouldCascadeWindows = false
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        contentWindow.title = "MassKillGuard Settings"
        prepareWindow()
        // The window takes on the size that the view has at this moment.
        let view = settingsViewController.view
        view.setFrameSize(view.fittingSize)
        contentWindow.contentViewController = settingsViewController
        contentWindow.center()
    }

    /// Opens the window in front of all others, ready for the keyboard.
    func showInFront() {
        showInFront(savingFrameAs: "Settings")
        // Scripts/check-app.zsh reads this.
        #log(.default, "app: settings-window=shown")
    }
}
