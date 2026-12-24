import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardInterface
import Testing

@Suite("The details of an event")
struct EventDetailsTests {
    private func event(
        _ layer: LoggedEvent.Layer = .launch, _ outcome: LoggedEvent.Outcome = .stopped, reason: String = "manyPrograms(3)"
    ) -> LoggedEvent {
        LoggedEvent(
            date: Date(timeIntervalSince1970: 1_800_014_400), layer: layer, outcome: outcome, reason: reason,
            commandLine: ["pkill", "-f", "a b"], user: 501, workingDirectory: "/Users/me/Project", herdrPane: "w2A:p1",
            ancestors: ["/bin/zsh", "/Users/me/.local/share/claude/versions/2.0.14", "/opt/homebrew/bin/herdr", "/sbin/launchd"],
            programs: ["/bin/cat": 2, "/Applications/Xcode.app": 12, "/usr/bin/cat": 2]
        )
    }

    private func details(of event: LoggedEvent) -> EventDetails {
        EventDetails(of: event, locale: Locale(identifier: "en_GB"), timeZone: .gmt) { $0 == 501 ? "me" : nil }
    }

    @Test("the programs with the most processes come first")
    func programs() {
        #expect(details(of: event()).programs == [
            .init(name: "Xcode", path: "/Applications/Xcode.app", processCount: 12),
            .init(name: "cat", path: "/bin/cat", processCount: 2),
            .init(name: "cat", path: "/usr/bin/cat", processCount: 2),
        ])
    }

    @Test("a program has the name that people know", arguments: [
        ("/Applications/Google Chrome.app", "Google Chrome"),
        ("/usr/bin/python3.13", "python3.13"),
        ("/Users/me/.local/share/claude/versions/2.0.14", "claude"),
        ("/Users/me/.local/share/codex/v1.2.0-beta.3/codex", "codex"),
        ("/opt/tool/1.0/bin/7z", "7z"),
        ("kernel_task", "kernel_task"),
        // A process that had ended before anybody could ask for its path.
        ("4711", "4711"),
        ("", ""),
    ])
    func programNames(path: String, name: String) {
        #expect(EventDetails.programName(at: path) == name)
    }

    @Test("it says who it was, and where")
    func facts() {
        let facts = details(of: event()).facts
        #expect(facts.map(\.title) == ["When", "Started by", "User", "Directory", "herdr pane"])
        #expect(facts[0].value.contains("15 January 2027"))
        #expect(facts[0].value.contains("12:00:00"))
        #expect(facts.dropFirst().map(\.value) == ["zsh ← claude ← herdr ← launchd", "me (501)", "/Users/me/Project", "w2A:p1"])
        #expect(facts[1].explanation?.hasPrefix("/bin/zsh\n/Users/me/.local/share/claude") == true)
    }

    @Test("what is not known is left out")
    func missingFacts() {
        var event = event()
        (event.workingDirectory, event.herdrPane, event.ancestors, event.user) = (nil, nil, [], 502)
        let facts = details(of: event).facts
        #expect(facts.map(\.title) == ["When", "User"])
        #expect(facts[1].value == "502")
    }

    @Test("each way to end has a title and an explanation of its own", arguments: [
        (LoggedEvent.Layer.launch, LoggedEvent.Outcome.stopped, "Stopped before it could start", "nothing was ended."),
        (.signal, .stopped, "Stopped once there were too many", "may have ended."),
        (.signal, .observed, "Only recorded", "is set to only record this, so nothing was stopped."),
        (.launch, .allowed, "Went ahead because it was allowed", "has used that up, so nothing was stopped."),
        (.signal, .allowed, "Went ahead because it was allowed", "has used that up, so nothing was stopped."),
        (.launch, .paused, "Went ahead during a pause", "was paused, so nothing was stopped."),
        (.signal, .paused, "Went ahead during a pause", "was paused, so nothing was stopped."),
    ])
    func outcomes(layer: LoggedEvent.Layer, outcome: LoggedEvent.Outcome, title: String, end: String) {
        let details = details(of: event(layer, outcome))
        #expect(details.title == title)
        #expect(details.explanation.hasSuffix(end))
        #expect(details.explanation.contains(layer == .launch ? "looks for processes by itself" : "one after the other"))
        #expect(details.explanation.contains("16 processes of 3 programs"))
    }

    @Test("it says what was too much, if the app understands it", arguments: [
        (LoggedEvent.Layer.launch, "manyPrograms(41)", "41 different programs at once are too much."),
        (.signal, "manyPrograms(5)", "got to 5 different programs"),
        (.launch, "severalAgentSessions(2)", "2 sessions of agents"),
        (.signal, "severalAgentSessions(2)", "got to 2 sessions of agents"),
        (.launch, "protectedProgram(/opt/homebrew/bin/herdr)", "Among them is herdr, which is set to be protected."),
    ])
    func causes(layer: LoggedEvent.Layer, reason: String, expected: String) {
        #expect(details(of: event(layer, reason: reason)).explanation.contains(expected))
    }

    @Test("a reason that the app does not know is not shown", arguments: ["", "somethingNew(3)", "nonsense"])
    func unknownCause(reason: String) {
        let explanation = details(of: event(reason: reason)).explanation
        #expect(explanation.hasSuffix("3 programs. The command did not run, so nothing was ended."))
    }

    @Test("a command is there completely unless it is extremely long")
    func command() {
        var event = event()
        event.commandLine = ["pkill", String(repeating: "a", count: 10000)]
        #expect(details(of: event).command.count == 10006)
        event.commandLine = ["pkill", String(repeating: "a", count: 1_000_000)]
        #expect(details(of: event).command.count < 21000)
    }
}
