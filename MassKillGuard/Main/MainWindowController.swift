import AppKit
import MassKillGuardApp
import os

/// The only window: what the guard has done, or how to set it up while it does
/// not run.
@Loggable(subsystem: "local.mass-kill-guard")
final class MainWindowController: XiblessWindowController<NSWindow> {
    /// The same for both pages, so that the window does not jump when the
    /// extension comes or goes.
    static let contentSize = NSSize(width: 960, height: 600)
    private static let smallestContentSize = NSSize(width: 720, height: 460)

    private let guardModel: GuardModel
    private let windowModel: MainWindowModel
    @UIBindable private var eventListModel: EventListModel
    private let setupViewController: SetupViewController
    private let splitViewController: MainSplitViewController
    private lazy var toolbar = {
        let toolbar = NSToolbar("Main", allowsUserCustomization: false) {
            NSToolbar.box.flexibleSpace
            NSToolbar.SegmentedControl(NSToolbarItem.Identifier("Filter"), segmentedControl: NSSegmentedControl(
                selection: $eventListModel.filter, options: EventListModel.Filter.allCases, title: { $0.title }
            ))
            .label("Filter").toolTip("Choose which events the list shows")
        }
        // The segments say themselves what they do.
        toolbar.displayMode = .iconOnly
        return toolbar
    }()

    /// - Parameter perform: Does what the button of a step says.
    init(
        guardModel: GuardModel, setupModel: SetupModel, eventListModel: EventListModel, windowModel: MainWindowModel,
        perform: @escaping (SetupModel.Step.Action) -> Void
    ) {
        self.guardModel = guardModel
        self.windowModel = windowModel
        self.eventListModel = eventListModel
        setupViewController = SetupViewController(
            setupModel: setupModel, eventListModel: eventListModel, windowModel: windowModel, perform: perform
        )
        splitViewController = MainSplitViewController(
            guardModel: guardModel, setupModel: setupModel, eventListModel: eventListModel, windowModel: windowModel,
            perform: perform
        )
        super.init(windowGenerator: NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        ))
        // There is only one, and it opens where it was.
        shouldCascadeWindows = false
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        contentWindow.title = "MassKillGuard"
        contentWindow.toolbarStyle = .unified
        contentWindow.contentMinSize = Self.smallestContentSize
        // Closing it only puts it away.
        contentWindow.isReleasedWhenClosed = false
        contentWindow.isRestorable = false
        // An app without a place in the Dock should be found where the user is.
        contentWindow.collectionBehavior.insert(.moveToActiveSpace)
        observe { [unowned self] in show(windowModel.page) }
        observe { [unowned self] in
            if guardModel.state != .notRunning {
                windowModel.forgetChoice()
            }
        }
        contentWindow.center()
    }

    /// Opens the window in front of all others, ready for the keyboard.
    func showInFront() {
        let start = ContinuousClock.now
        eventListModel.load()
        // Not before this, so that pictures of the interface do not depend on it.
        if let window, window.frameAutosaveName.isEmpty {
            window.setFrameAutosaveName("Main")
        }
        NSApp.activate()
        showWindow(nil)
        // The system can refuse to activate an app that has just been started.
        contentWindow.orderFrontRegardless()
        contentWindow.displayIfNeeded()
        // Scripts/check-app.zsh reads this.
        #log(.default, "app: window=shown milliseconds=\(Int(start.duration(to: .now) / .milliseconds(1)), privacy: .public)")
    }

    private func show(_ page: MainWindowModel.Page) {
        let isSetup = page == .setup
        let viewController = isSetup ? setupViewController : splitViewController
        guard viewController !== contentViewController else {
            return
        }
        // The window would take on the size of the view otherwise.
        let frame = contentWindow.frame
        viewController.view.setFrameSize(contentWindow.contentRect(forFrameRect: frame).size)
        contentViewController = viewController
        contentWindow.toolbar = isSetup ? nil : toolbar
        contentWindow.titleVisibility = isSetup ? .hidden : .visible
        contentWindow.titlebarAppearsTransparent = isSetup
        contentWindow.isMovableByWindowBackground = isSetup
        contentWindow.setFrame(frame, display: false)
        if !isSetup {
            // A click into the list would not give it the keyboard.
            contentWindow.makeFirstResponder(splitViewController.eventListViewController.tableView)
        }
    }
}
