import AppKit
import MassKillGuardApp

/// The icon in the menu bar and its menu.
final class StatusItemController: NSObject, NSMenuDelegate {
    /// Longer commands would make the menu very wide.
    private static let longestCommand = 44

    private let guardModel: GuardModel
    private let showWindow: () -> Void
    private var statusItem: NSStatusItem?

    /// - Parameter showWindow: Opens the window with everything else.
    init(guardModel: GuardModel, showWindow: @escaping () -> Void) {
        self.guardModel = guardModel
        self.showWindow = showWindow
        super.init()
    }

    /// Puts the icon into the menu bar, where it stays.
    func install() {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        self.statusItem = statusItem
        observe { [unowned self] in
            let description = "MassKillGuard: \(guardModel.summary)"
            statusItem.button?.image = guardModel.state.image(description: description)
            statusItem.button?.toolTip = ([description] + guardModel.remarks).joined(separator: "\n")
        }
    }

    // MARK: - The menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Every item says itself whether it can be chosen.
        menu.autoenablesItems = false
        menu.items(makeItems)
    }

    func menuWillOpen(_ menu: NSMenu) {
        guardModel.lookForExtension()
    }

    @MenuBuilder
    private func makeItems() -> [NSMenuItem] {
        for line in [guardModel.summary] + guardModel.remarks {
            NSMenuItem(line).isEnabled(false)
        }
        NSMenuItem.separator()
        if !guardModel.recentEvents.isEmpty {
            for event in guardModel.recentEvents {
                makeItem(for: event)
            }
            NSMenuItem.separator()
        }
        // "Allow Next Mass Kill…" and "Pause" belong here.
        switch guardModel.state {
        case .paused:
            NSMenuItem("Resume", action: #selector(resume)).target(self)
            NSMenuItem.separator()
            NSMenuItem("Show Status", action: #selector(showStatus)).target(self)
        case .notRunning:
            NSMenuItem("Set Up…", action: #selector(showStatus)).target(self)
        default:
            NSMenuItem("Show Status", action: #selector(showStatus)).target(self)
        }
        // "Settings…" belongs here.
        NSMenuItem.separator()
        NSMenuItem("Quit MassKillGuard", action: #selector(NSApplication.terminate), keyEquivalent: "q")
            .target(NSApp)
            .toolTip(guardModel.status == nil ? nil : "The extension goes on protecting this Mac.")
    }

    /// An event, which cannot be chosen as long as no window shows its details.
    private func makeItem(for event: LoggedEvent) -> NSMenuItem {
        let command = event.shortCommand
        let title = command.count > Self.longestCommand ? command.prefix(Self.longestCommand - 1) + "…" : command
        let item = NSMenuItem(title, image: event.outcome.image).isEnabled(false).toolTip(event.explanation)
        item.badge = NSMenuItemBadge(string: guardModel.age(of: event))
        return item
    }

    @objc private func showStatus() {
        showWindow()
    }

    @objc private func resume() {
        Task {
            do {
                try await guardModel.resumeGuard()
            } catch {
                // The app has no window that could show this.
                NSApp.activate()
                NSAlert(error: error).runModal()
            }
        }
    }
}
