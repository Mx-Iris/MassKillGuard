import Foundation
public import MassKillGuardCore
import System

/// How the protected apps are written for people, in one line.
public enum ProtectedAppText {
    /// Writes the names of apps, with what is special about each of them: its
    /// scope, and why it is not or may not be protected right now.
    public static func text(of apps: [ProtectedApp]) -> String {
        apps.map { text(of: $0, at: ProtectedAppPlace(of: $0)) }.joined(separator: ", ")
    }

    /// What people call an app.
    package static func name(of app: ProtectedApp) -> String {
        app.path.stem ?? app.path.string
    }

    /// Writes the name of an app that was looked for already.
    package static func text(of app: ProtectedApp, at place: ProtectedAppPlace) -> String {
        let name = Self.name(of: app)
        let scope: String? = app.scope == .allProcesses ? "all processes" : nil
        let remarks: [String?] = switch place {
        case .asWritten: [scope]
        case .gone: [scope, "not there any more"]
        case .elsewhere(let path): ["not protected, its path has to be \(path)"]
        case .doubtful(.startsWithScript): [scope, "may not be protected, it starts with a script"]
        case .doubtful(.iPhoneApp): ["not protected, an iPhone app"]
        }
        let text = remarks.compactMap(\.self).joined(separator: ", ")
        return LoggedEvent.showingControlCharacters(in: text.isEmpty ? name : "\(name) (\(text))")
    }
}
