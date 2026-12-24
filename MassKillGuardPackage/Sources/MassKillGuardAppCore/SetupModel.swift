public import Observation

/// Whether the app may show notifications.
public enum NotificationPermission: Equatable, Sendable {
    /// Nobody has asked the system yet, or it has not answered.
    case unknown
    /// The user was not asked yet.
    case undecided
    case allowed
    case denied

    /// - Parameter isDecided: Whether the user has answered when the system asked.
    public init(_ settings: NotificationSettings, isDecided: Bool) {
        // The same as when something has to be told: with nothing to see anywhere, the
        // extension notifies the user, and they should find out here why.
        self = !isDecided ? .undecided : settings.reachesUser ? .allowed : .denied
    }
}

/// What the user has to do until this Mac is protected.
@MainActor
@Observable
public final class SetupModel {
    /// One thing to do.
    public struct Step: Equatable, Sendable {
        public enum Kind: Sendable {
            case installation
            case approval
            case notifications
        }

        public enum Progress: Equatable, Sendable {
            /// Something else comes first.
            case pending
            /// The system or the user is at it.
            case underway
            case done
            /// It does not go on by itself.
            case failed
        }

        public enum Action: Equatable, Sendable {
            case installExtension
            case tryAgain
            case openExtensionSettings
            case requestNotifications
            case openNotificationSettings

            /// What its button says.
            public var title: String {
                switch self {
                case .installExtension: "Install"
                case .tryAgain: "Try Again"
                case .openExtensionSettings: "Open System Settings"
                case .requestNotifications: "Allow…"
                case .openNotificationSettings: "Open System Settings"
                }
            }
        }

        public var kind: Kind
        public var title: String
        /// What the user should know about it at the moment.
        public var explanation: String?
        public var progress: Progress
        /// What the user can do now, if anything helps.
        public var action: Action?
    }

    /// Whoever asks the system keeps this up to date.
    public var notificationPermission = NotificationPermission.unknown

    @ObservationIgnored private let guardModel: GuardModel
    @ObservationIgnored private let activation: () -> ExtensionActivation

    /// - Parameter activation: Returns how far the extension has come. When it
    ///   reads something observable, the steps are too.
    public init(guardModel: GuardModel, activation: @escaping () -> ExtensionActivation) {
        self.guardModel = guardModel
        self.activation = activation
    }

    /// Everything there is to do, in this order.
    public var steps: [Step] {
        extensionSteps + [notificationStep]
    }

    /// What is left to do once the extension runs, or `nil`. Somebody who has
    /// decided against notifications is not asked again.
    public var remainingStep: Step? {
        notificationPermission == .undecided ? notificationStep : nil
    }

    private var isExtensionRunning: Bool {
        guardModel.state != nil && guardModel.state != .notRunning
    }

    private var extensionSteps: [Step] {
        var installation = Step(kind: .installation, title: "Install the extension", progress: .done)
        var approval = Step(kind: .approval, title: "Allow it in System Settings", progress: .done)
        // Another copy of the app can have installed it. What this one knows does
        // not matter then, not even that it waits to replace it by a newer one.
        if isExtensionRunning {
            return [installation, approval]
        }
        approval.progress = .pending
        switch activation().state {
        case .unknown, .activating:
            installation.progress = .underway
            installation.explanation = "Waiting for the system."
        case .notIncluded:
            installation.progress = .failed
            installation.explanation = "This copy of the app comes without the extension. Run install.sh to install the complete app."
        case .notInstalled:
            installation.progress = .failed
            installation.explanation = "The extension was removed."
            installation.action = .installExtension
        case .failed(let reason):
            installation.progress = .failed
            installation.explanation = reason
            installation.action = .tryAgain
        case .needsRestart:
            installation.progress = .underway
            installation.explanation = "Restart this Mac to finish."
        case .waitingForApproval:
            approval.progress = .underway
            approval.explanation = "Turn on MassKillGuard in General > Login Items & Extensions > Endpoint Security Extensions."
            approval.action = .openExtensionSettings
        // It was active when the app has asked, but it does not answer. It starts
        // just now, or somebody has turned it off since then.
        case .active:
            approval.progress = .underway
            approval.explanation = "The extension does not run. Check that MassKillGuard is turned on in General > "
                + "Login Items & Extensions > Endpoint Security Extensions."
            approval.action = .openExtensionSettings
        }
        return [installation, approval]
    }

    private var notificationStep: Step {
        var step = Step(kind: .notifications, title: "Allow notifications (optional)", progress: .pending)
        switch notificationPermission {
        case .unknown:
            break
        case .undecided:
            step.explanation = "They tell you what was stopped, and who tried it."
            step.action = .requestNotifications
        case .allowed:
            step.progress = .done
        case .denied:
            step.explanation = "They are turned off."
            step.action = .openNotificationSettings
        }
        return step
    }
}
