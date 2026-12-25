import Darwin
package import MassKillGuardCore
package import System

/// Whether a protected app is where the settings say.
package enum ProtectedAppPlace: Equatable, Sendable {
    case asWritten
    /// Behind a symbolic link, or written differently. The system tells the real
    /// path of a process, so such an entry never matches.
    case elsewhere(FilePath)
    case gone

    /// Looks for an app on the disk.
    package init(of app: ProtectedApp) {
        guard let resolved = realpath(app.path.string, nil) else {
            // Whoever asks may not be able to look into the folder. That says
            // nothing about the app.
            self = [ENOENT, ENOTDIR].contains(errno) ? .gone : .asWritten
            return
        }
        defer { free(resolved) }
        let path = FilePath(String(cString: resolved))
        self = ProtectedApp(path: path).canonicalPath == app.canonicalPath ? .asWritten : .elsewhere(path)
    }
}
