import Dispatch
import Foundation
import MassKillGuardCore
@testable import MassKillGuardEngine
import MassKillGuardInterface
import os
import ProcessInformationCore
import Testing
import TestingSupport

// MARK: - Support

/// Stands in for the password dialog.
private final class FakeGate: AuthorizationVerifying {
    /// What the user was asked for.
    let prompts = Recorder<String>()
    let registrations = Recorder<Bool>()
    private let answer: @Sendable (Data) throws -> Void

    /// - Parameter answer: Runs while the dialog is open. Throws unless the
    ///   password was right.
    init(answer: @escaping @Sendable (Data) throws -> Void = { _ in }) {
        self.answer = answer
    }

    func register() throws {
        registrations.add(true)
    }

    func verify(_ authorization: Data, prompt: String, allowsInteraction: Bool) throws {
        prompts.add(prompt)
        try answer(authorization)
    }
}

/// An app that is connected to the service.
private final class FakeApp: NSObject, GuardObserverProtocol, Sendable {
    /// What it says when it is asked to notify the user.
    enum Answer {
        case isNotified
        case isNotNotified
        /// It hangs.
        case nothing
    }

    typealias Reply = @Sendable (Bool) -> Void

    struct ReceivedEvent: Equatable {
        var event: LoggedEvent
        var shouldNotify: Bool
    }

    let events = Recorder<ReceivedEvent>()
    let statuses = Recorder<GuardStatus>()
    private let answer: Answer
    /// A reply that is thrown away would tell the service that none will come.
    private let pendingReplies = Recorder<Reply>()
    private nonisolated(unsafe) let connection: NSXPCConnection

    init(endpoint: NSXPCListenerEndpoint, answer: Answer) {
        self.answer = answer
        connection = NSXPCConnection(listenerEndpoint: endpoint)
        super.init()
        connection.remoteObjectInterface = NSXPCInterface(with: (any GuardServiceProtocol).self)
        connection.exportedInterface = NSXPCInterface(with: (any GuardObserverProtocol).self)
        connection.exportedObject = self
        connection.resume()
    }

    func disconnect() {
        connection.invalidate()
    }

    func eventDidOccur(_ event: Data, shouldNotify: Bool, reply: @escaping @Sendable (Bool) -> Void) {
        if let event = try? GuardService.decode(LoggedEvent.self, from: event) {
            events.add(ReceivedEvent(event: event, shouldNotify: shouldNotify))
        }
        switch answer {
        case .isNotified: reply(true)
        case .isNotNotified: reply(false)
        case .nothing: pendingReplies.add(reply)
        }
    }

    func statusDidChange(_ status: Data) {
        if let status = try? GuardService.decode(GuardStatus.self, from: status) {
            statuses.add(status)
        }
    }

    /// Comes to itself and answers what it has left open.
    func answerPending() {
        pendingReplies.removeAll().forEach { $0(true) }
    }

    func status() async throws -> GuardStatus {
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { continuation.resume(throwing: $0) }
            guard let service = proxy as? any GuardServiceProtocol else {
                continuation.resume(throwing: GuardServiceError(.unreachable, "no proxy"))
                return
            }
            service.status { continuation.resume(returning: $0) }
        }
        return try GuardService.decode(GuardStatus.self, from: data)
    }

    /// Asks for something and returns why it was not done, if it was not.
    func failure(
        of request: (any GuardServiceProtocol, @escaping @Sendable ((any Error)?) -> Void) -> Void
    ) async -> GuardServiceError? {
        await withCheckedContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                continuation.resume(returning: GuardServiceError(received: error))
            }
            guard let service = proxy as? any GuardServiceProtocol else {
                continuation.resume(returning: GuardServiceError(.unreachable, "no proxy"))
                return
            }
            request(service) { error in
                continuation.resume(returning: error.map { GuardServiceError(received: $0) })
            }
        }
    }
}

/// The service with files of its own, without a guard behind it.
private final class ServiceFixture {
    let directory: TemporaryDirectory
    let gate: FakeGate
    let host: GuardServiceHost
    let context: GuardContext
    /// What the user was told without an app.
    let fallbacks: Recorder<LoggedEvent>
    private let endpoint: NSXPCListenerEndpoint
    private var apps: [FakeApp] = []

