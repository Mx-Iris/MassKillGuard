import AppKit
import MassKillGuardApp

/// Opens the settings window, and does what its buttons ask of the system.
final class SettingsCoordinator {
    private let guardModel: GuardModel
    private let extensionActivator: ExtensionActivator
    private let showSetup: () -> Void
    private let settingsModel: SettingsModel
    private let loginItemController: LoginItemController
    private lazy var windowController = SettingsWindowController(
        settingsModel: settingsModel, actions: SettingsViewController.Actions(
            showSetup: showSetup,
            showFile: { NSWorkspace.shared.activateFileViewerSelecting([GuardPaths().configuration]) },
            setOpensAtLogin: { [unowned self] in setOpensAtLogin($0) },
            openLoginItemSettings: { [unowned self] in loginItemController.openSystemSettings() },
            removeExtension: { [unowned self] in removeExtension() }
        )
    )

    /// - Parameter showSetup: Shows how to set the guard up.
    init(guardModel: GuardModel, extensionActivator: ExtensionActivator, showSetup: @escaping () -> Void) {
        self.guardModel = guardModel
        self.extensionActivator = extensionActivator
        self.showSetup = showSetup
        settingsModel = SettingsModel(guardModel: guardModel) { extensionActivator.activation }
        loginItemController = LoginItemController(settingsModel: settingsModel)
    }

    func showWindow() {
        refresh()
        guardModel.lookForExtension()
        windowController.showInFront()
    }

    /// Looks again at what the user can have changed in System Settings.
    func refresh() {
        loginItemController.refresh()
    }

    private func setOpensAtLogin(_ opensAtLogin: Bool) {
        do {
            try loginItemController.setOpensAtLogin(opensAtLogin)
        } catch {
            let title = opensAtLogin ? "The app does not open at login" : "The app still opens at login"
            Task {
                await RequestPresenter.show(title: title, explanation: error.localizedDescription, for: windowController.window)
            }
        }
    }

    // MARK: - Removing the extension

    private func removeExtension() {
        Task {
            guard await confirmRemoval() else {
                return
            }
            switch await extensionActivator.remove() {
            case .done:
                guardModel.extensionWasRemoved()
                windowController.close()
                showSetup()
            case .needsRestart:
                await RequestPresenter.show(
                    title: "Restart this Mac to remove the extension", explanation: "It can go on stopping mass kills until then.",
                    for: windowController.window
                )
            case .failed(let reason):
                await RequestPresenter.show(
                    title: "The extension was not removed", explanation: reason, for: windowController.window
                )
            }
        }
    }

    private func confirmRemoval() async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove the extension?"
        alert.informativeText = """
        After that nothing stops a mass kill on this Mac, the apps in “Protected Apps” are not protected any more, and nothing \
        is recorded. Your settings and the recorded events stay. macOS asks for the password of an administrator first.

        You can install the extension again in this app.
        """
        let removal = NSAlertAction(title: "Remove Extension", style: .destructive, handler: nil)
        alert.addAction(removal)
        alert.addAction(NSAlertAction(title: "Cancel", style: .cancel, handler: nil))
        return await alert.present(for: windowController.window) === removal
    }
}
