import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardCore
import MassKillGuardInterface
import System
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

    // MARK: - Protected apps

    @Test("the protected apps are shown by name, and follow the settings until they are edited")
    func protectedApps() {
        let xcode = ProtectedApp(path: "/Nowhere/Xcode.app")
        let chrome = ProtectedApp(path: "/Nowhere/Google Chrome.app", scope: .allProcesses)
        let (firstMail, secondMail) = (ProtectedApp(path: "/Nowhere/1/Mail.app"), ProtectedApp(path: "/Nowhere/2/Mail.app"))
        let fixture = Fixture(KillPolicy(protectedApps: [xcode, secondMail, chrome, firstMail]))
        let settings = fixture.settings
        #expect(settings.protectedApps == [chrome, firstMail, secondMail, xcode])
        #expect(!settings.isEdited)

        fixture.change(to: KillPolicy(protectedApps: [xcode]))
        #expect(settings.protectedApps == [xcode])
        // Something else that is edited does not stop that.
        settings[.programLimit] = "7"
        fixture.change(to: KillPolicy(protectedApps: [chrome]))
        #expect(settings.protectedApps == [chrome])
        #expect(settings.canApply)
        settings.revert()

        fixture.guardModel.show(nil)
        settings.protectedApps = [xcode]
        #expect(settings.protectedApps.isEmpty)
        #expect(!settings.isEdited)
    }

    @Test("apps that were added, removed or changed can be reverted, and what is as before is no change")
    func editingProtectedApps() throws {
        let directory = try AppDirectory("Added.app/Contents/MacOS")
        let (xcode, mail) = (ProtectedApp(path: "/Nowhere/Xcode.app"), ProtectedApp(path: "/Nowhere/Mail.app"))
        let settings = Fixture(KillPolicy(protectedApps: [xcode, mail])).settings
        let changes: [(change: () -> Void, result: [ProtectedApp])] = [
            (
                { #expect(settings.addProtectedApps(at: [directory.url("Added.app")]).isEmpty) },
                [ProtectedApp(path: directory.path.appending("Added.app")), mail, xcode]
            ),
            ({ settings.removeProtectedApps([xcode]) }, [mail]),
            ({ settings.setScope(.allProcesses, of: mail) }, [ProtectedApp(path: mail.path, scope: .allProcesses), xcode]),
        ]
        for (change, result) in changes {
            change()
            #expect(settings.protectedApps == result)
            #expect(settings.isEdited)
            #expect(settings.canApply)
            #expect(settings.canRevert)
            settings.revert()
            #expect(settings.protectedApps == [mail, xcode])
            #expect(!settings.isEdited)
        }

        settings.setScope(.allProcesses, of: mail)
        settings.setScope(.mainProcess, of: mail)
        #expect(!settings.isEdited)
        settings.removeProtectedApps([mail])
        settings.protectedApps.append(mail)
        #expect(!settings.isEdited)
        #expect(!settings.canApply)
        // Not in the list.
        settings.setScope(.allProcesses, of: ProtectedApp(path: "/Nowhere/Other.app"))
        settings.removeProtectedApps([ProtectedApp(path: "/Nowhere/Other.app")])
        #expect(!settings.isEdited)
    }

    @Test("neither the order of the apps nor how the path of a system app is written makes a difference")
    func sameProtectedApps() {
        let xcode = ProtectedApp(path: "/Nowhere/Xcode.app")
        let apps = ["/System/Cryptexes", "/System/Volumes/Preboot/Cryptexes"].map { start in
            ProtectedApp(path: FilePath("\(start)/App/System/Applications/Safari.app"))
        }
        let fixture = Fixture(KillPolicy(protectedApps: [xcode, apps[0]]))
        let settings = fixture.settings
        settings.protectedApps = [apps[1], xcode]
        #expect(!settings.isEdited)
        #expect(settings.protectedApps == [apps[0], xcode])

        // Somebody else turns the list around, and later does what the user did.
        settings.protectedApps = [apps[0]]
        fixture.change(to: KillPolicy(protectedApps: [apps[0], xcode]))
        #expect(settings.notice == nil)
        #expect(settings.canApply)
        fixture.change(to: KillPolicy(protectedApps: [apps[1]]))
        #expect(settings.notice == nil)
        #expect(!settings.isEdited)
        #expect(!settings.canApply)
    }

    @Test("an app that is added twice is in the list once, with the scope that it had")
    func addingTwice() throws {
        let directory = try AppDirectory("Real.app/Contents/MacOS")
        try directory.link("Link.app", to: "Real.app")
        let path = directory.path.appending("Real.app")
        let settings = Fixture().settings
        #expect(settings.addProtectedApps(at: [directory.url("Real.app"), directory.url("Link.app")]).isEmpty)
        #expect(settings.protectedApps == [ProtectedApp(path: path)])
        settings.setScope(.allProcesses, of: ProtectedApp(path: path))
        #expect(settings.addProtectedApps(at: [directory.url("Real.app")]).isEmpty)
        #expect(settings.protectedApps == [ProtectedApp(path: path, scope: .allProcesses)])
        settings.protectedApps.append(ProtectedApp(path: path))
        #expect(settings.protectedApps == [ProtectedApp(path: path, scope: .allProcesses)])
        #expect(settings.canApply)
    }

    @Test("an entry with the path of a link stays as somebody wrote it, until the app is added again")
    func correctingLink() throws {
        let directory = try AppDirectory("Real.app/Contents/MacOS", "Other.app/Contents/MacOS")
        try directory.link("Link.app", to: "Real.app")
        let link = ProtectedApp(path: directory.path.appending("Link.app"), scope: .allProcesses)
        let settings = Fixture(KillPolicy(protectedApps: [link])).settings
        #expect(settings.addProtectedApps(at: [directory.url("Other.app")]).isEmpty)
        #expect(settings.protectedApps == [link, ProtectedApp(path: directory.path.appending("Other.app"))])
        settings.revert()

        #expect(settings.addProtectedApps(at: [directory.url("Link.app")]).isEmpty)
        #expect(settings.protectedApps == [ProtectedApp(path: directory.path.appending("Real.app"), scope: .allProcesses)])
        // The real path was not in the settings before.
        #expect(settings.protectedAppRows.map(\.remark) == ["Not protected until you apply this."])
        #expect(settings.canApply)
    }

    @Test("what is no app is not added, and the window hears of it")
    func addingOtherFiles() throws {
        let directory = try AppDirectory("Real.app/Contents/MacOS", "Folder")
        let settings = Fixture().settings
        let otherURLs = [directory.url("Folder"), directory.url("Missing.app")]
        #expect(settings.addProtectedApps(at: otherURLs) == otherURLs)
        #expect(!settings.isEdited)
        #expect(settings.addProtectedApps(at: [otherURLs[0], directory.url("Real.app"), otherURLs[1]]) == otherURLs)
        #expect(settings.protectedApps == [ProtectedApp(path: directory.path.appending("Real.app"))])
    }

    @Test("when somebody else changes the protected apps too, it says so, but not to what")
    func conflictOfProtectedApps() {
        let (xcode, mail) = (ProtectedApp(path: "/Nowhere/Xcode.app"), ProtectedApp(path: "/Nowhere/Mail.app"))
        let fixture = Fixture(KillPolicy(protectedApps: [xcode]))
        let settings = fixture.settings
        settings.setScope(.allProcesses, of: xcode)
        // Something else first.
        fixture.change(to: KillPolicy(programLimit: 9, protectedApps: [xcode]))
        guard case .changedElsewhere(let otherExplanation) = settings.notice else {
            Issue.record("nobody hears of it: \(String(describing: settings.notice))")
            return
        }
        #expect(otherExplanation.contains("What you have not edited shows the new values."))

        fixture.change(to: KillPolicy(protectedApps: [xcode, mail]))
        #expect(settings.protectedApps == [ProtectedApp(path: xcode.path, scope: .allProcesses)])
        guard case .changedElsewhere(let explanation) = settings.notice else {
            Issue.record("nobody hears of it: \(String(describing: settings.notice))")
            return
        }
        #expect(explanation.contains("The list of protected apps is different now. Apply replaces that"))
        #expect(!explanation.contains("Mail"))
        #expect(settings.canApply)
        settings.revert()
        #expect(settings.notice == nil)
        #expect(settings.protectedApps == [mail, xcode])
    }

    @Test("when somebody else changes the protected apps and the user something else, the new list shows")
    func protectedAppsChangedElsewhere() {
        let fixture = Fixture()
        let settings = fixture.settings
        settings[.programLimit] = "7"
        let app = ProtectedApp(path: "/Nowhere/Xcode.app")
        fixture.change(to: KillPolicy(protectedApps: [app]))
        #expect(settings.protectedApps == [app])
        guard case .changedElsewhere(let explanation) = settings.notice else {
            Issue.record("nobody hears of it: \(String(describing: settings.notice))")
            return
        }
        #expect(explanation.contains("What you have not edited shows the new values."))
    }

    @Test("while the protected apps wait for the password, nobody can change them")
    func protectedAppsWhileApplying() throws {
        let directory = try AppDirectory("Real.app/Contents/MacOS")
        let app = ProtectedApp(path: "/Nowhere/Xcode.app")
        let fixture = Fixture()
        fixture.change(to: KillPolicy(protectedApps: [app]), pendingRequest: .apply(GuardConfiguration()))
        let settings = fixture.settings
        #expect(settings.addProtectedApps(at: [directory.url("Real.app")]).isEmpty)
        settings.setScope(.allProcesses, of: app)
        settings.removeProtectedApps([app])
        #expect(settings.protectedApps == [app])
        #expect(!settings.isEdited)
    }

    @Test("only the protected apps that were edited are applied, and every path as it was written")
    func applyingProtectedApps() async throws {
        let safari = ProtectedApp(path: "/System/Cryptexes/App/System/Applications/Safari.app")
        let (xcode, mail) = (ProtectedApp(path: "/Nowhere/Xcode.app"), ProtectedApp(path: "/Nowhere/Mail.app"))
        var status = GuardStatus.fixture(mode: .observe)
        status.configuration.policy.protectedApps = [xcode, safari, mail]
        let fake = FakeExtension(status: status)
        let (fixture, settings) = try await connect(to: fake)

        settings[.programLimit] = "7"
        let isFirstDone = try await settings.apply()
        #expect(isFirstDone)
        var firstExpectation = status.configuration
        firstExpectation.policy.programLimit = 7
        #expect(fake.requests.values == [.apply(firstExpectation, authorization: Data([1]))])

        settings.removeProtectedApps([mail])
        let isSecondDone = try await settings.apply()
        #expect(isSecondDone)
        var secondExpectation = firstExpectation
        secondExpectation.policy.protectedApps = [safari, xcode]
        #expect(fake.requests.values.last == .apply(secondExpectation, authorization: Data([2])))
        #expect(settings.protectedApps == [safari, xcode])
        #expect(!settings.isEdited)
        #expect(fixture.model.status?.configuration == secondExpectation)
    }

    @Test("the window tells which apps are not protected, and why")
    func protectedAppRows() throws {
        let directory = try AppDirectory("Real-1.2.app/Contents/MacOS")
        try directory.link("Link.app", to: "Real-1.2.app")
        let link = directory.path.appending("Link.app")
        let rows = Fixture(KillPolicy(protectedApps: [
            ProtectedApp(path: directory.path.appending("Real-1.2.app"), scope: .allProcesses),
            ProtectedApp(path: link),
            ProtectedApp(path: "/Nowhere/Notes+.app"),
            ProtectedApp(path: "/Nowhere/a\u{1B}[2J.app"),
        ])).settings.protectedAppRows
        #expect(rows.count == 4)
        let rowsByName = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0) })
        #expect(rowsByName["Real-1.2"]?.remark == nil)
        #expect(rowsByName["Real-1.2"]?.scope == .allProcesses)
        #expect(rowsByName["Real-1.2"]?.isGone == false)
        #expect(rowsByName["Link"]?.remark == "Not protected, because \(link) is not its real path. Add it again.")
        #expect(rowsByName["Link"]?.isGone == false)
        #expect(rowsByName["Notes+"]?.remark == "Not at /Nowhere/Notes+.app any more")
        #expect(rowsByName["Notes+"]?.scope == .mainProcess)
        #expect(rowsByName["Notes+"]?.isGone == true)
        #expect(rowsByName["a\\u{1b}[2J"]?.remark == "Not at /Nowhere/a\\u{1b}[2J.app any more")
    }

    @Test("an app that was only added yet is not protected, and the window says so until it is applied")
    func remarkUntilApplied() throws {
        let directory = try AppDirectory("Old.app/Contents/MacOS", "New.app/Contents/MacOS")
        let (old, new) = (ProtectedApp(path: directory.path.appending("Old.app")), ProtectedApp(path: directory.path.appending("New.app")))
        let fixture = Fixture(KillPolicy(protectedApps: [old]))
        let settings = fixture.settings
        #expect(settings.addProtectedApps(at: [directory.url("New.app")]).isEmpty)
        settings.setScope(.allProcesses, of: old)
        #expect(settings.protectedAppRows.map(\.name) == ["New", "Old"])
        // Another scope is no reason to say that nothing is protected.
        #expect(settings.protectedAppRows.map(\.remark) == ["Not protected until you apply this.", nil])

        // What was taken out and put back is protected all the time.
        settings.removeProtectedApps([old])
        #expect(settings.addProtectedApps(at: [directory.url("Old.app")]).isEmpty)
        #expect(settings.protectedAppRows.map(\.remark) == ["Not protected until you apply this.", nil])

        fixture.change(to: KillPolicy(protectedApps: [old, new]))
        #expect(settings.protectedAppRows.map(\.remark) == [nil, nil])
    }

    @Test("an app that cannot be protected says why, whether it is applied or not")
    func unprotectableApps() throws {
        let directory = try AppDirectory("Game.app/Wrapper/Game.app")
        let settings = Fixture().settings
        #expect(settings.addProtectedApps(at: [directory.url("Game.app")]).isEmpty)
        let remarks = ["Not protected: iPhone apps run from another place."]
        #expect(settings.protectedAppRows.map(\.remark) == remarks)
        #expect(settings.protectedAppRows.map(\.isGone) == [false])
        #expect(Fixture(KillPolicy(protectedApps: settings.protectedApps)).settings.protectedAppRows.map(\.remark) == remarks)

        // An entry that never matches does not get any better when it is applied.
        settings.protectedApps = [ProtectedApp(path: "/Nowhere/Mail.app")]
        #expect(settings.protectedAppRows.map(\.remark) == ["Not at /Nowhere/Mail.app any more"])
    }

    @Test("showing an app in an unusual folder does not open its files, so nothing is said about a script")
    func scriptInUnusualFolder() throws {
        let directory = try AppDirectory("Script.app/Contents/MacOS")
        let information = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleExecutable": "launcher"], format: .xml, options: 0
        )
        try information.write(to: directory.url("Script.app/Contents/Info.plist"))
        try Data("#!/bin/sh".utf8).write(to: directory.url("Script.app/Contents/MacOS/launcher"))
        let app = ProtectedApp(path: directory.path.appending("Script.app"))
        #expect(Fixture(KillPolicy(protectedApps: [app])).settings.protectedAppRows.map(\.remark) == [nil])
    }

    // MARK: - The extension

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