    var paths: GuardPaths {
        directory.paths
    }

    /// - Parameters:
    ///   - answerTime: So long that a test fails if it has to wait for it, unless
    ///     it says otherwise.
    ///   - consoleUser: Who is at the screen. By default whoever runs the tests,
    ///     as all apps belong to them.
    init(
        gate: FakeGate = FakeGate(), answerTime: TimeInterval = 600, limits: ConnectionLimits = ConnectionLimits(),
        consoleUser: uid_t? = geteuid()
    ) throws {
        let directory = try TemporaryDirectory()
        let listener = NSXPCListener.anonymous()
        let configuration = ConfigurationStore(url: directory.paths.configuration)
        let host = GuardServiceHost(
            listener: listener, paths: directory.paths, configuration: configuration, build: "2026.1224.2105",
            gate: gate, answerTime: answerTime, limits: limits, consoleUser: { consoleUser }
        )
        let fallbacks = Recorder<LoggedEvent>()
        context = GuardContext(paths: directory.paths, configuration: configuration, service: host) { fallbacks.add($0) }
        endpoint = listener.endpoint
        self.directory = directory
        self.gate = gate
        self.host = host
        self.fallbacks = fallbacks
        host.resume()
    }

    deinit {
        apps.forEach { $0.disconnect() }
        host.invalidate()
    }

    /// Waits until an app has got so many events and answered all of them.
    func hasSettled(_ app: FakeApp, after count: Int) async -> Bool {
        await eventually { app.events.values.count == count && host.busyPeerCount == 0 }
    }

    func connect(answer: FakeApp.Answer = .isNotified) async throws -> FakeApp {
        let app = FakeApp(endpoint: endpoint, answer: answer)
        apps.append(app)
        // The service gets to know the app with its first message.
        _ = try await app.status()
        return app
    }
}

private func event(
    _ number: Int = 1, outcome: LoggedEvent.Outcome = .stopped, herdrPane: String? = nil
) -> LoggedEvent {
    LoggedEvent(
        date: Date(timeIntervalSince1970: Double(number)), layer: .launch, outcome: outcome, reason: "many",
        commandLine: ["pkill", "-f", "a"], user: 501, workingDirectory: "/tmp", herdrPane: herdrPane,
        ancestors: ["/bin/zsh"], programs: ["/usr/bin/a": 2]
    )
}

private let credential = Data("a credential".utf8)

// MARK: - Requests

@Suite("What apps can ask for")
struct ServiceRequestTests {
    @Test("everybody gets to know the status")
    func status() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        let initial = try await app.status()
        #expect(initial.build == "2026.1224.2105")
        #expect(abs(initial.startDate.timeIntervalSinceNow) < 60)
        #expect(initial.configuration == GuardConfiguration())
        #expect(initial.configurationProblem == nil)
        #expect(initial.pausedUntil == nil)
        #expect(initial.nextKillAllowedUntil == nil)

