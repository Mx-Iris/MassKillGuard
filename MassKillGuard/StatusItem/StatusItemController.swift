import AppKit
import MassKillGuardApp

/// The icon in the menu bar and its menu.
final class StatusItemController: NSObject, NSMenuDelegate {
    /// What the menu can open in the window.
    struct Actions {
        /// Shows what the guard has done.
        var showEvents: () -> Void
        /// Shows everything about an event.
        var showEvent: (LoggedEvent) -> Void
        /// Shows how to set the guard up.
        var showSetup: () -> Void
        var showSettings: () -> Void
    }

    /// Longer commands would make the menu very wide.
    private static let longestCommand = 44

    private let guardModel: GuardModel
    private let requestMenu: RequestMenu
    private let actions: Actions
    private var statusItem: NSStatusItem?
    /// The menu while the user looks at it.
    private weak var openMenu: NSMenu?

    init(guardModel: GuardModel, requestMenu: RequestMenu, actions: Actions) {
        self.guardModel = guardModel
        self.requestMenu = requestMenu
        self.actions = actions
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
            statusItem.button?.image = guardModel.state.image(
                isNextKillAllowed: guardModel.nextKillAllowedUntil != nil, description: description
            )
            statusItem.button?.toolTip = ([description] + guardModel.remarks).joined(separator: "\n")
        }
        observe { [unowned self] in
            // A permission can be used up while somebody looks at the menu.
            _ = (guardModel.summary, guardModel.remarks)
            if let openMenu {
                menuNeedsUpdate(openMenu)
            }
        }
    }

    // MARK: - The menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Every item says itself whether it can be chosen.
        menu.autoenablesItems = false
        menu.items(makeItems)
    }

    func menuWillOpen(_ menu: NSMenu) {
        openMenu = menu
        guardModel.lookForExtension()
    }

    func menuDidClose(_ menu: NSMenu) {
        openMenu = nil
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
        if requestMenu.isAvailable {
            requestMenu.makeItems()
            NSMenuItem.separator()
        } else if guardModel.state == .notRunning {
            NSMenuItem("Set Up…", action: #selector(showSetup)).target(self)
            NSMenuItem.separator()
        }
        NSMenuItem("Show Events", action: #selector(showEvents)).target(self)
        NSMenuItem("Settings…", action: #selector(showSettings), keyEquivalent: ",").target(self)
        NSMenuItem.separator()
        NSMenuItem("Quit MassKillGuard", action: #selector(NSApplication.terminate), keyEquivalent: "q")
            .target(NSApp)
            .toolTip(guardModel.status == nil ? nil : "The extension goes on protecting this Mac.")
    }

    private func makeItem(for event: LoggedEvent) -> NSMenuItem {
        let command = event.shortCommand
        let title = command.count > Self.longestCommand ? command.prefix(Self.longestCommand - 1) + "…" : command
        let item = NSMenuItem(title, image: event.outcome.image).representedObject(event).toolTip(event.explanation)
            .target(self).action(#selector(showEvent(_:)))
        item.badge = NSMenuItemBadge(string: guardModel.age(of: event))
        return item
    }

    @objc private func showEvents() {
        actions.showEvents()
    }

    @objc private func showEvent(_ sender: NSMenuItem) {
        if let event = sender.representedObject as? LoggedEvent {
            actions.showEvent(event)
        }
    }

    @objc private func showSetup() {
        actions.showSetup()
    }

    @objc private func showSettings() {
        actions.showSettings()
    }
}
