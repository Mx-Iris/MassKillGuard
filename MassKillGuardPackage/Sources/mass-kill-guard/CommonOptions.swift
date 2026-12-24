import ArgumentParser
import Foundation
import MassKillGuardInterface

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
