import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardInterface
import Testing
import TestingSupport

/// The app from a click on a notification on, without anything on the screen.
@MainActor
private final class AppFixture {
    let modelFixture: ModelFixture
    let store: EventStore
    let listModel: EventListModel
    let windowModel: MainWindowModel
    let responder = NotificationResponder()
    /// How requests have ended.
    let results = Recorder<GuardServiceError?>()

    init(open: @escaping () -> NSXPCConnection = FakeExtension.missingConnection) throws {
        modelFixture = try ModelFixture(open: open)
        store = EventStore(url: modelFixture.log.url)
        listModel = EventListModel(store: store)
        windowModel = MainWindowModel(guardModel: modelFixture.model)
    }

    /// What the app does once it has finished launching.
    func start() {
        modelFixture.model.start()
        responder.start(with: NotificationResponder.Actions(
            showEvent: { [listModel, windowModel] event in
                if let event {
                    listModel.show(event)
                }
                windowModel.showEvents()
            },
            allowNextKill: { [results, model = modelFixture.model] in
                Task {
                    do throws(GuardServiceError) {
                        try await model.perform(.allowNextKill)
                        results.add(nil)
                    } catch {
                        results.add(error)
                    }
                }
            }
        ))
    }
}

@Suite("What a click on a notification does")
@MainActor
struct NotificationResponderTests {
    private func show(_ event: LoggedEvent) -> NotificationResponse {
        NotificationResponse(.show, userInfo: EventReference(to: event).userInfo)
    }

    @Test("a click that has started the app shows the event once the log was read")
    func showAfterLaunch() async throws {
        let fixture = try AppFixture()
        try fixture.modelFixture.log.append((1 ... 2000).map { .fixture($0) })
        // The system can be faster than the app.
        fixture.responder.respond(to: show(.fixture(3)))
        #expect(fixture.listModel.selectedEntry == nil)
        fixture.start()
        #expect(await eventually { fixture.listModel.selectedEntry?.event == .fixture(3) })
        #expect(!fixture.listModel.isWantedEventMissing)
    }

    @Test("when it turns out after that click that no extension runs, the events stay")
    func showWithoutExtension() async throws {
        let fixture = try AppFixture()
        fixture.responder.respond(to: show(.fixture(1)))
        fixture.start()
        #expect(await eventually { fixture.modelFixture.model.state == .notRunning })
        #expect(fixture.windowModel.page == .events)
    }

    @Test("a click while the app runs shows an event that the app has not read yet")
    func showNewEvent() async throws {
        let fixture = try AppFixture()
        try fixture.modelFixture.log.append([.fixture(1)])
        fixture.start()
        fixture.listModel.load()
        #expect(await eventually { fixture.listModel.isComplete })
        try fixture.modelFixture.log.append([.fixture(2)])
        fixture.responder.respond(to: show(.fixture(2)))
        #expect(await eventually { fixture.listModel.selectedEntry?.event == .fixture(2) })
    }

    @Test("a notification that does not say which event it is about shows all of them")
    func showNothingInParticular() throws {
        let fixture = try AppFixture()
        fixture.modelFixture.model.show(nil)
        #expect(fixture.windowModel.page == .setup)
        fixture.start()
        fixture.responder.respond(to: NotificationResponse(.show, userInfo: [:]))
        #expect(fixture.windowModel.page == .events)
        #expect(!fixture.listModel.isWantedEventMissing)
    }

    @Test("a request that has started the app waits for the extension, and allows nothing until the password was entered")
    func allowanceAfterLaunch() async throws {
        let fake = FakeExtension(isAnswering: false)
        fake.askForPassword()
        let fixture = try AppFixture(open: fake.connection)
        fixture.responder.respond(to: .allowNextKill)
        fixture.start()
        #expect(await eventually { fake.connectionCount == 1 })
        #expect(await eventually { fixture.modelFixture.model.pendingRequest == .allowNextKill })
        #expect(fake.requests.values.isEmpty)
        #expect(fixture.results.values.isEmpty)

        fake.answer()
        #expect(await eventually { fake.requests.values.count == 1 })
        #expect(fixture.modelFixture.model.nextKillAllowedUntil == nil)
        fake.finishRequests(with: GuardServiceError(.cancelled, "The password was not entered."))
        #expect(await eventually { fixture.results.values == [nil] })
        #expect(fixture.modelFixture.model.nextKillAllowedUntil == nil)
    }

    @Test("a request that has started the app fails when no extension runs, and does not wait forever")
    func allowanceWithoutExtension() async throws {
        let fixture = try AppFixture()
        fixture.responder.respond(to: .allowNextKill)
        fixture.start()
        #expect(await eventually { fixture.results.values.map { $0?.code } == [.unreachable] })
        #expect(fixture.modelFixture.model.pendingRequest == nil)
    }

    @Test("when the app ends before the extension has answered, nobody waits any longer")
    func end() async throws {
        let fake = FakeExtension(isAnswering: false)
        let fixture = try AppFixture(open: fake.connection)
        fixture.responder.respond(to: .allowNextKill)
        fixture.start()
        #expect(await eventually { fixture.modelFixture.model.pendingRequest == .allowNextKill })
        fixture.modelFixture.model.stop()
        #expect(await eventually { fixture.results.values.map { $0?.code } == [.unreachable] })
    }
}
