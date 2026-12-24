import Foundation
import MassKillGuardCore
@testable import MassKillGuardEngine
import MassKillGuardInterface
import Testing

@Suite("What the password dialog says about new settings")
struct SettingsChangeTests {
    private func description(from old: KillPolicy = KillPolicy(), to new: KillPolicy) -> String {
        var (oldSettings, newSettings) = (GuardConfiguration(), GuardConfiguration())
        oldSettings.policy = old
        newSettings.policy = new
        return SettingsChange(old: oldSettings, new: newSettings).description
    }

    @Test("numbers are told with what they mean")
    func numbers() {
        #expect(description(to: KillPolicy()) == "This changes the settings: nothing is different.")
        #expect(description(to: KillPolicy(programLimit: 9, agentSessionLimit: 0))
            == "This changes the settings: stop at 9 programs; no limit for agent sessions.")
        #expect(description(to: KillPolicy(windowSeconds: 2)) == "This changes the settings: count signals within 2.0 seconds.")
    }

    @Test("a time that stops nothing any more says so", arguments: [0, 1e-9, 0.009])
    func window(seconds: Double) {
        #expect(description(to: KillPolicy(windowSeconds: seconds)).contains("a series of kills is"))
        #expect(!description(to: KillPolicy(windowSeconds: seconds)).contains("e-"))
    }

    @Test("names that come and go are shown")
    func names() {
        #expect(description(to: KillPolicy(agentProgramNames: ["claude", "codex", "gemini"]))
            == #"This changes the settings: no longer recognize 1 agent: "agy"; recognize 1 more agent: "gemini"."#)
        #expect(description(
            from: KillPolicy(protectedCommands: [["herdr", "server"], ["tmux"]]),
            to: KillPolicy(protectedCommands: [["tmux"], ["my program", "run"]])
        ) == #"This changes the settings: no longer protect 1 command: "herdr server"; protect 1 more command: "'my program' run"."#)
    }

    @Test("a command looks the same as in the settings window", arguments: [["my program", "run"], ["a,b", ""], ["it's"]])
    func sameText(command: [String]) {
        let text = description(to: KillPolicy(protectedCommands: [["herdr", "server"], command]))
        #expect(text.contains("\"\(CommandText.text(of: command))\""))
    }

    @Test("when nothing is left, that is said", arguments: [[], [[]]] as [[[String]]])
    func nothingLeft(commands: [[String]]) {
        #expect(description(to: KillPolicy(protectedCommands: commands))
            == #"This changes the settings: no longer protect any command (so far "herdr server")."#)
        #expect(description(to: KillPolicy(agentProgramNames: Set(commands.map { $0.joined(separator: " ") })))
            == #"This changes the settings: no longer recognize any agent (so far "agy", "claude", "codex")."#)
    }

    @Test("a loss is seen at the beginning, however much there is")
    func manyNames() {
        let many = (1000 ..< 2000).map { "name\($0)" }
        let gain = description(to: KillPolicy(agentProgramNames: Set(many), protectedCommands: many.map { [$0] }))
        #expect(gain.hasPrefix(#"This changes the settings: no longer protect 1 command: "herdr server"; "#
                + #"no longer recognize 3 agents: "agy", "claude", "codex"; "#))
        #expect(gain.contains(#"protect 1000 more commands: "name1000", "name1001", "name1002" and 997 more"#))
        let loss = description(from: KillPolicy(protectedCommands: many.map { [$0] }), to: KillPolicy(protectedCommands: [["name1000"]]))
        #expect(loss == #"This changes the settings: no longer protect 999 commands: "name1001", "name1002", "name1003" and 996 more."#)
        #expect(gain.count < 600)
    }

    @Test("a name cannot change how the rest looks", arguments: [
        "a\nb", "a\u{0}b", "a\u{1B}[2Kb", "a\u{202E}b", "a\u{2028}b", "a\u{200B}b",
    ])
    func hiddenCharacters(name: String) {
        let text = description(to: KillPolicy(protectedCommands: [["herdr", "server"], [name]]))
        #expect(text.contains("a\u{FFFD}"))
        #expect(text.unicodeScalars.allSatisfy { scalar in
            ![.control, .format, .lineSeparator].contains(scalar.properties.generalCategory)
        })
    }

    @Test("a name is not longer than a few words, and cannot look like its own end")
    func longName() {
        // One character for whoever only counts those.
        let accents = "a" + String(repeating: "\u{301}", count: 50000)
        for name in [String(repeating: "x", count: 90000), accents] {
            let text = description(to: KillPolicy(protectedCommands: [["herdr", "server"], [name]]))
            #expect(text.unicodeScalars.count < 200)
            #expect(text.contains("…"))
        }
        let quoted = description(to: KillPolicy(protectedCommands: [["herdr", "server"], [#"a"; nothing else"#]]))
        #expect(quoted.contains(#": "'a'; nothing else'"."#))
    }

    @Test("a different name that looks the same is still a loss")
    func lookalikes() {
        let split = description(to: KillPolicy(protectedCommands: [["herdr server"]]))
        #expect(split.contains(#"no longer protect 1 command: "herdr server"; protect 1 more command: "'herdr server'""#))
        let old = KillPolicy(protectedCommands: [["a b"]])
        #expect(description(from: old, to: KillPolicy(protectedCommands: [["'a", "b'"]])).contains("no longer protect 1 command"))
    }

    @Test("another order is no change")
    func order() {
        let old = KillPolicy(protectedCommands: [["a"], ["b"]])
        #expect(description(from: old, to: KillPolicy(protectedCommands: [["b"], ["a"], ["a"]])).contains("nothing is different"))
    }
}
