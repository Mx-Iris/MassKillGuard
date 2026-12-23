import Foundation
import FoundationToolbox
import os
import MassKillGuardCore

/// The settings of the guard.
struct GuardConfiguration: Codable, Equatable, Sendable {
    /// What to do about too many signals.
    enum SignalMode: String, Codable, Sendable {
        /// Write down what would be stopped, and let it happen.
        case observe
        case enforce
    }

    var policy = KillPolicy()
    var signalMode = SignalMode.observe

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        policy = try container.decodeIfPresent(KillPolicy.self, forKey: .policy) ?? KillPolicy()
        signalMode = try container.decodeIfPresent(SignalMode.self, forKey: .signalMode) ?? .observe
    }
}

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
final class ConfigurationStore: Sendable {
    private struct State {
        var configuration = GuardConfiguration()
        var modificationTime: timespec?
        var problem: String?
    }

    private let url: URL
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(url: URL) {
        self.url = url
    }

    /// The settings of the file, or the standard ones when there is none or it
    /// cannot be understood.
    var current: GuardConfiguration {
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
    var problem: String? {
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
    /// - Throws: When the file cannot be understood. Writing it would lose what
    ///   somebody has set there.
    func update(_ change: (inout GuardConfiguration) -> Void) throws {
        var configuration = GuardConfiguration()
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                configuration = try JSONDecoder().decode(GuardConfiguration.self, from: Data(contentsOf: url))
            } catch {
                throw InvalidConfiguration(path: url.path, reason: "\(error)")
            }
        }
        change(&configuration)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try url.write(encoder.encode(configuration))
    }
}
