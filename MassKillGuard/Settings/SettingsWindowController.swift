import AppKit
import MassKillGuardApp
import os

/// The window with the settings. It is as large as what it shows, unless the screen is
/// too low for that.
@Loggable(subsystem: "local.mass-kill-guard")
final class SettingsWindowController: XiblessWindowController<NSWindow> {
    private let settingsViewController: SettingsViewController

    /// - Parameter availableHeight: Returns how high a window may be. Pictures of the
    ///   interface must not depend on the screen.
    init(
        settingsModel: SettingsModel, actions: SettingsViewController.Actions,
        availableHeight: @escaping @MainActor (NSWindow) -> CGFloat = SettingsWindowController.heightOfScreen
    ) {
        settingsViewController = SettingsViewController(
            settingsModel: settingsModel, actions: actions, availableHeight: availableHeight
        )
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
        view.setFrameSize(settingsViewController.fittingSize(in: contentWindow))
        contentWindow.contentViewController = settingsViewController
        settingsViewController.fitWindow()
        contentWindow.center()
    }

    /// How high a window can be without going below the Dock or the menu bar.
    static func heightOfScreen(with window: NSWindow) -> CGFloat {
        (window.screen ?? NSScreen.main)?.visibleFrame.height ?? .greatestFiniteMagnitude
    }

    /// Opens the window in front of all others, ready for the keyboard.
    func showInFront() {
        showInFront(savingFrameAs: "Settings")
        // Scripts/check-app.zsh reads this.
        #log(.default, "app: settings-window=shown")
    }
}
