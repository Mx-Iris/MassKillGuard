import MassKillGuardAppCore
import Testing

private func version(_ text: String) throws -> ExtensionVersion {
    try #require(ExtensionVersion(text))
}

@Suite("Versions of the extension")
struct ExtensionVersionTests {
    @Test("they are compared number by number", arguments: [
        ("2026.1224.905", "2026.1224.2105"), ("2026.1224.2105", "2027.105.5"), ("2026.905.2359", "2026.1001.0"),
        ("1", "2026.1224.2105"), ("1.0", "1.0.1"), ("9", "10"),
    ])
    func order(earlier: String, later: String) throws {
        #expect(try version(earlier) < version(later))
        #expect(try version(later) > version(earlier))
        #expect(try version(earlier) != version(later))
    }

    @Test("zeros that change nothing do not make another version")
    func zeros() throws {
        #expect(try version("1") == version("1.0.0"))
        #expect(try version("1").hashValue == version("1.0.0").hashValue)
        #expect(try version("2026.0105.7") == version("2026.105.07"))
        #expect(try version("2026.0105.7").description == "2026.0105.7")
    }

    @Test("anything but numbers is no version", arguments: ["", ".", "1.", ".1", "1..2", "1.x", "-1", "+1", " 1", "1.٢", "99999999999999999999"])
    func nonsense(text: String) {
        #expect(ExtensionVersion(text) == nil)
    }
}

@Suite("Activating the extension")
struct ExtensionActivationTests {
    private typealias Copy = ExtensionActivation.InstalledCopy

    private func activation() throws -> ExtensionActivation {
        try ExtensionActivation(bundledVersion: version("2026.1224.2105"))
    }

    @Test("one that is missing, older, not allowed yet or on its way out is activated")
    func needed() throws {
        let copies: [[Copy]] = try [
            [],
            [Copy(version: version("2026.1224.905"), isEnabled: true)],
            [Copy(version: version("2026.1224.2105"), isEnabled: false, isAwaitingApproval: true)],
            // Somebody has turned it off, and installed a newer one since then.
            [Copy(version: version("2026.1224.905"), isEnabled: false)],
            [Copy(version: version("2026.1224.2105"), isEnabled: true, isUninstalling: true)],
            [Copy(version: nil, isEnabled: true)],
        ]
        for copies in copies {
            var activation = try activation()
            #expect(activation.state == .unknown)
            let isNeeded = activation.needsActivation(given: copies)
            #expect(isNeeded)
            #expect(activation.state == .activating)
        }
    }

    @Test("the same or a newer one stays", arguments: ["2026.1224.2105", "2026.1225.1"])
    func notNeeded(installed: String) throws {
        var activation = try activation()
        let isNeeded = try activation.needsActivation(given: [
            Copy(version: version("2026.1201.1"), isEnabled: true, isUninstalling: true),
            Copy(version: version(installed), isEnabled: true),
        ])
        #expect(!isNeeded)
        #expect(try activation.state == .active(version(installed)))
    }

    @Test("what the user has turned off in System Settings is not asked for again each time")
    func turnedOff() throws {
        var activation = try activation()
        let isNeeded = try activation.needsActivation(given: [Copy(version: version("2026.1224.2105"), isEnabled: false)])
        #expect(!isNeeded)
        // This leads to the place where they can turn it on.
        #expect(activation.state == .waitingForApproval)
    }

    @Test("one that the user has deleted in System Settings is not installed again by itself")
    func deletedElsewhere() throws {
        var activation = try activation()
        _ = try activation.needsActivation(given: [Copy(version: version("2026.1224.2105"), isEnabled: true)])
        #expect(try activation.installedVersion == version("2026.1224.2105"))

        // Without and with the copy that stays until the next restart, in the same process and after
        // the app was opened again.
        for copies in try [[], [Copy(version: version("2026.1224.2105"), isEnabled: true, isUninstalling: true)]] {
            for var activation in try [
                activation,
                ExtensionActivation(bundledVersion: version("2026.1224.2105"), installedVersion: activation.installedVersion),
            ] {
                let isNeeded = activation.needsActivation(given: copies)
                #expect(!isNeeded)
                #expect(activation.state == .notInstalled)
                #expect(try activation.removedVersion == version("2026.1224.2105"))

                activation.forgetRemoval()
                let isNeededNow = activation.needsActivation(given: copies)
                #expect(isNeededNow)
            }
        }
    }

