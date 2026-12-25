import Foundation
import MassKillGuardCore
@testable import MassKillGuardEngine
import MassKillGuardInterface
import System
import Testing

/// A directory that goes away with the test.
final class TemporaryDirectory {
    let paths: GuardPaths
    private let url = FileManager.default.temporaryDirectory.appending(path: "MassKillGuardEngineTests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        paths = GuardPaths(root: url.path)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

@Suite("Settings")
struct ConfigurationStoreTests {
    @Test("without a file the standard settings apply")
    func missing() throws {
        let store = ConfigurationStore(url: try TemporaryDirectory().paths.configuration)
        #expect(store.current == GuardConfiguration())
        #expect(store.current.policy.programLimit == 5)
        #expect(store.current.signalMode == .observe)
    }

    @Test("what a file leaves out keeps its standard value, and changes count at once")
    func partial() throws {
        let directory = try TemporaryDirectory()
        let store = ConfigurationStore(url: directory.paths.configuration)
        _ = store.current
        try directory.paths.configuration.write(Data(#"{"policy": {"programLimit": 9}}"#.utf8))
        #expect(store.current.policy == KillPolicy(programLimit: 9))
        try store.update { $0.signalMode = .enforce }
        #expect(store.current.policy.programLimit == 9)
        #expect(store.current.signalMode == .enforce)
    }

    @Test("a broken file means the standard settings, and is never replaced")
    func broken() throws {
        let directory = try TemporaryDirectory()
        let text = Data(#"{"policy": {"programLimit": 9}"#.utf8)
        try directory.paths.configuration.write(text)
        let store = ConfigurationStore(url: directory.paths.configuration)
        #expect(store.current == GuardConfiguration())
        #expect(store.problem != nil)
        #expect(throws: InvalidConfiguration.self) {
            try store.update { $0.signalMode = .enforce }
        }
        #expect(try Data(contentsOf: directory.paths.configuration) == text)
    }

    @Test("what is wrong with a broken file is told without the names of types", arguments: [
        (#"{"policy": {"programLimit": 9}"#, "not valid JSON"),
        (#"{"policy": {"programLimit": "many"}}"#, #"In "policy.programLimit": "#),
        (#"{"policy": {"protectedCommands": [["herdr"], 5]}}"#, #"In "policy.protectedCommands."#),
        (#"{"signalMode": "sometimes"}"#, #"In "signalMode": "#),
    ])
    func explanation(text: String, part: String) throws {
        let directory = try TemporaryDirectory()
        try directory.paths.configuration.write(Data(text.utf8))
        let store = ConfigurationStore(url: directory.paths.configuration)
        let problem = try #require(store.problem)
        #expect(problem.hasPrefix(directory.paths.configuration.path + " cannot be understood. "))
        #expect(problem.contains(part))
        for name in ["DecodingError", "Context", "codingPath", "Swift."] {
            #expect(!problem.contains(name))
        }
        #expect { try store.update { $0.signalMode = .enforce } } throws: { error in
            (error as? InvalidConfiguration)?.reason.contains(part) == true
        }
    }

    @Test("numbers that would turn a rule off count as a broken file", arguments: [
        #"{"signalMode": "enforce", "policy": {"programLimit": -5}}"#,
        #"{"signalMode": "enforce", "policy": {"agentSessionLimit": -1}}"#,
        #"{"signalMode": "enforce", "policy": {"windowSeconds": -1}}"#,
    ])
    func negativeNumbers(text: String) throws {
        let directory = try TemporaryDirectory()
        try directory.paths.configuration.write(Data(text.utf8))
        let store = ConfigurationStore(url: directory.paths.configuration)
        #expect(store.current == GuardConfiguration())
        #expect(store.problem?.contains("cannot be negative") == true)
        #expect(throws: InvalidConfiguration.self) {
            try store.update { $0.signalMode = .observe }
        }
        #expect(try Data(contentsOf: directory.paths.configuration) == Data(text.utf8))
    }

    @Test("protected apps are read from the file, by default with their main process only, and written back")
    func protectedApps() throws {
        let directory = try TemporaryDirectory()
        let store = ConfigurationStore(url: directory.paths.configuration)
        #expect(store.current.policy.protectedApps.isEmpty)
        try directory.paths.configuration.write(Data(#"""
        {"policy": {"protectedApps": [
            {"path": "/Applications/Xcode.app"}, {"path": "/Applications/Google Chrome.app", "scope": "allProcesses"}
        ]}}
        """#.utf8))
        let apps = [
            ProtectedApp(path: "/Applications/Xcode.app", scope: .mainProcess),
            ProtectedApp(path: "/Applications/Google Chrome.app", scope: .allProcesses),
        ]
        #expect(store.problem == nil)
        #expect(store.current.policy == KillPolicy(protectedApps: apps))
        try store.update { $0.signalMode = .enforce }
        #expect(ConfigurationStore(url: directory.paths.configuration).current.policy.protectedApps == apps)
    }

    @Test("a protected app that could never match, or is there twice, counts as a broken file", arguments: [
        (#"[{"path": "Xcode.app"}]"#, #""Xcode.app" is not the path of an app."#),
        (#"[{"path": ""}]"#, "\"\" is not the path of an app."),
        (#"[{"path": "/Applications/Xcode"}]"#, #""/Applications/Xcode" is not the path of an app."#),
        (#"[{"path": "/Applications/Xcode.app/Contents/MacOS/Xcode"}]"#, "is not the path of an app."),
        (
            #"[{"path": "/Applications/Xcode.app"}, {"path": "/Applications/Xcode.app/", "scope": "allProcesses"}]"#,
            #"The app "/Applications/Xcode.app" is in the list of protected apps twice."#
        ),
        (
            #"[{"path": "/System/Cryptexes/App/Safari.app"}, {"path": "/System/Volumes/Preboot/Cryptexes/App/Safari.app"}]"#,
            "is in the list of protected apps twice."
        ),
        (#"[{"scope": "allProcesses"}]"#, #"In "policy.protectedApps."#),
        (#"[{"path": "/Applications/Xcode.app", "scope": "some"}]"#, #"In "policy.protectedApps."#),
    ])
    func wrongProtectedApps(list: String, part: String) throws {
        let directory = try TemporaryDirectory()
        let text = Data(#"{"policy": {"protectedApps": \#(list)}}"#.utf8)
        try directory.paths.configuration.write(text)
        let store = ConfigurationStore(url: directory.paths.configuration)
        #expect(store.current == GuardConfiguration())
        #expect(try #require(store.problem).contains(part))
        #expect(throws: InvalidConfiguration.self) {
            try store.update { $0.signalMode = .enforce }
        }
        #expect(try Data(contentsOf: directory.paths.configuration) == text)
    }

    @Test("settings that are there but cannot be read are a problem too, and only none at all are fine")
    func unreadable() throws {
        let directory = try TemporaryDirectory()
        let url = directory.paths.configuration
        #expect(ConfigurationStore(url: url).problem == nil)
        // Whatever the reason is, somebody who has set something has to find out.
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = ConfigurationStore(url: url)
        #expect(store.current == GuardConfiguration())
        #expect(store.problem?.hasPrefix(url.path) == true)
        #expect(throws: InvalidConfiguration.self) {
            try store.update { $0.signalMode = .enforce }
        }
    }
}

@Suite("The log")
struct EventLogTests {
    private func event(_ number: UInt32) -> LoggedEvent {
        LoggedEvent(
            date: Date(timeIntervalSince1970: Double(number)), layer: .launch, outcome: .stopped, reason: "many",
            commandLine: ["pkill", "-f", "a \"b\" \\ c"], user: number, workingDirectory: "/tmp", herdrPane: nil,
            ancestors: ["/bin/zsh"], programs: ["/usr/bin/a": 2, "/usr/bin/b": 1]
        )
    }

    @Test("events come back the way they went in, the oldest first")
    func roundTrip() throws {
        let directory = try TemporaryDirectory()
        let log = EventLog(url: directory.paths.log)
        let reader = EventLogReader(url: directory.paths.log)
        #expect(reader.events().isEmpty)
        log.append(event(1))
        log.append(event(2))
        #expect(reader.events() == [event(1), event(2)])
    }

    @Test("a line that cannot be understood does not hide the others")
    func damage() throws {
        let directory = try TemporaryDirectory()
        let log = EventLog(url: directory.paths.log)
        log.append(event(1))
        let text = try Data(contentsOf: directory.paths.log)
        try directory.paths.log.write(text + Data("{\"date\": \n\n".utf8))
        log.append(event(2))
        #expect(EventLogReader(url: directory.paths.log).events() == [event(1), event(2)])
    }

    @Test("a log that gets too long starts anew and keeps the one before")
    func rotation() throws {
        let directory = try TemporaryDirectory()
        let log = EventLog(url: directory.paths.log, sizeLimit: 1000)
        for number in 1 ... 40 as ClosedRange<UInt32> {
            log.append(event(number))
        }
        let numbers = EventLogReader(url: directory.paths.log).events().map(\.user)
        #expect(numbers.last == 40)
        #expect(numbers == Array((numbers.first ?? 0) ... 40))
        #expect((2 ..< 20).contains(numbers.count))
    }

    @Test("a line that was cut off does not take the next event with it")
    func unfinishedLine() throws {
        let directory = try TemporaryDirectory()
        let log = EventLog(url: directory.paths.log)
        log.append(event(1))
        // As when the disk was full.
        let file = try FileHandle(forWritingTo: directory.paths.log)
        try file.seekToEnd()
        try file.write(contentsOf: Data(#"{"date":"2026-12"#.utf8))
        try file.close()
        log.append(event(2))
        log.append(event(3))
        #expect(EventLogReader(url: directory.paths.log).events().map(\.user) == [1, 2, 3])
    }

    @Test("an event is described in one line")
    func description() {
        #expect(event(1).shortCommand == #"pkill -f 'a "b" \ c'"#)
        var escaping = event(1)
        escaping.commandLine = ["pkill", "a\u{1B}[2Kb\n"]
        #expect(escaping.shortCommand == #"pkill a\u{1b}[2Kb"#)
        #expect(event(1).summary == "3 processes of 2 programs")
    }

    @Test("what is said about an event fits how it ended", arguments: [
        (LoggedEvent.Layer.launch, LoggedEvent.Outcome.stopped, "killall a would have ended 3 processes of 2 programs"),
        (.signal, .stopped, "killall a was stopped while it tried to end 3 processes of 2 programs"),
        (.launch, .allowed, "killall a aimed at 3 processes of 2 programs and went ahead because it was allowed"),
        (.signal, .allowed, "killall a aimed at 3 processes of 2 programs and went ahead because it was allowed"),
        (.launch, .paused, "killall a aimed at 3 processes of 2 programs and went ahead during a pause"),
        (.signal, .paused, "killall a aimed at 3 processes of 2 programs and went ahead during a pause"),
        (.launch, .observed, "killall a aimed at 3 processes of 2 programs and was only recorded"),
        (.signal, .observed, "killall a aimed at 3 processes of 2 programs and was only recorded"),
    ])
    func explanation(layer: LoggedEvent.Layer, outcome: LoggedEvent.Outcome, expected: String) {
        var event = event(1)
        (event.layer, event.outcome, event.commandLine) = (layer, outcome, ["killall", "a"])
        #expect(event.explanation == expected)
    }

    @Test("what is said about a protected program names it, and says that it ended when it did", arguments: [
        (LoggedEvent.Layer.launch, LoggedEvent.Outcome.stopped, "kill 1 did not run, because it would have ended Xcode"),
        (.signal, .stopped, "kill 1 was about to end Xcode"),
        (.signal, .observed, "kill 1 aimed at Xcode and was only recorded"),
        (.signal, .allowed, "kill 1 aimed at Xcode and went ahead because it was allowed"),
        (.signal, .paused, "kill 1 aimed at Xcode and went ahead during a pause"),
    ])
    func protectedProgram(layer: LoggedEvent.Layer, outcome: LoggedEvent.Outcome, expected: String) {
        var event = event(1)
        (event.layer, event.outcome, event.commandLine) = (layer, outcome, ["kill", "1"])
        (event.reason, event.programs) = ("protectedProgram(/Applications/Xcode.app)", ["/Applications/Xcode.app": 1])
        #expect(event.explanation == expected)
    }

    @Test("the whole command can go back into a shell", arguments: [
        (["pkill", "-f", "cat", "-u", "me"], "pkill -f cat -u me"),
        (["/bin/zsh", "-c", "kill $(pgrep a)"], "/bin/zsh -c 'kill $(pgrep a)'"),
        (["pkill", "it's", ""], #"pkill 'it'\''s' ''"#),
        (["zsh", "-c", "a\nb"], "zsh -c 'a\nb'"),
        (["pkill", "a\u{1B}[2K"], #"pkill 'a\u{1b}[2K'"#),
    ])
    func command(commandLine: [String], expected: String) {
        var event = event(1)
        event.commandLine = commandLine
        #expect(event.command == expected)
    }

    @Test("the short command has the lines of a script in one", arguments: [
        ("for a in b; do\n    kill $a\ndone", "zsh -c 'for a in b; do kill $a done'"),
        ("kill 1\r\n\r\n\tkill 2\n", "zsh -c 'kill 1 kill 2'"),
        ("kill 1\n    \nkill 2\n    ", "zsh -c 'kill 1 kill 2'"),
        // Without lines everything counts, for instance for a pattern.
        (" a  b ", "zsh -c ' a  b '"),
        ("\n", "zsh -c ''"),
    ])
    func lines(script: String, expected: String) {
        var event = event(1)
        event.commandLine = ["zsh", "-c", script]
        #expect(event.shortCommand == expected)
    }

    @Test("the short command says that something is missing even when it has become short")
    func manyEmptyLines() {
        var event = event(1)
        event.commandLine = ["zsh", "-c", "kill 1" + String(repeating: "\n", count: 200) + "kill 2"]
        #expect(event.shortCommand == "zsh -c 'kill 1'…")
    }

    @Test("only the short command is cut off")
    func longCommand() {
        var event = event(1)
        event.commandLine = ["pkill", String(repeating: "a", count: 500)]
        #expect(event.shortCommand.count == 120)
        #expect(event.command.count == 506)
    }

    @Test("the short command has the beginning of the long one, however it is made up", arguments: 100 ... 125)
    func shortCommandLength(length: Int) {
        for count in [1, 2, 7, 60, length] {
            var event = event(1)
            // Arguments of the same length, with a space between them, and the rest.
            let argument = String(repeating: "a", count: max(length / count - 1, 1))
            event.commandLine = Array(repeating: argument, count: count)
            let whole = event.commandLine.joined(separator: " ")
            #expect(event.shortCommand == (whole.count > 120 ? whole.prefix(119) + "…" : whole))
        }
    }

    @Test("a command of a megabyte is not looked at as a whole for that")
    func hugeCommand() {
        var event = event(1)
        event.commandLine = ["pkill", "-f"] + Array(repeating: String(repeating: "a", count: 1_000_000), count: 3)
        let time = ContinuousClock().measure {
            for _ in 0 ..< 100 {
                _ = event.shortCommand
            }
        }
        // A hundred times three megabytes would take much longer.
        #expect(time < .seconds(1))
        #expect(event.shortCommand.hasPrefix("pkill -f aaa"))
    }
}

@Suite("Permission")
struct PassTests {
    @Test("it is good for one kill")
    func once() throws {
        let directory = try TemporaryDirectory()
        let pass = Pass(url: directory.paths.pass)
        #expect(!pass.use())
        try pass.grant(until: Date(timeIntervalSinceNow: 60))
        #expect(pass.use())
        #expect(!pass.use())
    }

    @Test("its end can be read without using it up")
    func endDate() throws {
        let directory = try TemporaryDirectory()
        let pass = Pass(url: directory.paths.pass)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(pass.endDate(at: start) == nil)
        try pass.grant(until: start + 60, at: start)
        #expect(pass.endDate(at: start) == start + 60)
        #expect(pass.endDate(at: start + 60) == start + 60)
        #expect(pass.endDate(at: start + 61) == nil)
        #expect(pass.use(at: start))
        #expect(pass.endDate(at: start) == nil)
        for text in ["", "soon", "nan", "inf", "1800000000 soon", "nan 1800000060", "1 2 3", "1800000000  1800000060"] {
            try directory.paths.pass.write(Data(text.utf8))
            #expect(pass.endDate(at: start) == nil)
        }
    }

    @Test("a file of the first version, which only has the end, still counts")
    func earlierFormat() throws {
        let directory = try TemporaryDirectory()
        let pass = Pass(url: directory.paths.pass)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try directory.paths.pass.write(Data("1800000060.0".utf8))
        #expect(pass.endDate(at: start) == start + 60)
        #expect(pass.endDate(at: start + 61) == nil)
        #expect(pass.use(at: start))
        #expect(!pass.use(at: start))
    }

    @Test("a clock that is set back to before its beginning does not bring it back")
    func clock() throws {
        let directory = try TemporaryDirectory()
        let pass = Pass(url: directory.paths.pass)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try pass.grant(until: start + 60, at: start)
        #expect(pass.endDate(at: start - 1) == nil)
        #expect(!pass.use(at: start - 1))
        // Whoever has tried has used it up, whatever the clock says later.
        #expect(!pass.use(at: start + 1))
    }

    @Test("it runs out")
    func expiry() throws {
        let directory = try TemporaryDirectory()
        let pass = Pass(url: directory.paths.pass)
        try pass.grant(until: Date(timeIntervalSinceNow: 60))
        #expect(!pass.use(at: Date(timeIntervalSinceNow: 61)))
        #expect(!pass.use())
    }
}

@Suite("A pause")
struct PauseTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let directory: TemporaryDirectory
    private let pause: Pause

    init() throws {
        directory = try TemporaryDirectory()
        pause = Pause(url: directory.paths.pause)
    }

    @Test("without a file there is none")
    func missing() {
        #expect(pause.endDate(at: start) == nil)
    }

    @Test("it lasts until its end and then is over by itself")
    func expiry() throws {
        let end = start + 900
        try pause.begin(until: end, at: start)
        #expect(pause.endDate(at: start) == end)
        #expect(pause.endDate(at: start + 899) == end)
        #expect(pause.endDate(at: end) == nil)
        #expect(pause.endDate(at: end + 1) == nil)
    }

    @Test("another process sees it too, for instance the guard after a restart")
    func persistence() throws {
        try pause.begin(until: start + 900, at: start)
        #expect(Pause(url: directory.paths.pause).endDate(at: start) == start + 900)
    }

    @Test("it lasts an hour at most, and a longer one does not count later either")
    func longest() throws {
        try pause.begin(until: start + 3600, at: start)
        #expect(pause.endDate(at: start) == start + 3600)
        try pause.begin(until: start + 3601, at: start)
        #expect(pause.endDate(at: start) == nil)
        #expect(pause.endDate(at: start + 10) == nil)
    }

    @Test("a clock that is set back to before its beginning does not bring it back or extend it")
    func clock() throws {
        try pause.begin(until: start + 900, at: start)
        #expect(pause.endDate(at: start - 1) == nil)
        #expect(pause.endDate(at: start - 2000) == nil)
    }

    @Test("a new one replaces the one before, also with an earlier end")
    func replacement() throws {
        try pause.begin(until: start + 900, at: start)
        try pause.begin(until: start + 60, at: start)
        #expect(pause.endDate(at: start) == start + 60)
    }

    @Test("it can be ended early, and ending none is no mistake")
    func ending() throws {
        try pause.end()
        try pause.begin(until: start + 900, at: start)
        try pause.end()
        #expect(pause.endDate(at: start) == nil)
    }

    @Test("a file that makes no sense is no pause", arguments: [
        "", "soon", "nan", "inf", "-inf", "1800000900 ", "1800000900", "1800000000 soon", "nan 1800000900", "-inf 1800000900",
        "1800000000 1800000900 1800000900",
    ])
    func damage(text: String) throws {
        try directory.paths.pause.write(Data(text.utf8))
        #expect(pause.endDate(at: start) == nil)
    }

    @Test("everybody can read it, and only its owner can change it")
    func permissions() throws {
        try pause.begin(until: start + 900, at: start)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.paths.pause.path)
        #expect(attributes[.posixPermissions] as? Int == 0o644)
    }
}

@Suite("What the guard says about itself")
struct GuardStateTests {
    @Test("a running process is recognized, another one with its number is not")
    func recognition() throws {
        let directory = try TemporaryDirectory()
        #expect(GuardState.read(directory.paths.state) == nil)
        var state = GuardState.current
        try directory.paths.state.write(JSONEncoder().encode(state))
        #expect(GuardState.read(directory.paths.state)?.processIdentifier == getpid())
        state.processStartTime = 12345
        try directory.paths.state.write(JSONEncoder().encode(state))
        #expect(GuardState.read(directory.paths.state) == nil)
    }
}
