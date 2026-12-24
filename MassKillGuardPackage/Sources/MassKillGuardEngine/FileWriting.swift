import Foundation

extension URL {
    /// Writes a file that everybody can read, creating the directories.
    func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: self, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
    }
}
