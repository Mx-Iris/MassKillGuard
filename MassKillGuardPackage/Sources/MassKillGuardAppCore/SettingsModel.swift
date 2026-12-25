public import Foundation
public import MassKillGuardCore
public import MassKillGuardInterface
public import Observation
import System

/// What the settings window shows, and what the user has entered there.
///
/// Only what was edited is kept here. Everything else follows the settings that
/// the extension has, whoever changes them.
@MainActor
@Observable
public final class SettingsModel {
    /// A setting that is entered as a text.
    public enum Field: CaseIterable, Sendable {
        case programLimit
        case agentSessionLimit
        case windowSeconds
        case agentProgramNames
        case protectedCommands

        /// What messages call it.
        var title: String {
            switch self {
            case .programLimit: "The number of programs"
            case .agentSessionLimit: "The number of agent sessions"
            case .windowSeconds: "The time"
            case .agentProgramNames: "The list of agents"
            case .protectedCommands: "The list of what never ends"
            }
        }
    }

    /// Something that the user has to know before anything else.
    public enum Notice: Equatable, Sendable {
        /// Nobody knows the settings, and nobody would take new ones.
        case notRunning(isConnecting: Bool)
        /// The settings in the file do not apply, and nothing may replace them.
        case invalidFile(reason: String)
        /// Somebody else has changed the settings since the user began to.
        case changedElsewhere(explanation: String)
    }

    /// Whether the system opens the app when the user logs in.
    public enum LoginItem: Equatable, Sendable {
        case off
        case on
        /// The app wants to, but the user has turned it off in System Settings.
        case needsApproval
    }

    /// A text that cannot be understood.
    private struct InvalidText: Error {
        var explanation: String
    }

    /// Whoever asks the system keeps this up to date.
    public var loginItem = LoginItem.off

    @ObservationIgnored private let guardModel: GuardModel
    @ObservationIgnored private let activation: () -> ExtensionActivation

    /// What the user has entered, without what is the same as the setting.
    private var editedTexts: [Field: String] = [:]
    private var editedSignalMode: GuardConfiguration.SignalMode?
    private var editedProtectedApps: [ProtectedApp]?
    /// The settings that the user saw when they began to edit.
    private var originalConfiguration: GuardConfiguration?

    /// - Parameter activation: Returns how far the extension has come. When it
    ///   reads something observable, everything here is too.
    public init(guardModel: GuardModel, activation: @escaping () -> ExtensionActivation) {
        self.guardModel = guardModel
        self.activation = activation
    }

    // MARK: - What the window shows

    /// The settings that apply, or `nil` while the extension does not run.
    private var currentConfiguration: GuardConfiguration? {
        guard let state = guardModel.state, state != .notRunning else {
            return nil
        }
        return guardModel.status?.configuration
    }

    /// Whether there are any settings to show.
    public var hasSettings: Bool {
        currentConfiguration != nil
    }

    /// Whether the user can edit them now.
    public var isEditable: Bool {
        hasSettings && guardModel.status?.configurationProblem == nil && !isApplying
    }

    /// Whether to stop other signals than those of `pkill` and `killall` too.
    public var signalMode: GuardConfiguration.SignalMode {
        get { editedSignalMode ?? currentConfiguration?.signalMode ?? .observe }
        set {
            guard newValue != signalMode else {
                return
            }
            edit { editedSignalMode = newValue == $0.signalMode ? nil : newValue }
        }
    }

    /// The text of a field, as the user has entered it.
    public subscript(field: Field) -> String {
        get { editedTexts[field] ?? currentConfiguration.map { Self.text(of: field, in: $0) } ?? "" }
        set {
            // Controls also write back what they were just given.
            guard newValue != self[field] else {
                return
            }
            edit { editedTexts[field] = newValue == Self.text(of: field, in: $0) ? nil : newValue }
        }
    }

    /// What is wrong with the text of a field, or `nil` when it makes sense.
    public func problem(of field: Field) -> String? {
        guard hasSettings else {
            return nil
        }
        // With nothing else that could be wrong, it has to be this one.
        var configuration = GuardConfiguration()
        do throws(InvalidText) {
            try Self.enter(self[field], as: field, into: &configuration)
        } catch {
            return error.explanation
        }
        return configuration.problem
    }

    public var notice: Notice? {
        guard let currentConfiguration else {
            return .notRunning(isConnecting: guardModel.state == nil)
        }
        if let reason = guardModel.status?.configurationProblem {
            return .invalidFile(reason: reason)
        }
        // While the user applies the settings, it is them who changes something.
        guard isEdited, !isApplying, let originalConfiguration,
              Self.areDifferent(currentConfiguration, originalConfiguration) else {
            return nil
        }
        var losses = Field.allCases.compactMap { field -> String? in
            let text = Self.text(of: field, in: currentConfiguration)
            guard let editedText = editedTexts[field], text != editedText,
                  text != Self.text(of: field, in: originalConfiguration) else {
                return nil
            }
            return "\(field.title) is now \(text.isEmpty ? "empty" : "“\(text)”")."
        }
        if changedProtectedApps(from: currentConfiguration) != nil,
           !Self.areSame(currentConfiguration.policy.protectedApps, originalConfiguration.policy.protectedApps) {
            // Without the list itself, which can be long.
            losses.append("The list of protected apps is different now.")
        }
        let beginning = "The settings were changed somewhere else in the meantime."
        return .changedElsewhere(explanation: losses.isEmpty
            ? "\(beginning) What you have not edited shows the new values."
            : "\(beginning) \(losses.joined(separator: " ")) Apply replaces that by what you have entered, Revert keeps it.")
    }

