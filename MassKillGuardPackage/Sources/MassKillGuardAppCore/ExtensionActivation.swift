/// How far the system extension has come, and what follows from what the system
/// says about it.
///
/// This does not talk to the system itself, so that everything it concludes can
/// be tested.
public struct ExtensionActivation: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Nobody has asked the system yet, or it has not answered.
        case unknown
        /// This copy of the app has no extension that it could install. It can
        /// still talk to one that another copy has installed.
        case notIncluded
        case notInstalled
        /// The system was asked to install or to replace it.
        case activating
        /// The user has to allow it in System Settings.
        case waitingForApproval
        /// This version is active. Whether it works is up to `GuardStatus`.
        case active(ExtensionVersion)
        /// The last change only takes effect once the Mac was restarted.
        case needsRestart
        case failed(reason: String)
    }

    /// An extension that the system has already.
    public struct InstalledCopy: Equatable, Sendable {
        /// `nil` when it has none that can be understood.
        public var version: ExtensionVersion?
        public var isEnabled: Bool
        /// Whether it stays only until the Mac is restarted.
        public var isUninstalling: Bool

        /// Creates a description of a copy.
        public init(version: ExtensionVersion?, isEnabled: Bool, isUninstalling: Bool = false) {
            self.version = version
            self.isEnabled = isEnabled
            self.isUninstalling = isUninstalling
        }
    }

    /// Why the system has not done something.
    public enum Failure: Equatable, Sendable {
        /// There is no such extension.
        case notFound
        /// The app itself did not want to go on.
        case cancelled
        case other(reason: String)
    }

    /// How an attempt to remove the extension went.
    public enum Removal: Equatable, Sendable {
        case done
        /// It can go on working until then.
        case needsRestart
        case failed(reason: String)

        /// What the app ends with when it was only started to remove the
        /// extension.
        public var exitStatus: Int32 {
            switch self {
            case .done: 0
            case .failed: 1
            case .needsRestart: 3
            }
        }
    }

    /// The version within this copy of the app, or `nil` when it has none.
    public let bundledVersion: ExtensionVersion?
    public private(set) var state: State
    /// The one that is newer than the bundled one and therefore stays.
    private var keptVersion: ExtensionVersion?

    public init(bundledVersion: ExtensionVersion?) {
        self.bundledVersion = bundledVersion
        state = bundledVersion == nil ? .notIncluded : .unknown
    }

    // MARK: - Installing

    /// Takes in what the system has.
    ///
    /// - Returns: Whether to ask it to activate the bundled extension.
    public mutating func needsActivation(given copies: [InstalledCopy]) -> Bool {
        guard let bundledVersion else {
            return false
        }
        let activeVersion = copies.filter { $0.isEnabled && !$0.isUninstalling }.compactMap(\.version).max()
        guard let activeVersion, activeVersion >= bundledVersion else {
            state = .activating
            return true
        }
        state = .active(activeVersion)
        return false
    }

    /// Call this when nobody can tell what the system has. Asking it to activate
    /// the extension does no harm when that is active already.
    public mutating func activatesWithoutKnowing() {
        if bundledVersion != nil {
            state = .activating
        }
    }

    /// Decides whether a new extension takes the place of the one there is. An
    /// old copy of the app must not bring back an old extension.
    public mutating func replaces(_ existingVersion: ExtensionVersion?, with newVersion: ExtensionVersion?) -> Bool {
        guard let existingVersion else {
            return true
        }
        guard let newVersion, newVersion >= existingVersion else {
            keptVersion = existingVersion
            return false
        }
        return true
    }

    public mutating func needsApproval() {
        state = .waitingForApproval
    }

    public mutating func activationHasFinished(needsRestart: Bool) {
        if needsRestart {
            state = .needsRestart
        } else if let bundledVersion {
            state = .active(bundledVersion)
        }
    }

    public mutating func activationHasFailed(_ failure: Failure) {
        switch failure {
        case .cancelled:
            state = keptVersion.map(State.active) ?? .failed(reason: "The request was cancelled.")
        case .notFound:
            state = .failed(reason: "The system does not find the extension in the app.")
        case .other(let reason):
            state = .failed(reason: reason)
        }
        keptVersion = nil
    }

    // MARK: - Removing

    public mutating func removalHasFinished(needsRestart: Bool) -> Removal {
        state = needsRestart ? .needsRestart : .notInstalled
        return needsRestart ? .needsRestart : .done
    }

    /// The extension stays the way it is, unless there was none.
    public mutating func removalHasFailed(_ failure: Failure) -> Removal {
        switch failure {
        case .notFound where bundledVersion != nil:
            state = .notInstalled
            return .done
        case .notFound:
            return .failed(reason: "This copy of the app has no extension.")
        case .cancelled:
            return .failed(reason: "The request was cancelled.")
        case .other(let reason):
            return .failed(reason: reason)
        }
    }
}
