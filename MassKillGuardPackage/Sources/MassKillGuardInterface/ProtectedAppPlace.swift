import Darwin
import Foundation
package import MassKillGuardCore
package import System

/// Whether a protected app is where the settings say, and whether anything there
/// makes it doubtful that its processes are recognized.
package enum ProtectedAppPlace: Equatable, Sendable {
    /// Why the processes of an app may not be told from others.
    package enum Doubt: Equatable, Sendable {
        /// The main program is a script. As long as that runs, the process runs a shell
        /// and nothing in the app. But a script can also give way to a program next to
        /// it, which is recognized.
        case startsWithScript
        /// An app for the iPhone is wrapped in another one on the Mac, and nobody has
        /// seen yet where its process runs from.
        case iPhoneApp
    }

    case asWritten
    /// Behind a symbolic link, or written differently. The system tells the real
    /// path of a process, so such an entry never matches.
    case elsewhere(FilePath)
    /// Where the settings say, but maybe not protected all the same.
    case doubtful(Doubt)
    case gone

    /// Where the usual folders for apps are. `*` stands for any name.
    package static let usualFolders: [FilePath] = ["/Applications", "/System", "/Users/*/Applications"]

    /// Looks for an app on the disk.
    ///
    /// - Parameter readableFolders: Where the files in an app may be opened. Elsewhere
    ///   it is only looked up which files there are, and nothing is said about scripts.
    ///   To open a file in the downloads or the documents can make the system ask the
    ///   user for permission. This is asked each time a list of apps is shown, which is
    ///   no reason for that. Even without opening anything, it waits for a volume in
    ///   the network that does not answer.
    package init(of app: ProtectedApp, readableFolders: [FilePath] = ProtectedAppPlace.usualFolders) {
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
        let isReadable = Self.mayOpenFiles(of: app, in: readableFolders)
        self = Self.doubt(about: path, isReadable: isReadable).map(ProtectedAppPlace.doubtful) ?? .asWritten
    }

    /// Whether an app is in one of some folders, at any depth.
    package static func mayOpenFiles(of app: ProtectedApp, in folders: [FilePath] = ProtectedAppPlace.usualFolders) -> Bool {
        // Everything on the data volume can also be written as if it was in `/System`.
        // The canonical path is without that.
        let components = app.canonicalPath.components
        return folders.contains { folder in
            components.count > folder.components.count
                && zip(folder.components, components).allSatisfy { $0 == "*" || $0 == $1 }
        }
    }

    /// - Returns: `nil` also when it cannot be told.
    private static func doubt(about app: FilePath, isReadable: Bool) -> Doubt? {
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
        guard isReadable,
              let information = beginning(of: app.appending("Contents").appending("Info.plist"), byteCount: 1_000_000),
              let properties = try? PropertyListSerialization.propertyList(from: information, format: nil) as? [String: Any],
              let name = (properties["CFBundleExecutable"] as? String).flatMap({ FilePath.Component($0) }), name.kind == .regular,
              beginning(of: programs.appending(name), byteCount: 2) == Data("#!".utf8) else {
            return nil
        }
        return .startsWithScript
    }

    private static func beginning(of file: FilePath, byteCount: Int) -> Data? {
        // Without `nonBlocking`, a named pipe would wait for somebody to write.
        guard let descriptor = try? FileDescriptor.open(file, .readOnly, options: [.nonBlocking, .closeOnExec]) else {
            return nil
        }
        return try? FileHandle(fileDescriptor: descriptor.rawValue, closeOnDealloc: true).read(upToCount: byteCount)
    }
}
