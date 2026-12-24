import AppKit
import MassKillGuardApp

/// How a state looks, in the menu bar and in the window.
extension GuardModel.State? {
    /// Shapes that can be told apart without any colour. A full shield protects,
    /// half a shield only in part, a crossed out one not at all. One with an
    /// exclamation mark lets the next mass kill through.
    private func symbolName(isNextKillAllowed: Bool) -> String {
        switch self {
        case .protecting where isNextKillAllowed, .observing where isNextKillAllowed: "exclamationmark.shield.fill"
        case .protecting: "checkmark.shield.fill"
        case .observing: "shield.lefthalf.filled"
        case .paused: "pause.circle"
        case .notRunning: "shield.slash"
        case nil: "shield"
        }
    }

    func color(isNextKillAllowed: Bool) -> NSColor {
        switch self {
        case .protecting where isNextKillAllowed, .observing where isNextKillAllowed: .systemOrange
        case .protecting: .systemGreen
        case .observing: .systemBlue
        case .paused: .systemOrange
        case .notRunning: .systemRed
        case nil: .secondaryLabelColor
        }
    }

    /// - Parameters:
    ///   - isNextKillAllowed: Whether one mass kill goes ahead now.
    ///   - description: What VoiceOver says.
    func image(isNextKillAllowed: Bool, description: String) -> NSImage? {
        // An image of a symbol is a template, so the menu bar gives it its colour.
        NSImage(systemSymbolName: symbolName(isNextKillAllowed: isNextKillAllowed), accessibilityDescription: description)
    }
}

/// How the end of a kill looks in a list.
extension LoggedEvent.Outcome {
    var image: NSImage? {
        let (symbolName, description) = switch self {
        case .stopped: ("hand.raised.fill", "Stopped")
        case .observed: ("eye", "Recorded")
        case .allowed: ("checkmark.circle", "Allowed")
        case .paused: ("pause.circle", "During a pause")
        }
        return NSImage(systemSymbolName: symbolName, accessibilityDescription: description)
    }

    var color: NSColor {
        self == .stopped ? .systemRed : .secondaryLabelColor
    }
}
