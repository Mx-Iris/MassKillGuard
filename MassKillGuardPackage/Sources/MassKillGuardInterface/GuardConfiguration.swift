public import MassKillGuardCore

/// The settings of the guard.
public struct GuardConfiguration: Codable, Equatable, Sendable {
    /// What to do about too many signals.
    public enum SignalMode: String, Codable, Sendable {
        /// Write down what would be stopped, and let it happen.
        case observe
        case enforce
    }

    public var policy = KillPolicy()
    public var signalMode = SignalMode.observe

    /// The standard settings.
    public init() {}

    /// Reads settings in which any part may be missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        policy = try container.decodeIfPresent(KillPolicy.self, forKey: .policy) ?? KillPolicy()
        signalMode = try container.decodeIfPresent(SignalMode.self, forKey: .signalMode) ?? .observe
    }

    /// What is wrong with the numbers, or `nil` when they make sense.
    public var problem: String? {
        if policy.programLimit < 0 || policy.agentSessionLimit < 0 {
            return "A limit cannot be negative."
        }
        guard policy.windowSeconds >= 0, policy.windowSeconds.isFinite else {
            return "The time in which signals count together cannot be negative."
        }
        return nil
    }
}
