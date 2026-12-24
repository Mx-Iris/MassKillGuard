import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardInterface
import Testing
import TestingSupport

@MainActor
private final class ConnectionFixture {
    let clock = ManualClock()
    /// Opens the next connection.
    var open: () -> NSXPCConnection
    private(set) var changes: [GuardConnection.Change] = []
    private(set) var attemptCount = 0
    private(set) lazy var connection = GuardConnection(clock: clock) { [unowned self] in
        attemptCount += 1
        return open()
    }

    init(open: @escaping () -> NSXPCConnection) {
        self.open = open
        connection.onChange = { [unowned self] in changes.append($0) }
        connection.start()
    }

    deinit {
        MainActor.assumeIsolated { connection.stop() }
    }

    var statuses: [GuardStatus] {
        changes.compactMap { change in
            if case .status(let status) = change { status } else { nil }
        }
    }

    func count(_ change: GuardConnection.Change) -> Int {
        changes.count { $0 == change }
    }
}

@Suite("The connection to the extension")
@MainActor
struct GuardConnectionTests {
    @Test("it asks for the status first, and then hears of every change")
    func changes() async throws {
        let fake = FakeExtension(status: .fixture(revision: 4))
        let fixture = ConnectionFixture(open: fake.connection)
        #expect(await eventually { fixture.statuses.map(\.revision) == [4] })
        try fake.push(.fixture(mode: .observe, revision: 5))
        #expect(await eventually { fixture.statuses.map(\.revision) == [4, 5] })
        #expect(fixture.statuses.last?.configuration.signalMode == .observe)
    }

    @Test("a status that is older than the last one does not count, but one that is the same does")
    func olderStatus() async throws {
        let fake = FakeExtension(status: .fixture(revision: 4))
        let fixture = ConnectionFixture(open: fake.connection)
        #expect(await eventually { fixture.statuses.count == 1 })
        for revision in [3, 4, 5] {
            try fake.push(.fixture(revision: revision))
        }
        #expect(await eventually { fixture.statuses.last?.revision == 5 })
        #expect(fixture.statuses.map(\.revision) == [4, 4, 5])
        // Each of them can mean that an event was missed.
        #expect(fixture.count(.logHasChanged) == 4)
    }

    @Test("every event is answered, and leads to another look at the log")
    func events() async throws {
        let fake = FakeExtension()
        let fixture = ConnectionFixture(open: fake.connection)
        #expect(await eventually { fixture.count(.logHasChanged) == 1 })
        try fake.push(LoggedEvent.fixture(1))
        try fake.push(LoggedEvent.fixture(2))
        #expect(await eventually { fixture.count(.logHasChanged) == 3 })
        // The app does not notify anybody yet, so the extension has to.
        #expect(await eventually { fake.answers.values == [false, false] })
    }

    @Test("after a crash it connects again, and lower revisions count again")
    func reconnection() async throws {
        let fake = FakeExtension(status: .fixture(revision: 40))
        let fixture = ConnectionFixture(open: fake.connection)
        #expect(await eventually { fixture.statuses.count == 1 })

        let next = FakeExtension(status: .fixture(build: "2026.1225.1", revision: 1))
        fixture.open = next.connection
        fake.crash()
        #expect(await eventually { fixture.changes.last == .lost })
        #expect(await fixture.clock.finishSleep(of: .seconds(1)))
        #expect(await eventually { fixture.statuses.last?.build == "2026.1225.1" })
        #expect(fixture.count(.lost) == 1)
        #expect(fixture.count(.missing) == 0)
        #expect(next.connectionCount == 1)
    }

    @Test("a connection waits for an extension that is about to start")
    func pendingStart() async throws {
        let fake = FakeExtension(isAnswering: false)
        let fixture = ConnectionFixture(open: fake.connection)
        #expect(await eventually { fixture.clock.remainingTimes == [GuardConnection.answerTime] })
        #expect(fixture.changes.isEmpty)
        fake.answer()
        #expect(await eventually { fixture.statuses.count == 1 })
        #expect(fixture.attemptCount == 1)
        // Nothing waits any more, so no other connection will replace this one.
        #expect(await eventually { fixture.clock.remainingTimes.isEmpty })
    }

    @Test("an extension that does not answer is asked again on a new connection")
    func silence() async throws {
        let silent = FakeExtension(isAnswering: false)
        let fixture = ConnectionFixture(open: silent.connection)
        let fake = FakeExtension()
        fixture.open = fake.connection
        #expect(await fixture.clock.finishSleep(of: GuardConnection.answerTime))
        #expect(await eventually { fixture.changes == [.lost] })
        #expect(await fixture.clock.finishSleep(of: .seconds(1)))
        #expect(await eventually { fixture.statuses.count == 1 })
    }

    @Test("without an extension it says so at once, and tries again less and less often")
    func missing() async throws {
        let fixture = ConnectionFixture(open: FakeExtension.missingConnection)
        for (index, time) in GuardConnection.retryTimes.enumerated() {
            #expect(await eventually { fixture.changes == Array(repeating: .missing, count: index + 1) })
            #expect(await fixture.clock.finishSleep(of: time))
        }
        #expect(await eventually { fixture.changes.count == GuardConnection.retryTimes.count + 1 })
        let fake = FakeExtension()
        fixture.open = fake.connection
        #expect(await fixture.clock.finishSleep(of: .seconds(10)))
        #expect(await eventually { fixture.statuses.count == 1 })
    }

    @Test("it can be told to try again at once, which does not make a second connection")
    func retry() async throws {
        let fixture = ConnectionFixture(open: FakeExtension.missingConnection)
        #expect(await eventually { fixture.changes == [.missing] })
        let fake = FakeExtension()
        fixture.open = fake.connection
        fixture.connection.retryNow()
        fixture.connection.retryNow()
        #expect(await eventually { fixture.statuses.count == 1 })
        fixture.connection.retryNow()
        #expect(fixture.attemptCount == 2)
        #expect(await eventually { fixture.clock.remainingTimes.isEmpty })
    }

    @Test("once it is stopped nothing comes any more")
    func stopping() async throws {
        let fake = FakeExtension()
        let fixture = ConnectionFixture(open: fake.connection)
        #expect(await eventually { fixture.statuses.count == 1 })
        let count = fixture.changes.count
        fixture.connection.stop()
        try fake.push(.fixture(revision: 9))
        fixture.connection.retryNow()
        await #expect(throws: GuardServiceError(.unreachable, "The extension does not answer.")) {
            try await fixture.connection.resumeGuard()
        }
        #expect(fixture.changes.count == count)
        #expect(fixture.attemptCount == 1)
        #expect(fixture.clock.remainingTimes.isEmpty)
    }

    @Test("why a pause could not be ended comes back")
    func failure() async throws {
        let fake = FakeExtension()
        let fixture = ConnectionFixture(open: fake.connection)
        #expect(await eventually { fixture.statuses.count == 1 })
        await #expect(throws: GuardServiceError(.failed, "The disk is full.")) {
            try await fixture.connection.resumeGuard()
        }
    }
}
