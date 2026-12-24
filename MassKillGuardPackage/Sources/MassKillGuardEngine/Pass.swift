public import Foundation

/// Permission for one mass kill within a short time.
public struct Pass: Sendable {
    /// The most seconds a permission can last.
    public static let longest: TimeInterval = 3600

    var url: URL

    /// - Parameter url: The file that stands for the permission.
    public init(url: URL) {
        self.url = url
    }

    /// Allows the next mass kill from `start` until `date`, which must not be
    /// further away than `longest`.
    public func grant(until date: Date, at start: Date = Date()) throws {
        try StoredPeriod(from: start, to: date).write(to: url)
    }

    /// When the permission ends, or `nil` when there is none at `date`. This does
    /// not use it up.
    ///
    /// One that would only begin later does not count: the clock was set back.
    public func endDate(at date: Date = Date()) -> Date? {
        guard let period = StoredPeriod(contentsOf: url), period.contains(date, longest: Self.longest) else {
            return nil
        }
        return Date(timeIntervalSince1970: period.end)
    }

    /// Uses up the permission.
    ///
    /// - Returns: Whether there was one that was still valid.
    func use(at date: Date = Date()) -> Bool {
        guard let period = StoredPeriod(contentsOf: url) else {
            return false
        }
        // Whoever removes the file has the permission, so only one kill can.
        return unlink(url.path) == 0 && period.contains(date, longest: Self.longest)
    }
}