        let end = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 600).rounded())
        try Pause(url: service.paths.pause).begin(until: end)
        try Pass(url: service.paths.pass).grant(until: end + 1)
        try service.paths.configuration.write(Data("{".utf8))
        let changed = try await app.status()
        #expect(changed.pausedUntil == end)
        #expect(changed.nextKillAllowedUntil == end + 1)
        #expect(changed.configurationProblem != nil)
    }

    @Test("with the password the next mass kill goes ahead, and only that one")
    func allowance() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        #expect(await app.failure { $0.allowNextKill(within: 60, authorization: credential, reply: $1) } == nil)
        #expect(service.gate.prompts.values == ["This lets one mass kill go ahead within 1 minute, or one kill of what is protected."])
        let end = try #require(try await app.status().nextKillAllowedUntil)
        #expect(50 ... 60 ~= end.timeIntervalSinceNow)
        #expect(service.context.pass.use())
        #expect(!service.context.pass.use())
    }

    @Test("with the password the guard pauses, and without one it resumes")
    func pausing() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        #expect(await app.failure { $0.pause(for: 900, authorization: credential, reply: $1) } == nil)
        #expect(service.gate.prompts.values == ["No kill is stopped for 15 minutes, not even of what is protected."])
        let end = try #require(service.context.pause.endDate())
        #expect(890 ... 900 ~= end.timeIntervalSinceNow)

        #expect(await app.failure { $0.resume(reply: $1) } == nil)
        #expect(service.context.pause.endDate() == nil)
        #expect(service.gate.prompts.values.count == 1)
    }

    @Test("with the password new settings apply")
    func settings() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        var settings = GuardConfiguration()
        settings.policy.programLimit = 9
        settings.signalMode = .enforce
        let data = try GuardService.encode(settings)
        #expect(await app.failure { $0.apply(data, authorization: credential, reply: $1) } == nil)
        #expect(service.gate.prompts.values == ["This changes the settings: stop other signals too; stop at 9 programs."])
        #expect(try await app.status().configuration == settings)
    }

    @Test("without the right password nothing changes, and the app gets to know why", arguments: [
        GuardServiceError(.cancelled, "The password was not entered."),
        GuardServiceError(.notAuthorized, "This needs the password of an administrator."),
    ])
    func refusal(error: GuardServiceError) async throws {
        let service = try ServiceFixture(gate: FakeGate { _ in throw error })
        let app = try await service.connect()
        let before = try await app.status()
        var settings = GuardConfiguration()
        settings.signalMode = .enforce
        let data = try GuardService.encode(settings)
        #expect(await app.failure { $0.allowNextKill(within: 60, authorization: credential, reply: $1) } == error)
        #expect(await app.failure { $0.pause(for: 60, authorization: credential, reply: $1) } == error)
        #expect(await app.failure { $0.apply(data, authorization: credential, reply: $1) } == error)
        #expect(try await app.status() == before)
        #expect(!FileManager.default.fileExists(atPath: service.paths.configuration.path))
    }

    @Test("the password is asked for again each time")
    func repetition() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        for _ in 0 ..< 2 {
            #expect(await app.failure { $0.allowNextKill(within: 60, authorization: credential, reply: $1) } == nil)
        }
        #expect(service.gate.prompts.values.count == 2)
    }

    @Test("times that are too short or too long are refused before anybody is asked", arguments: [Int.min, -1, 0, 3601, Int.max])
    func times(seconds: Int) async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        #expect(await app.failure { $0.allowNextKill(within: seconds, authorization: credential, reply: $1) }?.code == .invalidRequest)
        #expect(await app.failure { $0.pause(for: seconds, authorization: credential, reply: $1) }?.code == .invalidRequest)
        #expect(service.gate.prompts.values.isEmpty)
        #expect(service.context.pause.endDate() == nil)
        #expect(!service.context.pass.use())
    }

    @Test("settings that make no sense are refused before anybody is asked", arguments: [
        "", "{", "[]", #"{"policy": {"programLimit": -1}}"#, #"{"policy": {"agentSessionLimit": -1}}"#,
        #"{"policy": {"windowSeconds": -0.5}}"#, #"{"policy": {"programLimit": "many"}}"#, #"{"signalMode": "sleep"}"#,
        #"{"policy": {"programLimit": 1e99}}"#,
    ])
    func invalidSettings(text: String) async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        #expect(await app.failure { $0.apply(Data(text.utf8), authorization: credential, reply: $1) }?.code == .invalidRequest)
        #expect(service.gate.prompts.values.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: service.paths.configuration.path))
    }

    @Test("settings that are huge or deep are refused, and the service goes on")
    func hugeSettings() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        let deep = Data(repeating: UInt8(ascii: "["), count: 90000)
        let huge = Data(#"{"other": ""#.utf8) + Data(repeating: UInt8(ascii: "a"), count: 5_000_000) + Data(#""}"#.utf8)
        for data in [deep, huge] {
            #expect(await app.failure { $0.apply(data, authorization: credential, reply: $1) }?.code == .invalidRequest)
        }
        #expect(service.gate.prompts.values.isEmpty)
        #expect(try await app.status().configuration == GuardConfiguration())
    }

    @Test("a broken file is not replaced, and nobody is asked for a password in vain")
    func brokenFile() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        let text = Data(#"{"policy": {"programLimit": 9}"#.utf8)
        try service.paths.configuration.write(text)
        let data = try GuardService.encode(GuardConfiguration())
        #expect(await app.failure { $0.apply(data, authorization: credential, reply: $1) }?.code == .failed)
        #expect(service.gate.prompts.values.isEmpty)
        #expect(try Data(contentsOf: service.paths.configuration) == text)
    }

    @Test("a file that breaks while the password is entered is not replaced either")
    func fileThatBreaks() async throws {
        let text = Data("{".utf8)
        let directory = try TemporaryDirectory()
        let paths = directory.paths
        let configuration = ConfigurationStore(url: paths.configuration)
        let gate = FakeGate { _ in try paths.configuration.write(text) }
        let handler = GuardRequestHandler(paths: paths, configuration: configuration, build: "", gate: gate)
        let data = try GuardService.encode(GuardConfiguration())
        let error: GuardServiceError? = await withCheckedContinuation { continuation in
            handler.apply(data, authorization: credential, from: RequestOrigin()) { error in
                continuation.resume(returning: error.map { GuardServiceError(received: $0) })
            }
        }
        #expect(error?.code == .failed)
        #expect(try Data(contentsOf: paths.configuration) == text)
    }

    @Test("settings that somebody else changes while the password is entered stay as they are then")
    func settingsThatChange() async throws {
        let directory = try TemporaryDirectory()
        let paths = directory.paths
        let gate = FakeGate { _ in
            // As the command line does it.
            try ConfigurationStore(url: paths.configuration).update { $0.policy.programLimit = 3 }
        }
        let handler = GuardRequestHandler(
            paths: paths, configuration: ConfigurationStore(url: paths.configuration), build: "", gate: gate
        )
        var settings = GuardConfiguration()
        settings.signalMode = .enforce
        let data = try GuardService.encode(settings)
        let error: GuardServiceError? = await withCheckedContinuation { continuation in
            handler.apply(data, authorization: credential, from: RequestOrigin()) { error in
                continuation.resume(returning: error.map { GuardServiceError(received: $0) })
            }
        }
        #expect(error?.code == .failed)
        #expect(error?.explanation.contains("have changed") == true)
        let current = ConfigurationStore(url: paths.configuration).current
        #expect(current.policy.programLimit == 3)
        #expect(current.signalMode == .observe)
    }

    @Test("when the app goes away its request comes to nothing, and others need not wait")
    func appThatGoesAway() async throws {
        let (firstDialog, secondDialog) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let otherCredential = Data("another credential".utf8)
        let service = try ServiceFixture(gate: FakeGate { authorization in
            (authorization == credential ? firstDialog : secondDialog).wait()
        })
        let app = try await service.connect()
        let other = try await service.connect()
        let first = Task { await app.failure { $0.allowNextKill(within: 60, authorization: credential, reply: $1) } }
        #expect(await eventually { service.gate.prompts.values.count == 1 })
        app.disconnect()
        _ = await first.value
        #expect(await eventually { service.host.peerCount == 1 })

        // The old dialog is still open, and the next request gets its own.
        let second = Task { await other.failure { $0.pause(for: 60, authorization: otherCredential, reply: $1) } }
        #expect(await eventually { service.gate.prompts.values.count == 2 })
        firstDialog.signal()
        // The end of the old one does not make room for a third.
        try await Task.sleep(for: .milliseconds(300))
        #expect(await other.failure { $0.pause(for: 60, authorization: otherCredential, reply: $1) }?.code == .busy)
        secondDialog.signal()
        #expect(await second.value == nil)
        #expect(service.context.pause.endDate() != nil)
        #expect(service.context.pass.endDate() == nil)
    }

    @Test("the right password writes nothing once the app is gone")
    func lateDialog() async throws {
        let directory = try TemporaryDirectory()
        let paths = directory.paths
        let dialog = DispatchSemaphore(value: 0)
        let handler = GuardRequestHandler(
            paths: paths, configuration: ConfigurationStore(url: paths.configuration), build: "", gate: FakeGate { _ in dialog.wait() }
        )
        let origin = RequestOrigin()
        let error: GuardServiceError? = await withCheckedContinuation { continuation in
            handler.allowNextKill(within: 60, authorization: credential, from: origin) { error in
                continuation.resume(returning: error.map { GuardServiceError(received: $0) })
            }
            handler.originHasGone(origin)
            dialog.signal()
        }
        #expect(error?.code == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: paths.pass.path))
    }

    @Test("whoever connects again and again does not get any number of dialogs")
    func dialogLimit() async throws {
        let directory = try TemporaryDirectory()
        let paths = directory.paths
        let dialog = DispatchSemaphore(value: 0)
        let gate = FakeGate { _ in dialog.wait() }
        let handler = GuardRequestHandler(
            paths: paths, configuration: ConfigurationStore(url: paths.configuration), build: "", gate: gate
        )
        let codes = Recorder<GuardServiceError.Code?>()
        func ask() -> RequestOrigin {
            let origin = RequestOrigin()
            handler.allowNextKill(within: 60, authorization: credential, from: origin) { error in
                codes.add(error.map { GuardServiceError(received: $0).code })
            }
            return origin
        }
        for _ in 0 ..< GuardRequestHandler.dialogLimit {
            handler.originHasGone(ask())
        }
        #expect(codes.values.isEmpty)
        _ = ask()
        #expect(codes.values == [.busy])

        for _ in 0 ..< GuardRequestHandler.dialogLimit {
            dialog.signal()
        }
        #expect(await eventually { codes.values.count == GuardRequestHandler.dialogLimit + 1 })
        #expect(codes.values.dropFirst().allSatisfy { $0 == .cancelled })
        // Now that they are closed there is room again.
        dialog.signal()
        _ = ask()
        #expect(await eventually { codes.values.count == GuardRequestHandler.dialogLimit + 2 })
        #expect(codes.values.last == .some(nil))
        #expect(Pass(url: paths.pass).endDate() != nil)
    }

    @Test("while the password dialog is open the status is answered, and nobody can open a second one")
    func openDialog() async throws {
        let dialog = DispatchSemaphore(value: 0)
        let service = try ServiceFixture(gate: FakeGate { _ in dialog.wait() })
        let app = try await service.connect()
        let other = try await service.connect()
        let first = Task { await app.failure { $0.allowNextKill(within: 60, authorization: credential, reply: $1) } }
        #expect(await eventually { service.gate.prompts.values.count == 1 })
        #expect(try await app.status().nextKillAllowedUntil == nil)
        #expect(await other.failure { $0.pause(for: 60, authorization: credential, reply: $1) }?.code == .busy)
        #expect(service.gate.prompts.values.count == 1)

        dialog.signal()
        #expect(await first.value == nil)
        #expect(try await app.status().nextKillAllowedUntil != nil)
        // The next request gets a dialog of its own.
        dialog.signal()
        #expect(await other.failure { $0.pause(for: 60, authorization: credential, reply: $1) } == nil)
    }

    @Test("something that is no authorization at all is refused", arguments: [0, 12, 31, 33, 1_000_000])
    func noAuthorization(size: Int) {
        // This ends before the system is asked for anything.
        let error = #expect(throws: GuardServiceError.self) {
            try AuthorizationGate().verify(Data(repeating: 1, count: size), prompt: "", allowsInteraction: false)
        }
        #expect(error?.code == .notAuthorized)
    }

    @Test("the right is registered before the first app connects")
    func registration() throws {
        #expect(try ServiceFixture().gate.registrations.values.count == 1)
    }

    @Test("an error of the connection is told apart from one of the service")
    func unreachable() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        app.disconnect()
        #expect(await app.failure { $0.resume(reply: $1) }?.code == .unreachable)
    }
}

