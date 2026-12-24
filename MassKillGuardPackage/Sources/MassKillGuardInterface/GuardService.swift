public import Foundation

/// What the app and the extension have to agree on to talk to each other.
public enum GuardService {
    /// The Mach service of the extension.
    public static let name = "com.JH.MassKillGuard.Extension"

    /// The right that stands for the password of an administrator.
    public static let rightName = "com.JH.MassKillGuard.change"

    /// How many seconds an app has to say that it has notified the user. After that
    /// the extension does it.
    public static let notificationAnswerTime: TimeInterval = 2

    /// Packs a value for a message.
    public static func encode(_ value: some Encodable) throws -> Data {
        try JSONEncoder().encode(value)
    }

    /// Unpacks a value from a message.
    public static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try JSONDecoder().decode(type, from: data)
    }
}

/// What the app can ask the extension. Errors are what
/// `GuardServiceError(received:)` reads.
@objc public protocol GuardServiceProtocol {
    /// Replies with a `GuardStatus`. Everybody may ask.
    ///
    /// The reply and `statusDidChange` can overtake each other on the way: see
    /// `GuardStatus.revision`.
    func status(reply: @escaping @Sendable (Data) -> Void)

    /// Ends a pause early. Everybody may, because it only protects more.
    func resume(reply: @escaping @Sendable ((any Error)?) -> Void)

    // These ask for the password of an administrator. `authorization` is the
    // external form of an `AuthorizationRef` that the app has created without
    // asking for any right. When the connection ends before the password was
    // entered, nothing happens any more, even if it is entered later.

    /// Lets one mass kill go ahead.
    func allowNextKill(within seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void)

    /// Stops nothing for a while.
    func pause(for seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void)

    /// Replaces the settings. `configuration` is a `GuardConfiguration`. Fails
    /// when somebody else changes them while the password is entered.
    func apply(_ configuration: Data, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void)
}

/// What the extension tells every app that is connected.
///
/// Only so many connections are accepted, for each user and in total. An app
/// needs one, and one that is refused ends at once.
@objc public protocol GuardObserverProtocol {
    /// Something was logged. `event` is a `LoggedEvent`.
    ///
    /// When `shouldNotify` is true the user has to hear about it. The app
    /// replies whether it has seen to that; otherwise the extension does it. A
    /// source that goes on and on is only worth one notification, so
    /// `shouldNotify` can be false although the event was stopped. It is also
    /// false for apps of users who are not at the screen, and what they reply
    /// does not count.
    ///
    /// The app has to reply to every event, and soon: until it does, it is told
    /// nothing else, neither events nor changes of the status. If it has missed
    /// something by then, `statusDidChange` comes right after its reply.
    func eventDidOccur(_ event: Data, shouldNotify: Bool, reply: @escaping @Sendable (Bool) -> Void)

    /// Something about the guard has changed. `status` is a `GuardStatus`.
    ///
    /// This also comes when the app has missed something because it had not
    /// replied to an event. The status can be the same as before then, but there
    /// can be events that only the log has, so read the log again each time.
    func statusDidChange(_ status: Data)
}

/// What the guard does at the moment.
public struct GuardStatus: Codable, Equatable, Sendable {
    /// `CFBundleVersion` of the extension that runs.
    public var build: String
    public var startDate: Date
    public var configuration: GuardConfiguration
    /// Why the settings of the file do not apply, if they do not.
    public var configurationProblem: String?
    public var pausedUntil: Date?
    public var nextKillAllowedUntil: Date?
    /// Gets higher whenever something changes, for as long as a connection
    /// lasts. An app that has a status with a higher one already ignores this one.
    public var revision: Int

    /// Creates a status.
    public init(
        build: String, startDate: Date, configuration: GuardConfiguration, configurationProblem: String? = nil,
        pausedUntil: Date? = nil, nextKillAllowedUntil: Date? = nil, revision: Int = 0
    ) {
        self.build = build
        self.startDate = startDate
        self.configuration = configuration
        self.configurationProblem = configurationProblem
        self.pausedUntil = pausedUntil
        self.nextKillAllowedUntil = nextKillAllowedUntil
        self.revision = revision
    }
}

/// Why the extension has not done what the app asked for.
public struct GuardServiceError: LocalizedError, Equatable, Sendable {
    public enum Code: Int, Sendable {
        /// The user closed the password dialog. Nothing to complain about.
        case cancelled = 1
        /// There is no password, or it is not one of an administrator.
        case notAuthorized
        /// Another request waits for the password already.
        case busy
        /// The request itself makes no sense.
        case invalidRequest
        /// Everything was right, but it did not work.
        case failed
        /// The extension cannot be reached. Only the app comes to this.
        case unreachable
    }

    private static let domain = "com.JH.MassKillGuard.Error"

    public var code: Code
    /// The reason, as a sentence for the user.
    public var explanation: String

    public var errorDescription: String? {
        explanation
    }

    /// Creates an error.
    public init(_ code: Code, _ explanation: String) {
        self.code = code
        self.explanation = explanation
    }

    /// Reads an error that came with a reply, or that the connection reports.
    public init(received error: any Error) {
        if let error = error as? GuardServiceError {
            self = error
            return
        }
        let received = error as NSError
        if received.domain == Self.domain, let code = Code(rawValue: received.code) {
            self.init(code, received.localizedDescription)
        } else {
            let isUnreachable = (error as? CocoaError)?.isXPCConnectionError ?? false
            self.init(isUnreachable ? .unreachable : .failed, received.localizedDescription)
        }
    }

    /// The error as something that can be sent. A Swift error would lose its
    /// explanation on the way.
    public var transferable: NSError {
        NSError(domain: Self.domain, code: code.rawValue, userInfo: [NSLocalizedDescriptionKey: explanation])
    }
}
