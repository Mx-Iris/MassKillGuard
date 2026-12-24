import Foundation
public import MassKillGuardInterface
public import Observation

/// The list of events in the window: which of them it shows, and which one is
/// selected.
@MainActor
@Observable
public final class EventListModel {
    /// Which events the list shows.
    public enum Filter: CaseIterable, Sendable {
        case all
        case stopped
        case recorded
        /// What went ahead because it was allowed or during a pause.
        case letGo

        public var title: String {
            switch self {
            case .all: "All"
            case .stopped: "Stopped"
            case .recorded: "Recorded"
            case .letGo: "Let go"
            }
        }

        func includes(_ event: LoggedEvent) -> Bool {
            switch event.outcome {
            case .stopped: self == .all || self == .stopped
            case .observed: self == .all || self == .recorded
            case .allowed, .paused: self == .all || self == .letGo
            }
        }
    }

    /// Why the list is empty.
    public enum Emptiness: Equatable, Sendable {
        /// The log was not read to its beginning yet.
        case reading
        /// The guard has not written anything down.
        case noEvents
        /// There are only events that the filter leaves out.
        case noMatches
    }

    /// An event that somebody wants to see, but that was not read yet.
    private struct WantedEvent {
        var event: EventReference
        /// Whether to bring it into view.
        var isRevealed: Bool
    }

    public var filter = Filter.all {
        didSet {
            if filter != oldValue {
                entries = store.entries.filter { filter.includes($0.event) }
            }
        }
    }

    /// The events to show, the newest first.
    public private(set) var entries: [EventStore.Entry]
    /// Grows whenever the selected event should come into view.
    public private(set) var revealCount = 0
    /// Whether somebody wants to see an event that the log does not have. The guard
    /// drops the oldest ones, but a notification about one can still be there.
    public private(set) var isWantedEventMissing = false

    /// Stays the same while the filter leaves it out, and is there again after that.
    private var selection: EventStore.Entry?
    @ObservationIgnored private var wantedEvent: WantedEvent?
    @ObservationIgnored private let store: EventStore

    /// - Parameter store: Nobody else may use its `onChange`.
    public init(store: EventStore) {
        self.store = store
        entries = store.entries
        store.onChange = { [weak self] change in self?.take(in: change) }
    }

    /// Reads the whole log. Until then the list only has the latest events.
    public func load() {
        store.readEverything()
    }

    /// Whether the list has everything that the log has.
    public var isComplete: Bool {
        store.isComplete
    }

    /// Whether there is any event at all, whatever the filter is.
    public var hasEvents: Bool {
        !store.entries.isEmpty
    }

    /// Why there is nothing to show, or `nil` when there is something.
    public var emptiness: Emptiness? {
        guard entries.isEmpty else {
            return nil
        }
        return !store.isComplete ? .reading : hasEvents ? .noMatches : .noEvents
    }

    // MARK: - The selection

    /// The event whose details are shown.
    public var selectedEntry: EventStore.Entry? {
        selection.flatMap { row(of: $0.identifier) == nil ? nil : $0 }
    }

    /// The place of an event in the list, or `nil` when it is not in there.
    public func row(of identifier: Int) -> Int? {
        // The numbers get lower from each event to the next.
        var (lower, upper) = (0, entries.count)
        while lower < upper {
            let middle = (lower + upper) / 2
            if entries[middle].identifier > identifier {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower < entries.count && entries[lower].identifier == identifier ? lower : nil
    }

    /// Selects an event, as the user does in the list.
    ///
    /// - Parameter entry: `nil` to select nothing.
    public func select(_ entry: EventStore.Entry?) {
        wantedEvent = nil
        forgetMissingEvent()
        if entry != selection {
            selection = entry
        }
    }

    /// Selects an event and brings it into view, even if the filter leaves it out
    /// or if it was not read yet.
    ///
    /// - Parameter event: As the log has it, or as the extension has sent it.
    public func show(_ event: LoggedEvent) {
        show(EventReference(to: event))
    }

    public func show(_ event: EventReference) {
        selection = nil
        forgetMissingEvent()
        wantedEvent = WantedEvent(event: event, isRevealed: true)
        findWantedEvent(in: store.entries[...])
        if wantedEvent != nil {
            load()
        }
    }

    private func findWantedEvent(in entries: ArraySlice<EventStore.Entry>) {
        guard let wantedEvent, let entry = entries.first(where: { wantedEvent.event.matches($0.event) }) else {
            return
        }
        self.wantedEvent = nil
        forgetMissingEvent()
        selection = entry
        if wantedEvent.isRevealed {
            if !filter.includes(entry.event) {
                filter = .all
            }
            revealCount += 1
        }
    }

    private func forgetMissingEvent() {
        if isWantedEventMissing {
            isWantedEventMissing = false
        }
    }

    // MARK: - Changes of the log

    private func take(in change: EventStore.Change) {
        switch change {
        case .startedOver:
            entries = []
            // It gets another number, if it is still there.
            if let selection, wantedEvent == nil {
                wantedEvent = WantedEvent(event: EventReference(to: selection.event), isRevealed: false)
            }
            selection = nil
        case .dropped(let identifier):
            entries.removeLast(entries.reversed().prefix { $0.identifier < identifier }.count)
        case .newer(let newerEntries):
            add(newerEntries, at: 0)
        case .earlier(let earlierEntries):
            add(earlierEntries, at: entries.count)
        case .finished:
            // It still counts if it comes later on.
            if store.isComplete, wantedEvent?.isRevealed == true, !isWantedEventMissing {
                isWantedEventMissing = true
            }
        }
    }

    private func add(_ newEntries: ArraySlice<EventStore.Entry>, at position: Int) {
        let shownEntries = newEntries.filter { filter.includes($0.event) }
        if !shownEntries.isEmpty {
            entries.insert(contentsOf: shownEntries, at: position)
        }
        findWantedEvent(in: newEntries)
    }
}
