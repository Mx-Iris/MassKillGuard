import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardCore
import MassKillGuardInterface
import Testing
import TestingSupport

@Suite("The settings window")
@MainActor
struct SettingsModelTests {
    /// The settings of a guard without any connection.
    private struct Fixture {
        let guardModel: GuardModel
        let settings: SettingsModel

        @MainActor
        init(_ policy: KillPolicy = KillPolicy(), mode: GuardConfiguration.SignalMode = .observe, activation: ExtensionActivation? = nil) {
            let guardModel = GuardModel(connection: GuardConnection(), eventStore: EventStore(url: URL(filePath: "/nowhere")))
            self.guardModel = guardModel
            let activation = activation ?? ExtensionActivation(bundledVersion: nil)
            settings = SettingsModel(guardModel: guardModel) { activation }
            change(to: policy, mode: mode)
        }

        /// Gives the extension other settings, whoever has changed them.
        @MainActor
        func change(to policy: KillPolicy, mode: GuardConfiguration.SignalMode = .observe, pendingRequest: GuardRequest? = nil) {
            var status = GuardStatus.fixture(mode: mode)
            status.configuration.policy = policy
            guardModel.show(status, pendingRequest: pendingRequest)
        }
    }

    /// A model that is connected to an extension.
    private func connect(to fake: FakeExtension) async throws -> (ModelFixture, SettingsModel) {
        let fixture = try ModelFixture(open: fake.connection)
        fixture.model.start()
        #expect(await eventually { fixture.model.state != nil })
        return (fixture, SettingsModel(guardModel: fixture.model) { ExtensionActivation(bundledVersion: nil) })
    }

