import Darwin
public import Foundation
public import MassKillGuardInterface

/// Everything there is to say about an event, for somebody who does not know how
/// the guard works.
public struct EventDetails: Equatable, Sendable {
    /// A program that was aimed at.
    public struct Program: Equatable, Sendable {
        /// What people call it.
        public var name: String
        public var path: String
        public var processCount: Int
    }

    /// Something else that is known.
    public struct Fact: Equatable, Sendable {
        public var title: String
        public var value: String
        /// What does not fit there, if anything.
        public var explanation: String?
    }

    /// Longer commands are cut off, because to lay out a text of a megabyte takes
    /// very long.
    nonisolated static let longestCommand = 20000

    public var outcome: LoggedEvent.Outcome
    /// How it ended, in a few words.
    public var title: String
    /// The command, whole unless it is extremely long.
    public var command: String
    /// Why it was too much, and what the guard has done about it.
    public var explanation: String
    /// The programs with the most processes come first.
    public var programs: [Program]
    public var facts: [Fact]

    /// - Parameter userName: Returns the name of a user, if there is one.
    public init(
        of event: LoggedEvent, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent,
        userName: (UInt32) -> String? = Self.accountName
    ) {
        outcome = event.outcome
        title = Self.title(of: event)
        let command = event.command
        self.command = command.count > Self.longestCommand
            ? command.prefix(Self.longestCommand) + "…\n(Copy the event in the list to get the whole command.)" : command
        explanation = [Self.origin(of: event), Self.cause(of: event), Self.consequence(of: event)]
            .compactMap(\.self).joined(separator: " ")
        programs = event.programs.map { Program(name: LoggedEvent.programName(at: $0), path: $0, processCount: $1) }
            .sorted { ($1.processCount, $0.name, $0.path) < ($0.processCount, $1.name, $1.path) }

        let date = event.date.formatted(Date.FormatStyle(date: .long, time: .standard, locale: locale, timeZone: timeZone))
        facts = [Fact(title: "When", value: date)]
        if !event.ancestors.isEmpty {
            facts.append(Fact(
                title: "Started by", value: event.ancestors.map(LoggedEvent.programName).joined(separator: " ← "),
                explanation: event.ancestors.joined(separator: "\n")
            ))
        }
        facts.append(Fact(title: "User", value: userName(event.user).map { "\($0) (\(event.user))" } ?? "\(event.user)"))
        if let workingDirectory = event.workingDirectory {
            facts.append(Fact(title: "Directory", value: workingDirectory))
        }
        if let herdrPane = event.herdrPane {
            facts.append(Fact(title: "herdr pane", value: herdrPane))
        }
    }

    /// The name of an account on this Mac.
    public static func accountName(of user: UInt32) -> String? {
        getpwuid(user).map { String(cString: $0.pointee.pw_name) }
    }

    // MARK: - Explanations

    private static func title(of event: LoggedEvent) -> String {
        switch (event.outcome, event.layer) {
        case (.stopped, .launch): "Stopped before it could start"
        case (.stopped, .signal) where event.protectedProgramName != nil: "Protected program not ended"
        case (.stopped, .signal): "Stopped once there were too many"
        case (.observed, _): "Only recorded"
        case (.allowed, _): "Went ahead because it was allowed"
        case (.paused, _): "Went ahead during a pause"
        }
    }

    /// How the guard knows about it.
    private static func origin(of event: LoggedEvent) -> String {
        switch event.layer {
        case .launch:
            "This command looks for processes by itself and ends all that it finds. "
                + "Before it could start, the guard worked out which ones those are: \(event.summary)."
        // Each of these is judged alone, so there is nothing to count.
        case .signal where event.protectedProgramName != nil:
            "This program tried to end \(event.summary) by sending \(event.processCount == 1 ? "a signal" : "signals")."
        case .signal:
            "This program ended other processes one after the other, by sending a signal to each. "
                + "The guard counts such signals together when they follow each other closely. They went to \(event.summary)."
        }
    }

    /// Why that was too much, or `nil` when a version of the guard wrote it down
    /// that this app does not know.
    private static func cause(of event: LoggedEvent) -> String? {
        if let name = event.protectedProgramName {
            return event.processCount == 1
                ? "\(name) is set to be protected."
                : "Among them is \(name), which is set to be protected."
        }
        // The log has a case of `Verdict.Reason` as Swift prints it.
        guard let match = event.reason.wholeMatch(of: /(\w+)\((.*)\)/.dotMatchesNewlines()) else {
            return nil
        }
        let value = String(match.2)
        // Signals are judged one by one, so there it is where the limit was reached.
        let isSignal = event.layer == .signal
        switch match.1 {
        case "manyPrograms":
            return isSignal
                ? "When they got to \(value) different programs, that was too much."
                : "\(value) different programs at once are too much."
        case "severalAgentSessions":
            return isSignal
                ? "When they got to \(value) sessions of agents, that was too much."
                : "Among them are \(value) sessions of agents, which is too much."
        default:
            return nil
        }
    }

    private static func consequence(of event: LoggedEvent) -> String {
        let isAboutProtection = event.protectedProgramName != nil
        return switch (event.outcome, event.layer) {
        case (.stopped, .launch): "The command did not run, so nothing was ended."
        case (.stopped, .signal) where isAboutProtection:
            event.processCount == 1
                ? "The signal did not reach it, so it still runs."
                : "No signal reached it or anything else that is protected, so all of that still runs."
        case (.stopped, .signal): "The guard stopped the signals from then on. What they had reached before may have ended."
        // Whatever is protected is always stopped by now, so only an older version
        // has written this down.
        case (.observed, _) where isAboutProtection: "At that time the guard only recorded this, so nothing was stopped."
        case (.observed, _): "The guard is set to only record this, so nothing was stopped."
        case (.allowed, _) where isAboutProtection:
            "Somebody had allowed the next kill, and this one has used that up, so nothing was stopped."
        case (.allowed, _): "Somebody had allowed one mass kill, and this one has used that up, so nothing was stopped."
        case (.paused, _): "The guard was paused, so nothing was stopped."
        }
    }
}