// MARK: - Connections

@Suite("Connections")
struct ServiceConnectionTests {
    @Test("a user can only have so many, and gets another one when one has ended")
    func limit() async throws {
        let service = try ServiceFixture(limits: ConnectionLimits(perUser: 2, total: 10))
        let first = try await service.connect()
        let second = try await service.connect()
        let third = try? await service.connect()
        #expect(third == nil)
        #expect(service.host.peerCount == 2)
        // The others do not suffer.
        _ = try await second.status()

        first.disconnect()
        #expect(await eventually { service.host.peerCount == 1 })
        _ = try await service.connect()
    }

    @Test("a user who has all they can get does not keep others away")
    func severalUsers() {
        let limits = ConnectionLimits(perUser: 2, total: 5)
        #expect(limits.allowsConnection(of: 501, besides: []))
        #expect(limits.allowsConnection(of: 501, besides: [501, 502, 502]))
        #expect(!limits.allowsConnection(of: 501, besides: [501, 501]))
        #expect(limits.allowsConnection(of: 502, besides: [501, 501]))
        #expect(!limits.allowsConnection(of: 504, besides: [501, 501, 502, 502, 503]))
        // What really applies leaves room for others too.
        let standard = ConnectionLimits()
        #expect(standard.allowsConnection(of: 502, besides: Array(repeating: 501, count: standard.perUser)))
    }
}

