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
        /// `pkill` and `killall` are stopped, other signals are only recorded unless they
        /// are sent to something that is protected.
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

    /// `nil` until the extension has answered or was found missing.
    public private(set) var state: State?
    /// The last thing the extension has said, or `nil` when it does not run.
    public private(set) var status: GuardStatus?
    /// Until when one mass kill goes ahead, or `nil` when none does. That ends when
    /// the time is over, and as soon as a mass kill has made use of it.
    public private(set) var nextKillAllowedUntil: Date?
    /// The request that waits for the password. There is never more than one.
    public private(set) var pendingRequest: GuardRequest?

    @ObservationIgnored private let connection: GuardConnection
    @ObservationIgnored private let eventStore: EventStore
    @ObservationIgnored private let makeAuthorization: @MainActor () throws(GuardServiceError) -> any RequestAuthorization
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private let timeZone: TimeZone

    /// Runs while the extension is away and the app has not said so yet.
    @ObservationIgnored private var absenceTimer: Task<Void, Never>?
    /// Runs while the app has to go on saying that the extension is away.
    @ObservationIgnored private var shortestAbsenceTimer: Task<Void, Never>?
    /// Runs until the pause or the permission ends, whatever comes first.
    @ObservationIgnored private var periodTimer: Task<Void, Never>?
    /// Requests that were made before the extension has answered or was found
    /// missing.
    @ObservationIgnored private var stateWaiters: [CheckedContinuation<Void, Never>] = []

    /// - Parameters:
    ///   - connection: Nobody else may use its `onChange`.
    ///   - eventStore: Is told when the log has changed.
    ///   - makeAuthorization: Returns a new authorization for each request. Without
    ///     it no request gets as far as the password.
    ///   - clock: Goes on while the Mac sleeps by default, as a pause does.
    ///   - now: Returns the time on the wall, which pauses go by.
    public init(
        connection: GuardConnection, eventStore: EventStore,
        makeAuthorization: @escaping @MainActor () throws(GuardServiceError) -> any RequestAuthorization = { () throws(GuardServiceError) in
            throw GuardServiceError(.notAuthorized, "The password cannot be asked for here.")
        },
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping () -> Date = Date.init,
        locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) {
        self.connection = connection
        self.eventStore = eventStore
        self.makeAuthorization = makeAuthorization
        self.clock = clock
        self.now = now
        self.locale = locale
        self.timeZone = timeZone
    }

    public func start() {
        connection.onChange = { [weak self] change in self?.take(in: change) }
        waitForExtension()
        connection.start()
        eventStore.refresh()
    }

    /// Says goodbye to the extension, which goes on without the app.
    public func stop() {
        connection.stop()
        connection.onChange = nil
        for timer in [absenceTimer, shortestAbsenceTimer, periodTimer] {
            timer?.cancel()
        }
        resumeStateWaiters()
    }

    /// Looks for the extension at once instead of after a while.
    public func lookForExtension() {
        connection.retryNow()
    }

    /// Call this when the extension was removed. Then there is no use in waiting for
    /// it to come back.
    public func extensionWasRemoved() {
        extensionIsAway()
    }

    // MARK: - Requests

    /// Ends a pause. This needs no password.
    public func resumeGuard() async throws(GuardServiceError) {
        try await connection.resumeGuard()
    }

    /// Has the extension ask for the password of an administrator and then do
    /// something. When this returns, the model shows what has come of it.
    ///
    /// Right after `start()` it waits until it is known whether the extension runs.
    ///
    /// - Returns: Whether it was done. When the user closes the password dialog it
    ///   was not, and there is nothing to complain about.
    /// - Throws: What `RequestFailure` turns into something for the user.
    @discardableResult
    public func perform(_ request: GuardRequest) async throws(GuardServiceError) -> Bool {
        guard pendingRequest == nil else {
            throw GuardServiceError(.busy, "Another request waits for the password already.")
        }
        pendingRequest = request
        defer { pendingRequest = nil }
        if state == nil {
            await withCheckedContinuation { stateWaiters.append($0) }
        }
        // Scripts/check-app.zsh reads this and what follows.
        #log(.default, "app: request=\(request.name, privacy: .public) waiting")
        do throws(GuardServiceError) {
            let authorization = try makeAuthorization()
            defer { withExtendedLifetime(authorization) {} }
            try await connection.perform(request, authorization: authorization.externalForm)
        } catch {
            #log(.default, """
            app: request=\(request.name, privacy: .public) outcome=\(error.name, privacy: .public) \
            \(error.explanation, privacy: .public)
            """)
            guard error.code == .cancelled else {
                throw error
            }
            return false
        }
        #log(.default, "app: request=\(request.name, privacy: .public) outcome=done")
        return true
    }

    /// Shows a status without any extension, for pictures of the interface.
    ///
    /// - Parameters:
    ///   - status: `nil` when the extension does not run.
    ///   - pendingRequest: What seems to wait for the password.
    public func show(_ status: GuardStatus?, pendingRequest: GuardRequest? = nil) {
        self.status = status
        self.pendingRequest = pendingRequest
        let date = now()
        state = status.map { Self.state(of: $0, at: date) } ?? .notRunning
        nextKillAllowedUntil = status.flatMap { Self.permissionEnd(of: $0, at: date) }
    }

    /// As many of the latest events as the menu has room for, the newest first.
    public var recentEvents: [LoggedEvent] {
        eventStore.entries.prefix(EventStore.shortestCount).map(\.event)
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
        if let nextKillAllowedUntil {
            // It is so short that the seconds matter.
            let style = Date.FormatStyle(date: .omitted, time: .standard, locale: locale, timeZone: timeZone)
            remarks.append("Next mass kill: allowed until \(nextKillAllowedUntil.formatted(style))")
        }
        if isWaitingForPassword {
            remarks.append("Waiting for the password…")
        }
        if status?.configurationProblem != nil {
            // Why is a long story, which would make the menu very wide. The settings
            // window has room for it.
            remarks.append("The settings file is damaged, so the standard ones apply")
        }
        return remarks
    }

    /// Whether a password dialog for this app can be open. Right after the start a
    /// request waits until it is known whether the extension runs.
    public var isWaitingForPassword: Bool {
        pendingRequest != nil && state != nil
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

    /// When an event was, without the day if that was today, and without the year if
    /// that is the same. There is not much room in the list.
    public func time(of event: LoggedEvent) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if calendar.isDate(event.date, inSameDayAs: now()) {
            return event.date.formatted(timeStyle)
        }
        let isThisYear = calendar.isDate(event.date, equalTo: now(), toGranularity: .year)
        return event.date.formatted(isThisYear ? timeStyle.day().month(.abbreviated) : dateStyle)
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
            eventStore.refresh()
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
        let currentStatus = shortestAbsenceTimer == nil ? status : nil
        let newState = currentStatus.map { Self.state(of: $0, at: date) } ?? .notRunning
        let newPermissionEnd = currentStatus.flatMap { Self.permissionEnd(of: $0, at: date) }
        // The extension tells when a pause or a permission ends, but the app must not
        // depend on it.
        periodTimer?.cancel()
        periodTimer = nil
        let pauseEnd: Date? = if case .paused(let end) = newState { end } else { nil }
        if let end = [pauseEnd, newPermissionEnd].compactMap(\.self).min() {
            // A little later, so that it is over by then.
            periodTimer = after(.seconds(end.timeIntervalSince(date) + 0.05)) { [weak self] in self?.updateState() }
        }
        // Scripts/check-app.zsh reads both lines.
        if newState != state {
            state = newState
            #log(.default, """
            app: state=\(newState.name, privacy: .public) build=\(self.status?.build ?? "-", privacy: .public)
            """)
        }
        resumeStateWaiters()
        if newPermissionEnd != nextKillAllowedUntil {
            nextKillAllowedUntil = newPermissionEnd
            #log(.default, "app: next-kill=\(newPermissionEnd == nil ? "stopped" : "allowed", privacy: .public)")
        }
    }

    private func resumeStateWaiters() {
        let waiters = stateWaiters
        stateWaiters = []
        waiters.forEach { $0.resume() }
    }

    private static func permissionEnd(of status: GuardStatus, at date: Date) -> Date? {
        status.nextKillAllowedUntil.flatMap { $0 > date ? $0 : nil }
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
