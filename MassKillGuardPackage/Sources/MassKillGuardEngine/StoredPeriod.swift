import Foundation

/// From when until when something counts, as a file holds it.
///
/// With the end alone, something would count again, or for longer, after the
/// clock was set back.
struct StoredPeriod {
    /// `nil` in a file of the first version, which only wrote the end.
    var start: Double?
    var end: Double

    init(from start: Date, to end: Date) {
        self.start = start.timeIntervalSince1970
        self.end = end.timeIntervalSince1970
    }

    /// - Returns: `nil` when there is no file or it makes no sense.
    init?(contentsOf url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        let times = parts.compactMap { Double($0) }.filter(\.isFinite)
        guard 1 ... 2 ~= times.count, times.count == parts.count else {
            return nil
        }
        start = times.count == 2 ? times[0] : nil
        end = times[times.count - 1]
    }

    func write(to url: URL) throws {
        try url.write(Data([start, end].compactMap(\.self).map { String($0) }.joined(separator: " ").utf8))
    }

    /// Whether it counts at `date`. One that is longer than `longest` never does.
    func contains(_ date: Date, longest: TimeInterval) -> Bool {
        let time = date.timeIntervalSince1970
        let earliest = start ?? time
        return earliest <= time && time <= end && end - earliest <= longest
    }
}
