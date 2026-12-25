import Darwin
public import Foundation
public import MassKillGuardCore
import System

extension ProtectedApp {
    /// Finds out where an app that the user has chosen really is.
    ///
    /// - Parameter url: The app itself, or a symbolic link or an alias of the
    ///   Finder that leads to it.
    /// - Returns: `nil` when there is no app at the URL. Something inside of an app
    ///   is none, unless it is an app of its own.
    public init?(at url: URL, scope: Scope = .mainProcess) {
        // Anything but an alias comes back from this as it is.
        guard let chosenPath = Self.realPath(of: url),
              let originalURL = try? URL(
                  resolvingAliasFileAt: URL(filePath: chosenPath.string), options: [.withoutUI, .withoutMounting]
              ),
              let path = Self.realPath(of: originalURL),
              path.extension == "app",
              // An app for the iPhone is wrapped in another one on the Mac. It cannot be
              // protected, and `ProtectedAppPlace` says so.
              Self.isDirectory(path.appending("Contents").appending("MacOS")) || Self.isDirectory(path.appending("Wrapper"))
        else {
            return nil
        }
        self.init(path: path, scope: scope)
    }

    /// The path that the system tells for what is at a URL, or `nil` when nothing
    /// is there.
    ///
    /// `realpath` is not enough. `/Applications` is a firmlink to a folder on the
    /// data volume, and `realpath` leaves `/System/Volumes/Data/Applications/X.app`
    /// as it is, although a process of that app is in `/Applications/X.app`. Of the
    /// two paths that `fcntl` knows, `F_GETPATH` returns the one through firmlinks
    /// and `F_GETPATH_NOFIRMLINK` the one on the data volume. Neither has any
    /// symbolic links.
    private static func realPath(of url: URL) -> FilePath? {
        // Without `nonBlocking`, a named pipe would wait for somebody to write.
        guard url.isFileURL,
              let descriptor = try? FileDescriptor.open(
                  FilePath(url.path(percentEncoded: false)), .readOnly, options: [.nonBlocking, .closeOnExec]
              ) else {
            return nil
        }
        defer { try? descriptor.close() }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor.rawValue, F_GETPATH, &buffer) != -1 else {
            return nil
        }
        return FilePath(platformString: buffer)
    }

    private static func isDirectory(_ path: FilePath) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path.string, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
