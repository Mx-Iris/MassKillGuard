import AppKit

extension NSWindowController {
    /// Opens the window in front of all others, ready for the keyboard, where it was
    /// the last time.
    ///
    /// - Parameter name: The name for where it was. Pictures of the interface must
    ///   not depend on that, so the window has none before this.
    func showInFront(savingFrameAs name: NSWindow.FrameAutosaveName) {
        guard let window else {
            return
        }
        if window.frameAutosaveName.isEmpty {
            window.setFrameAutosaveName(name)
        }
        NSApp.activate()
        showWindow(nil)
        // The system can refuse to activate an app that has just been started.
        window.orderFrontRegardless()
    }

    /// Makes the window one that belongs to an app without a place in the Dock.
    func prepareWindow() {
        // Closing it only puts it away.
        window?.isReleasedWhenClosed = false
        window?.isRestorable = false
        // It should be found where the user is.
        window?.collectionBehavior.insert(.moveToActiveSpace)
    }
}