// MARK: - Events

@Suite("Telling the user")
struct ServiceEventTests {
    @Test("an app that notifies the user is enough")
    func app() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect(answer: .isNotified)
        service.context.report(event(), source: 100)
        #expect(await eventually { app.events.values == [.init(event: event(), shouldNotify: true)] })
        // Its answer comes before the one to the next question.
        _ = try await app.status()
        #expect(service.fallbacks.values.isEmpty)
    }

    @Test("without an app the guard does it at once")
    func noApp() async throws {
        let service = try ServiceFixture()
        service.context.report(event(), source: 100)
        #expect(await eventually { service.fallbacks.values == [event()] })
    }

    @Test("when no app will do it, the guard does it at once")
    func refusal() async throws {
        let service = try ServiceFixture()
        _ = try await service.connect(answer: .isNotNotified)
        _ = try await service.connect(answer: .isNotNotified)
        service.context.report(event(), source: 100)
        #expect(await eventually { service.fallbacks.values == [event()] })
    }

    @Test("an app that hangs has some time, then the guard does it, and nothing else waits")
    func hangingApp() async throws {
        let service = try ServiceFixture(answerTime: 0.5)
        let app = try await service.connect(answer: .nothing)
        let other = try await service.connect(answer: .isNotNotified)
        let start = ContinuousClock.now
        service.context.report(event(1), source: 100)
        #expect(await eventually { app.events.values.count == 1 && other.events.values.count == 1 })
        #expect(EventLogReader(url: service.paths.log).events() == [event(1)])
        _ = try await other.status()
        #expect(await eventually { service.fallbacks.values == [event(1)] })
        #expect(start.duration(to: .now) >= .milliseconds(500))
    }

    @Test("an app that has not answered gets nothing more and is not waited for, and hears about it when it answers")
    func unansweredEvent() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect(answer: .nothing)
        service.context.report(event(1), source: 100)
        #expect(await eventually { app.events.values.count == 1 })
        for number in 2 ... 50 {
            service.context.report(event(number), source: ProcessIdentifier(rawValue: Int32(number)))
        }
        // The answer time is long, so nobody has waited for these.
        #expect(await eventually { service.fallbacks.values.count == 49 })
        // A change of the status is kept back too, but whoever asks gets it.
        try Pause(url: service.paths.pause).begin(until: Date(timeIntervalSinceNow: 600))
        let status = try await app.status()
        #expect(status.pausedUntil != nil)
        #expect(app.events.values.count == 1)
        #expect(app.statuses.values.isEmpty)

        app.answerPending()
        // One is enough: the log has the rest.
        #expect(await eventually { app.statuses.values == [status] })
        #expect(EventLogReader(url: service.paths.log).events().count == 50)
        service.context.report(event(51), source: 1000)
        #expect(await eventually { app.events.values.map(\.event) == [event(1), event(51)] })
        #expect(app.statuses.values.count == 1)
    }

    @Test("an app that has missed nothing gets no status when it answers")
    func answerInTime() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        for number in 1 ... 3 {
            service.context.report(event(number), source: 100)
            #expect(await service.hasSettled(app, after: number))
        }
        _ = try await app.status()
        #expect(app.statuses.values.isEmpty)
    }

    @Test("an app of somebody who is not at the screen gets events, but cannot say that the user knows", arguments: [
        geteuid() + 1, nil,
    ] as [uid_t?])
    func otherUser(consoleUser: uid_t?) async throws {
        let service = try ServiceFixture(consoleUser: consoleUser)
        let app = try await service.connect(answer: .isNotified)
        service.context.report(event(), source: 100)
        #expect(await eventually { service.fallbacks.values == [event()] })
        #expect(await eventually { app.events.values == [.init(event: event(), shouldNotify: false)] })
    }

    @Test("nobody waits for an app that goes away")
    func disconnection() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect(answer: .nothing)
        service.context.report(event(), source: 100)
        #expect(await eventually { app.events.values.count == 1 })
        #expect(service.fallbacks.values.isEmpty)
        app.disconnect()
        #expect(await eventually { service.fallbacks.values == [event()] })
        #expect(await eventually { service.host.peerCount == 0 })
    }

    @Test("every app hears about it, and one that notifies the user is enough")
    func severalApps() async throws {
        let service = try ServiceFixture(answerTime: 0.5)
        let apps = [
            try await service.connect(answer: .isNotNotified), try await service.connect(answer: .nothing),
            try await service.connect(answer: .isNotified),
        ]
        service.context.report(event(), source: 100)
        for app in apps {
            #expect(await eventually { app.events.values.count == 1 })
        }
        try await Task.sleep(for: .seconds(1))
        #expect(service.fallbacks.values.isEmpty)
    }

    @Test("a source is worth one notification, whoever shows it")
    func limit() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect(answer: .isNotNotified)
        service.context.report(event(1), source: 100)
        #expect(await service.hasSettled(app, after: 1))
        service.context.report(event(2), source: 100)
        #expect(await service.hasSettled(app, after: 2))
        service.context.report(event(3, herdrPane: "w1:p1"), source: 100)
        #expect(await service.hasSettled(app, after: 3))
        service.context.report(event(4, herdrPane: "w1:p1"), source: 200)
        #expect(await service.hasSettled(app, after: 4))
        #expect(app.events.values.map(\.shouldNotify) == [true, false, true, false])
        #expect(await eventually { service.fallbacks.values.count == 2 })
        app.disconnect()
        #expect(await eventually { service.host.peerCount == 0 })
        // The guard keeps to it too.
        service.context.report(event(5), source: 100)
        service.context.report(event(6), source: 300)
        #expect(await eventually { service.fallbacks.values.count == 3 })
        #expect(service.fallbacks.values.map(\.date.timeIntervalSince1970).sorted() == [1, 3, 6])
    }

    @Test("apps also get what was not stopped, but nobody is notified", arguments: [
        LoggedEvent.Outcome.observed, .allowed, .paused,
    ])
    func otherOutcomes(outcome: LoggedEvent.Outcome) async throws {
        let service = try ServiceFixture()
        let app = try await service.connect(answer: .isNotNotified)
        service.context.report(event(1, outcome: outcome), source: 100)
        #expect(await service.hasSettled(app, after: 1))
        // It does not count for the limit.
        service.context.report(event(2), source: 100)
        #expect(await eventually { service.fallbacks.values == [event(2)] })
        #expect(app.events.values.map(\.shouldNotify) == [false, true])
    }
}

