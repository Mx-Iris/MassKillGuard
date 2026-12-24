import AppKit
import FoundationToolbox
import MassKillGuardAppCore
import os

@main
@Loggable(subsystem: "local.mass-kill-guard")
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Removes the extension and ends, for scripts. The system asks for the
    /// password of an administrator. What the app ends with is
    /// `ExtensionActivation.Removal.exitStatus`.
    private static let removalArgument = "--deactivate"

    let extensionActivator = ExtensionActivator()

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
        } else {
            extensionActivator.activateIfNeeded()
        }
    }

    private func removeExtensionAndExit() async {
        let removal = await extensionActivator.remove()
        let explanation = switch removal {
        case .done: "The extension is removed."
        case .needsRestart: "The extension is removed once the Mac was restarted."
        case .failed(let reason): "The extension was not removed: \(reason)"
        }
        // For whoever has started this in a terminal.
        try? FileHandle.standardError.write(contentsOf: Data((explanation + "\n").utf8))
        exit(removal.exitStatus)
    }
}
