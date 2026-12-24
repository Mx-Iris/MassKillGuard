public import Foundation
public import MassKillGuardInterface

/// Something that only happens once an administrator has entered the password.
public enum GuardRequest: Equatable, Sendable {
    /// How long nothing is stopped.
    public enum PauseLength: Int, CaseIterable, Sendable {
        case fifteenMinutes = 900
        case thirtyMinutes = 1800
        case oneHour = 3600

        public var seconds: Int {
            rawValue
        }

        public var title: String {
            switch self {
            case .fifteenMinutes: "15 Minutes"
            case .thirtyMinutes: "30 Minutes"
            case .oneHour: "1 Hour"
            }
        }
    }

    /// Lets one mass kill go ahead within the next minute.
    case allowNextKill
    case pause(PauseLength)
    /// Replaces the settings.
    case apply(GuardConfiguration)

    /// How long the next mass kill is allowed, as with the command line.
    static let allowanceSeconds = 60

    /// A name that stays the same, for the system log.
    var name: String {
        switch self {
        case .allowNextKill: "allow"
        case .pause: "pause"
        case .apply: "apply"
        }
    }
}

/// Tells the extension whose password it should ask for. Every request needs a new
/// one, and it has to exist until the extension has replied: the password dialog
/// belongs to it.
@MainActor
public protocol RequestAuthorization: AnyObject {
    /// What the extension gets of it.
    var externalForm: Data { get }
}

/// What to tell the user about a request that came to nothing.
public struct RequestFailure: Equatable, Sendable {
    /// What has not happened.
    public var title: String
    /// Why, and what helps.
    public var explanation: String

    /// - Parameter request: `nil` when it was about ending a pause.
    public init(of request: GuardRequest?, _ error: GuardServiceError) {
        title = switch request {
        case .allowNextKill: "The next mass kill is not allowed"
        case .pause: "The guard is not paused"
        case .apply: "The settings have not changed"
        case nil: "The pause has not ended"
        }
        let advice: String? = switch error.code {
        case .busy: "Answer or close that password dialog first, then try again."
        case .unreachable: "Look at the state in the menu bar, and try again once the extension runs."
        // The reason says already what is wrong.
        case .cancelled, .notAuthorized, .invalidRequest, .failed: nil
        }
        explanation = [error.explanation, advice].compactMap(\.self).joined(separator: " ")
    }

    /// - Parameter error: Why the settings were not applied, whatever they are.
    public init(ofSettings error: GuardServiceError) {
        self.init(of: .apply(GuardConfiguration()), error)
    }
}

extension GuardServiceError {
    /// How a request has ended, for the system log.
    var name: String {
        switch code {
        case .cancelled: "cancelled"
        case .notAuthorized: "not-authorized"
        case .busy: "busy"
        case .invalidRequest: "invalid"
        case .failed: "failed"
        case .unreachable: "unreachable"
        }
    }
}
