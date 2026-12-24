public import Foundation

/// A time in which nothing is stopped, only written down.
public struct Pause: Sendable {
    /// The most seconds a pause can last, so that nobody forgets one.
    public static let longest: TimeInterval = 3600

    var url: URL

    /// - Parameter url: The file that holds the end of the pause.
    public init(url: URL) {
        self.url = url
    }

    /// Stops nothing until `date`, which must not be further away than
    /// `longest`. Replaces a pause that has begun already.
    public func begin(until date: Date) throws {
        try url.write(Data(String(date.timeIntervalSince1970).utf8))
    }

    /// Ends the pause early, if there is one.
    public func end() throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {}
    }

    /// When the pause ends, or `nil` when there is none at `date`.
    ///
    /// An end further away than `longest` does not count: the clock was changed.
    public func endDate(at date: Date = Date()) -> Date? {
        guard let text = try? String(contentsOf: url, encoding: .utf8), let end = Double(text) else {
            return nil
        }
        let remaining = end - date.timeIntervalSince1970
        return remaining > 0 && remaining <= Self.longest ? Date(timeIntervalSince1970: end) : nil
    }
}