// MARK: - Status

@Suite("Changes of the status")
struct ServiceStatusTests {
    @Test("apps hear about what the command line does, once for each change")
    func files() async throws {
        let service = try ServiceFixture()
        let apps = [try await service.connect(), try await service.connect()]
        // As another process does it. None of the directories exists so far.
        let store = ConfigurationStore(url: service.paths.configuration)
        try store.update { $0.signalMode = .enforce }
        for app in apps {
            #expect(await eventually { app.statuses.values.count == 1 })
        }
        // The same again is no change.
        try store.update { $0.signalMode = .enforce }
        try Pause(url: service.paths.pause).begin(until: Date(timeIntervalSinceNow: 600))
        for app in apps {
            #expect(await eventually { app.statuses.values.count == 2 })
        }
        try Pause(url: service.paths.pause).end()
        for app in apps {
            #expect(await eventually { app.statuses.values.count == 3 })
            #expect(app.statuses.values.map(\.configuration.signalMode) == [.enforce, .enforce, .enforce])
            #expect(app.statuses.values.map { $0.pausedUntil != nil } == [false, true, false])
        }
    }

    @Test("apps hear about settings that are written in place, also after the file was replaced")
    func inPlace() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        let url = service.paths.configuration
        func arrives(_ limit: Int) async -> Bool {
            await eventually { app.statuses.values.last?.configuration.policy.programLimit == limit }
        }
        let store = ConfigurationStore(url: url)
        try store.update { $0.policy.programLimit = 6 }
        #expect(await arrives(6))
        try writeInPlace(#"{"policy": {"programLimit": 7}}"#, to: url)
        #expect(await arrives(7))
        try store.update { $0.policy.programLimit = 8 }
        #expect(await arrives(8))
        try writeInPlace(#"{"policy": {"programLimit": 9}}"#, to: url)
        #expect(await arrives(9))
        try FileManager.default.removeItem(at: url)
        #expect(await arrives(5))
        try store.update { $0.policy.programLimit = 10 }
        #expect(await arrives(10))
        try writeInPlace(#"{"policy": {"programLimit": 11}}"#, to: url)
        #expect(await arrives(11))
    }

    @Test("a status that an app asks for and one that it is told can be put in order")
    func revisions() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        let first = try await app.status()
        let store = ConfigurationStore(url: service.paths.configuration)
        try store.update { $0.policy.programLimit = 6 }
        let second = try await app.status()
        #expect(second.configuration.policy.programLimit == 6)
        #expect(second.revision > first.revision)
        #expect(await eventually { app.statuses.values == [second] })
        try store.update { $0.policy.programLimit = 7 }
        #expect(await eventually { app.statuses.values.count == 2 })
        let last = try #require(app.statuses.values.last)
        #expect(last.revision > second.revision)
    }

    @Test("apps hear when a permission is used up")
    func use() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        #expect(await app.failure { $0.allowNextKill(within: 60, authorization: credential, reply: $1) } == nil)
        #expect(await eventually { app.statuses.values.last?.nextKillAllowedUntil != nil })
        #expect(service.context.pass.use())
        #expect(await eventually { app.statuses.values.last.map { $0.nextKillAllowedUntil == nil } == true })
    }

