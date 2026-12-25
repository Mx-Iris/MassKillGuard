import Darwin
package import System

/// The protected apps of a policy, arranged so that an executable is looked up
/// among them instead of being compared with each.
///
/// Make it once for everything that is decided together: a command can aim at
/// hundreds of processes.
package struct ProtectedAppIndex: Sendable {
    /// An app of the list, and where in it an executable is.
    private struct Match {
        var app: ProtectedApp
        /// What follows the path of the app.
        var remainder: ArraySlice<FilePath.Component>

        /// Whether the executable is the one that the app itself runs as.
        var isMainExecutable: Bool {
            remainder.count == 3 && remainder.starts(with: ["Contents", "MacOS"])
        }

        var isProtected: Bool {
            switch app.scope {
            case .mainProcess: isMainExecutable
            case .allProcesses: !remainder.isEmpty
            }
        }
    }

    private let appsByPath: [FilePath: ProtectedApp]
    private let appsByName: [FilePath.Component: [ProtectedApp]]

    /// Arranges the apps of a list. Of several entries for the same app only the
    /// first one is taken.
    package init(_ apps: [ProtectedApp]) {
        let appsByPath = Dictionary(apps.map { ($0.canonicalPath, $0) }, uniquingKeysWith: { first, _ in first })
        var appsByName: [FilePath.Component: [ProtectedApp]] = [:]
        for (path, app) in appsByPath {
            if let name = path.lastComponent {
                appsByName[name, default: []].append(app)
            }
        }
        self.appsByPath = appsByPath
        self.appsByName = appsByName
    }

    /// The app that protects a process, or `nil` when none does. When one app is
    /// inside of another and both do, it is the inner one.
    ///
    /// An app may end its own processes, so nothing protects them from its main
    /// process. That one alone: anybody can run the tools in an app such as Xcode. But
    /// an app inside of it that is protected itself is none of its business.
    ///
    /// - Parameters:
    ///   - executablePath: What the process runs.
    ///   - sender: What the process runs that wants to end it, if that is known.
    package func app(protecting executablePath: FilePath, from sender: FilePath? = nil) -> ProtectedApp? {
        let matches = matches(for: executablePath)
        guard matches.contains(where: \.isProtected) else {
            return nil
        }
        let sendingApps = sender.map { self.matches(for: $0).filter(\.isMainExecutable).map(\.app) } ?? []
        // From the inside to the outside, whatever comes first decides.
        for match in matches {
            if sendingApps.contains(match.app) {
                return nil
            }
            if match.isProtected {
                return match.app
            }
        }
        return nil
    }

    /// The apps of the list that an executable is inside of, the innermost first.
    ///
    /// No real path is longer than the system allows. The first argument of a process
    /// can be a thousand times as long, and this looks at everything before each app
    /// in it: whoever wrote it would keep the guard busy for a minute.
    private func matches(for executablePath: FilePath) -> [Match] {
        guard !appsByPath.isEmpty, executablePath.length <= Int(MAXPATHLEN) else {
            return []
        }
        let path = ProtectedApp.canonicalPath(of: executablePath)
        let components = Array(path.components)
        let isTranslocated = Self.isTranslocated(components)
        var matches: [Match] = []
        var place = FilePath(root: path.root)
        for (position, component) in components.enumerated() {
            place.append(component)
            guard component.extension == "app" else {
                continue
            }
            let apps = isTranslocated ? appsByName[component] ?? [] : appsByPath[place].map { [$0] } ?? []
            matches = apps.map { Match(app: $0, remainder: components[(position + 1)...]) } + matches
        }
        return matches
    }

    /// Whether the system runs an app from somewhere else than where it is.
    ///
    /// It does that with an app that was downloaded and opened without being moved
    /// first. Its processes were seen to run from
    /// `/private/var/folders/<2 folders>/T/AppTranslocation/<UUID>/d/<name>.app`,
    /// which does not tell where the app really is. Only its name is the same, so an
    /// app of that name in the list is taken for this one. If it is another copy, too
    /// much is protected instead of too little.
    ///
    /// Anybody can call a folder `AppTranslocation`, so only the one of the system
    /// counts.
    private static func isTranslocated(_ components: [FilePath.Component]) -> Bool {
        // `/var` is a symbolic link to `/private/var`.
        let place = Array(components.first == "private" ? components.dropFirst() : components[...])
        return place.count > 8 && place[0] == "var" && place[1] == "folders" && place[4] == "T"
            && place[5] == "AppTranslocation" && place[7] == "d" && place[8].extension == "app"
    }
}
