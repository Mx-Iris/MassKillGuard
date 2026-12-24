import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardInterface
import Testing
import TestingSupport

/// The model with an extension, a log and a time of its own.
@MainActor
final class ModelFixture {
    /// Outlives the fixture if it has to, so that nobody asks a fixture that is
    /// gone.
    private final class Opener {
        var open: () -> NSXPCConnection

        init(_ open: @escaping () -> NSXPCConnection) {
            self.open = open
        }
    }

    let clock = ManualClock()
    /// The time on the wall when the clock begins: noon in Greenwich on 15 January
    /// 2027. Whether an hour before ten has a zero in front is up to the system.
    nonisolated static let start = Date(timeIntervalSince1970: 1_800_014_400)
    let log: LogFixture
    let model: GuardModel
    let authorizations = FakeAuthorizations()
    private let opener: Opener

    /// Opens the next connection.
    var open: () -> NSXPCConnection {
        get { opener.open }
        set { opener.open = newValue }
    }

    init(open: @escaping () -> NSXPCConnection = FakeExtension.missingConnection) throws {
        let opener = Opener(open)
        self.opener = opener
        log = try LogFixture()
        model = GuardModel(
            connection: GuardConnection(clock: clock) { opener.open() },
            eventStore: EventStore(url: log.url),
            makeAuthorization: { [authorizations] () throws(GuardServiceError) in try authorizations.make() }, clock: clock,
            now: { [clock] in Self.start + clock.elapsedTime / .seconds(1) },
            locale: Locale(identifier: "en_GB"), timeZone: .gmt
        )
    }

    deinit {
        MainActor.assumeIsolated { model.stop() }
    }
}

@Suite("What the app shows about the guard")
@MainActor
struct GuardModelTests {
    @Test("each state has a summary of its own", arguments: [
        (GuardStatus.fixture(), GuardModel.State.protecting, "Protecting this Mac", []),
        (.fixture(mode: .observe), .observing, "Protecting this Mac", ["Signals: only recorded"]),
        (
            .fixture(mode: .observe, pausedUntil: ModelFixture.start + 1800), .paused(until: ModelFixture.start + 1800),
            "Paused until 12:30", []
        ),
        (.fixture(pausedUntil: ModelFixture.start - 1), .protecting, "Protecting this Mac", []),
        (.fixture(problem: "It is no JSON."), .protecting, "Protecting this Mac", ["The settings file is damaged, so the standard ones apply"]),
    ])
    func states(status: GuardStatus, state: GuardModel.State, summary: String, remarks: [String]) async throws {
        let fake = FakeExtension(status: status)
        let fixture = try ModelFixture(open: fake.connection)
        #expect(fixture.model.state == nil)
        #expect(fixture.model.summary == "Connecting…")
        fixture.model.start()
        #expect(await eventually { fixture.model.state == state })
        #expect(fixture.model.summary == summary)
        #expect(fixture.model.remarks == remarks)
        #expect(fixture.model.status?.build == "2026.1224.2105")
    }

    @Test("without an extension it says so at once")
    func missing() async throws {
        let fixture = try ModelFixture()
        fixture.model.start()
        #expect(await eventually { fixture.model.state == .notRunning })
        #expect(fixture.clock.elapsedTime == .zero)
        #expect(fixture.model.summary == "Not running")
        #expect(fixture.model.status == nil)
    }

