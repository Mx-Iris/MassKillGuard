import Foundation
import MassKillGuardCore
@testable import MassKillGuardEngine
import MassKillGuardInterface
import ProcessInformationCore
import System
import Testing
import TestingSupport

@Suite("What is protected")
struct ProtectionTests {
    @Test("the system and Activity Monitor may end anything, as long as they are what they look like", arguments: [
        ("/System/Applications/Utilities/Activity Monitor.app/Contents/MacOS/Activity Monitor", true),
        ("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", true),
        ("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", false),
        ("/bin/kill", false),
    ] as [(FilePath, Bool)])
    func trustedPrograms(path: FilePath, isTrusted: Bool) {
        #expect(SignalGuard.isTrusted(path, isPlatformBinary: true) == isTrusted)
        #expect(!SignalGuard.isTrusted(path, isPlatformBinary: false))
    }

    @Test("a permission is good for a protected target, and for all else that its source ends right after")
    func permission() throws {
        let directory = try TemporaryDirectory()
        let context = GuardContext(paths: directory.paths, configuration: ConfigurationStore(url: directory.paths.configuration))
        let target = KillTarget.fixture(10, "/Applications/Xcode.app/Contents/MacOS/Xcode", isProtected: true)
        let withoutPermission = context.usePass(for: target, from: [50], policy: KillPolicy())
        #expect(!withoutPermission.isAllowed)

        try context.pass.grant(until: Date(timeIntervalSinceNow: 60))
        let first = context.usePass(for: target, from: [50], policy: KillPolicy())
        #expect(first.isAllowed && first.isFirst)
        let second = context.usePass(for: target, from: [50], policy: KillPolicy())
        #expect(second.isAllowed && !second.isFirst)
        #expect(!context.usePass(for: target, from: [60], policy: KillPolicy()).isAllowed)
        withExtendedLifetime(directory) {}
    }
}

@Suite("Which events the user is told about")
struct NotifiedEventTests {
    private func event(_ reason: String, herdrPane: String? = nil) -> LoggedEvent {
        LoggedEvent(
            date: Date(timeIntervalSince1970: 1_800_014_400), layer: .signal, outcome: .stopped, reason: reason,
            commandLine: ["kill", "4711"], user: 501, workingDirectory: nil, herdrPane: herdrPane, ancestors: [], programs: [:]
        )
    }

    @Test("what was protected and what was too much are mentioned once each, although they have one source", arguments: ["w1:p1", nil])
    func twoKinds(herdrPane: String?) async throws {
        let directory = try TemporaryDirectory()
        let notified = Recorder<String>()
        let context = GuardContext(
            paths: directory.paths, configuration: ConfigurationStore(url: directory.paths.configuration)
        ) { notified.add($0.reason) }
        let (tooMuch, protected) = ("manyPrograms(5)", "protectedProgram(/Applications/Xcode.app)")
        for reason in [tooMuch, protected, tooMuch, protected] {
            context.report(event(reason, herdrPane: herdrPane), source: 50)
        }
        // They are reported in order, so nothing comes after this one.
        context.report(event("severalAgentSessions(2)", herdrPane: "another"), source: 60)
        #expect(await eventually { notified.values.contains("severalAgentSessions(2)") })
        #expect(notified.values == [tooMuch, protected, "severalAgentSessions(2)"])
        withExtendedLifetime(directory) {}
    }
}

@Suite("Signals that make up one event")
struct SignalBurstsTests {
    @Test("what was spared because it is protected is told apart from what was too much")
    func protection() async {
        let bursts = SignalBursts()
        let app = KillTarget.fixture(10, "/Applications/Xcode.app/Contents/MacOS/Xcode", isProtected: true)
        let others = [KillTarget.fixture(11, "/usr/bin/tail"), .fixture(12, "/usr/bin/less")]
        let spared = SignalBursts.Series(source: 50, outcome: .stopped, reason: .protectedProgram(app.program))
        let tooMany = SignalBursts.Series(source: 50, outcome: .stopped, reason: .manyPrograms(5))
        #expect(bursts.add([app], to: spared))
        #expect(bursts.add(others, to: tooMany))
        // Two protected programs of one source are one event.
        #expect(!bursts.add([app], to: SignalBursts.Series(source: 50, outcome: .stopped, reason: .protectedProgram(others[0].program))))
        async let sparedTargets = bursts.finish(spared)
        async let otherTargets = bursts.finish(tooMany)
        #expect(await sparedTargets == [app])
        #expect(await Set(otherTargets) == Set(others))
    }
}

