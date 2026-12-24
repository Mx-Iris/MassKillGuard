import Darwin
import Foundation
import MassKillGuardCore
import ProcessInformationCore
import System

/// What a `pkill` or `killall` would do, worked out in a process of its own.
///
/// Anybody can pass expressions to these commands, and a short one can take
/// gigabytes or hours in the C library, which cannot be interrupted. The guard
/// itself must not get stuck on them, so a worker compares the names: without
/// any rights, and only for a short time.
public enum Evaluation {
    /// The only argument of a worker. Whatever starts the guard has to do the
    /// work of one when it gets this.
    public static let argument = "evaluate"

    /// Thrown when it cannot be told what the command would do.
    public struct Failure: Error {}

    struct Request: Codable, Sendable {
        var tool: String
        var arguments: [String]
        /// The process that is about to run the command.
        var process: Int32
        var policy: KillPolicy
    }

    struct Answer: Codable, Sendable {
        /// What is too much about it, or `nil` when it may go ahead.
        var reason: String?
        var programs: [String: Int]
        var ancestors: [String]
        var parent: Int32?
    }

    /// Runs in the worker. Reads a request from the standard input and writes the
    /// answer to the standard output.
    ///
    /// This gives up the rights of the whole process and limits its time, so it
    /// has to end afterwards.
    public static func answerRequest() throws {
        let request = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readToEnd() ?? Data())
        // Only root can read the arguments of all processes and look up users.
        guard let tool = KillCommand.Tool(rawValue: request.tool),
              let command = KillCommand(tool: tool, arguments: request.arguments) else {
            throw Failure()
        }
        let snapshot = try ProcessSnapshot.current()
        try giveUpRights()
        // The guard ends a worker that takes too long. This is for the case that
        // the guard itself is gone.
        var limit = rlimit(rlim_cur: 5, rlim_max: 5)
        setrlimit(RLIMIT_CPU, &limit)

        // Otherwise expressions would take each byte for a character.
        setlocale(LC_CTYPE, "UTF-8")
        let process = ProcessIdentifier(rawValue: request.process)
        guard let plan = KillPlan(command, runBy: process, in: snapshot, policy: request.policy) else {
            throw Failure()
        }
        let reason: String? = if case .deny(let reason) = plan.verdict { "\(reason)" } else { nil }
        let answer = Answer(
            reason: reason, programs: plan.targets.countsByProgram,
            ancestors: snapshot.ancestors(of: process).map { $0.executablePath?.string ?? $0.shortName },
            parent: snapshot[process]?.parentIdentifier.rawValue
        )
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(answer))
    }

    /// Becomes nobody. Not the user who runs the command, who could then
    /// interfere.
    private static func giveUpRights() throws {
        guard geteuid() == 0 else {
            return
        }
        guard let nobody = getpwnam("nobody")?.pointee, setgroups(0, nil) == 0, setgid(nobody.pw_gid) == 0,
              setuid(nobody.pw_uid) == 0, getuid() != 0, geteuid() != 0 else {
            throw Failure()
        }
    }
}

/// Starts workers and ends them when they take too much.
enum EvaluationWorker {
    private static let timeLimit = 3.0
    private static let memoryLimit: UInt64 = 256_000_000

    /// Starting the worker blocks until the guard has allowed that, so it must
    /// not use one of the threads that decide.
    private static let queue = DispatchQueue(label: "MassKillGuard.evaluation", attributes: .concurrent)

    /// - Returns: `nil` when the worker could not tell.
    static func evaluate(_ request: Evaluation.Request) async -> Evaluation.Answer? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: try? run(request))
            }
        }
    }

    private struct TookTooMuch: Error {}

    private static func run(_ request: Evaluation.Request) throws -> Evaluation.Answer {
        let worker = Process()
        let (input, output) = (Pipe(), Pipe())
        worker.executableURL = try URL(filePath: ProcessIdentifier.current.executablePath().string)
        worker.arguments = [Evaluation.argument]
        worker.environment = [:]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        try worker.run()
        defer {
            if worker.isRunning {
                kill(worker.processIdentifier, SIGKILL)
            }
            worker.waitUntilExit()
        }
        let end = Date(timeIntervalSinceNow: timeLimit)
        // It reads everything before it does anything else.
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(request))
        try input.fileHandleForWriting.close()

        var answer = Data()
        var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while true {
            guard Date() < end, footprint(of: worker.processIdentifier) < memoryLimit else {
                throw TookTooMuch()
            }
            guard poll(&descriptor, 1, 10) > 0 else {
                continue
            }
            let part = output.fileHandleForReading.availableData
            guard !part.isEmpty else {
                return try JSONDecoder().decode(Evaluation.Answer.self, from: answer)
            }
            answer += part
        }
    }

    private static func footprint(of process: pid_t) -> UInt64 {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? usage.ri_phys_footprint : 0
    }
}
