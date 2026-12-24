import ArgumentParser
import Foundation
import MassKillGuardEngine

/// Runs the guard. `launchd` starts this.
struct Daemon: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Runs the guard. launchd does this.", shouldDisplay: false)

    @OptionGroup var common: CommonOptions

    func run() async throws {
        try NeedsRoot.check()
        // Whoever starts the guard reads its output through a pipe or a file.
        setvbuf(stdout, nil, _IOLBF, 0)
        let engine = try GuardEngine(paths: common.paths)
        // For whoever has started the guard and waits for it.
        print("ready")
        while !Task.isCancelled {
            try await Task.sleep(for: .seconds(86400))
        }
        withExtendedLifetime(engine) {}
    }
}
