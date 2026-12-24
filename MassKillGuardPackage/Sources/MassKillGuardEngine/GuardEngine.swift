import EndpointSecurityEvents
public import Foundation
import FoundationToolbox
import os
public import MassKillGuardInterface

/// Both guards, whatever process they live in. They work for as long as this
/// exists.
@Loggable(subsystem: "local.mass-kill-guard")
public final class GuardEngine: Sendable {
    private let client: EndpointSecurityClient
    private let service: GuardServiceHost?

    /// Starts to decide about launches and signals. Needs root and the
    /// entitlement for Endpoint Security.
    ///
    /// - Parameters:
    ///   - listener: Where apps connect, for instance to `GuardService.name`. It
    ///     must not have been resumed. Without one, nobody can connect.
    ///   - build: What apps get to know as `GuardStatus.build`.
    public init(paths: GuardPaths, listener: NSXPCListener? = nil, build: String = "") throws {
        // A worker can end before it has read everything.
        signal(SIGPIPE, SIG_IGN)
        let configuration = ConfigurationStore(url: paths.configuration)
        let service = listener.map { GuardServiceHost(listener: $0, paths: paths, configuration: configuration, build: build) }
        let context = GuardContext(paths: paths, configuration: configuration, service: service)
        let launches = LaunchGuard(context: context)
        let signals = SignalGuard(context: context)

        // If the guard is stuck everything goes ahead: missing one mass kill is
        // better than a Mac that cannot start or end anything.
        let client = try EndpointSecurityClient()
        try client.authorize(.exec, fallback: .allow) { await launches.decide($0) }
        try client.authorize(.signal, fallback: .allow) { await signals.decide($0) }
        self.client = client
        self.service = service
        Self.writeState(to: paths.state)
        // Last, because this waits for the system, which starts programs.
        service?.resume()
    }

    deinit {
        service?.invalidate()
    }

    /// Does the work of a worker and never returns when the process was started
    /// as one. Call it first in `main`: the guard starts its own executable
    /// again to have a command looked at.
    public static func runWorkerIfNeeded() {
        guard isWorker(arguments: CommandLine.arguments) else {
            return
        }
        do {
            try Evaluation.answerRequest()
        } catch {
            exit(1)
        }
        exit(0)
    }

    /// - Parameter arguments: All of them, beginning with the program.
    static func isWorker(arguments: [String]) -> Bool {
        arguments.dropFirst() == [Evaluation.argument]
    }

    /// Only `status` needs this, so the guard does its work without it.
    private static func writeState(to url: URL) {
        do {
            try url.write(JSONEncoder().encode(GuardState.current))
        } catch {
            #log(.error, "cannot write the state: \(error, privacy: .public)")
        }
    }
}
