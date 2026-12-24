import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardInterface
import Testing
import TestingSupport

@Suite("The list of events")
@MainActor
struct EventListModelTests {
    /// The list with a log of its own.
    @MainActor
    private struct Fixture {
        let log: LogFixture
        let store: EventStore
        let model: EventListModel

        init() throws {
            log = try LogFixture()
            store = EventStore(url: log.url)
            model = EventListModel(store: store)
        }

        /// The numbers of the events that the list shows.
        var numbers: [Int] {
            model.entries.map(\.event.number)
        }

        /// Reads everything, and waits until that is done.
        func load() async -> Bool {
            model.load()
            return await eventually { model.isComplete }
        }
    }

    // MARK: - Reading

    @Test("at first only the end of a long log is read, and all of it when somebody wants to see it")
    func beginning() async throws {
        let fixture = try Fixture()
        try fixture.log.append((1 ... 2000).map { .fixture($0) })
        #expect(fixture.model.emptiness == .reading)
        fixture.store.refresh()
        #expect(await eventually { !fixture.model.entries.isEmpty })
        #expect(fixture.numbers.first == 2000)
        #expect(5 ..< 2000 ~= fixture.numbers.count)
        #expect(!fixture.model.isComplete)

        #expect(await fixture.load())
        #expect(fixture.numbers == Array((1 ... 2000).reversed()))
    }

    @Test("the events of the earlier file come after those of the latest one")
    func bothFiles() async throws {
        let fixture = try Fixture()
        try fixture.log.append([1, 2, 3].map { .fixture($0) })
        try fixture.log.rotate()
        try fixture.log.append([4, 5].map { .fixture($0) })
        #expect(await fixture.load())
        #expect(fixture.numbers == [5, 4, 3, 2, 1])
    }

    @Test("a log with twenty megabytes is read completely")
    func largeLog() async throws {
        let fixture = try Fixture()
        let programs = Dictionary(uniqueKeysWithValues: (1 ... 200).map { ("/Applications/Application Number \($0).app", 1) })
        let events = (1 ... 2000).map { number in
            var event = LoggedEvent.fixture(number)
            event.programs = programs
            return event
        }
        try fixture.log.append(Array(events[..<1000]))
        try fixture.log.rotate()
        try fixture.log.append(Array(events[1000...]))
        #expect(try #require(FileManager.default.attributesOfItem(atPath: fixture.log.url.path)[.size] as? Int) > 9_000_000)
        #expect(await fixture.load())
        #expect(fixture.numbers == Array((1 ... 2000).reversed()))
    }

    @Test("a line that is longer than what is read at a time does not get in the way")
    func longLine() async throws {
        let fixture = try Fixture()
        var event = LoggedEvent.fixture(2)
        event.commandLine.append(String(repeating: "a", count: 3_000_000))
        try fixture.log.append([.fixture(1), event, .fixture(3)])
        #expect(await fixture.load())
        #expect(fixture.numbers == [3, 2, 1])
    }

    @Test("lines that cannot be understood are left out")
    func brokenLines() async throws {
        let fixture = try Fixture()
        try fixture.log.append([.fixture(1)])
        try fixture.log.append(Data("\n\n{\"date\":\nnonsense\n".utf8))
        try fixture.log.append([.fixture(2)])
        #expect(await fixture.load())
        #expect(fixture.numbers == [2, 1])
    }

