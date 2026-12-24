public import Foundation
public import MassKillGuardInterface
public import Observation

/// The events that the guard has written down, for everything in the app that
/// shows them.
///
/// Until somebody wants to see all of them it only reads the end of the log,
/// which can have many megabytes.
@MainActor
@Observable
public final class EventStore {
    /// An event with a number of its own, because two of them can be the same.
    public struct Entry: Equatable, Sendable {
        /// Higher than that of every event before.
        public let identifier: Int
        public let event: LoggedEvent
    }

    /// What has changed about the entries.
    enum Change {
        /// All of them are gone, and other ones follow.
        case startedOver
        /// The oldest ones are gone, up to but not including this one.
        case dropped(before: Int)
        /// These came on top.
        case newer(ArraySlice<Entry>)
        /// These came at the end.
        case earlier(ArraySlice<Entry>)
        /// Nothing else follows until the log changes or somebody asks for more.
        case finished
    }

    /// How many events there should be at least, without anybody asking for more.
    nonisolated static let shortestCount = 5
    /// How much of the log to read before the end of it can be shown.
    private nonisolated static let firstByteCount = 65536
    /// How much of the log to read at a time after that.
    private nonisolated static let laterByteCount = 1_000_000

    /// The events that were read so far, the newest first.
    public private(set) var entries: [Entry] = []
    /// Whether these are all that the log has.
    public private(set) var isComplete = false

    /// Called after each change.
    @ObservationIgnored var onChange: ((Change) -> Void)?

    @ObservationIgnored private var follower: EventLogFollower
    @ObservationIgnored private var wantsEverything = false
    @ObservationIgnored private var hasLogChanged = false
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var nextNewerIdentifier = 0
    @ObservationIgnored private var nextEarlierIdentifier = -1

    /// - Parameter url: The file with the latest events.
    public init(url: URL) {
        follower = EventLogFollower(url: url)
    }

    /// Reads what the guard has added.
    public func refresh() {
        hasLogChanged = true
        read()
    }

    /// Reads the whole log, the latest events first.
    public func readEverything() {
        wantsEverything = true
        refresh()
    }

    /// Shows events without any log, for pictures of the interface.
    ///
    /// - Parameter events: The newest first.
    public func show(_ events: [LoggedEvent]) {
        startOver()
        addEarlier(events)
        isComplete = true
    }

    // MARK: - Reading

    private func read() {
        guard !isReading else {
            return
        }
        isReading = true
        Task {
            while hasLogChanged || needsMore {
                hasLogChanged = false
                let byteCount = !needsMore ? 0 : entries.isEmpty ? Self.firstByteCount : Self.laterByteCount
                let step: EventLogFollower.Step
                (follower, step) = await Self.advance(follower, readingBack: byteCount)
                take(in: step)
            }
            isReading = false
            onChange?(.finished)
        }
    }

    private var needsMore: Bool {
        !isComplete && (wantsEverything || entries.count < Self.shortestCount)
    }

    /// There can be much to decode, so this is not done on the main thread.
    @concurrent
    private nonisolated static func advance(
        _ follower: EventLogFollower, readingBack byteCount: Int
    ) async -> (EventLogFollower, EventLogFollower.Step) {
        var follower = follower
        let step = follower.advance(readingBack: byteCount)
        return (follower, step)
    }

    private func take(in step: EventLogFollower.Step) {
        if step.isStartingOver {
            startOver()
        }
        if step.droppedCount > 0 {
            entries.removeLast(step.droppedCount)
            onChange?(.dropped(before: entries.last?.identifier ?? nextNewerIdentifier))
        }
        if !step.newerEvents.isEmpty {
            let count = step.newerEvents.count
            nextNewerIdentifier += count
            entries.insert(contentsOf: step.newerEvents.enumerated().map { index, event in
                Entry(identifier: nextNewerIdentifier - 1 - index, event: event)
            }, at: 0)
            onChange?(.newer(entries.prefix(count)))
        }
        addEarlier(step.earlierEvents)
        if follower.isComplete != isComplete {
            isComplete = follower.isComplete
        }
    }

    private func startOver() {
        entries = []
        onChange?(.startedOver)
    }

    private func addEarlier(_ events: [LoggedEvent]) {
        guard !events.isEmpty else {
            return
        }
        entries.append(contentsOf: events.enumerated().map { index, event in
            Entry(identifier: nextEarlierIdentifier - index, event: event)
        })
        nextEarlierIdentifier -= events.count
        onChange?(.earlier(entries.suffix(events.count)))
    }
}
