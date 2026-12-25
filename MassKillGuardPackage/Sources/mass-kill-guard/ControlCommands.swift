import ArgumentParser
import Foundation
import MassKillGuardCore
import MassKillGuardEngine
import MassKillGuardInterface

/// Lets the next mass kill happen.
struct Allow: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Lets the next kill that would be stopped go ahead, even of something protected. Needs root."
    )

    @OptionGroup var common: CommonOptions

    @Option(name: .customLong("for"), help: "How many seconds the permission lasts.")
    var seconds = 60

    func validate() throws {
        guard 1 ... Int(Pass.longest) ~= seconds else {
            throw ValidationError("The permission can last from 1 to \(Int(Pass.longest)) seconds.")
        }
    }

    func run() throws {
        try NeedsRoot.check()
        try Pass(url: common.paths.pass).grant(until: Date(timeIntervalSinceNow: Double(seconds)))
        print("the next kill within \(seconds) seconds that would be stopped goes ahead, even of something protected")
    }
}

/// Stops nothing for a while.
struct PauseCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pause", abstract: "Stops nothing for a while, not even kills of what is protected. Needs root."
    )

    @OptionGroup var common: CommonOptions

    @Option(name: .customLong("for"), help: "How many seconds the pause lasts.")
    var seconds = 900

    func validate() throws {
        guard 1 ... Int(Pause.longest) ~= seconds else {
            throw ValidationError("A pause can last from 1 to \(Int(Pause.longest)) seconds.")
        }
    }

    func run() throws {
        try NeedsRoot.check()
        let end = Date(timeIntervalSinceNow: Double(seconds))
        try Pause(url: common.paths.pause).begin(until: end)
        print("nothing is stopped until \(end.formatted(date: .omitted, time: .standard)), not even kills of what is protected")
    }
}

/// Ends a pause early.
struct ResumeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "resume", abstract: "Ends a pause early. Needs root.")

    @OptionGroup var common: CommonOptions

    func run() throws {
        try NeedsRoot.check()
        try Pause(url: common.paths.pause).end()
        print("not paused")
    }
}

extension GuardConfiguration.SignalMode {
    /// What becomes of signals, in a few words. The scripts and checks look for the
    /// first one.
    fileprivate var statusText: String {
        switch self {
        case .enforce: "enforcing"
        case .observe: "observing, except to what is protected"
        }
    }
}

/// Starts to stop signals.
struct Enforce: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Stops signals too, not only pkill and killall. Needs root."
    )

    @OptionGroup var common: CommonOptions

    func run() throws {
        try NeedsRoot.check()
        try ConfigurationStore(url: common.paths.configuration).update { $0.signalMode = .enforce }
        print("signals: \(GuardConfiguration.SignalMode.enforce.statusText)")
    }
}

/// Goes back to only writing signals down.
struct Observe: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Only writes signals down, except to what is protected. Needs root."
    )

    @OptionGroup var common: CommonOptions

    func run() throws {
        try NeedsRoot.check()
        try ConfigurationStore(url: common.paths.configuration).update { $0.signalMode = .observe }
        print("signals: \(GuardConfiguration.SignalMode.observe.statusText)")
    }
}

/// Tells whether the guard works and what it has done.
struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Shows whether the guard runs and what it did.")

    @OptionGroup var common: CommonOptions

    func run() throws {
        guard let state = GuardState.read(common.paths.state) else {
            print("not running")
            throw ExitCode(1)
        }
        let store = ConfigurationStore(url: common.paths.configuration)
        let configuration = store.current
        print("running since \(state.startDate.formatted(date: .abbreviated, time: .standard))")
        print("pkill and killall: enforcing, signals: \(configuration.signalMode.statusText)")
        if !configuration.policy.protectedApps.isEmpty {
            print("protected apps: \(ProtectedAppText.text(of: configuration.policy.protectedApps))")
        }
        if let end = Pause(url: common.paths.pause).endDate() {
            print("paused until \(end.formatted(date: .omitted, time: .standard)): nothing is stopped")
        }
        if let problem = store.problem {
            print("the standard settings apply: \(problem)")
        }
        let events = EventLogReader(url: common.paths.log).events().filter { $0.date > Date(timeIntervalSinceNow: -7 * 86400) }
        func count(_ outcome: LoggedEvent.Outcome) -> Int {
            events.count { $0.outcome == outcome }
        }
        print("last 7 days: \(count(.stopped)) stopped, \(count(.observed)) would have been stopped, \(count(.allowed)) allowed, \(count(.paused)) during a pause")
    }
}

/// Shows what was stopped.
struct Log: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Shows the latest mass kills.")

    @OptionGroup var common: CommonOptions

    @Option(name: .shortAndLong, help: "How many to show.")
    var number = 20

    @Flag(help: "Print every detail as JSON, one event per line.")
    var json = false

    func run() throws {
        for event in EventLogReader(url: common.paths.log).events().suffix(max(number, 0)) {
            if json {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                try print(String(decoding: encoder.encode(event), as: UTF8.self))
                continue
            }
            let place = event.herdrPane.map { "herdr pane \($0)" } ?? event.workingDirectory ?? event.ancestors.first ?? "?"
            print("\(event.date.formatted(date: .abbreviated, time: .standard))  \(event.outcome.rawValue)  \(event.shortCommand)")
            print("    \(event.summary), \(place)")
        }
    }
}
