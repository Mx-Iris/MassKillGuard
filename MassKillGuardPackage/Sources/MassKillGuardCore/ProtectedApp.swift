public import System

/// An app that nobody should end by accident.
///
/// It is known by its place and not by its bundle identifier: an app that is
/// being debugged often has the identifier of the one that is installed, and has
/// to be ended all the time.
public struct ProtectedApp: Codable, Hashable, Sendable {
    /// Which processes of an app are protected.
    public enum Scope: String, Codable, CaseIterable, Sendable {
        /// The one that the app itself runs as. While it is there, the app is open.
        case mainProcess
        /// Everything that is inside of the app, such as the compilers in Xcode.
        case allProcesses
    }

    /// Where the app is, without symbolic links.
    public var path: FilePath
    public var scope: Scope

    /// Creates an entry for the app at a path.
    public init(path: FilePath, scope: Scope = .mainProcess) {
        self.path = path
        self.scope = scope
    }

    /// Whether an executable is the one that the app itself runs as.
    public func isMainExecutable(_ executablePath: FilePath) -> Bool {
        let components = componentsInside(executablePath) ?? []
        guard components.count == 3 else {
            return false
        }
        // An app for the iPhone is wrapped in another one on the Mac.
        return components[0] == "Contents" && components[1] == "MacOS"
            || components[0] == "Wrapper" && components[1].extension == "app"
    }

    /// Whether a process that runs an executable is protected.
    public func protects(_ executablePath: FilePath) -> Bool {
        switch scope {
        case .mainProcess: isMainExecutable(executablePath)
        case .allProcesses: contains(executablePath)
        }
    }

    /// Whether an executable is inside of the app, protected or not.
    func contains(_ executablePath: FilePath) -> Bool {
        componentsInside(executablePath) != nil
    }

    /// What follows the path of the app, or `nil` when the executable is not
    /// inside of it.
    private func componentsInside(_ executablePath: FilePath) -> [FilePath.Component]? {
        var remainder = Self.canonicalPath(of: executablePath)
        guard remainder.removePrefix(canonicalPath), !remainder.isEmpty else {
            return nil
        }
        return Array(remainder.components)
    }
}

// MARK: - Paths

extension ProtectedApp {
    /// The path in the one way of writing it that can be compared.
    package var canonicalPath: FilePath {
        Self.canonicalPath(of: path)
    }

    /// Apps such as Safari are on a volume of their own. The system tells their
    /// place in two ways, and which one it takes differs between processes.
    ///
    /// Folders such as `/Applications` really are on the data volume. The system
    /// never tells that of a process, but people can write it.
    private static func canonicalPath(of path: FilePath) -> FilePath {
        var remainder = path.lexicallyNormalized()
        if remainder.removePrefix("/System/Volumes/Data") {
            remainder = FilePath("/").appending(remainder.components)
        }
        guard remainder.removePrefix("/System/Cryptexes") else {
            return remainder
        }
        return FilePath("/System/Volumes/Preboot/Cryptexes").appending(remainder.components)
    }
}

// MARK: - Coding

extension ProtectedApp {
    private enum CodingKeys: String, CodingKey {
        case path
        case scope
    }

    /// Reads an entry in which the scope may be missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            path: FilePath(container.decode(String.self, forKey: .path)),
            scope: container.decodeIfPresent(Scope.self, forKey: .scope) ?? .mainProcess
        )
    }

    /// Writes the path as plain text, because people edit the file too.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path.string, forKey: .path)
        try container.encode(scope, forKey: .scope)
    }
}
