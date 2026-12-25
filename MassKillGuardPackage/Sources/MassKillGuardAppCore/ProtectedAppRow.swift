public import MassKillGuardCore
package import MassKillGuardInterface
public import System

/// What the settings window shows about a protected app.
public struct ProtectedAppRow: Equatable, Identifiable, Sendable {
    public let app: ProtectedApp
    /// What people call the app.
    public let name: String
    /// Why the app is not or may not be protected right now, or `nil` when nothing
    /// speaks against it.
    public let remark: String?
    /// Whether nothing is at the path of the app any more, so that it has no icon.
    public let isGone: Bool

    /// The same for as long as the app is in the list, whatever its scope.
    public var id: FilePath {
        app.canonicalPath
    }

    public var scope: ProtectedApp.Scope {
        app.scope
    }

    /// - Parameters:
    ///   - isApplied: Whether the app is in the settings that apply, with whatever
    ///     scope.
    ///   - place: What was found when somebody looked for the app on the disk.
    package init(_ app: ProtectedApp, isApplied: Bool, place: ProtectedAppPlace) {
        let remark: String? = switch place {
        case .asWritten: isApplied ? nil : "Not protected until you apply this."
        case .gone: "Not at \(app.path) any more"
        case .elsewhere: "Not protected, because \(app.path) is not its real path. Add it again."
        case .doubtful(.startsWithScript): "It starts with a script, so it may not be protected."
        case .doubtful(.iPhoneApp): "Not protected: iPhone apps run from another place."
        }
        self.app = app
        // Whoever makes an app chooses its name.
        name = LoggedEvent.showingControlCharacters(in: ProtectedAppText.name(of: app))
        self.remark = remark.map { LoggedEvent.showingControlCharacters(in: $0) }
        isGone = place == .gone
    }
}
