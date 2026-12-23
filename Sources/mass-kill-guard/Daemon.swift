import ArgumentParser
import EndpointSecurityEvents
import Foundation
import FoundationToolbox
import os
import MassKillGuardCore
import ProcessInformationCore

/// What a running guard says about itself.
struct GuardState: Codable, Sendable {
    var processIdentifier: Int32
    var startDate: Date
    /// When the kernel says the process started. After a restart another
    /// process can have the same number, but not the same time.
    var processStartTime: Double?

    static var current: GuardState {
        let process = ProcessIdentifier.current
        return GuardState(processIdentifier: process.rawValue, startDate: Date(), processStartTime: process.startTime)
    }

    static func read(_ url: URL) -> GuardState? {
        guard let state = try? JSONDecoder().decode(GuardState.self, from: Data(contentsOf: url)),
              let startTime = ProcessIdentifier(rawValue: state.processIdentifier).startTime,
              startTime == state.processStartTime else {
            return nil
        }
        return state
    }
}

/// Runs the guard. `launchd` starts this.
@Loggable(subsystem: "local.mass-kill-guard")
struct Daemon: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Runs the guard. launchd does this.", shouldDisplay: false)

    @OptionGroup var common: CommonOptions

    func run() async throws {
        try NeedsRoot.check()
        // Whoever starts the guard reads its output through a pipe or a file.
        setvbuf(stdout, nil, _IOLBF, 0)
        // Otherwise expressions would take each byte for a character.
        setlocale(LC_CTYPE, "UTF-8")
        let context = GuardContext(paths: common.paths)
        let launches = LaunchGuard(context: context)
        let signals = SignalGuard(context: context)

        // If the guard is stuck everything goes ahead: missing one mass kill is
        // better than a Mac that cannot start or end anything.
        let client = try EndpointSecurityClient()
        try client.authorize(.exec, fallback: .allow) { await launches.decide($0) }
        try client.authorize(.signal, fallback: .allow) { await signals.decide($0) }

        // Only `status` needs this, so the guard does its work without it.
        do {
            try common.paths.state.write(JSONEncoder().encode(GuardState.current))
        } catch {
            #log(.error, "cannot write the state: \(error, privacy: .public)")
        }
        // For whoever has started the guard and waits for it.
        print("ready")
        while !Task.isCancelled {
            try await Task.sleep(for: .seconds(86400))
        }
        withExtendedLifetime(client) {}
    }
}
