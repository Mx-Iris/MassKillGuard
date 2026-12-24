public import Observation

/// Which page the window shows.
@MainActor
@Observable
public final class MainWindowModel {
    public enum Page: Sendable {
        /// What is left to do until this Mac is protected.
        case setup
        /// What the guard has done.
        case events
    }

    private let guardModel: GuardModel
    /// Whether the user wants to see the events although the guard does not run.
    private var prefersEvents = false

    public init(guardModel: GuardModel) {
        self.guardModel = guardModel
    }

    /// Without the guard, setting it up comes first, unless the user wants
    /// something else.
    public var page: Page {
        guardModel.state == .notRunning && !prefersEvents ? .setup : .events
    }

    /// Shows the events even while the guard does not run.
    public func showEvents() {
        // Right after the start nobody knows yet whether it does, and a click on a
        // notification must not end at the setup when it turns out that it does not.
        if guardModel.state == nil || guardModel.state == .notRunning {
            prefersEvents = true
        }
    }

    /// Goes back to setting up the guard, if it does not run.
    public func showSetup() {
        forgetChoice()
    }

    /// Call this when the guard runs. When it stops the next time, the user has to
    /// hear of it first.
    public func forgetChoice() {
        if prefersEvents {
            prefersEvents = false
        }
    }
}
