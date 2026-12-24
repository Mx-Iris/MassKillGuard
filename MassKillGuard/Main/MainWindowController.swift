import AppKit
import MassKillGuardApp

/// The only window: how to set the app up while the extension does not run, and
/// what it does otherwise.
final class MainWindowController: XiblessWindowController<NSWindow> {
    /// The same for both pages, so that the window keeps its size.
    static let contentSize = NSSize(width: 540, height: 540)

    private let guardModel: GuardModel
    private let setupModel: SetupModel
    private let perform: (SetupModel.Step.Action) -> Void

    /// - Parameter perform: Does what the button of a step says.
    init(guardModel: GuardModel, setupModel: SetupModel, perform: @escaping (SetupModel.Step.Action) -> Void) {
        self.guardModel = guardModel
        self.setupModel = setupModel
        self.perform = perform
        super.init(windowGenerator: NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false
        ))
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        contentWindow.title = "MassKillGuard"
        contentWindow.titleVisibility = .hidden
        contentWindow.titlebarAppearsTransparent = true
        contentWindow.isMovableByWindowBackground = true
        // Closing it only puts it away.
        contentWindow.isReleasedWhenClosed = false
        contentWindow.isRestorable = false
        // An app without a place in the Dock should be found where the user is.
        contentWindow.collectionBehavior.insert(.moveToActiveSpace)
        observe { [unowned self] in
            showPage(isSetUp: guardModel.state != .notRunning)
        }
        contentWindow.center()
    }

    /// Opens the window in front of all others, ready for the keyboard.
    func showInFront() {
        NSApp.activate()
        showWindow(nil)
        // The system can refuse to activate an app that has just been started.
        contentWindow.orderFrontRegardless()
    }

    private func showPage(isSetUp: Bool) {
        if isSetUp, !(contentViewController is StatusViewController) {
            contentViewController = StatusViewController(guardModel: guardModel, setupModel: setupModel, perform: perform)
        } else if !isSetUp, !(contentViewController is SetupViewController) {
            contentViewController = SetupViewController(setupModel: setupModel, perform: perform)
        }
    }
}
