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

    /// The command about as one would type it, in one line and not longer than fits a
    /// notification.
    public var shortCommand: String {
        let limit = 120
        var parts: [String] = []
        var length = 0
        var isCut = false
        // Lists and menus ask for this again and again, and an argument can have a
        // megabyte. So this stops as soon as there is too much.
        for argument in commandLine {
            guard length <= limit + 1 else {
                break
            }
            let beginning = argument.prefix(limit + 1)
            isCut = isCut || beginning.endIndex < argument.endIndex
            // Agents like to run scripts of several lines. Only what indents a line is
            // left out, because a pattern can begin with a space.
            let lines = beginning.split(whereSeparator: \.isNewline)
            let line = lines.enumerated().map { $0 == 0 ? $1 : $1.drop(while: \.isWhitespace) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            parts.append(line.isEmpty || line.contains(" ") ? "'\(line)'" : line)
            length += line.count + 1
        }
        let command = Self.showingControlCharacters(in: parts.joined(separator: " "))
        return isCut || command.count > limit ? command.prefix(limit - 1) + "…" : command
    }

    /// The whole command, quoted so that a shell takes it apart the same way. A
    /// script in it keeps its lines, so this is not for a terminal.
    public var command: String {
        Self.showingControlCharacters(in: commandLine.map(Self.quoted).joined(separator: " "), except: ["\n", "\t"])
    }

    private static func quoted(_ argument: String) -> String {
        let isPlain = argument.unicodeScalars.allSatisfy { scalar in
            scalar.properties.isAlphabetic || scalar.properties.numericType != nil || "_-+=:,./@%".unicodeScalars.contains(scalar)
        }
        return isPlain && !argument.isEmpty ? argument : "'\(argument.replacing("'", with: #"'\''"#))'"
    }

    /// Control characters could change what a terminal shows.
    public static func showingControlCharacters(in text: String, except harmless: Set<Unicode.Scalar> = []) -> String {
        text.unicodeScalars.map { scalar in
            scalar.properties.generalCategory == .control && !harmless.contains(scalar)
                ? "\\u{\(String(scalar.value, radix: 16))}"
                : String(scalar)
        }.joined()
    }

    /// What happened, in a sentence without its period.
    public var explanation: String {
        explanation(of: shortCommand)
    }

    /// - Parameter command: What stands for the command, where there is less room.
    public func explanation(of command: String) -> String {
        if let protectedProgramName {
            return explanation(of: command, aimedAt: protectedProgramName)
        }
        return switch (outcome, layer) {
        case (.stopped, .launch): "\(command) would have ended \(summary)"
        // Some of them have ended before there were too many.
        case (.stopped, .signal): "\(command) was stopped while it tried to end \(summary)"
        case (.observed, _): "\(command) aimed at \(summary) and was only recorded"
        case (.allowed, _): "\(command) aimed at \(summary) and went ahead because it was allowed"
        case (.paused, _): "\(command) aimed at \(summary) and went ahead during a pause"
        }
    }

    private func explanation(of command: String, aimedAt protectedProgramName: String) -> String {
        let target = processCount > 1 ? "\(summary) including \(protectedProgramName)" : protectedProgramName
        return switch (outcome, layer) {
        case (.stopped, .launch): "\(command) did not run, because it would have ended \(target)"
        // Everything in such an event was spared, and nothing else is a part of it.
        case (.stopped, .signal): "\(command) was about to end \(target)"
        case (.observed, _): "\(command) aimed at \(target) and was only recorded"
        case (.allowed, _): "\(command) aimed at \(target) and went ahead because it was allowed"
        case (.paused, _): "\(command) aimed at \(target) and went ahead during a pause"
        }
    }

    public var summary: String {
        "\(processCount) process\(processCount == 1 ? "" : "es") of \(programs.count) program\(programs.count == 1 ? "" : "s")"
    }

    // MARK: - Names

    /// What people call the program that is set to be protected, or `nil` when the
    /// event is about how much would have ended. That it was spared is only true if
    /// the event was stopped.
    public var protectedProgramName: String? {
        // The log has a case of `Verdict.Reason` as Swift prints it.
        let beginning = "protectedProgram("
        guard reason.hasPrefix(beginning), reason.hasSuffix(")") else {
            return nil
        }
        let path = String(reason.dropFirst(beginning.count).dropLast())
        let name = Self.showingControlCharacters(in: Self.programName(at: path))
        return name.count > Self.longestName ? name.prefix(Self.longestName - 1) + "…" : name
    }

    /// Whoever makes an app chooses its name.
    private static let longestName = 40

    /// What people call the program at a path: an app without its extension, and
    /// not the version of a program that keeps each of them in a file or folder of
    /// its own.
    public static func programName(at path: String) -> String {
        let components = path.split(separator: "/")
        let name = components.last { component in
            // The name of an app can be a number.
            component.hasSuffix(".app")
                || component.wholeMatch(of: /v?[0-9]+([.-][0-9A-Za-z]+)*/) == nil && !["versions", "bin"].contains(component.lowercased())
        } ?? components.last
        guard let name else {
            return path
        }
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : String(name)
    }
}
