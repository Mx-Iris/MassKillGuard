import Foundation
import MassKillGuardInterface

/// A log that goes away with the test, written the way the guard does it.
final class LogFixture {
    let url = FileManager.default.temporaryDirectory.appending(path: "MassKillGuardAppCoreTests-\(UUID().uuidString)/events.jsonl")

    init() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func append(_ events: [LoggedEvent]) throws {
        try append(Self.lines(events))
    }

    func append(_ data: Data) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data().write(to: url)
        }
        let file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        try file.write(contentsOf: data)
        try file.close()
    }

    /// Puts the file aside, as the guard does when it gets too long. The next
    /// event begins a new one.
    func rotate() throws {
        let earlierURL = EventLogReader(url: url).earlierURL
        try? FileManager.default.removeItem(at: earlierURL)
        try FileManager.default.moveItem(at: url, to: earlierURL)
    }

    static func lines(_ events: [LoggedEvent]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try Data(events.map { try encoder.encode($0) + Data("\n".utf8) }.joined())
    }
}
