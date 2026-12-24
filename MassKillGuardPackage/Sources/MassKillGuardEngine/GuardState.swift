public import Foundation
import MassKillGuardCore
import ProcessInformationCore

/// What a running guard says about itself.
public struct GuardState: Codable, Sendable {
    var processIdentifier: Int32
    public var startDate: Date
    /// When the kernel says the process started. After a restart another
    /// process can have the same number, but not the same time.
    var processStartTime: Double?

    static var current: GuardState {
        let process = ProcessIdentifier.current
        return GuardState(processIdentifier: process.rawValue, startDate: Date(), processStartTime: process.startTime)
    }

    /// - Returns: `nil` when the guard that wrote the file does not run any more.
    public static func read(_ url: URL) -> GuardState? {
        guard let state = try? JSONDecoder().decode(GuardState.self, from: Data(contentsOf: url)),
              let startTime = ProcessIdentifier(rawValue: state.processIdentifier).startTime,
              startTime == state.processStartTime else {
            return nil
        }
        return state
    }
}
