import Darwin
import Foundation
import MassKillGuardCore
import MassKillGuardEngine
import MassKillGuardInterface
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

/// The guard under test: one with files of its own, or the extension that is
/// installed.
///
/// A new one always begins with the same settings, nothing allowed, no pause and
/// an empty log.
final class Guard {
    /// The directory that stands for `/`.
    let root: URL
    private let program: String
    /// `nil` when the extension is the guard.
    private var process: Process?
    private var logStart = LogPosition()

    /// What the log had before this guard.
    private struct LogPosition {
        var size = 0
        /// Tells the file from the one that follows when it gets too long.
        var fileNumber: UInt64?
    }

    /// - Parameters:
    ///   - program: The command line.
    ///   - policy: Its rules, if they are not the standard ones.
    ///   - knowsNoSources: Whether the first kill has to lead to a notification,
    ///     whoever was mentioned before.
    init(program: String, policy: KillPolicy? = nil, enforcesSignals: Bool = false, knowsNoSources: Bool = false) throws {
        self.program = program
        if InstalledGuard.isTested {
            root = URL(filePath: "/", directoryHint: .isDirectory)
            // What was stopped a moment ago is still to be logged, and its source
            // stays under suspicion until it has been quiet for a second. One that
            // was mentioned is not mentioned again within ten seconds.
            usleep(knowsNoSources ? 11_000_000 : 2_500_000)
            try InstalledGuard.resetFiles()
            try InstalledGuard.waitUntilAtWork()
            logStart = currentLogPosition()
        } else {
            root = workspace.appending(path: "root-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        }
        if let policy {
            try apply(policy)
        }
        if enforcesSignals {
            try expectEqual(command("enforce").status, 0, "enforce")
        }
        if !InstalledGuard.isTested {
            try start()
        }
    }

    private func start() throws {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(filePath: program)
        process.arguments = ["daemon", "--root", root.path]
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        try process.run()
        self.process = process
        var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let greeting = poll(&descriptor, 1, 20000) > 0
            ? String(decoding: output.fileHandleForReading.availableData, as: UTF8.self) : "nothing within 20 seconds"
        try expect(greeting.hasPrefix("ready"), "the guard did not start: \(greeting)")
    }

    deinit {
        process?.terminate()
        process?.waitUntilExit()
    }

    /// The most memory it has used so far, in bytes.
    func memory() throws -> UInt64 {
        let identifier = try process?.processIdentifier ?? InstalledGuard.processIdentifier()
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(identifier, RUSAGE_INFO_V4, $0) }
        }
        try expectEqual(result, 0, "proc_pid_rusage")
        return usage.ri_lifetime_max_phys_footprint
    }

    /// Ends it the hard way. Only for a guard that nobody starts again.
    func crash() {
        guard let process else {
            return
        }
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
    }

    /// Ends it the hard way and has it start again, with the same files.
    func restart() throws {
        if process == nil {
            try InstalledGuard.crashAndWait()
        } else {
            crash()
            try start()
        }
    }

    /// Changes its rules. They count from the next signal on.
    func apply(_ policy: KillPolicy) throws {
        try ConfigurationStore(url: GuardPaths(root: root.path).configuration).update { $0.policy = policy }
    }

    func command(_ arguments: String..., user: String? = nil) throws -> CommandResult {
        let own = [program] + arguments + ["--root", root.path]
        return try user.map { try run("/usr/bin/sudo", arguments: ["-n", "-u", $0] + own) } ?? run(own[0], arguments: Array(own.dropFirst()))
    }

    // MARK: - The log

    private var log: URL {
        GuardPaths(root: root.path).log
    }

    /// A shell command that prints what this guard has logged.
    var logCommand: String {
        "tail -c +\(logStart.size + 1) '\(log.path)'"
    }

    /// The log, once it has at least `count` lines.
    func events(atLeast count: Int = 0) throws -> [[String: Any]] {
        for _ in 0 ..< 40 {
            let lines = newLog().split(separator: UInt8(ascii: "\n"))
            if lines.count >= count {
                return try lines.map { try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] ?? [:] }
            }
            usleep(100_000)
        }
        throw CheckFailure("the log has fewer than \(count) lines")
    }

    private func newLog() -> Data {
        let current = (try? Data(contentsOf: log)) ?? Data()
        guard let fileNumber = logStart.fileNumber else {
            return current
        }
        if fileNumber == currentLogPosition().fileNumber {
            return Data(current.dropFirst(logStart.size))
        }
        // The file got too long meanwhile.
        let earlier = (try? Data(contentsOf: EventLogReader(url: log).earlierURL)) ?? Data()
        return Data(earlier.dropFirst(logStart.size)) + current
    }

    private func currentLogPosition() -> LogPosition {
        var status = stat()
        guard stat(log.path, &status) == 0 else {
            return LogPosition()
        }
        return LogPosition(size: Int(status.st_size), fileNumber: status.st_ino)
    }
}

/// One behavior, checked against real processes.
struct Check: Sendable {
    /// Which guard a check is for.
    enum Subject: Sendable {
        case anyGuard
        /// Not for the extension, for the reason given.
        case ownGuard(because: String)
        case extensionOnly
    }

    var name: String
    var subject = Subject.anyGuard
    /// Whether everything on the machine would end if the guard failed.
    var isDangerous = false
    var body: @Sendable (_ program: String) throws -> Void

    /// Why it cannot be done with the guard under test, if it cannot.
    var obstacle: String? {
        switch subject {
        case .anyGuard: nil
        case .ownGuard(let reason): InstalledGuard.isTested ? reason : nil
        case .extensionOnly: InstalledGuard.isTested ? nil : "only the extension that is installed has this, see --installed"
        }
    }
}
