import Foundation
@testable import MassKillGuardAppCore
import MassKillGuardInterface
import Testing

@Suite("What is left to set up")
@MainActor
struct SetupModelTests {
    private typealias Step = SetupModel.Step

    /// - Parameter change: Brings the extension as far as the test needs it.
    private func setup(
        isRunning: Bool = false, bundledVersion: String? = "2026.1224.2105", change: (inout ExtensionActivation) -> Void = { _ in }
    ) throws -> SetupModel {
        var activation = ExtensionActivation(bundledVersion: bundledVersion.flatMap(ExtensionVersion.init))
        change(&activation)
        let guardModel = GuardModel(connection: GuardConnection(), eventStore: EventStore(url: URL(filePath: "/nowhere")))
        guardModel.show(isRunning ? .fixture() : nil)
        return SetupModel(guardModel: guardModel) { [activation] in activation }
    }

    @Test("it goes from installing to allowing to a guard that runs")
    func course() throws {
        let looking = try setup()
        #expect(looking.steps.map(\.kind) == [.installation, .approval, .notifications])
        #expect(looking.steps.map(\.progress) == [.underway, .pending, .pending])

        let installing = try setup { _ = $0.needsActivation(given: []) }
        #expect(installing.steps.map(\.progress) == [.underway, .pending, .pending])
        #expect(installing.steps.allSatisfy { $0.action == nil })

        let waiting = try setup { $0.needsApproval() }
        #expect(waiting.steps.map(\.progress) == [.done, .underway, .pending])
        #expect(waiting.steps[1].action == .openExtensionSettings)

        let running = try setup(isRunning: true) { $0.activationHasFinished(needsRestart: false) }
        #expect(running.steps.map(\.progress) == [.done, .done, .pending])
        #expect(running.steps[1].action == nil)
    }

    @Test("when the extension runs, it does not matter what this copy of the app knows")
    func otherCopy() throws {
        for setup in try [
            setup(isRunning: true), setup(isRunning: true, bundledVersion: nil),
            // A newer one waits to take its place.
            setup(isRunning: true) { $0.needsApproval() },
            setup(isRunning: true) { $0.activationHasFailed(.notFound) },
        ] {
            #expect(setup.steps.prefix(2).map(\.progress) == [.done, .done])
            #expect(setup.steps.prefix(2).allSatisfy { $0.action == nil && $0.explanation == nil })
        }
    }

    @Test("a copy without the extension says so and offers nothing that cannot work")
    func debugCopy() throws {
        let setup = try setup(bundledVersion: nil)
        #expect(setup.steps.map(\.progress) == [.failed, .pending, .pending])
        #expect(setup.steps.allSatisfy { $0.action == nil })
        #expect(setup.steps[0].explanation?.contains("install.sh") == true)
    }

    @Test("a failure is explained and can be tried again")
    func failure() throws {
        let failed = try setup { $0.activationHasFailed(.other(reason: "No space.")) }
        #expect(failed.steps[0].progress == .failed)
        #expect(failed.steps[0].explanation == "No space.")
        #expect(failed.steps[0].action == .tryAgain)
        #expect(failed.steps[1].progress == .pending)

        let removed = try setup { _ = $0.removalHasFinished(needsRestart: false) }
        #expect(removed.steps[0].action == .installExtension)
    }

    @Test("notifications that nobody would see count as turned off", arguments: [
        (NotificationSettings(isAllowed: false, showsBanners: false, isListed: false), false, NotificationPermission.undecided),
        (NotificationSettings(isAllowed: false, showsBanners: true, isListed: true), true, .denied),
        (NotificationSettings(isAllowed: true, showsBanners: false, isListed: false), true, .denied),
        (NotificationSettings(isAllowed: true, showsBanners: false, isListed: true), true, .allowed),
        (NotificationSettings(isAllowed: true, showsBanners: true, isListed: false), true, .allowed),
    ])
    func notificationPermission(settings: NotificationSettings, isDecided: Bool, permission: NotificationPermission) {
        #expect(NotificationPermission(settings, isDecided: isDecided) == permission)
    }

    @Test("an extension that was turned off leads to System Settings")
    func turnedOff() throws {
        let setup = try setup { $0.activationHasFinished(needsRestart: false) }
        #expect(setup.steps.map(\.progress) == [.done, .underway, .pending])
        #expect(setup.steps[1].action == .openExtensionSettings)
    }

    @Test("nothing helps but a restart when the system wants one")
    func restart() throws {
        let setup = try setup { $0.activationHasFinished(needsRestart: true) }
        #expect(setup.steps[0].explanation == "Restart this Mac to finish.")
        #expect(setup.steps.allSatisfy { $0.action == nil })
    }

    @Test("notifications are offered once, and stay optional", arguments: [
        (NotificationPermission.unknown, SetupModel.Step.Progress.pending, SetupModel.Step.Action?.none, false),
        (.undecided, .pending, .requestNotifications, true),
        (.allowed, .done, nil, false),
        (.denied, .pending, .openNotificationSettings, false),
    ])
    func notifications(
        permission: NotificationPermission, progress: SetupModel.Step.Progress, action: SetupModel.Step.Action?, isLeft: Bool
    ) throws {
        let setup = try setup(isRunning: true)
        setup.notificationPermission = permission
        #expect(setup.steps[2].progress == progress)
        #expect(setup.steps[2].action == action)
        #expect((setup.remainingStep != nil) == isLeft)
    }
}
