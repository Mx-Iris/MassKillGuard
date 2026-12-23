import Darwin
@testable import MassKillGuardCore
import ProcessInformationCore
import System
import TestingSupport
import Testing

@Suite("Selecting processes")
struct ProcessSelectionTests {
    /// launchd, a terminal with a shell that runs the command, and others.
    private let snapshot = ProcessSnapshot([
        .fixture(1, "/sbin/launchd", parent: 0, user: 0),
        .fixture(10, "/Applications/Terminal.app/Contents/MacOS/Terminal", startTime: 1),
        .fixture(11, "-zsh", path: "/bin/zsh", parent: 10, terminal: 7, startTime: 2),
        .fixture(12, "pkill", parent: 11, group: 12, terminal: 7, startTime: 9),
        .fixture(20, "/usr/bin/tail", "-f", "/var/log/cat.log", parent: 11, group: 12, terminal: 7, startTime: 5),
        .fixture(21, "/bin/cat", startTime: 6),
        .fixture(22, "/bin/cat", "-u", user: 0, startTime: 3),
        .fixture(23, "/usr/libexec/concatenate", realGroup: 80, startTime: 4),
        .fixture(24, path: "/usr/libexec/hidden", user: 0, shortName: "hidden-cat"),
    ])

    private func pick(_ tool: KillCommand.Tool = .pkill, _ arguments: String...) throws -> Set<pid_t> {
        let command = try #require(KillCommand(tool: tool, arguments: arguments))
        let processes = try #require(command.selection.processes(in: snapshot, pickedBy: 12))
        return Set(processes.map(\.identifier.rawValue))
    }

    @Test("pkill searches in the name of the program")
    func programName() throws {
        #expect(try pick(.pkill, "cat") == [21, 22, 23, 24])
        #expect(try pick(.pkill, "-x", "cat") == [21, 22])
        #expect(try pick(.pkill, "-i", "CAT$") == [21, 22, 24])
    }

    @Test("-f searches in the whole command line, but leaves out those who led to it")
    func commandLine() throws {
        // The path of Terminal contains "cat" too.
        #expect(try pick(.pkill, "-f", "cat") == [20, 21, 22, 23, 24])
        #expect(try pick(.pkill, "-a", "-f", "cat") == [10, 20, 21, 22, 23, 24])
    }

    @Test("any pattern is enough, every condition is needed")
    func combinations() throws {
        #expect(try pick(.pkill, "tail", "^cat$") == [20, 21, 22])
        #expect(try pick(.pkill, "-U", "0", "cat") == [22, 24])
        #expect(try pick(.pkill, "-G", "80", "-U", "501") == [23])
        #expect(try pick(.pkill, "-P", "11") == [20])
        #expect(try pick(.pkill, "-g", "0") == [20])
        #expect(try pick(.pkill, "-t", "-", "tail|concat") == [23])
    }

    @Test("-v picks the others, also those who led to the command")
    func inversion() throws {
        #expect(try pick(.pkill, "-v", "cat") == [1, 10, 11, 20])
        #expect(try pick(.pkill, "-v", "-n", "cat") == [1, 10, 11, 20, 22, 23, 24])
    }

    @Test("killall compares whole names of its user's processes")
    func killall() throws {
        #expect(try pick(.killall, "cat") == [21])
        #expect(try pick(.killall, "-m", "cat") == [21, 23])
        #expect(try pick(.killall, "-u", "root", "cat") == [22])
        // Without "--" these are the options z, s and h.
        #expect(KillCommand(tool: .killall, arguments: ["-zsh"]) == nil)
        #expect(try pick(.killall, "--", "-zsh") == [11])
    }

    @Test("everybody else is picked when only a file knows the one")
    func invertedFile() throws {
        #expect(try pick(.pkill, "-v", "-F", "/tmp/some.pid") == [1, 10, 11, 20, 21, 22, 23, 24])
    }

    @Test("killall takes an invalid expression for a name and goes on")
    func killallWithInvalidExpression() throws {
        #expect(try pick(.killall, "-m", "*", "cat") == [21])
    }

    @Test("killall -e looks at the effective user")
    func effectiveUser() throws {
        let snapshot = ProcessSnapshot([
            .fixture(12, "killall", parent: 1), .fixture(30, "tool", user: 501, effectiveUser: 0), .fixture(31, "tool", user: 0, effectiveUser: 501),
        ])
        func pick(_ arguments: String...) throws -> [pid_t] {
            let command = try #require(KillCommand(tool: .killall, arguments: arguments))
            return try #require(command.selection.processes(in: snapshot, pickedBy: 12)).map(\.identifier.rawValue)
        }
        #expect(try pick("tool") == [30])
        #expect(try pick("-e", "tool") == [31])
    }

    @Test("expressions that would take gigabytes or minutes are not tried", .timeLimit(.minutes(1)), arguments: [
        ["((((a{255}){255}){255}){255})"], ["((a?){50}){40}"], [String](repeating: "(a{255}){3}", count: 4000),
        [String](repeating: "b", count: 2000),
    ])
    func hugeExpression(patterns: [String]) throws {
        let command = try #require(KillCommand(tool: .pkill, arguments: patterns))
        #expect(command.selection.processes(in: snapshot, pickedBy: 12) == nil)
        #expect(try pick(.pkill, "c{1}a{1,3}t") == [21, 22, 23, 24])
        // Long names and paths are no trouble.
        #expect(try pick(.pkill, "cat", String(repeating: "x", count: 600)) == [21, 22, 23, 24])
    }

    @Test("an invalid expression picks nobody, because the command gives up")
    func invalidExpression() throws {
        let command = try #require(KillCommand(tool: .pkill, arguments: ["("]))
        #expect(command.selection.processes(in: snapshot, pickedBy: 12) == nil)
    }
}

@Suite("Reading arguments")
struct ProcessArgumentsTests {
    @Test("the kernel's bytes are taken apart, also with empty arguments")
    func kernelBytes() throws {
        let bytes: [UInt8] = [3, 0, 0, 0] + Array("/bin/x\0\0\0\0x\0\0last\0HERDR_PANE_ID=w7:pG\0EMPTY=\0\0rest\0".utf8)
        let arguments = try #require(ProcessArguments(kernelBytes: bytes[...]))
        #expect(arguments.arguments == ["x", "", "last"])
        #expect(arguments.environment == ["HERDR_PANE_ID=w7:pG", "EMPTY="])
        #expect(arguments.environmentValue(named: "HERDR_PANE_ID") == "w7:pG")
        #expect(arguments.environmentValue(named: "EMPTY") == "")
        #expect(arguments.environmentValue(named: "HERDR") == nil)
    }

    @Test("bytes that end early do not crash", arguments: [[], [1, 0, 0], [9, 0, 0, 0], [2, 0, 0, 0, 65, 0, 66]] as [[UInt8]])
    func truncated(bytes: [UInt8]) {
        #expect((ProcessArguments(kernelBytes: bytes[...])?.arguments.count ?? 0) <= 1)
    }

    @Test("this process can read its own")
    func ownArguments() throws {
        let arguments = try #require(ProcessArguments(of: .current))
        #expect(arguments.arguments == CommandLine.arguments)
        #expect(try ProcessSnapshot.current()[.current]?.arguments == CommandLine.arguments)
    }
}
