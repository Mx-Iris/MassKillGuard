import Darwin
import Foundation
import MassKillGuardCore
import ProcessInformationCore
import System

/// Why a check did not pass.
struct CheckFailure: Error, CustomStringConvertible {
    var description: String

    init(_ description: String) {
        self.description = description
    }
}

func expect(_ condition: Bool, _ explanation: @autoclosure () -> String) throws {
    guard condition else {
        throw CheckFailure(explanation())
    }
}

func expectEqual<Value: Equatable>(_ actual: Value, _ expected: Value, _ subject: String) throws {
    try expect(actual == expected, "\(subject): got \(actual), expected \(expected)")
}

/// How a command ended, and what it printed.
struct CommandResult {
    var status: Int32
    var signal: Int32?
    var output: String

    var wasKilled: Bool {
        signal == SIGKILL
    }
}

/// Runs a program and waits for it.
@discardableResult
func run(_ path: String, _ arguments: String..., environment: [String: String]? = nil) throws -> CommandResult {
    try run(path, arguments: arguments, environment: environment)
}

@discardableResult
func run(_ path: String, arguments: [String], environment: [String: String]? = nil) throws -> CommandResult {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(filePath: path)
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    let wasSignalled = process.terminationReason == .uncaughtSignal
    return CommandResult(
        status: wasSignalled ? 128 + process.terminationStatus : process.terminationStatus,
        signal: wasSignalled ? process.terminationStatus : nil, output: output
    )
}

@discardableResult
func shell(_ script: String) throws -> CommandResult {
    try run("/bin/bash", "-c", script)
}

/// A directory for everything the checks make.
let workspace = URL(filePath: "/private/tmp/mass-kill-guard-checks-\(getpid())", directoryHint: .isDirectory)

/// Processes that do nothing until they are ended, of several programs.
///
/// They have no parent but `launchd`, so that they are nobody's own.
struct Targets {
    private let directory: URL

    /// - Parameters:
    ///   - programCount: How many different programs to run.
    ///   - count: How many processes to start, taking turns with the programs.
    init(programCount: Int, count: Int, user: String? = nil, environment: String = "") throws {
        directory = workspace.appending(path: "targets-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ownProgram = URL(filePath: CommandLine.arguments[0])
        for index in 0 ..< programCount {
            try FileManager.default.copyItem(at: ownProgram, to: directory.appending(path: "target-\(index)"))
        }
        let prefix = user.map { "sudo -n -u \($0) " } ?? ""
        let starts = (0 ..< count).map { "\(directory.path)/target-\($0 % programCount) target > /dev/null 2>&1 < /dev/null &" }
        // The shell in between ends and leaves its children to launchd.
        try run("/bin/bash", "-c", "\(prefix)/bin/bash -c '\(environment)\n\(starts.joined(separator: "\n"))'")
        for _ in 0 ..< 100 where try alive().count < count {
            usleep(20000)
        }
        try expectEqual(alive().count, count, "targets that started")
    }

    /// A pattern that matches the command line of every target.
    var pattern: String {
        directory.lastPathComponent
    }

    func alive() throws -> [RunningProcess] {
        // The path of a program that was deleted cannot be read any more.
        try ProcessSnapshot.current().processes.filter { process in
            (process.executablePath?.string ?? process.arguments.first ?? "").hasPrefix(directory.path + "/")
        }
    }

    /// Whom the guard has spared.
    func survivors() throws -> (count: Int, deadPrograms: Int, programs: Int) {
        // A process needs a moment to end.
        usleep(200_000)
        let alive = try alive()
        let programs = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let counts = Dictionary(grouping: alive) { $0.executablePath?.lastComponent?.string ?? "" }.mapValues(\.count)
        let mostCommon = counts.values.max() ?? 0
        return (alive.count, programs.count { (counts[$0] ?? 0) < mostCommon }, programs.count)
    }

    /// Removes the programs while they run, as an update does.
    func deletePrograms() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// Ends the rest with a signal the guard does not care about.
    func end() throws {
        for process in try alive() {
            kill(process.identifier.rawValue, SIGUSR1)
        }
    }
}

/// The guard under test, with files of its own.
final class Guard {
    let root = workspace.appending(path: "root-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    private var process = Process()
    private let program: String

    init(program: String, enforcesSignals: Bool = false) throws {
        self.program = program
        if enforcesSignals {
            try expectEqual(command("enforce").status, 0, "enforce")
        }
        try start()
    }

    private func start() throws {
        let output = Pipe()
        process.executableURL = URL(filePath: program)
        process.arguments = ["daemon", "--root", root.path]
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        try process.run()
        var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let greeting = poll(&descriptor, 1, 10000) > 0
            ? String(decoding: output.fileHandleForReading.availableData, as: UTF8.self) : "nothing within 10 seconds"
        try expect(greeting.hasPrefix("ready"), "the guard did not start: \(greeting)")
    }

    deinit {
        process.terminate()
        process.waitUntilExit()
    }

    /// The memory it uses, in bytes.
    func memory() throws -> UInt64 {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process.processIdentifier, RUSAGE_INFO_V4, $0) }
        }
        try expectEqual(result, 0, "proc_pid_rusage")
        return usage.ri_lifetime_max_phys_footprint
    }

    /// Ends it the hard way.
    func crash() {
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
    }

    /// Starts it again after a crash, with the same files.
    func restart() throws {
        crash()
        process = Process()
        try start()
    }

    func command(_ arguments: String..., user: String? = nil) throws -> CommandResult {
        let own = [program] + arguments + ["--root", root.path]
        return try user.map { try run("/usr/bin/sudo", arguments: ["-n", "-u", $0] + own) } ?? run(own[0], arguments: Array(own.dropFirst()))
    }

    /// The log, once it has at least `count` lines.
    func events(atLeast count: Int = 0) throws -> [[String: Any]] {
        let url = root.appending(path: "Library/Logs/MassKillGuard/events.jsonl")
        for _ in 0 ..< 40 {
            let lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n")
            if lines.count >= count {
                return try lines.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:] }
            }
            usleep(100_000)
        }
        throw CheckFailure("the log has fewer than \(count) lines")
    }
}

/// One behavior, checked against real processes.
struct Check: Sendable {
    var name: String
    /// Whether everything on the machine would end if the guard failed.
    var isDangerous = false
    var body: @Sendable (_ program: String) throws -> Void
}
