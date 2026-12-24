import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardInterface
import Testing
import TestingSupport

@Suite("Whether the user was notified")
struct EventNotifierTests {
    /// Something that tells the user about one event.
    private struct Fixture {
        let clock = ManualClock()
        let delivery: FakeNotificationDelivery
        /// What the extension gets to know.
        let answers = Recorder<Bool>()

        init(_ delivery: FakeNotificationDelivery) {
            self.delivery = delivery
        }

        func notify(about event: LoggedEvent = .fixture()) {
            EventNotifier(delivery: delivery, clock: clock).notify(about: event) { [answers] in answers.add($0) }
        }

        /// Waits until nobody has anything left to do, so that a second answer
        /// would be there.
        func hasSettled() async -> Bool {
            let isQuiet = await eventually { clock.remainingTimes.isEmpty && delivery.waitingCount == 0 }
            try? await Task.sleep(for: .milliseconds(50))
            return isQuiet
        }
    }

    @Test("once the system has taken the notification, the answer is yes, and it stays")
    func posted() async {
        let fixture = Fixture(FakeNotificationDelivery())
        fixture.notify()
        #expect(await eventually { fixture.answers.values == [true] })
        #expect(await fixture.hasSettled())
        #expect(fixture.answers.values == [true])
        #expect(fixture.delivery.requests.values == [EventNotification(about: .fixture())])
        #expect(fixture.delivery.withdrawals.values.isEmpty)
        #expect(fixture.clock.elapsedTime == .zero)
    }

    @Test("when the user would not see it, the answer is no at once, and the system is not asked to show it", arguments: [
        // Neither asked yet nor allowed.
        NotificationSettings(isAllowed: false, showsBanners: false, isListed: false),
        NotificationSettings(isAllowed: false, showsBanners: true, isListed: true),
        // Allowed, but everything that shows is turned off.
        NotificationSettings(isAllowed: true, showsBanners: false, isListed: false),
    ])
    func notAllowed(settings: NotificationSettings) async {
        let fixture = Fixture(FakeNotificationDelivery(settings: settings))
        fixture.notify()
        #expect(await eventually { fixture.answers.values == [false] })
        #expect(await fixture.hasSettled())
        #expect(fixture.answers.values == [false])
        #expect(fixture.delivery.requests.values.isEmpty)
        #expect(fixture.clock.elapsedTime == .zero)
    }

    @Test("somebody who has turned off only the banners or only the list has still been notified", arguments: [
        NotificationSettings(isAllowed: true, showsBanners: false, isListed: true),
        NotificationSettings(isAllowed: true, showsBanners: true, isListed: false),
    ])
    func partlyTurnedOff(settings: NotificationSettings) async {
        let fixture = Fixture(FakeNotificationDelivery(settings: settings))
        fixture.notify()
        #expect(await eventually { fixture.answers.values == [true] })
        #expect(fixture.delivery.requests.values.count == 1)
    }

    @Test("when the system does not take it, the answer is no at once")
    func refusal() async {
        let fixture = Fixture(FakeNotificationDelivery(.refuses))
        fixture.notify()
        #expect(await eventually { fixture.answers.values == [false] })
        #expect(await fixture.hasSettled())
        #expect(fixture.answers.values == [false])
        #expect(fixture.clock.elapsedTime == .zero)
    }

    @Test("when the system does not answer in time, the answer is no, and what it still shows later is withdrawn")
    func lateDelivery() async {
        let fixture = Fixture(FakeNotificationDelivery(.hangs))
        fixture.notify()
        #expect(await eventually { fixture.delivery.waitingCount == 1 })
        #expect(fixture.answers.values.isEmpty)
        #expect(await fixture.clock.finishSleep(of: EventNotifier.answerTime))
        #expect(await eventually { fixture.answers.values == [false] })
        // It can be on the screen already.
        let identifier = EventNotification(about: .fixture()).identifier
        #expect(await eventually { fixture.delivery.withdrawals.values == [identifier] })

        fixture.delivery.answer()
        #expect(await eventually { fixture.delivery.withdrawals.values == [identifier, identifier] })
        #expect(await fixture.hasSettled())
        #expect(fixture.answers.values == [false])
    }

    @Test("when the system only says too late what the user allows, nothing is shown any more")
    func lateSettings() async {
        let fixture = Fixture(FakeNotificationDelivery(hangsWithSettings: true))
        fixture.notify()
        #expect(await eventually { fixture.delivery.waitingCount == 1 })
        #expect(await fixture.clock.finishSleep(of: EventNotifier.answerTime))
        #expect(await eventually { fixture.answers.values == [false] })
        fixture.delivery.answer()
        #expect(await fixture.hasSettled())
        #expect(fixture.answers.values == [false])
        #expect(fixture.delivery.requests.values.isEmpty)
    }

    @Test("a system that takes its time, but not too much, has notified the user")
    func slowDelivery() async {
        let fixture = Fixture(FakeNotificationDelivery(.hangs))
        fixture.notify()
        #expect(await eventually { fixture.delivery.waitingCount == 1 && !fixture.clock.remainingTimes.isEmpty })
        fixture.clock.advance(by: EventNotifier.answerTime - .milliseconds(1))
        #expect(fixture.answers.values.isEmpty)
        fixture.delivery.answer()
        #expect(await eventually { fixture.answers.values == [true] })
        #expect(await fixture.hasSettled())
        #expect(fixture.answers.values == [true])
        #expect(fixture.delivery.withdrawals.values.isEmpty)
    }

    @Test("the answer has at least half a second to get to the extension before that gives up")
    func margin() {
        #expect(EventNotifier.answerTime > .zero)
        #expect(EventNotifier.answerTime + .milliseconds(500) <= Duration.seconds(GuardService.notificationAnswerTime))
    }

    @Test("the extension gets the answer, and what nobody has to hear about is answered with no, and not shown")
    @MainActor
    func connection() async throws {
        let fake = FakeExtension()
        let delivery = FakeNotificationDelivery()
        let notifier = EventNotifier(delivery: delivery)
        let connection = GuardConnection(openConnection: fake.connection, notify: { notifier.notify(about: $0, reply: $1) })
        defer { connection.stop() }
        var isConnected = false
        connection.onChange = { change in
            if case .status = change {
                isConnected = true
            }
        }
        connection.start()
        #expect(await eventually { isConnected })

        try fake.push(LoggedEvent.fixture(1))
        #expect(await eventually { fake.answers.values == [true] })
        try fake.push(LoggedEvent.fixture(2), shouldNotify: false)
        #expect(await eventually { fake.answers.values == [true, false] })
        #expect(delivery.requests.values.map(\.event) == [EventReference(to: .fixture(1))])
    }
}
