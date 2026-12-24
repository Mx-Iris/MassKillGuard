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
                let newline = Data("\n".utf8)
                let line = try encoder.encode(event) + newline
                if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > sizeLimit {
                    _ = rename(url.path, EventLogReader(url: url).earlierURL.path)
                }
                if !FileManager.default.fileExists(atPath: url.path) {
                    try url.write(Data())
                }
                let file = try FileHandle(forUpdating: url)
                defer { try? file.close() }
                let end = try file.seekToEnd()
                var isLineOpen = false
                if end > 0 {
                    try file.seek(toOffset: end - 1)
                    // This also moves on to the end again.
                    isLineOpen = try file.read(upToCount: 1) != newline
                }
                // When the disk was full, the last event can have been cut off. Together
                // with it, this one could not be read either.
                try file.write(contentsOf: isLineOpen ? newline + line : line)
            } catch {
                #log(.error, "cannot write \(self.url.path, privacy: .public): \(error, privacy: .public)")
            }
        }
    }
}
