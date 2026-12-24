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
        do {
            return try (load(url), nil)
        } catch {
            #log(.error, "using the standard settings, \(url.path, privacy: .public) is invalid: \(error.reason, privacy: .public)")
            return (GuardConfiguration(), "\(error.path) cannot be understood. \(error.reason)")
        }
    }

    /// Reads settings and makes sure that they make sense. A negative limit would
    /// turn a rule off without anybody noticing.
    ///
    /// - Returns: The standard settings when there is no file. One that is there but
    ///   cannot be read is an error, because somebody has set something.
    private static func load(_ url: URL) throws(InvalidConfiguration) -> GuardConfiguration {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return GuardConfiguration()
        } catch {
            throw InvalidConfiguration(path: url.path, reason: error.localizedDescription)
        }
        let configuration: GuardConfiguration
        do {
            configuration = try JSONDecoder().decode(GuardConfiguration.self, from: data)
        } catch {
            throw InvalidConfiguration(path: url.path, reason: explanation(of: error))
        }
        if let problem = configuration.problem {
            throw InvalidConfiguration(path: url.path, reason: problem)
        }
        return configuration
    }

    /// Says what is wrong with the file, and where, for whoever has to correct it.
    private static func explanation(of error: any Error) -> String {
        let context: DecodingError.Context
        switch error {
        case DecodingError.typeMismatch(_, let mismatch): context = mismatch
        case DecodingError.valueNotFound(_, let missing): context = missing
        case DecodingError.keyNotFound(_, let missing): context = missing
        case DecodingError.dataCorrupted(let corruption): context = corruption
        default: return error.localizedDescription
        }
        // For a file that is no JSON at all, this has the line.
        let detail = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
        let place = context.codingPath.map(\.stringValue).joined(separator: ".")
        let parts = [place.isEmpty ? nil : "In \"\(place)\":", context.debugDescription, detail]
        return parts.compactMap(\.self).joined(separator: " ")
    }

    /// Changes the settings in the file.
    ///
    /// - Parameter change: Gets the settings that are in the file by now. When it
    ///   throws, the file stays as it is.
    /// - Throws: Also when the file cannot be understood. Writing it would lose
    ///   what somebody has set there.
    public func update(_ change: (inout GuardConfiguration) throws -> Void) throws {
        var configuration = try Self.load(url)
        try change(&configuration)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try url.write(encoder.encode(configuration))
    }
}
