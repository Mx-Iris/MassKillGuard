import AppKit
import MassKillGuardApp
import os

/// The main window: what the guard has done, or how to set it up while it does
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
        requestPresenter: RequestPresenter, perform: @escaping (SetupModel.Step.Action) -> Void
    ) {
        self.guardModel = guardModel
        self.windowModel = windowModel
        self.eventListModel = eventListModel
        setupViewController = SetupViewController(
            setupModel: setupModel, eventListModel: eventListModel, windowModel: windowModel, perform: perform
        )
        splitViewController = MainSplitViewController(
            guardModel: guardModel, setupModel: setupModel, eventListModel: eventListModel, windowModel: windowModel,
            requestPresenter: requestPresenter, perform: perform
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
        prepareWindow()
        observe { [unowned self] in show(windowModel.page) }
        observe { [unowned self] in
            // While that is not known yet, the user can have chosen already.
            if let state = guardModel.state, state != .notRunning {
                windowModel.forgetChoice()
            }
        }
        contentWindow.center()
    }

    /// Opens the window in front of all others, ready for the keyboard.
    func showInFront() {
        let start = ContinuousClock.now
        eventListModel.load()
        showInFront(savingFrameAs: "Main")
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