    @Test("a line only counts once it is complete, whether the list is there already or not", arguments: [true, false])
    func unfinishedLine(isLoadedBefore: Bool) async throws {
        let fixture = try Fixture()
        try fixture.log.append([.fixture(1)])
        if isLoadedBefore {
            #expect(await fixture.load())
        }
        let line = try LogFixture.lines([.fixture(2)])
        try fixture.log.append(line.prefix(20))
        #expect(await fixture.load())
        #expect(fixture.numbers == [1])
        try fixture.log.append(line.dropFirst(20))
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == [2, 1] })
    }

    @Test("without a log there is nothing, until there is one")
    func missingLog() async throws {
        let fixture = try Fixture()
        #expect(await fixture.load())
        #expect(fixture.model.emptiness == .noEvents)
        try fixture.log.append([.fixture(1)])
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == [1] })
        #expect(fixture.model.emptiness == nil)
    }

    @Test("what was read before is not read again")
    func newEvents() async throws {
        let fixture = try Fixture()
        try fixture.log.append([1, 2].map { .fixture($0) })
        #expect(await fixture.load())
        // Whoever reads this again gets something else.
        let file = try FileHandle(forWritingTo: fixture.log.url)
        try file.write(contentsOf: Data("nonsense".utf8))
        try file.close()
        try fixture.log.append([3, 4].map { .fixture($0) })
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == [4, 3, 2, 1] })
    }

    @Test("when a new file begins nothing is lost but the file before the last one")
    func rotation() async throws {
        let fixture = try Fixture()
        try fixture.log.append([1, 2].map { .fixture($0) })
        try fixture.log.rotate()
        try fixture.log.append([3, 4].map { .fixture($0) })
        #expect(await fixture.load())
        fixture.model.select(fixture.model.entries[1])

        // 5 still goes into the old file, and nobody has looked since.
        try fixture.log.append([.fixture(5)])
        try fixture.log.rotate()
        try fixture.log.append([.fixture(6)])
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == [6, 5, 4, 3] })
        #expect(fixture.model.selectedEntry?.event == .fixture(3))
        #expect(fixture.model.row(of: try #require(fixture.model.selectedEntry).identifier) == 3)
    }

    @Test("between two files, when there is no latest one, everything stays")
    func rotationUnderway() async throws {
        let fixture = try Fixture()
        try fixture.log.append([1, 2].map { .fixture($0) })
        #expect(await fixture.load())
        try fixture.log.append([.fixture(3)])
        try fixture.log.rotate()
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == [3, 2, 1] })
        try fixture.log.append([.fixture(4)])
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == [4, 3, 2, 1] })
    }

    @Test("a log that is another one altogether is read from the start, and keeps the selection if it can")
    func otherLog() async throws {
        let fixture = try Fixture()
        try fixture.log.append([1, 2, 3].map { .fixture($0) })
        #expect(await fixture.load())
        fixture.model.select(fixture.model.entries[1])
        try FileManager.default.removeItem(at: fixture.log.url)
        try fixture.log.append([2, 7].map { .fixture($0) })
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == [7, 2] })
        #expect(fixture.model.selectedEntry?.event == .fixture(2))
        #expect(fixture.model.revealCount == 0)
    }

    // MARK: - The filter

    @Test("the filter only leaves events that ended that way, also of those that come later", arguments: [
        (EventListModel.Filter.all, [4, 3, 2, 1], [8, 7, 6, 5, 4, 3, 2, 1]),
        (.stopped, [1], [5, 1]),
        (.recorded, [2], [6, 2]),
        (.letGo, [4, 3], [8, 7, 4, 3]),
    ])
    func filter(filter: EventListModel.Filter, before: [Int], after: [Int]) async throws {
        let outcomes: [LoggedEvent.Outcome] = [.stopped, .observed, .allowed, .paused]
        let fixture = try Fixture()
        try fixture.log.append(zip(1 ... 4, outcomes).map { .fixture($0, outcome: $1) })
        #expect(await fixture.load())
        fixture.model.filter = filter
        #expect(fixture.numbers == before)
        try fixture.log.append(zip(5 ... 8, outcomes).map { .fixture($0, outcome: $1) })
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == after })
        fixture.model.filter = .all
        #expect(fixture.numbers == Array((1 ... 8).reversed()))
    }

    @Test("a list that the filter has emptied says so")
    func noMatches() async throws {
        let fixture = try Fixture()
        try fixture.log.append([.fixture(1)])
        #expect(await fixture.load())
        fixture.model.filter = .recorded
        #expect(fixture.model.emptiness == .noMatches)
        fixture.model.filter = .stopped
        #expect(fixture.model.emptiness == nil)
    }

    // MARK: - The selection

    @Test("the selected event stays selected when others come, even the same once more")
    func selection() async throws {
        let fixture = try Fixture()
        try fixture.log.append([1, 2, 2, 3].map { .fixture($0) })
        #expect(await fixture.load())
        #expect(fixture.model.selectedEntry == nil)
        let entry = fixture.model.entries[2]
        fixture.model.select(entry)
        try fixture.log.append([2, 4].map { .fixture($0) })
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == [4, 2, 3, 2, 2, 1] })
        #expect(fixture.model.selectedEntry == entry)
        #expect(fixture.model.row(of: entry.identifier) == 4)
        #expect(fixture.model.revealCount == 0)
        fixture.model.select(nil)
        #expect(fixture.model.selectedEntry == nil)
    }

    @Test("an event that the filter leaves out is selected again when it is back")
    func hiddenSelection() async throws {
        let fixture = try Fixture()
        try fixture.log.append([.fixture(1), .fixture(2, outcome: .observed)])
        #expect(await fixture.load())
        fixture.model.select(fixture.model.entries[0])
        fixture.model.filter = .stopped
        #expect(fixture.model.selectedEntry == nil)
        fixture.model.filter = .all
        #expect(fixture.model.selectedEntry?.event.number == 2)
    }

    @Test("an event that the extension has sent can be shown whatever the filter is, and before it was read")
    func show() async throws {
        let fixture = try Fixture()
        try fixture.log.append([.fixture(1), .fixture(2, outcome: .observed)])
        #expect(await fixture.load())
        fixture.model.filter = .stopped
        // Unlike the log, the extension does not round the time.
        var event = LoggedEvent.fixture(2, outcome: .observed)
        event.date += 0.7
        fixture.model.show(event)
        #expect(fixture.model.filter == .all)
        #expect(fixture.model.selectedEntry?.event.number == 2)
        #expect(fixture.model.revealCount == 1)

        fixture.model.filter = .letGo
        event = .fixture(3)
        fixture.model.show(event)
        #expect(fixture.model.selectedEntry == nil)
        try fixture.log.append([event])
        fixture.store.refresh()
        #expect(await eventually { fixture.model.selectedEntry?.event.number == 3 })
        #expect(fixture.model.filter == .all)
        #expect(fixture.model.revealCount == 2)
    }

    @Test("an event that fits the filter leaves it alone, and one at the far end of the log is found")
    func showDistantEvent() async throws {
        let fixture = try Fixture()
        try fixture.log.append((1 ... 2000).map { .fixture($0) })
        fixture.store.refresh()
        #expect(await eventually { !fixture.model.entries.isEmpty })
        fixture.model.filter = .stopped
        fixture.model.show(.fixture(1))
        #expect(await eventually { fixture.model.selectedEntry?.event.number == 1 })
        #expect(fixture.model.filter == .stopped)
    }

    @Test("an event that the log does not have any more is missing once all of it was read, until somebody wants something else")
    func missingEvent() async throws {
        let fixture = try Fixture()
        try fixture.log.append((2 ... 2000).map { .fixture($0) })
        fixture.model.show(.fixture(1))
        #expect(!fixture.model.isWantedEventMissing)
        #expect(await eventually { fixture.model.isWantedEventMissing })
        #expect(fixture.model.isComplete)
        #expect(fixture.model.selectedEntry == nil)

        fixture.model.select(fixture.model.entries[0])
        #expect(!fixture.model.isWantedEventMissing)
        fixture.model.show(.fixture(1))
        #expect(await eventually { fixture.model.isWantedEventMissing })
        fixture.model.show(.fixture(7))
        #expect(!fixture.model.isWantedEventMissing)
        #expect(fixture.model.selectedEntry?.event.number == 7)
    }

    @Test("without a log every event is missing")
    func missingEventWithoutLog() async throws {
        let fixture = try Fixture()
        fixture.model.show(.fixture(1))
        #expect(await eventually { fixture.model.isWantedEventMissing })
        // Better late than never.
        try fixture.log.append([.fixture(1)])
        fixture.store.refresh()
        #expect(await eventually { fixture.model.selectedEntry?.event.number == 1 })
        #expect(!fixture.model.isWantedEventMissing)
    }

    @Test("whoever selects something else does not wait for an event any more")
    func changeOfMind() async throws {
        let fixture = try Fixture()
        try fixture.log.append([.fixture(1)])
        #expect(await fixture.load())
        fixture.model.show(.fixture(2))
        fixture.model.select(fixture.model.entries[0])
        try fixture.log.append([.fixture(2)])
        fixture.store.refresh()
        #expect(await eventually { fixture.numbers == [2, 1] })
        #expect(fixture.model.selectedEntry?.event.number == 1)
    }
}

