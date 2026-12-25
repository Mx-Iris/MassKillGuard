import AppKit
import MassKillGuardApp
import os

/// The window with the settings. It is as large as what it shows, unless the screen is
/// too low for that.
@Loggable(subsystem: "local.mass-kill-guard")
final class SettingsWindowController: XiblessWindowController<NSWindow> {
    private let settingsViewController: SettingsViewController

    /// - Parameter screen: Returns the screen that a window has to fit, or `nil` when
    ///   nothing limits it. Pictures of the interface must not depend on the real one.
    init(
        settingsModel: SettingsModel, actions: SettingsViewController.Actions,
        screen: @escaping @MainActor (NSWindow) -> SettingsWindowPlacement.Screen? = SettingsWindowController.screen(of:)
    ) {
        settingsViewController = SettingsViewController(
            settingsModel: settingsModel, actions: actions, screen: screen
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

    /// The screen that has the title bar of a window, or most of the window when the
    /// title bar is on none.
    static func screen(of window: NSWindow) -> SettingsWindowPlacement.Screen? {
        func describe(_ screen: NSScreen) -> SettingsWindowPlacement.Screen {
            SettingsWindowPlacement.Screen(frame: screen.frame, visibleFrame: screen.visibleFrame)
        }
        return SettingsWindowPlacement.screen(withTitleBarOfWindowAt: window.frame, among: NSScreen.screens.map(describe))
            ?? (window.screen ?? NSScreen.main).map(describe)
    }

    /// Opens the window in front of all others, ready for the keyboard.
    func showInFront() {
        showInFront(savingFrameAs: "Settings")
        // Scripts/check-app.zsh reads this.
        #log(.default, "app: settings-window=shown")
    }
}
