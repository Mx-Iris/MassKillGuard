import Foundation
import FoundationToolbox
import os
import MassKillGuardInterface

/// Writes events to a file, one JSON object per line.
@Loggable(subsystem: "local.mass-kill-guard")
final class EventLog: Sendable {
    private let url: URL
    private let sizeLimit: Int
    private let lock = OSAllocatedUnfairLock()

    init(url: URL, sizeLimit: Int = 10_000_000) {
        self.url = url
        self.sizeLimit = sizeLimit
    }

    /// Adds an event. A log that cannot be written must not stop the guard.
    func append(_ event: LoggedEvent) {
        lock.withLock {
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let line = try encoder.encode(event) + Data("\n".utf8)
                if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > sizeLimit {
                    _ = rename(url.path, EventLogReader(url: url).earlierURL.path)
                }
                if !FileManager.default.fileExists(atPath: url.path) {
                    try url.write(Data())
                }
                let file = try FileHandle(forWritingTo: url)
                defer { try? file.close() }
                try file.seekToEnd()
                try file.write(contentsOf: line)
            } catch {
                #log(.error, "cannot write \(self.url.path, privacy: .public): \(error, privacy: .public)")
            }
        }
    }
}
