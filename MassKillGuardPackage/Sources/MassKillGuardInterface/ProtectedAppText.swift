import Foundation
public import MassKillGuardCore
import System

/// How the protected apps are written for people, in one line.
public enum ProtectedAppText {
    /// Writes the names of apps, with what is special about each of them: its
    /// scope, and why it is not protected right now.
    public static func text(of apps: [ProtectedApp]) -> String {
        LoggedEvent.showingControlCharacters(in: apps.map { entry(for: $0) }.joined(separator: ", "))
    }

    /// What people call an app.
    package static func name(of app: ProtectedApp) -> String {
        app.path.stem ?? app.path.string
    }

    private static func entry(for app: ProtectedApp) -> String {
        let name = Self.name(of: app)
        let scope: String? = app.scope == .allProcesses ? "all processes" : nil
        let remarks: [String?] = switch ProtectedAppPlace(of: app) {
        case .asWritten: [scope]
        case .gone: [scope, "not there any more"]
        case .elsewhere(let path): ["not protected, its path has to be \(path)"]
        case .unrecognizable(.script): ["not protected, it starts with a script"]
        case .unrecognizable(.iPhoneApp): ["not protected, an iPhone app"]
        }
        let text = remarks.compactMap(\.self).joined(separator: ", ")
        return text.isEmpty ? name : "\(name) (\(text))"
    }
}
