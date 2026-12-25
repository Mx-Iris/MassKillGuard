import Foundation
import System

/// A directory for apps that goes away with the test. There are no symbolic links
/// in its path, unlike in the one of the usual directory for temporary files.
final class AppDirectory {
    let path = FilePath("/private/tmp/MassKillGuardAppCoreTests-\(UUID().uuidString)")

    /// - Parameter directories: What to create, such as `Some.app/Contents/MacOS`.
    init(_ directories: String...) throws {
        for directory in directories {
            try FileManager.default.createDirectory(atPath: path.appending(directory).string, withIntermediateDirectories: true)
        }
    }

    deinit {
        try? FileManager.default.removeItem(atPath: path.string)
    }

    func url(_ name: String) -> URL {
        URL(filePath: path.appending(name).string)
    }

    /// Creates a symbolic link.
    func link(_ name: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: path.appending(name).string, withDestinationPath: path.appending(destination).string
        )
    }

    /// Creates an alias, as the Finder does.
    func alias(_ name: String, to destination: String) throws {
        let bookmark = try url(destination).bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(bookmark, to: url(name))
    }
}
