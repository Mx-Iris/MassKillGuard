public import Foundation
import FoundationToolbox
public import MassKillGuardInterface
public import Observation
import os

/// What the app shows about the guard.
@MainActor
@Observable
@Loggable(subsystem: "local.mass-kill-guard")
public final class GuardModel {
    public enum State: Equatable, Sendable {
        /// Everything that is too much is stopped.
        case protecting
        /// `pkill` and `killall` are stopped, other signals are only recorded.
        case observing
        /// Nothing is stopped until then.
        case paused(until: Date)
        /// Nothing guards this Mac.
        case notRunning
    }

    /// How long the extension can be away before the app says so.
    ///
    /// After a crash the system starts the extension again, which takes about five
    /// seconds. The app has to say within five seconds that nothing guards this Mac,
    /// so it cannot wait for that. It waits long enough for an update, though, where
    /// one extension takes over from the other.
    static let absenceTolerance = Duration.seconds(4)
    /// How long the app says that at least, so that it does not only flash up when
    /// the extension comes back right after.
    static let shortestAbsence = Duration.seconds(3)
    /// How many events the menu has room for.
    public nonisolated static let recentEventCount = 5

    /// `nil` until the extension has answered or was found missing.
    public private(set) var state: State?
    /// The last thing the extension has said, or `nil` when it does not run.
    public private(set) var status: GuardStatus?
    /// The latest events, the newest first.
    public private(set) var recentEvents: [LoggedEvent] = []

    @ObservationIgnored private let connection: GuardConnection
    @ObservationIgnored private let reader: EventLogReader
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private let timeZone: TimeZone

    /// Runs while the extension is away and the app has not said so yet.
    @ObservationIgnored private var absenceTimer: Task<Void, Never>?
    /// Runs while the app has to go on saying that the extension is away.
    @ObservationIgnored private var shortestAbsenceTimer: Task<Void, Never>?
    @ObservationIgnored private var pauseTimer: Task<Void, Never>?
    @ObservationIgnored private var isReadingLog = false
    @ObservationIgnored private var hasLogChanged = false

    /// - Parameters:
    ///   - connection: Nobody else may use its `onChange`.
    ///   - clock: Goes on while the Mac sleeps by default, as a pause does.
    ///   - now: Returns the time on the wall, which pauses go by.
    public init(
        connection: GuardConnection, reader: EventLogReader = EventLogReader(url: GuardPaths().log),
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping () -> Date = Date.init,
        locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) {
        self.connection = connection
        self.reader = reader
        self.clock = clock
        self.now = now
        self.locale = locale
        self.timeZone = timeZone
    }

    public func start() {
        connection.onChange = { [weak self] change in self?.take(in: change) }
        waitForExtension()
        connection.start()
        readLog()
    }

    /// Says goodbye to the extension, which goes on without the app.
    public func stop() {
        connection.stop()
        connection.onChange = nil
        for timer in [absenceTimer, shortestAbsenceTimer, pauseTimer] {
            timer?.cancel()
        }
    }

    /// Looks for the extension at once instead of after a while.
    public func lookForExtension() {
        connection.retryNow()
    }

    /// Ends a pause.
    public func resumeGuard() async throws(GuardServiceError) {
        try await connection.resumeGuard()
    }

    /// Shows a status without any extension, for pictures of the interface.
    ///
    /// - Parameter status: `nil` when the extension does not run.
    public func show(_ status: GuardStatus?, recentEvents: [LoggedEvent]) {
        self.status = status
        self.recentEvents = recentEvents
        state = status.map { Self.state(of: $0, at: now()) } ?? .notRunning
    }

    // MARK: - Texts

    /// What the guard does, in a few words.
    public var summary: String {
        switch state {
        case .protecting, .observing: "Protecting this Mac"
        case .paused(let end): "Paused until \(end.formatted(timeStyle))"
        case .notRunning: "Not running"
        case nil: "Connecting…"
        }
    }

    /// What else there is to know, each in a line.
    public var remarks: [String] {
        var remarks: [String] = []
        if state == .observing {
            remarks.append("Signals: only recorded")
        }
        if let settingsProblem {
            remarks.append(settingsProblem)
        }
        return remarks
    }

