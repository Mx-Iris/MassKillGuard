import Darwin
@testable import MassKillGuardCore
import Testing

@Suite("pkill")
struct PkillCommandTests {
    private func parse(_ arguments: String...) -> KillCommand? {
        KillCommand(tool: .pkill, arguments: arguments)
    }

    @Test("options after the first pattern are patterns, as in the accident")
    func accident() throws {
        let command = try #require(parse("-f", "cat", "-u", "me", "-n"))
        #expect(command.selection.patterns == ["cat", "-u", "me", "-n"])
        #expect(command.selection.name == .commandLine)
        #expect(command.selection.effectiveUsers.isEmpty)
        #expect(command.selection.age == nil)
        #expect(command.misplacedOptions == ["-u", "-n"])
    }

    @Test("a signal is the first argument, by number or name", arguments: [
        (["-9", "x"], SIGKILL), (["-KILL", "x"], SIGKILL), (["-SIGKILL", "x"], SIGKILL), (["-sigusr1", "x"], SIGUSR1),
        (["-int", "x"], SIGINT), (["x"], SIGTERM), (["-f", "x"], SIGTERM), (["-0", "x"], 0),
    ] as [([String], Int32)])
    func signal(arguments: [String], number: Int32) throws {
        let command = try #require(KillCommand(tool: .pkill, arguments: arguments))
        #expect(command.signalNumber == number)
        #expect(command.selection.patterns == ["x"])
    }

    @Test("a signal further back is not one")
    func lateSignal() {
        #expect(parse("-f", "-9", "x") == nil)
        #expect(parse("x", "-9")?.selection.patterns == ["x", "-9"])
    }

    @Test("options can share a dash and carry their value", arguments: [
        ["-fxi", "-u0", "x"], ["-f", "-x", "-i", "-u", "0", "x"], ["-xfiu", "root", "x"], ["-fxi", "-uroot", "--", "x"],
    ])
    func clusters(arguments: [String]) throws {
        let selection = try #require(KillCommand(tool: .pkill, arguments: arguments)).selection
        #expect(selection.name == .commandLine)
        #expect(selection.isExact)
        #expect(selection.ignoresCase)
        #expect(selection.effectiveUsers == [0])
        #expect(selection.patterns == ["x"])
    }

    @Test("conditions take lists")
    func lists() throws {
        let selection = try #require(parse("-P", "10,0x14", "-g", "0,30", "-U", "501,root", "-G", "wheel")).selection
        #expect(selection.parents == [10, 20])
        #expect(selection.processGroups == [0, 30])
        #expect(selection.realUsers == [501, 0])
        #expect(selection.realGroups == [0])
        #expect(selection.patterns.isEmpty)
    }

    @Test("a condition that is given twice adds up")
    func repeatedConditions() throws {
        let selection = try #require(parse("-u", "501", "-u", "0", "-U", "1", "-U", "2", "-P", "3", "-P", "4", "-g", "5", "-g", "6", "-G", "7", "-G", "8")).selection
        #expect(selection.effectiveUsers == [501, 0])
        #expect(selection.realUsers == [1, 2])
        #expect(selection.parents == [3, 4])
        #expect(selection.processGroups == [5, 6])
        #expect(selection.realGroups == [7, 8])
    }

    @Test("a file with one process stands for all others when inverted", arguments: [["-v", "-F", "/x"], ["-F", "/x", "-L", "-v"]])
    func invertedFile(arguments: [String]) throws {
        let selection = try #require(KillCommand(tool: .pkill, arguments: arguments)).selection
        #expect(selection.isInverted)
        #expect(selection.picksUnknownProcess)
    }

    @Test("a command that cannot end several processes is none", arguments: [
        [], ["-f"], ["-Z", "x"], ["-u"], ["-u", "nobody-has-this-name", "x"], ["-u", "", "x"], ["-u", "1,,2", "x"],
        ["-I", "x"], ["-q", "x"], ["-L", "x"], ["-d", ",", "x"], ["-F", "/tmp/pid"], ["-t", "no-such-terminal"],
    ])
    func harmless(arguments: [String]) {
        #expect(KillCommand(tool: .pkill, arguments: arguments) == nil)
    }

    @Test("one process alone can be worth protecting", arguments: ["-n", "-o"])
    func single(option: String) {
        #expect(parse(option, "x")?.selection.age != nil)
    }

    @Test("-l prints and still ends, and -v turns the newest into everything else")
    func misleading() {
        #expect(parse("-l", "x")?.selection.patterns == ["x"])
        #expect(parse("-v", "-n", "x")?.selection.isInverted == true)
    }
}

@Suite("killall")
struct KillallCommandTests {
    private func parse(_ arguments: String...) -> KillCommand? {
        KillCommand(tool: .killall, arguments: arguments)
    }

    @Test("names are literal and belong to the user")
    func names() throws {
        let command = try #require(parse("Dock", "Finder"))
        #expect(command.signalNumber == SIGTERM)
        #expect(command.selection.patterns == ["Dock", "Finder"])
        #expect(command.selection.isLiteral)
        #expect(command.selection.isLimitedToOwnProcesses)
        #expect(command.selection.includesAncestors)
    }

    @Test("a signal can stand anywhere before --", arguments: [
        ["-9", "Dock"], ["Dock", "-9"], ["-KILL", "Dock"], ["Dock", "-SIGKILL"],
    ])
    func signal(arguments: [String]) throws {
        let command = try #require(KillCommand(tool: .killall, arguments: arguments))
        #expect(command.signalNumber == SIGKILL)
        #expect(command.selection.patterns == ["Dock"])
    }

    @Test("a user can stand in for a name")
    func user() throws {
        let command = try #require(parse("-u", "0"))
        #expect(command.selection.realUsers == [0])
        #expect(command.selection.patterns.isEmpty)
        #expect(!command.selection.isLimitedToOwnProcesses)
        #expect(parse("-e", "-u", "root", "x")?.selection.effectiveUsers == [0])
        // Unlike pkill it only reads decimal numbers.
        #expect(parse("-u", "0501", "x")?.selection.realUsers == [501])
        #expect(parse("-u", " 501", "x")?.selection.realUsers == [501])
        #expect(parse("-u", "", "x") == nil)
    }

    @Test("-m makes names expressions, -c asks for one more")
    func expressions() throws {
        let selection = try #require(parse("-m", "-c", "Safari", "^Web")).selection
        #expect(!selection.isLiteral)
        #expect(selection.requiredName == "Safari")
        #expect(selection.patterns == ["^Web"])
    }

    @Test("a command that cannot end several processes is none", arguments: [
        [], ["-l"], ["-s", "Dock"], ["-d", "Dock"], ["-I", "Dock"], ["-help"], ["-99", "Dock"], ["-9x", "Dock"], ["-NOPE", "Dock"], ["-q"],
    ])
    func harmless(arguments: [String]) {
        #expect(KillCommand(tool: .killall, arguments: arguments) == nil)
    }
}
