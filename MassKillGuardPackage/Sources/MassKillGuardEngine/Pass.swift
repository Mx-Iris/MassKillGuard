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

    /// Allows the next mass kill until `date`.
    public func grant(until date: Date) throws {
        try url.write(Data(String(date.timeIntervalSince1970).utf8))
    }

    /// When the permission ends, or `nil` when there is none at `date`. This does
    /// not use it up.
    public func endDate(at date: Date = Date()) -> Date? {
        guard let end = storedEnd(), end.isFinite, date.timeIntervalSince1970 <= end else {
            return nil
        }
        return Date(timeIntervalSince1970: end)
    }

    /// Uses up the permission.
    ///
    /// - Returns: Whether there was one that was still valid.
    func use(at date: Date = Date()) -> Bool {
        guard let end = storedEnd() else {
            return false
        }
        // Whoever removes the file has the permission, so only one kill can.
        return unlink(url.path) == 0 && date.timeIntervalSince1970 <= end
    }

    private func storedEnd() -> Double? {
        (try? String(contentsOf: url, encoding: .utf8)).flatMap(Double.init)
    }
}