    /// Why the settings of the user do not apply, if they do not.
    public var settingsProblem: String? {
        status?.configurationProblem.map { "The standard settings apply: \($0)" }
    }

    /// How long ago an event was.
    public func age(of event: LoggedEvent) -> String {
        let date = now()
        // The clock can have been set back.
        guard date.timeIntervalSince(event.date) >= 60 else {
            return "Just now"
        }
        let style = Date.RelativeFormatStyle(presentation: .numeric, unitsStyle: .abbreviated, locale: locale)
        return style.format(event.date.addingTimeInterval(Date.now.timeIntervalSince(date)))
    }

    /// When an event was, without the day if that was today.
    public func time(of event: LoggedEvent) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return event.date.formatted(calendar.isDate(event.date, inSameDayAs: now()) ? timeStyle : dateStyle)
    }

    /// Which extension runs, and since when.
    public var origin: String? {
        status.map { "Extension \($0.build), running since \($0.startDate.formatted(dateStyle))" }
    }

    private var timeStyle: Date.FormatStyle {
        Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone)
    }

    private var dateStyle: Date.FormatStyle {
        Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone)
    }

    // MARK: - The state

    private func take(in change: GuardConnection.Change) {
        switch change {
        case .status(let status):
            absenceTimer?.cancel()
            absenceTimer = nil
            self.status = status
            updateState()
        case .logHasChanged:
            readLog()
        case .missing where state == nil:
            // There is nothing yet that could flicker.
            extensionIsAway()
        case .lost, .missing:
            waitForExtension()
        }
    }

    /// Gives the extension some time to answer.
    private func waitForExtension() {
        guard absenceTimer == nil, status != nil || state == nil else {
            return
        }
        absenceTimer = after(Self.absenceTolerance) { [weak self] in self?.extensionIsAway() }
    }

    private func extensionIsAway() {
        absenceTimer?.cancel()
        absenceTimer = nil
        status = nil
        shortestAbsenceTimer?.cancel()
        shortestAbsenceTimer = after(Self.shortestAbsence) { [weak self] in
            self?.shortestAbsenceTimer = nil
            self?.updateState()
        }
        updateState()
    }

    private func updateState() {
        let date = now()
        let isAway = status == nil || shortestAbsenceTimer != nil
        let newState = isAway ? .notRunning : status.map { Self.state(of: $0, at: date) } ?? .notRunning
        // The extension tells when a pause ends, but the app must not depend on it.
        pauseTimer?.cancel()
        pauseTimer = nil
        if case .paused(let end) = newState {
            // A little later, so that it is over by then.
            pauseTimer = after(.seconds(end.timeIntervalSince(date) + 0.05)) { [weak self] in self?.updateState() }
        }
        guard newState != state else {
            return
        }
        state = newState
        // Scripts/check-app.zsh reads this.
        #log(.default, """
        app: state=\(newState.name, privacy: .public) build=\(self.status?.build ?? "-", privacy: .public)
        """)
    }

    private static func state(of status: GuardStatus, at date: Date) -> State {
        if let end = status.pausedUntil, end > date {
            return .paused(until: end)
        }
        return status.configuration.signalMode == .enforce ? .protecting : .observing
    }

    private func after(_ duration: Duration, _ action: @escaping () -> Void) -> Task<Void, Never> {
        Task { [clock] in
            try? await clock.sleep(for: duration)
            if !Task.isCancelled {
                action()
            }
        }
    }

    // MARK: - The log

    /// Reads the log again. When it changes meanwhile, it is read once more.
    private func readLog() {
        hasLogChanged = true
        guard !isReadingLog else {
            return
        }
        isReadingLog = true
        Task {
            while hasLogChanged {
                hasLogChanged = false
                let events = await Self.latestEvents(in: reader)
                if events != recentEvents {
                    recentEvents = events
                }
            }
            isReadingLog = false
        }
    }

    /// The log can have many megabytes, so this is not done on the main thread.
    @concurrent
    private nonisolated static func latestEvents(in reader: EventLogReader) async -> [LoggedEvent] {
        reader.latestEvents(recentEventCount)
    }
}

extension GuardModel.State {
    /// A name that stays the same, for the system log and for file names.
    public var name: String {
        switch self {
        case .protecting: "protecting"
        case .observing: "observing"
        case .paused: "paused"
        case .notRunning: "not-running"
        }
    }
}
