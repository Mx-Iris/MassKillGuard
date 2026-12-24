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
        /// Whether the user has never allowed it. Otherwise one that is not enabled
        /// was turned off by them.
        public var isAwaitingApproval: Bool
        /// Whether it stays only until the Mac is restarted.
        public var isUninstalling: Bool

        /// Creates a description of a copy.
        public init(version: ExtensionVersion?, isEnabled: Bool, isAwaitingApproval: Bool = false, isUninstalling: Bool = false) {
            self.version = version
            self.isEnabled = isEnabled
            self.isAwaitingApproval = isAwaitingApproval
            self.isUninstalling = isUninstalling
        }
    }

    /// Why the system has not done something.
    public enum Failure: Equatable, Sendable {
        /// There is no such extension.
        case notFound
        /// The app itself did not want to go on.
        case cancelled
        /// Another request has taken the place of this one.
        case superseded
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
    /// The version that the user has removed, or `nil` when they want to have one.
    ///
    /// The app only installs that version again when the user says so. A newer copy
    /// of the app is a new decision, because somebody has installed it since then.
    public private(set) var removedVersion: ExtensionVersion?
    /// The version that was active when the app last knew, or `nil` when there was
    /// none.
    ///
    /// When the system does not have it any more, the user has deleted it in System
    /// Settings.
    public private(set) var installedVersion: ExtensionVersion?
    /// Whether the system was asked to remove the extension and has not answered.
    public private(set) var isRemoving = false
    /// The one that is newer than the bundled one and therefore stays.
    private var keptVersion: ExtensionVersion?

    /// - Parameters:
    ///   - removedVersion: What `removedVersion` was the last time.
    ///   - installedVersion: What `installedVersion` was the last time.
    public init(
        bundledVersion: ExtensionVersion?, removedVersion: ExtensionVersion? = nil, installedVersion: ExtensionVersion? = nil
    ) {
        self.bundledVersion = bundledVersion
        self.removedVersion = removedVersion
        self.installedVersion = installedVersion
        state = bundledVersion == nil ? .notIncluded : .unknown
    }

    /// Whether the user can have turned the extension off or deleted it since the
    /// system was asked. When it does not run, ask again then: the switch that the
    /// user would be sent to can be gone.
    public var mayBeOutdated: Bool {
        switch state {
        case .active, .waitingForApproval: true
        case .unknown, .notIncluded, .notInstalled, .activating, .needsRestart, .failed: false
        }
    }

    // MARK: - Installing

    /// Whether the user has removed exactly what this copy of the app would install.
    private var staysRemoved: Bool {
        bundledVersion != nil && removedVersion == bundledVersion
    }

    /// Call this when the user wants the extension back.
    public mutating func forgetRemoval() {
        removedVersion = nil
        installedVersion = nil
    }

    /// Takes in what is remembered about a removal. Another process of the app can
    /// have done it since this one was started.
    ///
    /// - Parameter version: `nil` when nothing is remembered, which changes nothing.
    public mutating func recallRemoval(of version: ExtensionVersion?) {
        removedVersion = version ?? removedVersion
    }

    /// Takes in what the system has.
    ///
    /// - Returns: Whether to ask it to activate the bundled extension.
    public mutating func needsActivation(given copies: [InstalledCopy]) -> Bool {
        guard let bundledVersion else {
            return false
        }
        let activeVersion = copies.filter { $0.isEnabled && !$0.isUninstalling }.compactMap(\.version).max()
        guard let activeVersion, activeVersion >= bundledVersion else {
            if activeVersion == nil, staysRemoved {
                state = .notInstalled
                return false
            }
            // Turning it off in System Settings is how to do without the guard for
            // longer. Asking for it each time the app is opened would work against
            // that.
            let turnedOffVersion = copies.filter { !$0.isEnabled && !$0.isAwaitingApproval && !$0.isUninstalling }.compactMap(\.version).max()
            if activeVersion == nil, let turnedOffVersion, turnedOffVersion >= bundledVersion {
                state = .waitingForApproval
                return false
            }
            let isAwaitingApproval = copies.contains { $0.isAwaitingApproval && !$0.isUninstalling }
            if activeVersion == nil, !isAwaitingApproval, installedVersion == bundledVersion {
                removedVersion = bundledVersion
                state = .notInstalled
                return false
            }
            state = .activating
            return true
        }
        state = .active(activeVersion)
        installedVersion = activeVersion
        return false
    }

    /// Call this when nobody can tell what the system has. Asking it to activate the
    /// extension does no harm when that is active already, but it would bother a user
    /// who has turned it off. So this only asks for a version that was never active.
    ///
    /// - Returns: Whether to ask it.
    @discardableResult
    public mutating func activatesWithoutKnowing() -> Bool {
        guard let bundledVersion else {
            return false
        }
        if staysRemoved {
            state = .notInstalled
        } else if installedVersion == bundledVersion {
            // The guard itself tells whether it works.
            state = .active(bundledVersion)
        } else {
            state = .activating
        }
        return state == .activating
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
            installedVersion = bundledVersion
        }
    }

    public mutating func activationHasFailed(_ failure: Failure) {
        switch failure {
        case .cancelled:
            state = keptVersion.map(State.active) ?? .failed(reason: "The request was cancelled.")
        case .notFound:
            state = .failed(reason: "The system does not find the extension in the app.")
        case .superseded:
            // How far it is, is up to the request that goes on.
            break
        case .other(let reason):
            state = .failed(reason: reason)
        }
        keptVersion = nil
    }

    // MARK: - Removing

    /// Counts as a removal already, because the app can end before the system has
    /// answered. That does no harm when it comes to nothing: an extension that is
    /// active is never installed again anyway.
    public mutating func removalHasBegun() {
        isRemoving = true
        removedVersion = bundledVersion
    }

    public mutating func removalHasFinished(needsRestart: Bool) -> Removal {
        isRemoving = false
        removedVersion = bundledVersion
        state = needsRestart ? .needsRestart : .notInstalled
        return needsRestart ? .needsRestart : .done
    }

    /// The extension stays the way it is, unless there was none.
    public mutating func removalHasFailed(_ failure: Failure) -> Removal {
        isRemoving = false
        switch failure {
        case .notFound where bundledVersion != nil:
            removedVersion = bundledVersion
            state = .notInstalled
            return .done
        case .notFound:
            return .failed(reason: "This copy of the app has no extension.")
        case .cancelled, .superseded:
            removedVersion = nil
            return .failed(reason: "The request was cancelled.")
        case .other(let reason):
            removedVersion = nil
            return .failed(reason: reason)
        }
    }
}