    @Test("one that was turned off or active can be gone, so the system has to be asked again")
    func deletedAfterTurningItOff() throws {
        var activation = try activation()
        #expect(!activation.mayBeOutdated)
        _ = try activation.needsActivation(given: [Copy(version: version("2026.1224.2105"), isEnabled: true)])
        #expect(activation.mayBeOutdated)
        _ = try activation.needsActivation(given: [Copy(version: version("2026.1224.2105"), isEnabled: false)])
        #expect(activation.state == .waitingForApproval)
        #expect(activation.mayBeOutdated)

        // Otherwise the app would send the user to a switch that is not there any more.
        let isNeeded = activation.needsActivation(given: [])
        #expect(!isNeeded)
        #expect(activation.state == .notInstalled)
        #expect(!activation.mayBeOutdated)
    }

    @Test("when nobody can tell what the system has, one that was installed before is not asked for again")
    func installedWithoutKnowing() throws {
        var activation = try ExtensionActivation(bundledVersion: version("2026.1224.2105"), installedVersion: version("2026.1224.2105"))
        let isNeeded = activation.activatesWithoutKnowing()
        #expect(!isNeeded)
        // If it was turned off, the app says where to turn it on.
        #expect(try activation.state == .active(version("2026.1224.2105")))

        var newer = try ExtensionActivation(bundledVersion: version("2026.1225.1"), installedVersion: version("2026.1224.2105"))
        let isNewerNeeded = newer.activatesWithoutKnowing()
        #expect(isNewerNeeded)
    }

    @Test("a request that another one has replaced changes nothing")
    func replacedRequest() throws {
        var activation = try activation()
        _ = activation.needsActivation(given: [])
        activation.needsApproval()
        activation.activationHasFailed(.superseded)
        #expect(activation.state == .waitingForApproval)
    }

    @Test("an app without an extension activates none")
    func notIncluded() {
        var activation = ExtensionActivation(bundledVersion: nil)
        let isNeeded = activation.needsActivation(given: [])
        #expect(!isNeeded)
        activation.activatesWithoutKnowing()
        #expect(activation.state == .notIncluded)
        // It cannot tell that there is none.
        let removal = activation.removalHasFailed(.notFound)
        #expect(removal.exitStatus == 1)
    }

    @Test("it waits for the user and is active afterwards")
    func approval() throws {
        var activation = try activation()
        _ = activation.needsActivation(given: [])
        activation.needsApproval()
        #expect(activation.state == .waitingForApproval)
        activation.activationHasFinished(needsRestart: false)
        #expect(try activation.state == .active(version("2026.1224.2105")))
    }

    @Test("a change that needs a restart is not active yet")
    func restart() throws {
        var activation = try activation()
        activation.activationHasFinished(needsRestart: true)
        #expect(activation.state == .needsRestart)
    }

    @Test("a newer extension replaces an older one, and an older one never a newer one")
    func replacement() throws {
        var activation = try activation()
        // The system only asks about the same version in its developer mode.
        for existing in [nil, "2026.1224.905", "2026.1224.2105"] {
            let isReplaced = try activation.replaces(existing.map(version), with: version("2026.1224.2105"))
            #expect(isReplaced, "\(existing ?? "something without a version")")
        }
        for new in [nil, "2026.1224.2105"] {
            let isReplaced = try activation.replaces(version("2026.1225.1"), with: new.map(version))
            #expect(!isReplaced, "\(new ?? "something without a version")")
        }
        activation.activationHasFailed(.cancelled)
        #expect(try activation.state == .active(version("2026.1225.1")))
    }

    @Test("a failure says why")
    func failure() throws {
        var activation = try activation()
        activation.activationHasFailed(.other(reason: "The signature is invalid."))
        #expect(activation.state == .failed(reason: "The signature is invalid."))
        for failure in [ExtensionActivation.Failure.cancelled, .notFound] {
            activation.activationHasFailed(failure)
            guard case .failed(let reason) = activation.state else {
                Issue.record("\(failure) leads to \(activation.state)")
                continue
            }
            #expect(!reason.isEmpty)
        }
    }

