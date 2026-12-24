public import Foundation

/// A time in which nothing is stopped, only written down.
public struct Pause: Sendable {
    /// The most seconds a pause can last, so that nobody forgets one.
    public static let longest: TimeInterval = 3600

    var url: URL

    /// - Parameter url: The file that holds the beginning and the end of the
    ///   pause.
    public init(url: URL) {
        self.url = url
    }

    /// Stops nothing from `start` until `date`, which must not be further away
    /// than `longest`. Replaces a pause that has begun already.
    public func begin(until date: Date, at start: Date = Date()) throws {
        try StoredPeriod(from: start, to: date).write(to: url)
    }

    /// Ends the pause early, if there is one.
    public func end() throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {}
    }

    /// When the pause ends, or `nil` when there is none at `date`.
    ///
    /// A pause that would only begin later does not count: the clock was set
    /// back. Neither does one that is longer than `longest`.
    public func endDate(at date: Date = Date()) -> Date? {
        guard let period = StoredPeriod(contentsOf: url), period.start != nil,
              period.contains(date, longest: Self.longest), date.timeIntervalSince1970 < period.end else {
            return nil
        }
        return Date(timeIntervalSince1970: period.end)
    }
}
