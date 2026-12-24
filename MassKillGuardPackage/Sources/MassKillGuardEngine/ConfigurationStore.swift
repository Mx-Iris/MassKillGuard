public import Foundation
import FoundationToolbox
import os
public import MassKillGuardInterface

/// Thrown instead of replacing settings that cannot be understood.
struct InvalidConfiguration: Error, CustomStringConvertible {
    var path: String
    var reason: String

    var description: String {
        "\(path) cannot be understood, so it stays as it is. Correct it or delete it first. \(reason)"
    }
}

/// Keeps the settings and reads them again when the file changes.
@Loggable(subsystem: "local.mass-kill-guard")
public final class ConfigurationStore: Sendable {
    private struct State {
        var configuration = GuardConfiguration()
        var modificationTime: timespec?
        var problem: String?
    }

    private let url: URL
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(url: URL) {
        self.url = url
    }

    /// The settings of the file, or the standard ones when there is none or it
    /// cannot be understood.
    public var current: GuardConfiguration {
        var status = stat()
        let modificationTime = stat(url.path, &status) == 0 ? status.st_mtimespec : nil
        return state.withLock { state in
            if modificationTime?.tv_sec != state.modificationTime?.tv_sec
                || modificationTime?.tv_nsec != state.modificationTime?.tv_nsec {
                state.modificationTime = modificationTime
                (state.configuration, state.problem) = Self.read(url)
            }
            return state.configuration
        }
    }

    /// Why the settings of the file do not apply, if they do not.
    public var problem: String? {
        _ = current
        return state.withLock(\.problem)
    }

    private static func read(_ url: URL) -> (GuardConfiguration, problem: String?) {
        guard let data = try? Data(contentsOf: url) else {
            return (GuardConfiguration(), nil)
        }
        do {
            return try (JSONDecoder().decode(GuardConfiguration.self, from: data), nil)
        } catch {
            #log(.error, "using the standard settings, \(url.path, privacy: .public) is invalid: \(error, privacy: .public)")
            return (GuardConfiguration(), "\(url.path) cannot be understood: \(error)")
        }
    }

    /// Changes the settings in the file.
    ///
    /// - Parameter change: Gets the settings that are in the file by now. When it
    ///   throws, the file stays as it is.
    /// - Throws: Also when the file cannot be understood. Writing it would lose
    ///   what somebody has set there.
    public func update(_ change: (inout GuardConfiguration) throws -> Void) throws {
        var configuration = GuardConfiguration()
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                configuration = try JSONDecoder().decode(GuardConfiguration.self, from: Data(contentsOf: url))
            } catch {
                throw InvalidConfiguration(path: url.path, reason: "\(error)")
            }
        }
        try change(&configuration)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try url.write(encoder.encode(configuration))
    }
}