extension LoggedEvent {
    /// What a fixture was made with.
    fileprivate var number: Int {
        Int(date.timeIntervalSince1970)
    }
}

@Suite("Which page the window shows")
@MainActor
struct MainWindowModelTests {
    @Test("without the guard setting it up comes first, unless the user wants to see the events")
    func pages() {
        let guardModel = GuardModel(connection: GuardConnection(), eventStore: EventStore(url: URL(filePath: "/nowhere")))
        let model = MainWindowModel(guardModel: guardModel)
        #expect(model.page == .events)
        guardModel.show(nil)
        #expect(model.page == .setup)
        model.showEvents()
        #expect(model.page == .events)
        model.showSetup()
        #expect(model.page == .setup)

        model.showEvents()
        guardModel.show(.fixture())
        #expect(model.page == .events)
        model.forgetChoice()
        guardModel.show(nil)
        #expect(model.page == .setup)
    }

    @Test("whoever wants to see the events right after the start keeps them when it turns out that there is no guard")
    func earlyChoice() {
        let guardModel = GuardModel(connection: GuardConnection(), eventStore: EventStore(url: URL(filePath: "/nowhere")))
        let model = MainWindowModel(guardModel: guardModel)
        model.showEvents()
        guardModel.show(nil)
        #expect(model.page == .events)
    }
}