    @Test("it shows the settings that apply")
    func texts() {
        let settings = Fixture(KillPolicy(windowSeconds: 0.5, protectedCommands: [["herdr", "server"], ["my program", "run"]]), mode: .enforce).settings
        #expect(settings.signalMode == .enforce)
        #expect(SettingsModel.Field.allCases.map { settings[$0] } == [
            "5", "2", "0.5", "agy, claude, codex", "herdr server, 'my program' run",
        ])
        #expect(Fixture(KillPolicy(windowSeconds: 2)).settings[.windowSeconds] == "2")
        #expect(settings.notice == nil)
        #expect(!settings.isEdited)
        #expect(!settings.canApply)
        #expect(!settings.canRevert)
    }

    @Test("as long as nothing was edited, it follows the settings, whoever changes them")
    func following() {
        let fixture = Fixture()
        fixture.change(to: KillPolicy(programLimit: 8), mode: .enforce)
        #expect(fixture.settings[.programLimit] == "8")
        #expect(fixture.settings.signalMode == .enforce)
        #expect(fixture.settings.notice == nil)
        #expect(!fixture.settings.isEdited)
    }

    @Test("only what makes a difference can be applied, and what is reverted follows again")
    func editing() {
        let fixture = Fixture()
        let settings = fixture.settings
        settings[.programLimit] = "7"
        #expect(settings.canApply)
        #expect(settings.canRevert)
        settings[.programLimit] = "5"
        #expect(!settings.isEdited)
        #expect(!settings.canApply)

        // The same number, only written in another way.
        settings[.programLimit] = "05"
        #expect(settings.canRevert)
        #expect(!settings.canApply)
        settings.signalMode = .enforce
        #expect(settings.canApply)

        settings.revert()
        #expect(settings[.programLimit] == "5")
        #expect(settings.signalMode == .observe)
        fixture.change(to: KillPolicy(programLimit: 8))
        #expect(settings[.programLimit] == "8")
        #expect(settings.notice == nil)
    }

    @Test("a value that makes no sense is found in its own field, and cannot be applied", arguments: [
        (SettingsModel.Field.programLimit, "-1", "A limit cannot be negative."),
        (.agentSessionLimit, "-2", "A limit cannot be negative."),
        (.windowSeconds, "-0.5", "The time in which signals count together cannot be negative."),
        (.programLimit, "", "This has to be a whole number. 0 means no limit."),
        (.programLimit, "1.5", "This has to be a whole number. 0 means no limit."),
        (.agentSessionLimit, "two", "This has to be a whole number. 0 means no limit."),
        (.windowSeconds, "1,5", "This has to be a number like 1 or 0.5."),
        (.windowSeconds, "nan", "This has to be a number like 1 or 0.5."),
        (.windowSeconds, "1e999", "This has to be a number like 1 or 0.5."),
        (.agentProgramNames, "claude, 'codex", "A quotation mark is missing."),
        (.protectedCommands, "herdr \"server", "A quotation mark is missing."),
    ])
    func problems(field: SettingsModel.Field, text: String, explanation: String) {
        let settings = Fixture().settings
        // Something else that would be worth applying.
        settings.signalMode = .enforce
        settings[field] = text
        #expect(settings[field] == text)
        #expect(settings.problem(of: field) == explanation)
        for other in SettingsModel.Field.allCases where other != field {
            #expect(settings.problem(of: other) == nil)
        }
        #expect(!settings.canApply)
        #expect(settings.canRevert)
    }

    @Test("values at the edge are fine", arguments: [
        (SettingsModel.Field.programLimit, "0"), (.agentSessionLimit, " 3 "), (.windowSeconds, "0"),
        (.agentProgramNames, ""), (.protectedCommands, ""),
    ])
    func edges(field: SettingsModel.Field, text: String) {
        let settings = Fixture().settings
        settings[field] = text
        #expect(settings.problem(of: field) == nil)
        #expect(settings.canApply)
    }

    @Test("when somebody else changes something, it shows, and what was entered stays")
    func changeElsewhere() {
        let fixture = Fixture()
        let settings = fixture.settings
        settings[.programLimit] = "7"
        fixture.change(to: KillPolicy(windowSeconds: 3), mode: .enforce)
        #expect(settings[.programLimit] == "7")
        #expect(settings[.windowSeconds] == "3")
        #expect(settings.signalMode == .enforce)
        guard case .changedElsewhere(let explanation) = settings.notice else {
            Issue.record("nobody hears of it: \(String(describing: settings.notice))")
            return
        }
        #expect(explanation.contains("What you have not edited shows the new values."))
        #expect(settings.canApply)

        settings.revert()
        #expect(settings.notice == nil)
        #expect(settings[.programLimit] == "5")
    }

    @Test("when somebody else changes the same setting, it says to what")
    func conflict() {
        let fixture = Fixture()
        let settings = fixture.settings
        settings[.programLimit] = "7"
        fixture.change(to: KillPolicy(programLimit: 9))
        #expect(settings[.programLimit] == "7")
        guard case .changedElsewhere(let explanation) = settings.notice else {
            Issue.record("nobody hears of it: \(String(describing: settings.notice))")
            return
        }
        #expect(explanation.contains("The number of programs is now “9”."))
        // Somebody else has done just that.
        fixture.change(to: KillPolicy(programLimit: 7))
        #expect(settings.notice == nil)
        #expect(!settings.canApply)
    }

    @Test("a broken file is explained, and nothing can replace it")
    func brokenFile() {
        let fixture = Fixture()
        let settings = fixture.settings
        settings[.programLimit] = "7"
        fixture.guardModel.show(.fixture(problem: "Configuration.json cannot be understood."))
        #expect(settings.notice == .invalidFile(reason: "Configuration.json cannot be understood."))
        #expect(settings.hasSettings)
        #expect(!settings.isEditable)
        #expect(!settings.canApply)
        // Somebody has repaired it.
        fixture.change(to: KillPolicy())
        #expect(settings.canApply)
        #expect(settings[.programLimit] == "7")
    }

    @Test("while the extension is away there is nothing to edit, and after that everything is as before")
    func notRunning() {
        let fixture = Fixture()
        let settings = fixture.settings
        settings[.programLimit] = "7"
        fixture.guardModel.show(nil)
        #expect(settings.notice == .notRunning(isConnecting: false))
        #expect(!settings.hasSettings)
        #expect(!settings.isEditable)
        #expect(!settings.canApply)
        settings[.agentSessionLimit] = "9"
        fixture.change(to: KillPolicy())
        #expect(settings[.programLimit] == "7")
        #expect(settings[.agentSessionLimit] == "2")
        #expect(settings.canApply)
    }

    @Test("before the first answer it does not claim that nothing runs")
    func connecting() {
        let guardModel = GuardModel(connection: GuardConnection(), eventStore: EventStore(url: URL(filePath: "/nowhere")))
        let settings = SettingsModel(guardModel: guardModel) { ExtensionActivation(bundledVersion: nil) }
        #expect(settings.notice == .notRunning(isConnecting: true))
    }

    @Test("with the right password the settings change, and only those that were edited")
    func applying() async throws {
        // Two of these commands would not be the same if they were read from the text.
        var status = GuardStatus.fixture(mode: .observe)
        status.configuration.policy.protectedCommands = [[], ["tmux"], []]
        let fake = FakeExtension(status: status)
        let (fixture, settings) = try await connect(to: fake)
        settings[.windowSeconds] = " 0.5 "
        settings[.agentProgramNames] = "claude, my agent"
        let isDone = try await settings.apply()
        #expect(isDone)
        var expectation = status.configuration
        expectation.policy.windowSeconds = 0.5
        expectation.policy.agentProgramNames = ["claude", "my agent"]
        #expect(fake.requests.values == [.apply(expectation, authorization: Data([1]))])
        #expect(settings[.windowSeconds] == "0.5")
        #expect(!settings.isEdited)
        #expect(settings.notice == nil)
        #expect(fixture.model.status?.configuration == expectation)
    }

    @Test("without the password everything that was entered is still there", arguments: [
        GuardServiceError(.cancelled, "The password was not entered."), GuardServiceError(.failed, "The disk is full."),
    ])
    func notApplying(failure: GuardServiceError) async throws {
        let fake = FakeExtension()
        let (fixture, settings) = try await connect(to: fake)
        settings[.programLimit] = "7"
        fake.askForPassword()
        let request = Task { () async -> GuardServiceError? in
            do throws(GuardServiceError) {
                let isDone = try await settings.apply()
                #expect(!isDone)
                return nil
            } catch {
                return error
            }
        }
        #expect(await eventually { fake.requests.values.count == 1 })
        #expect(settings.isApplying)
        #expect(!settings.isEditable)
        #expect(!settings.canApply)
        #expect(!settings.canRevert)
        fake.finishRequests(with: failure)
        #expect(await request.value == (failure.code == .cancelled ? nil : failure))
        #expect(settings[.programLimit] == "7")
        #expect(settings.canApply)
        #expect(settings.notice == nil)
        #expect(fixture.model.status?.configuration == GuardStatus.fixture().configuration)
    }

    @Test("while another request waits for the password, nothing can be applied, but edited")
    func otherRequest() {
        let fixture = Fixture()
        fixture.change(to: KillPolicy(), pendingRequest: .allowNextKill)
        fixture.settings[.programLimit] = "7"
        #expect(fixture.settings.isEditable)
        #expect(!fixture.settings.isApplying)
        #expect(!fixture.settings.canApply)
    }

    @Test("the own change is no change of somebody else, even if it shows before the reply")
    func ownChange() {
        let fixture = Fixture()
        let settings = fixture.settings
        settings[.programLimit] = "07"
        var configuration = GuardConfiguration()
        configuration.policy.programLimit = 7
        fixture.change(to: configuration.policy, pendingRequest: .apply(configuration))
        #expect(settings.notice == nil)
    }

    @Test("only a copy of the app that has an extension can remove it, and only once")
    func removal() {
        #expect(!Fixture().settings.canRemoveExtension)
        var activation = ExtensionActivation(bundledVersion: ExtensionVersion("1"))
        activation.activationHasFinished(needsRestart: false)
        #expect(Fixture(activation: activation).settings.canRemoveExtension)
        activation.removalHasBegun()
        #expect(!Fixture(activation: activation).settings.canRemoveExtension)
        #expect(Fixture(activation: activation).settings.isRemovingExtension)
        _ = activation.removalHasFinished(needsRestart: false)
        #expect(!Fixture(activation: activation).settings.canRemoveExtension)
        #expect(!Fixture(activation: activation).settings.isRemovingExtension)
    }
}
