import Foundation
import FoundationToolbox
import os
import MassKillGuardCore

/// One kill that was too much.
struct LoggedEvent: Codable, Equatable, Sendable {
    enum Layer: String, Codable, Sendable {
        /// `pkill` or `killall`, before it started.
        case launch
        /// Signals, once there were too many.
        case signal
    }

    enum Outcome: String, Codable, Sendable {
        case stopped
        /// Would have been stopped if the signals were not only observed.
        case observed
        /// Went ahead because somebody had allowed it.
        case allowed
    }

    var date: Date
    var layer: Layer
    var outcome: Outcome
    var reason: String
    var commandLine: [String]
    var user: UInt32
    var workingDirectory: String?
    var herdrPane: String?
    /// The programs that led to the command, the closest first.
    var ancestors: [String]
    /// The programs it aimed at, with the number of processes.
    var programs: [String: Int]

    var processCount: Int {
        programs.values.reduce(0, +)
    }

    /// The command as one would type it, not longer than fits a notification.
    var shortCommand: String {
        // Control characters could change what a terminal shows.
        let command = commandLine.map { $0.contains(" ") || $0.isEmpty ? "'\($0)'" : $0 }.joined(separator: " ")
            .unicodeScalars.map { scalar in
                scalar.properties.generalCategory == .control ? "\\u{\(String(scalar.value, radix: 16))}" : String(scalar)
            }.joined()
        return command.count > 120 ? command.prefix(119) + "…" : command
    }

    /// What was stopped, in a sentence.
    var explanation: String {
        switch layer {
        case .launch: "\(shortCommand) would have ended \(summary)"
        // Some of them have ended before there were too many.
        case .signal: "\(shortCommand) was stopped while it tried to end \(summary)"
        }
    }

    var summary: String {
        "\(processCount) process\(processCount == 1 ? "" : "es") of \(programs.count) program\(programs.count == 1 ? "" : "s")"
    }
}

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

    private var earlierURL: URL {
        url.appendingPathExtension("1")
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
                    _ = rename(url.path, earlierURL.path)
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

    /// All events, the oldest first.
    func events() -> [LoggedEvent] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return [earlierURL, url].flatMap { url in
            ((try? Data(contentsOf: url)) ?? Data()).split(separator: UInt8(ascii: "\n"))
                .compactMap { try? decoder.decode(LoggedEvent.self, from: $0) }
        }
    }
}
