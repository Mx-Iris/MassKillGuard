import MassKillGuardCore
import MassKillGuardInterface

/// What new settings turn into, for whoever enters the password.
///
/// The app that asks could show anything, so this has to tell everything that
/// matters. The names in the settings are not to be trusted either: they could
/// be endless, or change how the rest of the text looks.
struct SettingsChange: CustomStringConvertible {
    /// How many names of a kind are shown.
    private static let nameLimit = 3
    /// How many characters of a name are shown.
    private static let lengthLimit = 40

    var old: GuardConfiguration
    var new: GuardConfiguration

    var description: String {
        let commands = Self.difference(from: Self.commands(of: old), to: Self.commands(of: new)) { command in
            command.map { $0.isEmpty || $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
        }
        let agents = Self.difference(from: Self.agents(of: old), to: Self.agents(of: new)) { $0 }
        let changes: [String?] = [
            // What is not protected any more comes first: nothing can push it
            // out of sight.
            Self.describeLoss(of: commands.removed, isEverything: Self.commands(of: new).isEmpty, verb: "protect", noun: "command"),
            Self.describeLoss(of: agents.removed, isEverything: Self.agents(of: new).isEmpty, verb: "recognize", noun: "agent"),
            old.signalMode == new.signalMode ? nil : new.signalMode == .enforce ? "stop other signals too" : "only record other signals",
            old.policy.programLimit == new.policy.programLimit ? nil : Self.describeLimit(new.policy.programLimit, "programs"),
            old.policy.agentSessionLimit == new.policy.agentSessionLimit
                ? nil : Self.describeLimit(new.policy.agentSessionLimit, "agent sessions"),
            old.policy.windowSeconds == new.policy.windowSeconds ? nil : Self.describeWindow(new.policy.windowSeconds),
            Self.describeGain(of: commands.added, verb: "protect", noun: "command"),
            Self.describeGain(of: agents.added, verb: "recognize", noun: "agent"),
        ]
        let text = changes.compactMap(\.self).joined(separator: "; ")
        return "This changes the settings: \(text.isEmpty ? "nothing is different" : text)."
    }

    // MARK: - Numbers

    private static func describeLimit(_ number: Int, _ unit: String) -> String {
        number == 0 ? "no limit for \(unit)" : "stop at \(number) \(unit)"
    }

    private static func describeWindow(_ seconds: Double) -> String {
        if seconds == 0 {
            return "look at each signal alone, so that a series of kills is not stopped"
        }
        // Even a loop that does nothing else takes longer from one to the next.
        if seconds < 0.01 {
            return "count signals within less than 0.01 seconds, so that a series of kills is hardly ever stopped"
        }
        return "count signals within \(seconds) seconds"
    }

    // MARK: - Names

    /// Without those that never match anything.
    private static func commands(of configuration: GuardConfiguration) -> Set<[String]> {
        Set(configuration.policy.protectedCommands.filter { !$0.isEmpty })
    }

    /// Without those that never match anything.
    private static func agents(of configuration: GuardConfiguration) -> Set<String> {
        configuration.policy.agentProgramNames.filter { !$0.isEmpty }
    }

    /// Compares the names themselves, because two of them can look the same.
    private static func difference<Name: Hashable>(
        from old: Set<Name>, to new: Set<Name>, text: (Name) -> String
    ) -> (removed: [String], added: [String]) {
        (old.subtracting(new).map(text).sorted(), new.subtracting(old).map(text).sorted())
    }

    private static func describeLoss(of names: [String], isEverything: Bool, verb: String, noun: String) -> String? {
        guard !names.isEmpty else {
            return nil
        }
        return isEverything
            ? "no longer \(verb) any \(noun) (so far \(list(names)))"
            : "no longer \(verb) \(names.count) \(noun)\(names.count == 1 ? "" : "s"): \(list(names))"
    }

    private static func describeGain(of names: [String], verb: String, noun: String) -> String? {
        names.isEmpty ? nil : "\(verb) \(names.count) more \(noun)\(names.count == 1 ? "" : "s"): \(list(names))"
    }

    private static func list(_ names: [String]) -> String {
        let shown = names.prefix(nameLimit).map(quote).joined(separator: ", ")
        return names.count > nameLimit ? "\(shown) and \(names.count - nameLimit) more" : shown
    }

    /// Makes a name safe to show, whatever is in it.
    private static func quote(_ name: String) -> String {
        // Counted in scalars: a single character can have thousands of them.
        let scalars = name.unicodeScalars.prefix(lengthLimit).map { (scalar: Unicode.Scalar) -> Unicode.Scalar in
            switch scalar.properties.generalCategory {
            // A mark instead of nothing, so that a name with something hidden in
            // it does not look like the one without.
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: "\u{FFFD}"
            // It would look like the end of the name.
            default: scalar == "\"" ? "'" : scalar
            }
        }
        let isShortened = name.unicodeScalars.count > lengthLimit
        return "\"\(String(String.UnicodeScalarView(scalars)))\(isShortened ? "…" : "")\""
    }
}
