import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardInterface
import Testing

/// A mass kill about which everything is known, unless a test says otherwise.
private func event(
    _ layer: LoggedEvent.Layer = .launch, reason: String = "manyPrograms(2)", commandLine: [String] = ["pkill", "-f", "cat"],
    directory: String? = "/Users/somebody/Project", herdrPane: String? = "w2A:p1",
    ancestors: [String] = ["/bin/zsh", "/Users/somebody/.local/share/claude/versions/2.0.14", "/sbin/launchd"],
    programs: [String: Int] = ["/bin/cat": 2, "/Applications/Xcode.app": 12]
) -> LoggedEvent {
    LoggedEvent(
        date: Date(timeIntervalSince1970: 1_800_014_400.75), layer: layer, outcome: .stopped, reason: reason,
        commandLine: commandLine, user: 501, workingDirectory: directory, herdrPane: herdrPane, ancestors: ancestors, programs: programs
    )
}

private func notification(about event: LoggedEvent) -> EventNotification {
    EventNotification(about: event, homeDirectory: "/Users/somebody")
}

@Suite("What a notification says")
struct EventNotificationTests {
    @Test("it tells what was stopped, how much would have ended, who it was and where", arguments: [
        (
            LoggedEvent.Layer.launch, "Mass kill stopped before it began",
            "pkill -f cat would have ended 14 processes of 2 programs.\nStarted by claude in herdr pane w2A:p1."
        ),
        (
            .signal, "Mass kill stopped partway",
            "pkill -f cat was stopped while it tried to end 14 processes of 2 programs.\nStarted by claude in herdr pane w2A:p1."
        ),
    ])
    func everything(layer: LoggedEvent.Layer, title: String, body: String) {
        let notification = notification(about: event(layer))
        #expect(notification.title == title)
        #expect(notification.body == body)
    }

    @Test("a protected program is named, and the two ways to stop it are told apart", arguments: [
        (
            LoggedEvent.Layer.signal, ["kill", "4711"], "/Applications/Xcode.app", ["/Applications/Xcode.app": 1],
            "kill 4711 was about to end Xcode.\nStarted by claude in herdr pane w2A:p1."
        ),
        (
            .signal, ["kill", "4711", "4712"], "/Applications/Xcode.app", ["/Applications/Xcode.app": 1, "/opt/homebrew/bin/herdr": 1],
            "kill 4711 4712 was about to end 2 processes of 2 programs including Xcode.\nStarted by claude in herdr pane w2A:p1."
        ),
        // One that is inside of another app has its own name, and not that of the other one.
        (
            .signal, ["kill", "4711"], "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app", ["/Applications/Xcode.app": 1],
            "kill 4711 was about to end Simulator.\nStarted by claude in herdr pane w2A:p1."
        ),
        (
            .launch, ["killall", "herdr"], "/opt/homebrew/bin/herdr", ["/opt/homebrew/bin/herdr": 1],
            "killall herdr did not run, because it would have ended herdr.\nStarted by claude in herdr pane w2A:p1."
        ),
        (
            .launch, ["pkill", "-f", "cat"], "/Applications/Xcode.app", ["/bin/cat": 2, "/Applications/Xcode.app": 12],
            "pkill -f cat did not run, because it would have ended 14 processes of 2 programs including Xcode.\n"
                + "Started by claude in herdr pane w2A:p1."
        ),
    ] as [(LoggedEvent.Layer, [String], String, [String: Int], String)])
    func protectedProgram(layer: LoggedEvent.Layer, commandLine: [String], path: String, programs: [String: Int], body: String) {
        let notification = notification(about: event(
            layer, reason: "protectedProgram(\(path))", commandLine: commandLine, programs: programs
        ))
        #expect(notification.title == "Protected program not ended")
        #expect(notification.body == body)
    }

