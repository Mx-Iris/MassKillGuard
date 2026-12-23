import ArgumentParser
import Foundation

/// Where the guard keeps its files. Only root can write there.
struct GuardPaths: Sendable {
    var configuration: URL
    var log: URL
    var state: URL
    var pass: URL

    /// - Parameter root: The directory that stands for `/`, for checks.
    init(root: String = "/") {
        let root = URL(filePath: root, directoryHint: .isDirectory)
        configuration = root.appending(path: "Library/Application Support/MassKillGuard/Configuration.json")
        log = root.appending(path: "Library/Logs/MassKillGuard/events.jsonl")
        state = root.appending(path: "var/db/mass-kill-guard/state.json")
        pass = root.appending(path: "var/db/mass-kill-guard/pass")
    }
}

/// What all commands have in common.
struct CommonOptions: ParsableArguments {
    @Option(help: .private)
    var root = "/"

    var paths: GuardPaths {
        GuardPaths(root: root)
    }
}

/// Thrown by commands that change what the guard does.
struct NeedsRoot: Error, CustomStringConvertible {
    let description = "This needs root. Run it with sudo."

    static func check() throws {
        guard geteuid() == 0 else {
            throw NeedsRoot()
        }
    }
}

extension URL {
    /// Writes a file that everybody can read, creating the directories.
    func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: self, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
    }
}
