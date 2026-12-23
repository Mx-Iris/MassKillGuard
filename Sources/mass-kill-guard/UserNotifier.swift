import Foundation
import os

/// Tells whoever is logged in. A command that is stopped only shows
/// "Killed: 9" and cannot explain anything itself.
final class UserNotifier: Sendable {
    private let interval: TimeInterval
    private let lastTimes = OSAllocatedUnfairLock(initialState: [String: Date]())

    /// - Parameter interval: Seconds in which one source is only mentioned once.
    init(interval: TimeInterval = 10) {
        self.interval = interval
    }

    /// Shows a notification about a kill that was stopped.
    func notify(about event: LoggedEvent, source: String) {
        let isNew = lastTimes.withLock { times in
            let now = Date()
            times = times.filter { now.timeIntervalSince($0.value) < interval }
            defer { times[source] = times[source] ?? now }
            return times[source] == nil
        }
        guard isNew, let user = Self.loggedInUser() else {
            return
        }
        let verb = event.layer == .launch ? "would have ended" : "went on to end"
        let place = event.herdrPane.map { "herdr pane \($0)" } ?? event.workingDirectory.map { "in \($0)" }
        let body = ["\(event.shortCommand) \(verb) \(event.summary)", place, "To allow it: sudo mass-kill-guard allow"]
            .compactMap(\.self).joined(separator: ". ")
        // Starting these programs asks the guard itself, so never wait for them
        // while something waits for a decision.
        Thread.detachNewThread {
            Self.show(title: "Mass kill stopped", body: body, to: user)
        }
    }

    /// The user at the screen, or `nil` at the login window.
    private static func loggedInUser() -> (identifier: uid_t, name: String)? {
        var status = stat()
        guard stat("/dev/console", &status) == 0, status.st_uid != 0, let entry = getpwuid(status.st_uid) else {
            return nil
        }
        return (status.st_uid, String(cString: entry.pointee.pw_name))
    }

    private static func show(title: String, body: String, to user: (identifier: uid_t, name: String)) {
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
            FileHandle.standardError.write(Data("cannot notify: \(error)\n".utf8))
        }
    }
}