    @Test("removing it tells how it went")
    func removal() throws {
        var activation = try activation()
        var removal = activation.removalHasFinished(needsRestart: false)
        #expect(removal == .done)
        #expect(activation.state == .notInstalled)
        removal = activation.removalHasFinished(needsRestart: true)
        #expect(removal == .needsRestart)
        #expect(activation.state == .needsRestart)
        // There was nothing to remove.
        removal = activation.removalHasFailed(.notFound)
        #expect(removal == .done)
        #expect(activation.state == .notInstalled)
        let statuses = [ExtensionActivation.Removal.done, .needsRestart, .failed(reason: "")].map(\.exitStatus)
        #expect(statuses[0] == 0)
        #expect(Set(statuses).count == 3)
    }

    @Test("an extension that could not be removed is still active")
    func failedRemoval() throws {
        var activation = try activation()
        _ = try activation.needsActivation(given: [Copy(version: version("2026.1224.2105"), isEnabled: true)])
        let removal = activation.removalHasFailed(.other(reason: "No password."))
        #expect(removal == .failed(reason: "No password."))
        #expect(try activation.state == .active(version("2026.1224.2105")))
    }

    @Test("an extension that the user has removed is not installed again by itself")
    func staysRemoved() throws {
        var activation = try activation()
        activation.removalHasBegun()
        #expect(activation.isRemoving)
        // Already now, because the app can end before the system has answered.
        #expect(try activation.removedVersion == version("2026.1224.2105"))
        _ = activation.removalHasFinished(needsRestart: false)
        #expect(!activation.isRemoving)

        // The next time the app is opened.
        #expect(try activation.removedVersion == version("2026.1224.2105"))
        var next = try ExtensionActivation(bundledVersion: version("2026.1224.2105"), removedVersion: activation.removedVersion)
        let isNeeded = next.needsActivation(given: [])
        #expect(!isNeeded)
        #expect(next.state == .notInstalled)
        let isNeededWithoutKnowing = next.activatesWithoutKnowing()
        #expect(!isNeededWithoutKnowing)
        #expect(next.state == .notInstalled)

        next.forgetRemoval()
        let isNeededNow = next.needsActivation(given: [])
        #expect(isNeededNow)
        #expect(next.removedVersion == nil)
    }

    @Test("an app that runs already does not bring back what another process of it has removed")
    func removedMeanwhile() throws {
        var activation = try activation()
        _ = try activation.needsActivation(given: [Copy(version: version("2026.1224.2105"), isEnabled: true)])
        #expect(try activation.state == .active(version("2026.1224.2105")))

        try activation.recallRemoval(of: version("2026.1224.2105"))
        // This is how the system lists it until the next restart.
        let isNeeded = try activation.needsActivation(given: [
            Copy(version: version("2026.1224.2105"), isEnabled: true, isUninstalling: true),
        ])
        #expect(!isNeeded)
        #expect(activation.state == .notInstalled)
    }

    @Test("without anything to recall, a removal is not forgotten")
    func nothingToRecall() throws {
        var activation = try activation()
        _ = activation.removalHasFinished(needsRestart: true)
        activation.recallRemoval(of: nil)
        #expect(try activation.removedVersion == version("2026.1224.2105"))
    }

    @Test("a newer copy of the app installs its extension although the one before was removed")
    func newerCopy() throws {
        var activation = try ExtensionActivation(bundledVersion: version("2026.1225.1"), removedVersion: version("2026.1224.2105"))
        let isNeeded = activation.needsActivation(given: [])
        #expect(isNeeded)
        #expect(activation.state == .activating)
    }

    @Test("what somebody else has installed after the removal counts")
    func installedElsewhere() throws {
        var activation = try ExtensionActivation(bundledVersion: version("2026.1224.2105"), removedVersion: version("2026.1224.2105"))
        let isNeeded = try activation.needsActivation(given: [Copy(version: version("2026.1224.905"), isEnabled: true)])
        #expect(isNeeded)
        let isStillNeeded = try activation.needsActivation(given: [Copy(version: version("2026.1224.2105"), isEnabled: true)])
        #expect(!isStillNeeded)
        #expect(try activation.state == .active(version("2026.1224.2105")))
    }

    @Test("a removal that has failed is no removal")
    func failedRemovalIsForgotten() throws {
        var activation = try activation()
        activation.removalHasBegun()
        _ = activation.removalHasFailed(.other(reason: "No password."))
        #expect(!activation.isRemoving)
        #expect(activation.removedVersion == nil)
    }
}
