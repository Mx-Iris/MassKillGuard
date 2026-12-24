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
    /// Draws the interface into the directory that follows, and ends. Nobody can
    /// take a picture of the screen through ssh.
    private static let renderingArgument = "--render-interface"
    /// Draws the real events into the directory that follows, and ends.
    private static let logRenderingArgument = "--render-log"
    /// Shows the events of the log that follows instead of those of this Mac, and
    /// opens the window at once. For checks.
    private static let logArgument = "--show-log"

    private let extensionActivator = ExtensionActivator()
    private let eventStore = EventStore(url: AppDelegate.logURL)
    private lazy var guardModel = GuardModel(connection: GuardConnection(), eventStore: eventStore)
    private lazy var eventListModel = EventListModel(store: eventStore)
    private lazy var windowModel = MainWindowModel(guardModel: guardModel)
    private lazy var setupModel = SetupModel(guardModel: guardModel) { [extensionActivator] in extensionActivator.activation }
    private lazy var notificationPermissionController = NotificationPermissionController(setupModel: setupModel)
    /// `nil` unless the app was started to be used.
    private var statusItemController: StatusItemController?
    private lazy var mainWindowController = MainWindowController(
        guardModel: guardModel, setupModel: setupModel, eventListModel: eventListModel, windowModel: windowModel
    ) { [unowned self] in perform($0) }

    static func main() {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = Array(CommandLine.arguments.dropFirst())
        #log(.default, "the app was started with \(arguments, privacy: .public)")
        if arguments.contains(Self.removalArgument) {
            Task { await removeExtensionAndExit() }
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
            guardModel.lookForExtension()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guardModel.stop()
    }

    // MARK: - The interface

    /// - Parameter isLaunchedAtLogin: When it is true, no window opens by itself.
    private func startInterface(isLaunchedAtLogin: Bool) {
        // The app has no menu bar, but its windows need the shortcuts.
        NSApp.mainMenu = MainMenu.menu {
            MainMenu.application { $0.remove(.Application.settings) }
            MainMenu.file { MainMenu.File.close() }
            MainMenu.edit {
                MainMenu.Edit.copy()
                MainMenu.Edit.selectAll()
            }
            MainMenu.window()
        }
        let statusItemController = StatusItemController(guardModel: guardModel, actions: StatusItemController.Actions(
            showEvents: { [unowned self] in showEvents() },
            showEvent: { [unowned self] in showEvent($0) },
            showSetup: { [unowned self] in showSetup() }
        ))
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
        } else if !isLaunchedAtLogin {
            showSetupIfNeeded()
        }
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
        eventListModel.show(event)
        showEvents()
    }

    private func showSetup() {
        windowModel.showSetup()
        showMainWindow()
    }

    private func showMainWindow() {
        // Somebody can have turned the extension off since the system was asked.
        if guardModel.state == .notRunning, case .active = extensionActivator.activation.state {
            extensionActivator.activateIfNeeded()
        }
        guardModel.lookForExtension()
        notificationPermissionController.refresh()
        mainWindowController.showInFront()
    }

    private func perform(_ action: SetupModel.Step.Action) {
        switch action {
        case .installExtension, .tryAgain:
            extensionActivator.activateIfNeeded()
        case .openExtensionSettings:
            SystemSettings.openExtensions()
        case .requestNotifications:
            notificationPermissionController.request()
        case .openNotificationSettings:
            SystemSettings.openNotifications()
        }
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
        exit(removal.exitStatus)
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
