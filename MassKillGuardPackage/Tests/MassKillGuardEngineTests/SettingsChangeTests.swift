import Foundation
import MassKillGuardCore
@testable import MassKillGuardEngine
import MassKillGuardInterface
import System
import Testing

private let xcode = ProtectedApp(path: "/Applications/Xcode.app")
private let chrome = ProtectedApp(path: "/Applications/Google Chrome.app", scope: .allProcesses)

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

    @Test("apps that are protected, or not any more, are told with their places", arguments: [
        ([], [xcode], #"protect 1 more app: "/Applications/Xcode.app""#),
        ([xcode, chrome], [chrome], #"no longer protect 1 app: "/Applications/Xcode.app""#),
        ([xcode], [], #"no longer protect any app (so far "/Applications/Xcode.app")"#),
        ([], [xcode, chrome], #"protect 2 more apps: "/Applications/Google Chrome.app", "/Applications/Xcode.app""#),
        ([xcode, chrome], [chrome, xcode], "nothing is different"),
    ] as [([ProtectedApp], [ProtectedApp], String)])
    func apps(old: [ProtectedApp], new: [ProtectedApp], expected: String) {
        #expect(description(from: KillPolicy(protectedApps: old), to: KillPolicy(protectedApps: new))
            == "This changes the settings: \(expected).")
    }

    @Test("another scope is told")
    func scopes() {
        let paths: [FilePath] = ["/Applications/Xcode.app", "/Applications/Notes.app"]
        let narrow = paths.map { ProtectedApp(path: $0) }
        let wide = paths.map { ProtectedApp(path: $0, scope: .allProcesses) }
        #expect(description(from: KillPolicy(protectedApps: [wide[0]]), to: KillPolicy(protectedApps: [narrow[0]]))
            == #"This changes the settings: protect only the main process of 1 app: "/Applications/Xcode.app"."#)
        #expect(description(from: KillPolicy(protectedApps: wide), to: KillPolicy(protectedApps: narrow)) == "This changes the settings: "
            + #"protect only the main process of 2 apps: "/Applications/Notes.app", "/Applications/Xcode.app"."#)
        #expect(description(from: KillPolicy(protectedApps: [narrow[0]]), to: KillPolicy(protectedApps: [wide[0]]))
            == #"This changes the settings: protect all processes of 1 app: "/Applications/Xcode.app"."#)
    }

    @Test("what is lost comes first, and what is gained last")
    func orderOfChanges() {
        let old = KillPolicy(protectedApps: [xcode, chrome, ProtectedApp(path: "/Applications/Notes.app")])
        let new = KillPolicy(
            programLimit: 9, agentProgramNames: ["claude", "codex", "gemini"], protectedCommands: [["tmux"]],
            protectedApps: [
                ProtectedApp(path: "/Applications/Google Chrome.app"), ProtectedApp(path: "/Applications/Notes.app", scope: .allProcesses),
                ProtectedApp(path: "/Applications/Mail.app"),
            ]
        )
        #expect(description(from: old, to: new) == "This changes the settings: "
            + #"no longer protect 1 app: "/Applications/Xcode.app"; no longer protect 1 command: "herdr server"; "#
            + #"protect only the main process of 1 app: "/Applications/Google Chrome.app"; no longer recognize 1 agent: "agy"; "#
            + #"stop at 9 programs; protect 1 more app: "/Applications/Mail.app"; "#
            + #"protect all processes of 1 app: "/Applications/Notes.app"; protect 1 more command: "tmux"; "#
            + #"recognize 1 more agent: "gemini"."#)
    }

    @Test("the same app is no change when only its path is written differently")
    func equivalentPaths() {
        let short = ProtectedApp(path: "/System/Cryptexes/App/System/Applications/Safari.app")
        let long = ProtectedApp(path: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        #expect(description(from: KillPolicy(protectedApps: [short]), to: KillPolicy(protectedApps: [long]))
            == "This changes the settings: nothing is different.")
    }

    @Test("however its path looks, it can be seen which app it is", arguments: [
        ("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app", "…exes/App/System/Applications/Safari.app"),
        ("/Applications/a\nb\u{202E}\"c.app", "/Applications/a\u{FFFD}b\u{FFFD}'c.app"),
    ])
    func strangePaths(path: String, shown: String) {
        #expect(description(to: KillPolicy(protectedApps: [ProtectedApp(path: FilePath(path))]))
            == "This changes the settings: protect 1 more app: \"\(shown)\".")
    }

    @Test("many apps do not push a loss out of sight")
    func manyApps() {
        let many = (1000 ..< 2000).map { ProtectedApp(path: FilePath("/Applications/\($0).app")) }
        #expect(description(from: KillPolicy(protectedApps: [xcode]), to: KillPolicy(protectedApps: many)) == "This changes the settings: "
            + #"no longer protect 1 app: "/Applications/Xcode.app"; protect 1000 more apps: "#
            + #""/Applications/1000.app", "/Applications/1001.app", "/Applications/1002.app" and 997 more."#)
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
