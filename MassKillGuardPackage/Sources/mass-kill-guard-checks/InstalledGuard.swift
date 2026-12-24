import Darwin
import Foundation
import MassKillGuardCore
import MassKillGuardEngine
import MassKillGuardInterface
import ProcessInformationCore
import System

/// The system extension that is installed, as the guard under test.
enum InstalledGuard {
    static let isTested = CommandLine.arguments.dropFirst().first == "--installed"

    /// The command line that belongs to it.
    static let program = "/Library/PrivilegedHelperTools/local.mass-kill-guard"

    // MARK: - The process

    /// The program of the extension that runs.
    static func executable() throws -> URL {
        guard let path = try process()?.executablePath else {
            throw CheckFailure("the extension does not run")
        }
        return URL(filePath: path.string)
    }

    static func processIdentifier() throws -> pid_t {
        guard let process = try process() else {
            throw CheckFailure("the extension does not run")
        }
        return process.identifier.rawValue
    }

    private static func process() throws -> RunningProcess? {
        try ProcessSnapshot.current().processes.first { process in
            guard let path = process.executablePath else {
                return false
            }
            // Its workers are the same program.
            return path.string.hasPrefix("/Library/SystemExtensions/") && path.lastComponent?.string == GuardService.name
                && !process.arguments.contains(Evaluation.argument)
        }
    }

    static func waitUntilAtWork() throws {
        try expect(InstalledExtension.isAtWork(answerTime: 30), "the extension is gone")
        // It writes this after a start, and `status` needs it.
        for _ in 0 ..< 300 where GuardState.read(GuardPaths().state) == nil {
            usleep(100_000)
        }
        try expect(GuardState.read(GuardPaths().state) != nil, "the extension did not start within 30 seconds")
    }

    /// Ends the extension the hard way. The system starts it again.
    static func crashAndWait() throws {
        let earlier = try processIdentifier()
        try expectEqual(kill(earlier, SIGKILL), 0, "ending the extension")
        let start = Date()
        while try process().map({ $0.identifier.rawValue == earlier }) ?? true {
            try expect(Date().timeIntervalSince(start) < 60, "the system did not start the extension again within 60 seconds")
            usleep(100_000)
        }
        try waitUntilAtWork()
        print("      the system took \(Int(Date().timeIntervalSince(start))) seconds to start the extension again")
    }

    // MARK: - Its files

    /// What the checks change.
    private static var files: [URL] {
        let paths = GuardPaths()
        return [paths.configuration, paths.pass, paths.pause]
    }

    /// Where the files are during the checks. When a run is interrupted, the
    /// next one finds them here.
    private static let savedFiles = URL(filePath: "/var/db/mass-kill-guard-checks", directoryHint: .isDirectory)

    static func contents() -> [Data?] {
        files.map { try? Data(contentsOf: $0) }
    }

    /// Puts the files aside, unless an interrupted run has done so.
    static func saveFiles() throws {
        guard !FileManager.default.fileExists(atPath: savedFiles.path) else {
            return
        }
        let unfinished = savedFiles.appendingPathExtension("unfinished")
        try? FileManager.default.removeItem(at: unfinished)
        try FileManager.default.createDirectory(at: unfinished, withIntermediateDirectories: true)
        for file in files where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.copyItem(at: file, to: unfinished.appending(path: file.lastPathComponent))
        }
        try FileManager.default.moveItem(at: unfinished, to: savedFiles)
    }

    static func restoreFiles() throws {
        try resetFiles()
        for file in files {
            let saved = savedFiles.appending(path: file.lastPathComponent)
            if FileManager.default.fileExists(atPath: saved.path) {
                try FileManager.default.copyItem(at: saved, to: file)
            }
        }
        try FileManager.default.removeItem(at: savedFiles)
    }

    /// Goes back to the standard settings, with nothing allowed and no pause.
    static func resetFiles() throws {
        for file in files {
            do {
                try FileManager.default.removeItem(at: file)
            } catch CocoaError.fileNoSuchFile {}
        }
    }
}
