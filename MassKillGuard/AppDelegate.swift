import AppKit
import CoreServices
import MassKillGuardApp
import os

@main
@Loggable(subsystem: "local.mass-kill-guard")
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Removes the extension and ends, for scripts. The system asks for the
    /// password of an administrator. What the app ends with is
    /// `ExtensionActivation.Removal.exitStatus`.
    private static let removalArgument = "--deactivate"
    /// Has the system open the app at login with `on` after it, or no more with
    /// `off`. Prints how that is then, and ends. With `status` it only prints that.
    /// For scripts: only the app itself can change it.
    private static let loginItemArgument = "--login-item"
    /// Draws the interface into the directory that follows, and ends. Nobody can
    /// take a picture of the screen through ssh.
    private static let renderingArgument = "--render-interface"
    /// Draws the real events into the directory that follows, and ends.
    private static let logRenderingArgument = "--render-log"
    /// Shows the events of the log that follows instead of those of this Mac, and
    /// opens the window at once. For checks.
    private static let logArgument = "--show-log"
    /// Asks to let the next mass kill go ahead, as the menu does. For checks.
    private static let allowanceArgument = "--allow-next-kill"
    /// Opens the settings at once. For checks.
    private static let settingsArgument = "--show-settings"
    /// Does what a click on a notification does that has started the app. What
    /// follows is the button, as `EventNotification.Action` has it, and the event, as
    /// a line of the log. For checks.
    private static let responseArgument = "--respond-to-notification"

    private let extensionActivator = ExtensionActivator()
    private let eventStore = EventStore(url: AppDelegate.logURL)
    private let eventNotifier = EventNotifier(delivery: SystemNotificationDelivery())
    private let notificationResponder = NotificationResponder()
    private lazy var notificationController = NotificationController(responder: notificationResponder)
    private lazy var guardModel = GuardModel(
        connection: GuardConnection(notify: { [eventNotifier] in eventNotifier.notify(about: $0, reply: $1) }),
        eventStore: eventStore, makeAuthorization: AuthorizationRequester.makeAuthorization
    )
    private lazy var requestPresenter = RequestPresenter(guardModel: guardModel)
    private lazy var eventListModel = EventListModel(store: eventStore)
    private lazy var windowModel = MainWindowModel(guardModel: guardModel)
    private lazy var setupModel = SetupModel(guardModel: guardModel) { [extensionActivator] in extensionActivator.activation }
    private lazy var notificationPermissionController = NotificationPermissionController(setupModel: setupModel)
    /// `nil` unless the app was started to be used.
    private var statusItemController: StatusItemController?
    private lazy var mainWindowController = MainWindowController(
        guardModel: guardModel, setupModel: setupModel, eventListModel: eventListModel, windowModel: windowModel,
        requestPresenter: requestPresenter
    ) { [unowned self] in perform($0) }
    private lazy var settingsCoordinator = SettingsCoordinator(
        guardModel: guardModel, extensionActivator: extensionActivator
    ) { [unowned self] in showSetup() }

    static func main() {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Not for scripts, which must not depend on the user or on the system.
        let scriptArguments: Set = [
            Self.removalArgument, Self.loginItemArgument, Self.renderingArgument, Self.logRenderingArgument,
        ]
        if scriptArguments.isDisjoint(with: CommandLine.arguments) {
            notificationController.activate()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = Array(CommandLine.arguments.dropFirst())
        #log(.default, "the app was started with \(arguments, privacy: .public)")
        if arguments.contains(Self.removalArgument) {
            Task { await removeExtensionAndExit() }
        } else if arguments.contains(Self.loginItemArgument) {
            changeLoginItemAndExit(Self.value(of: Self.loginItemArgument))
        } else if arguments.contains(Self.renderingArgument) {
            renderAndExit(to: Self.value(of: Self.renderingArgument)) { try $0.render() }
        } else if arguments.contains(Self.logRenderingArgument) {
            renderAndExit(to: Self.value(of: Self.logRenderingArgument)) { try $0.render(EventLogReader(url: Self.logURL)) }
        } else {
            startInterface(isLaunchedAtLogin: Self.isLaunchedAtLogin)
        }
    }

    func applicationShouldHandleReopen(_ application: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if statusItemController != nil {
            showMainWindow()
        }
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // The user may come back from System Settings.
        if statusItemController != nil {
            notificationPermissionController.refresh()
            settingsCoordinator.refresh()
            lookForExtension()
        }
    }

    func applicationShouldTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
        // Nobody can close the password dialog. Whoever logs out loses it anyway.
        let isWaiting = guardModel.isWaitingForPassword || extensionActivator.activation.isRemoving
        guard isWaiting, !Self.isEndedBySystem else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = "A password dialog is still open"
        alert.informativeText = """
        It stays open when you quit, and nothing would tell you what has come of it. Answer or close it first, or quit and \
        close it afterwards.
        """
        var quitsAnyway = false
        alert.addAction(NSAlertAction(title: "Quit Anyway", style: .default) { _ in quitsAnyway = true })
        alert.addAction(NSAlertAction(title: "Cancel", style: .cancel, handler: nil))
        NSApp.activate()
        alert.runModal()
        return quitsAnyway ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        guardModel.stop()
    }

    // MARK: - The interface

    /// - Parameter isLaunchedAtLogin: When it is true, no window opens by itself.
    private func startInterface(isLaunchedAtLogin: Bool) {
        // The app has no menu bar, but its windows need the shortcuts.
        NSApp.mainMenu = MainMenu.menu {
            MainMenu.application { $0.item(for: .Application.settings)?.action(#selector(showSettings)) }
            MainMenu.file { MainMenu.File.close() }
            MainMenu.edit {
                MainMenu.Edit.undo()
                MainMenu.Edit.redo()
                NSMenuItem.separator()
                MainMenu.Edit.cut()
                MainMenu.Edit.copy()
                MainMenu.Edit.paste()
                MainMenu.Edit.selectAll()
            }
            MainMenu.window()
        }
        let requestMenu = RequestMenu(guardModel: guardModel, presenter: requestPresenter)
        let actions = StatusItemController.Actions(
            showEvents: { [unowned self] in showEvents() },
            showEvent: { [unowned self] in showEvent($0) },
            showSetup: { [unowned self] in showSetup() },
            showSettings: { [unowned self] in showSettings() }
        )
        let statusItemController = StatusItemController(guardModel: guardModel, requestMenu: requestMenu, actions: actions)
        statusItemController.install()
        self.statusItemController = statusItemController

        extensionActivator.activateIfNeeded()
        guardModel.start()
        notificationPermissionController.refresh()

        observe { [unowned self] in
            // The extension starts as soon as the user allows it.
            if case .active = extensionActivator.activation.state {
                guardModel.lookForExtension()
            }
        }
        if Self.value(of: Self.logArgument) != nil {
            showEvents()
        } else if CommandLine.arguments.contains(Self.settingsArgument) {
            showSettings()
        } else if !isLaunchedAtLogin {
            showSetupIfNeeded()
        }
        if CommandLine.arguments.contains(Self.allowanceArgument) {
            requestPresenter.allowNextKill()
        }
        respondToArguments()
        notificationResponder.start(with: NotificationResponder.Actions(
            showEvent: { [unowned self] event in
                if let event {
                    showEvent(event)
                } else {
                    showEvents()
                }
            },
            allowNextKill: { [unowned self] in requestPresenter.allowNextKill() }
        ))
    }

    /// Takes a click from the arguments, at the time when one comes that has started
    /// the app.
    private func respondToArguments() {
        guard let index = CommandLine.arguments.firstIndex(of: Self.responseArgument) else {
            return
        }
        let values = Array(CommandLine.arguments.dropFirst(index + 1).prefix(2))
        guard values.count == 2, let event = try? EventLogReader.decoder.decode(LoggedEvent.self, from: Data(values[1].utf8)) else {
            Self.tell("Say which button was clicked, and add the event as a line of the log.")
            exit(64)
        }
        notificationController.respond(to: values[0], userInfo: EventReference(to: event).userInfo)
    }

    /// Opens the window as soon as it turns out that the extension does not run,
    /// but not when it only stops later on.
    private func showSetupIfNeeded() {
        var isDecided = false
        observe { [unowned self] in
            guard !isDecided, let state = guardModel.state else {
                return
            }
            isDecided = true
            if state == .notRunning {
                showMainWindow()
            }
        }
    }

    /// Opens the window with everything that the guard has done.
    private func showEvents() {
        windowModel.showEvents()
        showMainWindow()
    }

    /// Opens the window with the details of an event, whatever the list shows.
    ///
    /// - Parameter event: As the log has it, or as the extension has sent it.
    private func showEvent(_ event: LoggedEvent) {
        showEvent(EventReference(to: event))
    }

    private func showEvent(_ event: EventReference) {
        eventListModel.show(event)
        showEvents()
    }

    private func showSetup() {
        windowModel.showSetup()
        showMainWindow()
    }

    @objc private func showSettings() {
        settingsCoordinator.showWindow()
    }

    private func showMainWindow() {
        lookForExtension()
        notificationPermissionController.refresh()
        mainWindowController.showInFront()
    }

    /// Finds out at once whether the extension runs by now, and why not.
    private func lookForExtension() {
        if guardModel.state == .notRunning, extensionActivator.activation.mayBeOutdated {
            extensionActivator.activateIfNeeded()
        }
        guardModel.lookForExtension()
    }

    private func perform(_ action: SetupModel.Step.Action) {
        switch action {
        case .installExtension, .tryAgain:
            extensionActivator.install()
        case .openExtensionSettings:
            SystemSettings.openExtensions()
        case .requestNotifications:
            notificationPermissionController.request()
        case .openNotificationSettings:
            SystemSettings.openNotifications()
        }
    }

    /// Whether the app ends because the user logs out, or the Mac restarts or shuts
    /// down.
    private static var isEndedBySystem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEQuitApplication else {
            return false
        }
        let keyword = AEKeyword(kAEQuitReason)
        return (event.attributeDescriptor(forKeyword: keyword) ?? event.paramDescriptor(forKeyword: keyword)) != nil
    }

    /// Whether the system has opened the app because the user has logged in.
    private static var isLaunchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else {
            return false
        }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    // MARK: - Arguments

    private static var logURL: URL {
        value(of: logArgument).map { URL(filePath: $0) } ?? GuardPaths().log
    }

    /// - Returns: What follows an argument, or `nil` when it is not there or the
    ///   last one.
    private static func value(of argument: String) -> String? {
        CommandLine.arguments.firstIndex(of: argument).flatMap { CommandLine.arguments.dropFirst($0 + 1).first }
    }

    // MARK: - For scripts

    private func removeExtensionAndExit() async {
        let removal = await extensionActivator.remove()
        let explanation = switch removal {
        case .done: "The extension is removed."
        case .needsRestart: "The extension is removed once the Mac was restarted."
        case .failed(let reason): "The extension was not removed: \(reason)"
        }
        Self.tell(explanation)
        // What is remembered about it must not get lost with the process.
        UserDefaults.standard.synchronize()
        exit(removal.exitStatus)
    }

    private func changeLoginItemAndExit(_ change: String?) {
        do {
            switch change {
            case "on":
                try LoginItemController.changeLoginItem(opensAtLogin: true)
            // The system complains when there is nothing to turn off.
            case "off":
                if LoginItemController.current != .off {
                    try LoginItemController.changeLoginItem(opensAtLogin: false)
                }
            case "status":
                break
            default:
                Self.tell("Say on, off or status.")
                exit(64)
            }
        } catch {
            Self.tell("The login item could not be changed: \(error.localizedDescription)")
            exit(1)
        }
        let loginItem = LoginItemController.current
        let name = switch loginItem {
        case .off: "off"
        case .on: "on"
        case .needsApproval: "needs-approval"
        }
        print(name)
        // When the user has to decide, changing it fails without an error.
        exit(change == "off" && loginItem != .off ? 1 : 0)
    }

    private func renderAndExit(to path: String?, _ render: (InterfaceRenderer) throws -> Void) {
        guard let path else {
            Self.tell("Say in which directory to put the pictures.")
            exit(64)
        }
        do {
            try render(InterfaceRenderer(directory: URL(filePath: path, directoryHint: .isDirectory)))
            exit(0)
        } catch {
            Self.tell("The interface could not be drawn: \(error.localizedDescription)")
            exit(1)
        }
    }

    /// For whoever has started the app in a terminal.
    private static func tell(_ text: String) {
        try? FileHandle.standardError.write(contentsOf: Data((text + "\n").utf8))
    }
}