    @Test("an extension that does not answer counts as not running after a while")
    func silence() async throws {
        let fake = FakeExtension(isAnswering: false)
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await fixture.clock.finishSleep(of: .seconds(4)))
        #expect(await eventually { fixture.model.state == .notRunning })
    }

    @Test("a pause is over on time even if the extension does not say so")
    func endOfPause() async throws {
        let fake = FakeExtension(status: .fixture(pausedUntil: ModelFixture.start + 900))
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await eventually { fixture.model.state == .paused(until: ModelFixture.start + 900) })
        #expect(await eventually { fixture.clock.remainingTimes.contains { $0 > .seconds(800) } })
        fixture.clock.advance(by: .seconds(899))
        #expect(fixture.model.state == .paused(until: ModelFixture.start + 900))
        fixture.clock.advance(by: .seconds(2))
        #expect(await eventually { fixture.model.state == .protecting })
    }

    @Test("the permission for a mass kill shows until its time is over, even if the extension does not say so")
    func endOfPermission() async throws {
        let fake = FakeExtension(status: .fixture(nextKillAllowedUntil: ModelFixture.start + 60))
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await eventually { fixture.model.nextKillAllowedUntil == ModelFixture.start + 60 })
        #expect(fixture.model.state == .protecting)
        #expect(fixture.model.remarks == ["Next mass kill: allowed until 12:01:00"])
        #expect(await eventually { fixture.clock.remainingTimes.contains { $0 > .seconds(59) } })
        fixture.clock.advance(by: .seconds(59))
        #expect(fixture.model.nextKillAllowedUntil != nil)
        fixture.clock.advance(by: .seconds(2))
        #expect(await eventually { fixture.model.nextKillAllowedUntil == nil })
        #expect(fixture.model.remarks.isEmpty)
        #expect(fixture.model.state == .protecting)
    }

    @Test("a permission that a mass kill has used does not show any more")
    func usedPermission() async throws {
        let fake = FakeExtension(status: .fixture(nextKillAllowedUntil: ModelFixture.start + 60))
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await eventually { fixture.model.nextKillAllowedUntil != nil })
        try fake.push(.fixture(revision: 2))
        #expect(await eventually { fixture.model.nextKillAllowedUntil == nil })
        #expect(fixture.clock.elapsedTime == .zero)
    }

    @Test("during a pause both ends are on time")
    func permissionDuringPause() async throws {
        let fake = FakeExtension(status: .fixture(
            pausedUntil: ModelFixture.start + 900, nextKillAllowedUntil: ModelFixture.start + 60
        ))
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await eventually { fixture.model.nextKillAllowedUntil != nil })
        #expect(await eventually { fixture.clock.remainingTimes.contains { $0 > .seconds(59) && $0 < .seconds(61) } })
        fixture.clock.advance(by: .seconds(61))
        #expect(await eventually { fixture.model.nextKillAllowedUntil == nil })
        #expect(fixture.model.state == .paused(until: ModelFixture.start + 900))
        #expect(await eventually { fixture.clock.remainingTimes.contains { $0 > .seconds(800) } })
        fixture.clock.advance(by: .seconds(840))
        #expect(await eventually { fixture.model.state == .protecting })
    }

    @Test("once the extension was removed, nobody waits for it to come back")
    func removal() async throws {
        let fake = FakeExtension(status: .fixture(nextKillAllowedUntil: ModelFixture.start + 60))
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await eventually { fixture.model.state == .protecting })
        fixture.model.extensionWasRemoved()
        #expect(fixture.model.state == .notRunning)
        #expect(fixture.model.nextKillAllowedUntil == nil)
        #expect(fixture.clock.elapsedTime == .zero)
    }

    @Test("a short absence does not show")
    func shortAbsence() async throws {
        let fake = FakeExtension(status: .fixture(revision: 40))
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await eventually { fixture.model.state == .protecting })

        let next = FakeExtension(status: .fixture(mode: .observe))
        fixture.open = next.connection
        fake.crash()
        #expect(await eventually { fixture.clock.remainingTimes == [.seconds(1), .seconds(4)] })
        fixture.clock.advance(by: .seconds(1))
        // From one to the other, with nothing in between.
        #expect(await eventually { fixture.model.state != .protecting })
        #expect(fixture.model.state == .observing)
        #expect(await eventually { fixture.clock.remainingTimes.isEmpty })
    }

    @Test("a longer absence shows within five seconds, and then long enough to be read")
    func longAbsence() async throws {
        let fake = FakeExtension()
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await eventually { fixture.model.state == .protecting })

        let next = FakeExtension(status: .fixture(build: "2026.1225.1"), isAnswering: false)
        fixture.open = next.connection
        fake.crash()
        #expect(await eventually { fixture.clock.remainingTimes == [.seconds(1), .seconds(4)] })
        fixture.clock.advance(by: .seconds(4))
        #expect(await eventually { fixture.model.state == .notRunning })
        #expect(await eventually { fixture.clock.remainingTimes.contains(.seconds(3)) })

        next.answer()
        #expect(await eventually { fixture.model.status?.build == "2026.1225.1" })
        #expect(fixture.model.state == .notRunning)
        fixture.clock.advance(by: .seconds(3))
        #expect(await eventually { fixture.model.state == .protecting })
    }

    @Test("the latest events are there from the start, and new ones appear on top")
    func events() async throws {
        let fake = FakeExtension()
        let fixture = try ModelFixture(open: fake.connection)
        try fixture.log.append((1 ... 7).map { .fixture($0) })
        fixture.model.start()
        #expect(await eventually { fixture.model.recentEvents == [7, 6, 5, 4, 3].map { .fixture($0) } })
        #expect(await eventually { fixture.model.state == .protecting })

        try fixture.log.append([.fixture(8)])
        try fake.push(LoggedEvent.fixture(8))
        #expect(await eventually { fixture.model.recentEvents.first == .fixture(8) })
        // One that was missed comes with the next status, even if that is the same.
        try fixture.log.append([.fixture(9)])
        try fake.push(.fixture())
        #expect(await eventually { fixture.model.recentEvents.first == .fixture(9) })
    }

    @Test("the age of an event is short and never lies in the future", arguments: [
        (0.0, "Just now"), (59, "Just now"), (-3600, "Just now"),
        // How the rest is abbreviated is up to the system.
        (120, "2 min"), (7200, "2 h"),
    ])
    func ages(seconds: Double, beginning: String) throws {
        let fixture = try ModelFixture()
        var event = LoggedEvent.fixture()
        event.date = ModelFixture.start - seconds
        #expect(fixture.model.age(of: event).hasPrefix(beginning))
    }

    @Test("the time of an event only has the day when that is not today, and the year when that is another one")
    func times() throws {
        let fixture = try ModelFixture()
        var event = LoggedEvent.fixture()
        event.date = ModelFixture.start - 3600
        #expect(fixture.model.time(of: event) == "11:00")
        event.date = ModelFixture.start - 86400
        #expect(fixture.model.time(of: event).contains("14 Jan"))
        #expect(fixture.model.time(of: event).contains("12:00"))
        #expect(!fixture.model.time(of: event).contains("2027"))
        event.date = ModelFixture.start - 30 * 86400
        #expect(fixture.model.time(of: event).contains("16 Dec 2026"))
    }
}
