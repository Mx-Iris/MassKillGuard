import Foundation
@testable import MassKillGuardEngine
import MassKillGuardInterface
import Testing
import TestingSupport

/// Stands in for the extension.
private final class FakeService: NSObject, NSXPCListenerDelegate, GuardServiceProtocol, Sendable {
    typealias Reply = @Sendable (Data) -> Void

    private let answers: Bool
    /// A reply that is thrown away would end the wait of the other side.
    private let pendingReplies = Recorder<Reply>()

    init(answers: Bool) {
        self.answers = answers
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: (any GuardServiceProtocol).self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func status(reply: @escaping @Sendable (Data) -> Void) {
        if answers {
            reply(Data())
        } else {
            pendingReplies.add(reply)
        }
    }

    func resume(reply: @escaping @Sendable ((any Error)?) -> Void) {}
    func allowNextKill(within seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {}
    func pause(for seconds: Int, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {}
    func apply(_ configuration: Data, authorization: Data, reply: @escaping @Sendable ((any Error)?) -> Void) {}
}

@Suite("Whether the extension is at work")
struct InstalledExtensionTests {
    private func answer(
        ofServiceThatAnswers answers: Bool, onlyTo requirement: String? = nil, answerTime: TimeInterval
    ) -> InstalledExtension.Answer {
        let service = FakeService(answers: answers)
        let listener = NSXPCListener.anonymous()
        if let requirement {
            listener.setConnectionCodeSigningRequirement(requirement)
        }
        listener.delegate = service
        listener.resume()
        defer { listener.invalidate() }
        return withExtendedLifetime(service) {
            InstalledExtension.ask(NSXPCConnection(listenerEndpoint: listener.endpoint), answerTime: answerTime)
        }
    }

    @Test("it is when it answers")
    func answers() {
        #expect(answer(ofServiceThatAnswers: true, answerTime: 10) == .isAtWork)
    }

    @Test("one that hangs is there all the same, and nobody waits for it for ever")
    func hangs() {
        let start = ContinuousClock.now
        #expect(answer(ofServiceThatAnswers: false, answerTime: 0.3) == .isSilent)
        #expect(start.duration(to: .now) < .seconds(5))
    }

    @Test("one that talks to nobody else is there all the same, although it gives no answer")
    func refuses() {
        let requirement = CodeSignature.requirement(forTeam: "A1B2C3D4E5")
        #expect(answer(ofServiceThatAnswers: true, onlyTo: requirement, answerTime: 10) == .isSilent)
    }

    @Test("a service that nobody has registered is missing, and that is clear at once")
    func missing() {
        let start = ContinuousClock.now
        let connection = NSXPCConnection(machServiceName: "com.JH.MassKillGuard.NobodyOffersThis", options: .privileged)
        #expect(InstalledExtension.ask(connection, answerTime: 30) == .isMissing)
        #expect(start.duration(to: .now) < .seconds(10))
    }
}