    // MARK: - Editing

    /// Whether the window shows anything else than the settings that apply.
    public var isEdited: Bool {
        guard let currentConfiguration else {
            return !editedTexts.isEmpty || editedSignalMode != nil || editedProtectedApps != nil
        }
        return signalMode != currentConfiguration.signalMode
            || changedProtectedApps(from: currentConfiguration) != nil
            || editedTexts.contains { field, text in text != Self.text(of: field, in: currentConfiguration) }
    }

    /// Whether what was entered makes sense and would change something.
    public var canApply: Bool {
        isEditable && guardModel.pendingRequest == nil && editedConfiguration != nil
            && editedConfiguration != currentConfiguration
    }

    public var canRevert: Bool {
        isEditable && isEdited
    }

    /// Whether these settings wait for the password.
    public var isApplying: Bool {
        if case .apply = guardModel.pendingRequest { true } else { false }
    }

    /// Goes back to the settings that apply.
    public func revert() {
        editedTexts = [:]
        editedSignalMode = nil
        editedProtectedApps = nil
        originalConfiguration = nil
    }

    /// Has the extension take over what was entered, which needs the password. What
    /// was entered stays when that comes to nothing.
    ///
    /// - Returns: Whether the settings have changed.
    @discardableResult
    public func apply() async throws(GuardServiceError) -> Bool {
        guard canApply, let editedConfiguration else {
            return false
        }
        guard try await guardModel.perform(.apply(editedConfiguration)) else {
            return false
        }
        revert()
        return true
    }

    /// - Parameter change: Gets the settings that apply.
    private func edit(_ change: (GuardConfiguration) -> Void) {
        // Nobody can enter anything without them.
        guard let currentConfiguration else {
            return
        }
        change(currentConfiguration)
        if editedTexts.isEmpty, editedSignalMode == nil, editedProtectedApps == nil {
            originalConfiguration = nil
        } else if originalConfiguration == nil {
            originalConfiguration = currentConfiguration
        }
    }

    /// The settings with everything that was entered, or `nil` when some of it makes
    /// no sense. What was not edited is not read from its text, so it stays exactly
    /// as it is.
    private var editedConfiguration: GuardConfiguration? {
        guard var configuration = currentConfiguration else {
            return nil
        }
        configuration.signalMode = signalMode
        if let apps = changedProtectedApps(from: configuration) {
            configuration.policy.protectedApps = apps
        }
        do throws(InvalidText) {
            for (field, text) in editedTexts {
                try Self.enter(text, as: field, into: &configuration)
            }
        } catch {
            return nil
        }
        return configuration.problem == nil ? configuration : nil
    }

    // MARK: - Protected apps

