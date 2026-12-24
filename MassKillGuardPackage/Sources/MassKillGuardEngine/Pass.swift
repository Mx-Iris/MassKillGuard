public import Foundation

/// Permission for one mass kill within a short time.
public struct Pass: Sendable {
    var url: URL

    /// - Parameter url: The file that stands for the permission.
    public init(url: URL) {
        self.url = url
    }

    /// Allows the next mass kill until `date`.
    public func grant(until date: Date) throws {
        try url.write(Data(String(date.timeIntervalSince1970).utf8))
    }

    /// Uses up the permission.
    ///
    /// - Returns: Whether there was one that was still valid.
    func use(at date: Date = Date()) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8), let end = Double(text) else {
            return false
        }
        // Whoever removes the file has the permission, so only one kill can.
        return unlink(url.path) == 0 && date.timeIntervalSince1970 <= end
    }
}
