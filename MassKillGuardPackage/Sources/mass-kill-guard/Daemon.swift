import ArgumentParser
import Foundation
import MassKillGuardEngine

/// Thrown instead of starting a second guard.
///
/// Both would be asked about everything, and one permission would not be enough
/// for the two of them.
struct ExtensionIsAtWork: Error, CustomStringConvertible {
    let description = "The system extension guards this Mac already, so this would be a second guard."
}

/// Runs the guard without the system extension. Only the checks do that.
struct Daemon: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Runs the guard without the system extension.", shouldDisplay: false)

    @OptionGroup var common: CommonOptions

    func run() async throws {
        try NeedsRoot.check()
        guard !InstalledExtension.isAtWork() else {
            throw ExtensionIsAtWork()
        }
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