    /// The protected apps, as the user has edited them, in the order of their names.
    ///
    /// Of several entries for the same app only the first one is taken. Neither the
    /// order nor the way in which a path is written counts as a change.
    public var protectedApps: [ProtectedApp] {
        get {
            let apps = editedProtectedApps ?? currentConfiguration?.policy.protectedApps ?? []
            return apps.sorted { first, second in
                switch ProtectedAppText.name(of: first).localizedStandardCompare(ProtectedAppText.name(of: second)) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: first.path.string < second.path.string
                }
            }
        }
        set {
            var knownPaths: Set<FilePath> = []
            let apps = newValue.filter { knownPaths.insert($0.canonicalPath).inserted }
            edit { editedProtectedApps = Self.areSame(apps, $0.policy.protectedApps) ? nil : apps }
        }
    }

    /// What the window shows about the protected apps, in the same order. Looks for
    /// each of them on the disk every time.
    public var protectedAppRows: [ProtectedAppRow] {
        let appliedPaths = Set(currentConfiguration?.policy.protectedApps.map(\.canonicalPath) ?? [])
        return protectedApps.map { app in
            ProtectedAppRow(app, isApplied: appliedPaths.contains(app.canonicalPath), place: ProtectedAppPlace(of: app))
        }
    }

    /// Adds the apps that the user has chosen. One that is in the list already keeps
    /// its scope.
    ///
    /// - Returns: The URLs that do not lead to an app.
    public func addProtectedApps(at urls: [URL]) -> [URL] {
        guard isEditable else {
            return []
        }
        var apps = protectedApps
        var otherURLs: [URL] = []
        for url in urls {
            if let app = ProtectedApp(at: url) {
                Self.add(app, to: &apps)
            } else {
                otherURLs.append(url)
            }
        }
        protectedApps = apps
        return otherURLs
    }

    /// Takes apps out of the list.
    public func removeProtectedApps(_ apps: [ProtectedApp]) {
        guard isEditable else {
            return
        }
        let paths = Set(apps.map(\.canonicalPath))
        protectedApps.removeAll { paths.contains($0.canonicalPath) }
    }

    /// Changes which processes of an app in the list are protected.
    public func setScope(_ scope: ProtectedApp.Scope, of app: ProtectedApp) {
        guard isEditable else {
            return
        }
        protectedApps = protectedApps.map { entry in
            entry.canonicalPath == app.canonicalPath ? ProtectedApp(path: entry.path, scope: scope) : entry
        }
    }

    private static func add(_ app: ProtectedApp, to apps: inout [ProtectedApp]) {
        // Somebody may have written the path of a link into the file. Such an entry
        // never matches, so this one takes its place. Nothing is opened to find that
        // out: the others can be where the system would ask the user about it.
        let ineffectiveApps = apps.filter { entry in
            guard case .elsewhere(let path) = ProtectedAppPlace(of: entry, readableFolders: []) else {
                return false
            }
            return ProtectedApp(path: path).canonicalPath == app.canonicalPath
        }
        apps.removeAll { ineffectiveApps.contains($0) }
        if !apps.contains(where: { $0.canonicalPath == app.canonicalPath }) {
            apps.append(ProtectedApp(path: app.path, scope: ineffectiveApps.first?.scope ?? app.scope))
        }
    }

    /// The apps that the user has entered, or `nil` when they are the same as in
    /// the settings.
    private func changedProtectedApps(from configuration: GuardConfiguration) -> [ProtectedApp]? {
        guard let editedProtectedApps, !Self.areSame(editedProtectedApps, configuration.policy.protectedApps) else {
            return nil
        }
        return editedProtectedApps
    }

    /// Whether two lists protect the same, however they are ordered and written.
    private static func areSame(_ first: [ProtectedApp], _ second: [ProtectedApp]) -> Bool {
        func comparable(_ apps: [ProtectedApp]) -> Set<ProtectedApp> {
            Set(apps.map { ProtectedApp(path: $0.canonicalPath, scope: $0.scope) })
        }
        return comparable(first) == comparable(second)
    }

    /// Whether two settings are different in more than how their apps are written.
    private static func areDifferent(_ first: GuardConfiguration, _ second: GuardConfiguration) -> Bool {
        var second = second
        if areSame(first.policy.protectedApps, second.policy.protectedApps) {
            second.policy.protectedApps = first.policy.protectedApps
        }
        return first != second
    }

    // MARK: - Texts

    private static func text(of field: Field, in configuration: GuardConfiguration) -> String {
        let policy = configuration.policy
        return switch field {
        case .programLimit: String(policy.programLimit)
        case .agentSessionLimit: String(policy.agentSessionLimit)
        // Without the ".0" of a whole number.
        case .windowSeconds: Int(exactly: policy.windowSeconds).map { String($0) } ?? String(policy.windowSeconds)
        case .agentProgramNames: CommandText.text(ofNames: policy.agentProgramNames)
        case .protectedCommands: CommandText.text(of: policy.protectedCommands)
        }
    }

    /// Only makes sure that a text can be understood. What the values may be is up to
    /// `GuardConfiguration.problem`.
    private static func enter(
        _ text: String, as field: Field, into configuration: inout GuardConfiguration
    ) throws(InvalidText) {
        let number = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case .programLimit:
            configuration.policy.programLimit = try wholeNumber(number)
        case .agentSessionLimit:
            configuration.policy.agentSessionLimit = try wholeNumber(number)
        case .windowSeconds:
            // A comma could separate thousands or decimals, depending on the reader.
            guard let seconds = Double(number), seconds.isFinite else {
                throw InvalidText(explanation: "This has to be a number like 1 or 0.5.")
            }
            configuration.policy.windowSeconds = seconds
        case .agentProgramNames:
            configuration.policy.agentProgramNames = Set(try readable { () throws(CommandText.MissingQuotationMark) in
                try CommandText.names(in: text)
            })
        case .protectedCommands:
            configuration.policy.protectedCommands = try readable { () throws(CommandText.MissingQuotationMark) in
                try CommandText.commands(in: text)
            }
        }
    }

    private static func wholeNumber(_ text: String) throws(InvalidText) -> Int {
        guard let number = Int(text) else {
            throw InvalidText(explanation: "This has to be a whole number. 0 means no limit.")
        }
        return number
    }

    private static func readable<Names>(
        _ read: () throws(CommandText.MissingQuotationMark) -> Names
    ) throws(InvalidText) -> Names {
        do {
            return try read()
        } catch {
            throw InvalidText(explanation: "A quotation mark is missing.")
        }
    }

    // MARK: - The extension

    /// Whether the user can have the extension removed. Only the copy of the app
    /// that contains one can do that.
    public var canRemoveExtension: Bool {
        let activation = activation()
        return activation.bundledVersion != nil && !activation.isRemoving
            && activation.state != .notInstalled && activation.state != .needsRestart
    }

    public var isRemovingExtension: Bool {
        activation().isRemoving
    }
}
