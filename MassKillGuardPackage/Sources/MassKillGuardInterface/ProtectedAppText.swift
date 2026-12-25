import Darwin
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

    private static func entry(for app: ProtectedApp) -> String {
        let name = app.path.stem ?? app.path.string
        let scope: String? = app.scope == .allProcesses ? "all processes" : nil
        let remarks: [String?] = switch place(of: app) {
        case .asWritten: [scope]
        case .gone: [scope, "not there any more"]
        case .elsewhere(let path): ["not protected, its path has to be \(path)"]
        }
        let text = remarks.compactMap(\.self).joined(separator: ", ")
        return text.isEmpty ? name : "\(name) (\(text))"
    }

    // MARK: - Places

    private enum Place {
        case asWritten
        /// Behind a symbolic link, or written differently. The system tells the
        /// real path of a process, so such an entry never matches.
        case elsewhere(FilePath)
        case gone
    }

    private static func place(of app: ProtectedApp) -> Place {
        guard let resolved = realpath(app.path.string, nil) else {
            // Whoever asks may not be able to look into the folder. That says
            // nothing about the app.
            return [ENOENT, ENOTDIR].contains(errno) ? .gone : .asWritten
        }
        defer { free(resolved) }
        let path = FilePath(String(cString: resolved))
        return ProtectedApp(path: path).canonicalPath == app.canonicalPath ? .asWritten : .elsewhere(path)
    }
}