    @Test("apps hear when a pause or a permission runs out by itself")
    func expiry() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        let end = Date(timeIntervalSinceNow: 2)
        try Pause(url: service.paths.pause).begin(until: end)
        try Pass(url: service.paths.pass).grant(until: end + 3)
        #expect(await eventually { app.statuses.values.last.map { $0.pausedUntil == nil && $0.nextKillAllowedUntil != nil } == true })
        #expect(await eventually { app.statuses.values.last.map { $0.nextKillAllowedUntil == nil } == true })
        #expect(app.statuses.values.contains { $0.pausedUntil != nil })
    }

    @Test("directories that are removed and made again are still watched")
    func replacedDirectory() async throws {
        let service = try ServiceFixture()
        let app = try await service.connect()
        for count in [1, 3] {
            try Pause(url: service.paths.pause).begin(until: Date(timeIntervalSinceNow: 600))
            #expect(await eventually { app.statuses.values.count == count })
            try FileManager.default.removeItem(at: service.paths.pause.deletingLastPathComponent())
            #expect(await eventually { app.statuses.values.count == count + 1 })
        }
    }

    @Test("an app that connects after all others have gone hears everything too")
    func reconnection() async throws {
        let service = try ServiceFixture()
        let first = try await service.connect()
        first.disconnect()
        #expect(await eventually { service.host.peerCount == 0 })
        try Pause(url: service.paths.pause).begin(until: Date(timeIntervalSinceNow: 600))
        let second = try await service.connect()
        #expect(try await second.status().pausedUntil != nil)
        try Pause(url: service.paths.pause).end()
        #expect(await eventually { second.statuses.values.map(\.pausedUntil) == [nil] })
        #expect(first.statuses.values.isEmpty)
    }
}
