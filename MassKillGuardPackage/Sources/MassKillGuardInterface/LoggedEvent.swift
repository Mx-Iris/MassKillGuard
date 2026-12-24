public import Foundation

/// One kill that was too much.
public struct LoggedEvent: Codable, Equatable, Sendable {
    public enum Layer: String, Codable, Sendable {
        /// `pkill` or `killall`, before it started.
        case launch
        /// Signals, once there were too many.
        case signal
    }

    public enum Outcome: String, Codable, Sendable {
        case stopped
        /// Would have been stopped if the signals were not only observed.
        case observed
        /// Went ahead because somebody had allowed it.
        case allowed
        /// Went ahead because nothing was stopped at that time.
        case paused
    }

    public var date: Date
    public var layer: Layer
    public var outcome: Outcome
    public var reason: String
    public var commandLine: [String]
    public var user: UInt32
    public var workingDirectory: String?
    public var herdrPane: String?
    /// The programs that led to the command, the closest first.
    public var ancestors: [String]
    /// The programs it aimed at, with the number of processes.
    public var programs: [String: Int]

    /// Creates an event.
    public init(
        date: Date, layer: Layer, outcome: Outcome, reason: String, commandLine: [String], user: UInt32,
        workingDirectory: String?, herdrPane: String?, ancestors: [String], programs: [String: Int]
    ) {
        self.date = date
        self.layer = layer
        self.outcome = outcome
        self.reason = reason
        self.commandLine = commandLine
        self.user = user
        self.workingDirectory = workingDirectory
        self.herdrPane = herdrPane
        self.ancestors = ancestors
        self.programs = programs
    }

    public var processCount: Int {
        programs.values.reduce(0, +)
    }

    /// The command as one would type it, not longer than fits a notification.
    public var shortCommand: String {
        // Control characters could change what a terminal shows.
        let command = commandLine.map { $0.contains(" ") || $0.isEmpty ? "'\($0)'" : $0 }.joined(separator: " ")
            .unicodeScalars.map { scalar in
                scalar.properties.generalCategory == .control ? "\\u{\(String(scalar.value, radix: 16))}" : String(scalar)
            }.joined()
        return command.count > 120 ? command.prefix(119) + "…" : command
    }

    /// What was stopped, in a sentence.
    public var explanation: String {
        switch layer {
        case .launch: "\(shortCommand) would have ended \(summary)"
        // Some of them have ended before there were too many.
        case .signal: "\(shortCommand) was stopped while it tried to end \(summary)"
        }
    }

    public var summary: String {
        "\(processCount) process\(processCount == 1 ? "" : "es") of \(programs.count) program\(programs.count == 1 ? "" : "s")"
    }
}
