import Foundation
import FoundationToolbox
import os
import MassKillGuardInterface

/// Keeps a source that goes on and on from causing one notification after the
/// other.
final class NotificationLimit: Sendable {
    private let interval: Duration
    /// Not the time on the wall: when that is set back, a source would not be
    /// mentioned for just as long.
    private let lastTimes = OSAllocatedUnfairLock(initialState: [String: ContinuousClock.Instant]())

    /// - Parameter interval: The time in which one source is only mentioned once.
    init(interval: Duration = .seconds(10)) {
        self.interval = interval
    }

    /// - Returns: Whether the source was not mentioned lately. It counts as
    ///   mentioned from now on.
    func allows(_ source: String) -> Bool {
        lastTimes.withLock { [interval] times in
            let now = ContinuousClock.now
            times = times.filter { $0.value.duration(to: now) < interval }
            defer { times[source] = times[source] ?? now }
            return times[source] == nil
        }
    }
}

/// Tells whoever is logged in when no app does. A command that is stopped only
/// shows "Killed: 9" and cannot explain anything itself.
@Loggable(subsystem: "local.mass-kill-guard")
enum UserNotifier {
    /// Shows a notification about a kill that was stopped.
    static func notify(about event: LoggedEvent) {
        guard let user = loggedInUser() else {
            return
        }
        let (title, body) = texts(about: event)
        // Starting these programs asks the guard itself, so never wait for them
        // while something waits for a decision.
        Thread.detachNewThread {
            if Self.show(title: title, body: body, to: user) {
                // Scripts/check-app.zsh reads this.
                #log(.default, "guard: notification by=osascript command=\(event.shortCommand, privacy: .public)")
            }
        }
    }

    /// What the notification says.
    static func texts(about event: LoggedEvent) -> (title: String, body: String) {
        let place = event.herdrPane.map { "herdr pane \($0)" } ?? event.workingDirectory.map { "in \($0)" }
        let body = [event.explanation, place, "To allow it: sudo mass-kill-guard allow"]
            .compactMap(\.self).joined(separator: ". ")
        return (event.protectedProgramName == nil ? "Mass kill stopped" : "Protected program not ended", body)
    }

    /// The user at the screen, or `nil` at the login window.
    private static func loggedInUser() -> (identifier: uid_t, name: String)? {
        guard let identifier = ConsoleUser.identifier, let entry = getpwuid(identifier) else {
            return nil
        }
        return (identifier, String(cString: entry.pointee.pw_name))
    }

    /// - Returns: Whether the system has taken it.
    private static func show(title: String, body: String, to user: (identifier: uid_t, name: String)) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/launchctl")
        // The texts are arguments and not a part of the script, so nothing in
        // a command line can turn into AppleScript.
        process.arguments = [
            "asuser", String(user.identifier), "/usr/bin/sudo", "-n", "-u", user.name, "/usr/bin/osascript",
            "-e", "on run argv",
            "-e", "display notification (item 1 of argv) with title (item 2 of argv) sound name \"Basso\"",
            "-e", "end run", "--", body, title,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.standardError
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            #log(.error, "cannot notify: \(error, privacy: .public)")
            return false
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            #log(.error, "cannot notify: osascript has ended with \(process.terminationStatus, privacy: .public)")
            return false
        }
        return true
    }
}
