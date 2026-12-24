import AppKit
import MassKillGuardApp

/// The commands that let something go ahead, for the menu in the menu bar and for
/// the window.
final class RequestMenu: NSObject {
    private let guardModel: GuardModel
    private let presenter: RequestPresenter

    init(guardModel: GuardModel, presenter: RequestPresenter) {
        self.guardModel = guardModel
        self.presenter = presenter
        super.init()
    }

    /// Whether there is a guard that could take a request.
    var isAvailable: Bool {
        guardModel.state != nil && guardModel.state != .notRunning
    }

    /// Makes the items for what is possible now, or none. The menu must not enable
    /// its items by itself.
    @MenuBuilder
    func makeItems() -> [NSMenuItem] {
        if isAvailable {
            // The password dialog of one request is open until it is answered.
            let isFree = guardModel.pendingRequest == nil
            NSMenuItem("Allow Next Mass Kill…", action: #selector(allowNextKill)).target(self).isEnabled(isFree)
                .toolTip("Lets one command end as many programs as it wants, within a minute.")
            if case .paused = guardModel.state {
                NSMenuItem("Resume", action: #selector(resume)).target(self)
            } else {
                NSMenuItem("Pause") {
                    for length in GuardRequest.PauseLength.allCases {
                        NSMenuItem("\(length.title)…", action: #selector(pause(_:))).target(self).representedObject(length)
                    }
                }.isEnabled(isFree)
            }
        }
    }

    /// Opens the commands below a button.
    func popUp(below button: NSButton) {
        let menu = NSMenu(items: makeItems())
        menu.autoenablesItems = false
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 6 : -6), in: button)
    }

    @objc private func allowNextKill() {
        presenter.allowNextKill()
    }

    @objc private func pause(_ sender: NSMenuItem) {
        if let length = sender.representedObject as? GuardRequest.PauseLength {
            presenter.pause(for: length)
        }
    }

    @objc private func resume() {
        presenter.resume()
    }
}
