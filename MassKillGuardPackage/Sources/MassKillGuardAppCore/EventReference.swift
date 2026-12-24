import CryptoKit
public import Foundation
public import MassKillGuardInterface

/// Tells an event from all others without keeping it.
///
/// A notification can stay around for days and the user can still click on it, but it
/// has no room for a command of a megabyte or for hundreds of programs.
public struct EventReference: Equatable, Sendable {
    private enum Key {
        static let date = "eventDate"
        static let fingerprint = "eventFingerprint"
    }

    /// The log only keeps whole seconds, but the extension sends the exact time.
    public var date: Date
    /// Stands for everything else about the event.
    public var fingerprint: String

    /// - Parameter event: As the log has it, or as the extension has sent it.
    public init(to event: LoggedEvent) {
        date = event.date
        var undatedEvent = event
        undatedEvent.date = Date(timeIntervalSinceReferenceDate: 0)
        let encoder = JSONEncoder()
        // Otherwise the programs would be in another order each time.
        encoder.outputFormatting = .sortedKeys
        let digest = SHA256.hash(data: (try? encoder.encode(undatedEvent)) ?? Data())
        fingerprint = digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Whether this was made from the same event.
    func matches(_ event: LoggedEvent) -> Bool {
        abs(date.timeIntervalSince(event.date)) < 1 && fingerprint == EventReference(to: event).fingerprint
    }

    // MARK: - In a notification

    /// Reads what a notification has kept.
    ///
    /// - Returns: `nil` when there is nothing that makes sense.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let date = userInfo[Key.date] as? Double, date.isFinite, let fingerprint = userInfo[Key.fingerprint] as? String else {
            return nil
        }
        self.date = Date(timeIntervalSinceReferenceDate: date)
        self.fingerprint = fingerprint
    }

    /// What a notification keeps. It only has types that a property list can have.
    public var userInfo: [String: Any] {
        [Key.date: date.timeIntervalSinceReferenceDate, Key.fingerprint: fingerprint]
    }
}