@Suite("How protected apps are written")
struct ProtectedAppTextTests {
    /// Makes apps, or what looks like them from outside, in a directory without
    /// symbolic links in its path. The usual one for temporary files has some.
    private func withApps(_ names: String..., body: (_ directory: FilePath) throws -> Void) throws {
        let directory = FilePath("/private/tmp/MassKillGuardEngineTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: directory.string) }
        for name in names {
            try FileManager.default.createDirectory(atPath: directory.appending(name).string, withIntermediateDirectories: true)
        }
        try body(directory)
    }

    @Test("the scope is mentioned when it is not the usual one, and so is an app that is gone")
    func names() throws {
        try withApps("Xcode-27.2.app", "Google Chrome.app") { directory in
            let apps = [
                ProtectedApp(path: directory.appending("Xcode-27.2.app")),
                ProtectedApp(path: directory.appending("Google Chrome.app"), scope: .allProcesses),
                ProtectedApp(path: directory.appending("Notes+.app")),
                ProtectedApp(path: "/Nowhere/Mail.app", scope: .allProcesses),
            ]
            #expect(ProtectedAppText.text(of: apps)
                == "Xcode-27.2, Google Chrome (all processes), Notes+ (not there any more), Mail (all processes, not there any more)")
        }
    }

    @Test("an entry with a symbolic link never matches, so the text tells the right path", arguments: ProtectedApp.Scope.allCases)
    func symbolicLink(scope: ProtectedApp.Scope) throws {
        try withApps("Real.app") { directory in
            let (link, real) = (directory.appending("Link.app"), directory.appending("Real.app"))
            try FileManager.default.createSymbolicLink(atPath: link.string, withDestinationPath: real.string)
            #expect(ProtectedAppText.text(of: [ProtectedApp(path: link, scope: scope)])
                == "Link (not protected, its path has to be \(real))")
        }
    }

    @Test("Safari is on a volume of its own, and both ways to write that are right")
    func cryptex() {
        #expect(ProtectedAppText.text(of: [ProtectedApp(path: "/Applications/Safari.app")])
            .hasPrefix("Safari (not protected, its path has to be /System/"))
        for start in ["/System/Cryptexes", "/System/Volumes/Preboot/Cryptexes"] {
            let app = ProtectedApp(path: FilePath("\(start)/App/System/Applications/Safari.app"))
            #expect(ProtectedAppText.text(of: [app]) == "Safari")
        }
    }

    @Test("an app whose process cannot be recognized is said not to be protected", arguments: ProtectedApp.Scope.allCases)
    func unrecognizableApps(scope: ProtectedApp.Scope) throws {
        try withApps("Script.app/Contents/MacOS", "Game.app/Wrapper/Game.app") { directory in
            let contents = directory.appending("Script.app/Contents")
            try write(["CFBundleExecutable": "launcher"], to: contents.appending("Info.plist"))
            try write("#!/bin/sh\nexec java", to: contents.appending("MacOS/launcher"))
            #expect(ProtectedAppText.text(of: [ProtectedApp(path: directory.appending("Script.app"), scope: scope)])
                == "Script (not protected, it starts with a script)")
            #expect(ProtectedAppText.text(of: [ProtectedApp(path: directory.appending("Game.app"), scope: scope)])
                == "Game (not protected, an iPhone app)")
        }
    }

    @Test("nothing is claimed about an app whose main program cannot be told", arguments: [
        // The program is there, but no script.
        ["CFBundleExecutable": "program"],
        ["CFBundleExecutable": "missing"], ["CFBundleExecutable": ""], ["CFBundleName": "App"], nil,
        // Only a program in the folder for programs is the main one.
        ["CFBundleExecutable": "../script"], ["CFBundleExecutable": ".."],
    ] as [[String: String]?])
    func unknownMainProgram(properties: [String: String]?) throws {
        try withApps("App.app/Contents/MacOS", "App.app/Wrapper") { directory in
            let contents = directory.appending("App.app/Contents")
            try write("\u{7F}not a script", to: contents.appending("MacOS/program"))
            try write("#!/bin/sh", to: contents.appending("MacOS/helper"))
            try write("#!/bin/sh", to: contents.appending("script"))
            if let properties {
                try write(properties, to: contents.appending("Info.plist"))
            }
            #expect(ProtectedAppText.text(of: [ProtectedApp(path: directory.appending("App.app"))]) == "App")
        }
    }

    private func write(_ text: String, to file: FilePath) throws {
        try Data(text.utf8).write(to: URL(filePath: file.string))
    }

    private func write(_ properties: [String: String], to file: FilePath) throws {
        try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0).write(to: URL(filePath: file.string))
    }

    @Test("an app in a folder that nobody may look into is not called gone")
    func unreadableFolder() throws {
        try withApps("Folder/Hidden.app") { directory in
            let folder = directory.appending("Folder")
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.string)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.string) }
            #expect(ProtectedAppText.text(of: [ProtectedApp(path: folder.appending("Hidden.app"))]) == "Hidden")
        }
    }

    @Test("a name cannot change what a terminal shows")
    func controlCharacters() {
        #expect(ProtectedAppText.text(of: [ProtectedApp(path: "/Nowhere/a\u{1B}[2J.app")]) == "a\\u{1b}[2J (not there any more)")
    }
}
