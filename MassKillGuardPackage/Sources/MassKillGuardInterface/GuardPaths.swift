public import Foundation

/// Where the guard keeps its files. Only root can write there.
public struct GuardPaths: Sendable {
    public var configuration: URL
    public var log: URL
    public var state: URL
    public var pass: URL
    public var pause: URL

    /// - Parameter root: The directory that stands for `/`, for checks.
    public init(root: String = "/") {
        let root = URL(filePath: root, directoryHint: .isDirectory)
        configuration = root.appending(path: "Library/Application Support/MassKillGuard/Configuration.json")
        log = root.appending(path: "Library/Logs/MassKillGuard/events.jsonl")
        state = root.appending(path: "var/db/mass-kill-guard/state.json")
        pass = root.appending(path: "var/db/mass-kill-guard/pass")
        pause = root.appending(path: "var/db/mass-kill-guard/pause")
    }
}
