import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardCore
import MassKillGuardInterface
import Testing
import TestingSupport

@Suite("Requests that need the password")
@MainActor
struct GuardRequestTests {
    /// A model that is connected.
    private func fixture(_ fake: FakeExtension) async throws -> ModelFixture {
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await eventually { fixture.model.state == .protecting })
        return fixture
    }

    /// Starts a request that waits for the password from then on.
    private func begin(_ request: GuardRequest, _ fixture: ModelFixture, _ fake: FakeExtension) async -> Task<Result<Bool, any Error>, Never> {
        fake.askForPassword()
        let count = fake.requests.values.count
        let task = Task {
            await Result { try await fixture.model.perform(request) }
        }
        #expect(await eventually { fake.requests.values.count == count + 1 })
        return task
    }

    @Test("each goes to the extension with an authorization of its own, and then the model shows what has come of it")
    func success() async throws {
        let fake = FakeExtension()
        let fixture = try await fixture(fake)
        var isDone = try await fixture.model.perform(.allowNextKill)
        #expect(isDone)
        #expect(fixture.model.nextKillAllowedUntil == ModelFixture.start + 60)

        isDone = try await fixture.model.perform(.pause(.thirtyMinutes))
        #expect(isDone)
        #expect(fixture.model.state == .paused(until: ModelFixture.start + 1800))

        var configuration = GuardConfiguration()
        configuration.policy.programLimit = 9
        isDone = try await fixture.model.perform(.apply(configuration))
        #expect(isDone)
        #expect(fixture.model.status?.configuration == configuration)

        #expect(fake.requests.values == [
            .allowNextKill(seconds: 60, authorization: Data([1])), .pause(seconds: 1800, authorization: Data([2])),
            .apply(configuration, authorization: Data([3])),
        ])
        #expect(fixture.model.pendingRequest == nil)
    }

    @Test("when the user closes the password dialog, nothing happens and nobody complains")
    func cancellation() async throws {
        let fake = FakeExtension()
        let fixture = try await fixture(fake)
        let request = await begin(.allowNextKill, fixture, fake)
        fake.finishRequests(with: GuardServiceError(.cancelled, "The password was not entered."))
        #expect(try await request.value.get() == false)
        #expect(fixture.model.pendingRequest == nil)
        #expect(fixture.model.nextKillAllowedUntil == nil)
    }

    @Test("anything else that goes wrong is said, and the next request is free to go", arguments: [
        GuardServiceError(.busy, "Another request waits for the password already."),
        GuardServiceError(.notAuthorized, "This needs the password of an administrator."),
        GuardServiceError(.failed, "The disk is full."),
        GuardServiceError(.invalidRequest, "A limit cannot be negative."),
    ])
    func failures(failure: GuardServiceError) async throws {
        let fake = FakeExtension()
        let fixture = try await fixture(fake)
        let request = await begin(.pause(.oneHour), fixture, fake)
        fake.finishRequests(with: failure)
        let result = await request.value
        #expect(throws: failure) { try result.get() }
        #expect(fixture.model.pendingRequest == nil)
        #expect(fixture.model.state == .protecting)
    }

    @Test("while one waits for the password, it shows and there is no other")
    func onlyOne() async throws {
        let fake = FakeExtension()
        let fixture = try await fixture(fake)
        let request = await begin(.allowNextKill, fixture, fake)
        #expect(fixture.model.pendingRequest == .allowNextKill)
        #expect(fixture.model.isWaitingForPassword)
        #expect(fixture.model.remarks == ["Waiting for the password…"])
        do {
            try await fixture.model.perform(.pause(.oneHour))
            Issue.record("the second request went through")
        } catch {
            #expect(error.code == .busy)
        }
        // The one that was turned down has not freed the place of the other.
        #expect(fixture.model.pendingRequest == .allowNextKill)
        #expect(fake.requests.values.count == 1)

        fake.finishRequests()
        #expect(try await request.value.get())
        #expect(fixture.model.pendingRequest == nil)
    }

    @Test("as long as nobody knows whether the extension runs, there is no password dialog to wait for")
    func beforeTheFirstAnswer() async throws {
        let fake = FakeExtension(isAnswering: false)
        fake.askForPassword()
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        let request = Task {
            await Result { try await fixture.model.perform(.allowNextKill) }
        }
        #expect(await eventually { fixture.model.pendingRequest == .allowNextKill })
        #expect(!fixture.model.isWaitingForPassword)
        #expect(fixture.model.remarks.isEmpty)

        fake.answer()
        #expect(await eventually { fake.requests.values.count == 1 })
        #expect(fixture.model.isWaitingForPassword)
        fake.finishRequests()
        #expect(try await request.value.get())
    }

    @Test("the authorization exists until the extension has replied, and no longer")
    func authorizationLifetime() async throws {
        let fake = FakeExtension()
        let fixture = try await fixture(fake)
        let request = await begin(.allowNextKill, fixture, fake)
        #expect(fixture.authorizations.livingCount == 1)
        fake.finishRequests()
        _ = await request.value
        #expect(await eventually { fixture.authorizations.livingCount == 0 })
    }

    @Test("when the extension goes away before it replies, nobody waits any longer")
    func crash() async throws {
        let fake = FakeExtension()
        let fixture = try await fixture(fake)
        let request = await begin(.allowNextKill, fixture, fake)
        fake.crash()
        guard case .failure(let error as GuardServiceError) = await request.value else {
            Issue.record("the request went through")
            return
        }
        #expect(error.code == .unreachable)
        // The user can still have it on the screen.
        #expect(error.explanation.contains("password dialog"))
        #expect(fixture.model.pendingRequest == nil)
        #expect(await eventually { fixture.authorizations.livingCount == 0 })
    }

    @Test("without the extension it fails at once")
    func missing() async throws {
        let fixture = try ModelFixture()
        fixture.model.start()
        #expect(await eventually { fixture.model.state == .notRunning })
        await #expect(throws: GuardServiceError(.unreachable, "The extension does not answer.")) {
            try await fixture.model.perform(.allowNextKill)
        }
        #expect(fixture.model.pendingRequest == nil)
    }

    @Test("when no authorization can be made, the extension hears nothing")
    func noAuthorization() async throws {
        let fake = FakeExtension()
        let fixture = try await fixture(fake)
        let failure = GuardServiceError(.failed, "The system makes no authorization.")
        fixture.authorizations.failure = failure
        await #expect(throws: failure) { try await fixture.model.perform(.allowNextKill) }
        #expect(fake.requests.values.isEmpty)
        #expect(fixture.model.pendingRequest == nil)
    }

    @Test("a failure says what has not happened, and what helps")
    func explanations() {
        let busy = RequestFailure(of: .allowNextKill, GuardServiceError(.busy, "Another request waits."))
        #expect(busy.title == "The next mass kill is not allowed")
        #expect(busy.explanation == "Another request waits. Answer or close that password dialog first, then try again.")
        let denied = RequestFailure(of: .apply(GuardConfiguration()), GuardServiceError(.notAuthorized, "This needs a password."))
        #expect(denied == RequestFailure(of: .apply(GuardConfiguration()), GuardServiceError(.failed, "This needs a password.")))
        #expect(denied.explanation == "This needs a password.")
        #expect(RequestFailure(of: nil, GuardServiceError(.failed, "")).title == "The pause has not ended")
    }
}

extension Result where Failure == any Error {
    /// Keeps what an operation returns or throws.
    fileprivate init(_ operation: () async throws -> Success) async {
        do {
            self = try await .success(operation())
        } catch {
            self = .failure(error)
        }
    }
}
