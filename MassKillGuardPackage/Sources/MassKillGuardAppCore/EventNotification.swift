public import Foundation
public import MassKillGuardInterface

/// What a notification about something that was stopped says.
public struct EventNotification: Equatable, Sendable {
    /// What its buttons do.
    public enum Action: String, CaseIterable, Sendable {
        /// Opens the window with the event.
        case show
        /// Opens the password dialog. Nothing is allowed before that is answered.
        case allowNextKill = "allow-next-kill"

        /// What the button says.
        public var title: String {
            switch self {
            case .show: "Show"
            case .allowNextKill: "Allow Next Time…"
            }
        }
    }

    /// A banner has only a few lines, and how much would have ended has to fit too.
    static let longestCommand = 80
    static let longestDirectory = 60
    /// Whoever runs a command chooses the name of its pane.
    static let longestName = 40
    private static let longestGroupIdentifier = 200
    /// Programs that only pass on what somebody else wants.
    private static let intermediaries: Set = [
        "sh", "bash", "zsh", "dash", "fish", "csh", "tcsh", "ksh", "nu", "env", "login", "sudo", "launchd",
    ]

    /// Different for each event.
    public var identifier: String
    /// The same for everything that comes from one place, so that the system puts it
    /// together.
    public var groupIdentifier: String
    public var title: String
    public var body: String
    /// Finds the event again when the user clicks.
    public var event: EventReference

    /// - Parameters:
    ///   - event: Something that was stopped.
    ///   - homeDirectory: Directories within it begin with `~`.
    public init(about event: LoggedEvent, homeDirectory: String = NSHomeDirectory()) {
        let reference = EventReference(to: event)
        self.event = reference
        identifier = "\(Int(reference.date.timeIntervalSince1970.rounded(.down)))-\(reference.fingerprint)"
        groupIdentifier = String(Self.group(of: event).prefix(Self.longestGroupIdentifier))
        // The details say the same in more words.
        title = switch event.layer {
        case _ where event.protectedProgramName != nil: "Protected program not ended"
        case .launch: "Mass kill stopped before it began"
        case .signal: "Mass kill stopped partway"
        }
        let command = Self.shortened(event.shortCommand, to: Self.longestCommand)
        body = [event.explanation(of: command) + ".", Self.origin(of: event, homeDirectory: homeDirectory)]
            .compactMap(\.self).joined(separator: "\n")
    }

    private static func group(of event: LoggedEvent) -> String {
        event.herdrPane.map { "pane \($0)" } ?? event.workingDirectory.map { "directory \($0)" } ?? "other"
    }

    // MARK: - Who it was

    /// Who has started it and where, or `nil` when neither is known.
    private static func origin(of event: LoggedEvent, homeDirectory: String) -> String? {
        let starter = starter(of: event).map { " by \(oneLine($0, longest: longestName))" }
        let place = event.herdrPane.map { " in herdr pane \(oneLine($0, longest: longestName))" }
            ?? event.workingDirectory.map { " in \(shortenedDirectory($0, homeDirectory: homeDirectory))" }
        guard starter != nil || place != nil else {
            return nil
        }
        return "Started\(starter ?? "")\(place ?? "")."
    }

    /// The closest program that somebody would recognize. A shell is behind nearly
    /// every command.
    private static func starter(of event: LoggedEvent) -> String? {
        let names = event.ancestors.map(LoggedEvent.programName)
        return names.first { !intermediaries.contains($0) } ?? names.first { $0 != "launchd" }
    }

    private static func shortenedDirectory(_ directory: String, homeDirectory: String) -> String {
        let isWithinHome = directory == homeDirectory || directory.hasPrefix(homeDirectory + "/")
        let path = LoggedEvent.showingControlCharacters(
            in: isWithinHome ? "~" + directory.dropFirst(homeDirectory.count) : directory
        )
        // The end tells more than the beginning.
        return path.count > longestDirectory ? "…" + path.suffix(longestDirectory - 1) : path
    }

    private static func oneLine(_ text: String, longest: Int) -> String {
        shortened(LoggedEvent.showingControlCharacters(in: text), to: longest)
    }

    private static func shortened(_ text: String, to length: Int) -> String {
        text.count > length ? text.prefix(length - 1) + "…" : text
    }
}