    @Test("the name of a protected program cannot make the notification long or change its lines", arguments: [
        ("a\nb", #"a\u{a}b"#),
        (String(repeating: "a", count: 1000), String(repeating: "a", count: 39) + "…"),
        ("A (B)", "A (B)"),
    ])
    func protectedProgramName(name: String, shown: String) {
        let event = event(
            .signal, reason: "protectedProgram(/Applications/\(name).app)", commandLine: ["kill", "4711"], directory: nil, herdrPane: nil,
            ancestors: [], programs: ["/Applications/\(name).app": 1]
        )
        #expect(notification(about: event).body == "kill 4711 was about to end \(shown).")
    }

    @Test("without a pane it says the directory, and without that only who it was", arguments: [
        ("/Users/somebody/Project", "Started by claude in ~/Project."),
        ("/Users/somebody", "Started by claude in ~."),
        ("/Users/somebodyelse", "Started by claude in /Users/somebodyelse."),
        ("/a\nb", "Started by claude in /a\\u{a}b."),
        (nil, "Started by claude."),
    ] as [(String?, String)])
    func places(directory: String?, line: String) {
        #expect(notification(about: event(directory: directory, herdrPane: nil)).body.hasSuffix("programs.\n" + line))
    }

    @Test("a shell only counts when nobody else is behind it", arguments: [
        (["/bin/zsh", "/usr/bin/login", "/Applications/Utilities/Terminal.app", "/sbin/launchd"], "Started by Terminal in ~/Project."),
        (["/bin/zsh", "/usr/bin/sudo", "/sbin/launchd"], "Started by zsh in ~/Project."),
        (["/sbin/launchd"], "Started in ~/Project."),
        ([], "Started in ~/Project."),
    ] as [([String], String)])
    func starters(ancestors: [String], line: String) {
        #expect(notification(about: event(herdrPane: nil, ancestors: ancestors)).body.hasSuffix("programs.\n" + line))
    }

    @Test("when nothing is known about the source, there is no line about it")
    func unknownSource() {
        let body = notification(about: event(directory: nil, herdrPane: nil, ancestors: [])).body
        #expect(body == "pkill -f cat would have ended 14 processes of 2 programs.")
    }

    @Test("a single program is no plural")
    func oneProgram() {
        #expect(notification(about: event(programs: ["/usr/bin/node": 1])).body.contains("ended 1 process of 1 program.\n"))
        #expect(notification(about: event(programs: ["/usr/bin/node": 9])).body.contains("ended 9 processes of 1 program.\n"))
    }

    @Test("however long the names are, all of it fits")
    func longNames() {
        let long = String(repeating: "a", count: 100_000)
        let notification = notification(about: event(commandLine: ["pkill", "-f", long], herdrPane: long, ancestors: ["/bin/" + long]))
        #expect(notification.body.count < 250)
        #expect(notification.body.hasPrefix("pkill -f aaa"))
        #expect(notification.body.contains("… would have ended 14 processes of 2 programs."))
        #expect(notification.groupIdentifier.count <= 200)
        // The end of a directory tells more than its beginning.
        let directory = "/Volumes/" + String(repeating: "directory/", count: 100) + "Project"
        let line = EventNotification(about: event(directory: directory, herdrPane: nil)).body.split(separator: "\n").last
        #expect(line?.hasPrefix("Started by claude in …") == true)
        #expect(line?.hasSuffix("/directory/Project.") == true)
        #expect((line?.count ?? 0) < 100)
    }

    @Test("it does not send anybody to the command line, because it has a button")
    func buttons() {
        #expect(!notification(about: event()).body.contains("sudo"))
        #expect(EventNotification.Action.allCases.map(\.title) == ["Show", "Allow Next Time…"])
    }

    @Test("what comes from the same place belongs together, and each event is another notification")
    func groups() {
        let first = notification(about: event())
        let second = notification(about: event(commandLine: ["killall", "node"], directory: "/tmp"))
        #expect(first.groupIdentifier == second.groupIdentifier)
        #expect(first.identifier != second.identifier)
        #expect(notification(about: event(herdrPane: "w2A:p2")).groupIdentifier != first.groupIdentifier)
        let withoutPane = [event(herdrPane: nil), event(directory: "/tmp", herdrPane: nil)].map { notification(about: $0).groupIdentifier }
        #expect(Set(withoutPane).count == 2)

        var later = event()
        later.date += 1
        #expect(notification(about: later).identifier != first.identifier)
    }
}

@Suite("Finding the event of a notification again")
struct EventReferenceTests {
    /// What the system gives back later on, maybe to another process.
    private func returned(_ reference: EventReference) throws -> (userInfo: [AnyHashable: Any], size: Int) {
        let data = try PropertyListSerialization.data(fromPropertyList: reference.userInfo, format: .binary, options: 0)
        let userInfo = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        return (userInfo, data.count)
    }

    /// As the guard writes it down and the app reads it.
    private func logged(_ event: LoggedEvent) throws -> LoggedEvent {
        try EventLogReader.decoder.decode(LoggedEvent.self, from: LogFixture.lines([event]))
    }

    /// The most that an event can have.
    private var hugeEvent: LoggedEvent {
        let programs = Dictionary(uniqueKeysWithValues: (1 ... 500).map { ("/Applications/Application Number \($0).app", $0) })
        return event(commandLine: ["pkill", "-f", String(repeating: "ä\n", count: 500_000)], programs: programs)
    }

    @Test("what a notification keeps leads to the event in the log, although that has no fractions of a second")
    func roundTrip() throws {
        for event in [event(), event(.signal, directory: nil, herdrPane: nil, ancestors: []), hugeEvent] {
            let reference = try #require(EventReference(userInfo: returned(EventReference(to: event)).userInfo))
            #expect(reference == EventReference(to: event))
            #expect(reference.matches(event))
            #expect(try reference.matches(logged(event)))
        }
    }

    @Test("it is small, however large the event is")
    func size() throws {
        #expect(try returned(EventReference(to: hugeEvent)).size < 300)
    }

    @Test("another event does not match, even if only one thing is different")
    func otherEvents() {
        let reference = EventReference(to: event())
        #expect(!reference.matches(event(commandLine: ["pkill", "-f", "dog"])))
        #expect(!reference.matches(event(programs: ["/bin/cat": 2, "/Applications/Xcode.app": 13])))
        #expect(!reference.matches(event(directory: nil)))
        var later = event()
        later.date += 1
        #expect(!reference.matches(later))
    }

    @Test("something that no event has made is no reference", arguments: [
        [:], ["eventDate": 1.5], ["eventFingerprint": "a"], ["eventDate": "today", "eventFingerprint": "a"],
        ["eventDate": Double.nan, "eventFingerprint": "a"],
    ] as [[String: any Sendable]])
    func nonsense(userInfo: [String: any Sendable]) {
        let userInfo = userInfo as [AnyHashable: Any]
        #expect(EventReference(userInfo: userInfo) == nil)
        #expect(NotificationResponse(.show, userInfo: userInfo) == .showEvent(nil))
        #expect(NotificationResponse(.allowNextKill, userInfo: userInfo) == .allowNextKill)
    }
}
