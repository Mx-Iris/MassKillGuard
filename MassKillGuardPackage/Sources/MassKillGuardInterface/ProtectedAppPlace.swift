import Darwin
import Foundation
package import MassKillGuardCore
package import System

/// Whether a protected app is where the settings say, and can be recognized there.
package enum ProtectedAppPlace: Equatable, Sendable {
    /// Why the processes of an app cannot be told from others.
    package enum Obstacle: Equatable, Sendable {
        /// The main program is a script, so the process runs a shell instead of
        /// anything in the app.
        case script
        /// An app for the iPhone is wrapped in another one on the Mac, and nobody has
        /// seen yet where its process runs from.
        case iPhoneApp
    }

    case asWritten
    /// Behind a symbolic link, or written differently. The system tells the real
    /// path of a process, so such an entry never matches.
    case elsewhere(FilePath)
    /// Where the settings say, but not protected all the same.
    case unrecognizable(Obstacle)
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
        guard ProtectedApp(path: path).canonicalPath == app.canonicalPath else {
            self = .elsewhere(path)
            return
        }
        self = Self.obstacle(in: path).map(ProtectedAppPlace.unrecognizable) ?? .asWritten
    }

    /// - Returns: `nil` also when it cannot be told.
    private static func obstacle(in app: FilePath) -> Obstacle? {
        let programs = app.appending("Contents").appending("MacOS")
        var status = stat()
        if stat(programs.string, &status) != 0 {
            guard [ENOENT, ENOTDIR].contains(errno), stat(app.appending("Wrapper").string, &status) == 0,
                  status.st_mode & S_IFMT == S_IFDIR else {
                return nil
            }
            return .iPhoneApp
        }
        // Whoever makes an app writes this. The name must not lead out of the folder.
        guard let information = beginning(of: app.appending("Contents").appending("Info.plist"), byteCount: 1_000_000),
              let properties = try? PropertyListSerialization.propertyList(from: information, format: nil) as? [String: Any],
              let name = (properties["CFBundleExecutable"] as? String).flatMap({ FilePath.Component($0) }), name.kind == .regular,
              beginning(of: programs.appending(name), byteCount: 2) == Data("#!".utf8) else {
            return nil
        }
        return .script
    }

    private static func beginning(of file: FilePath, byteCount: Int) -> Data? {
        // Without `nonBlocking`, a named pipe would wait for somebody to write.
        guard let descriptor = try? FileDescriptor.open(file, .readOnly, options: [.nonBlocking, .closeOnExec]) else {
            return nil
        }
        return try? FileHandle(fileDescriptor: descriptor.rawValue, closeOnDealloc: true).read(upToCount: byteCount)
    }
}
