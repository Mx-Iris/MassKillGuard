import Foundation
@testable import MassKillGuardCore
import System
import Testing

@Suite("Protected apps")
struct ProtectedAppTests {
    @Test("without anything else said, only the process that the app itself runs as is protected", arguments: [
        ("/Applications/Xcode.app/Contents/MacOS/Xcode", true),
        ("/Applications/Xcode.app/Contents/Developer/usr/bin/swift-frontend", false),
        ("/Applications/Xcode.app/Contents/XPCServices/Helper.xpc/Contents/MacOS/Helper", false),
        ("/Applications/Xcode.app/Contents/Applications/Instruments.app/Contents/MacOS/Instruments", false),
        // Firefox has some of its helpers there.
        ("/Applications/Xcode.app/Contents/MacOS/helper.app/Contents/MacOS/helper", false),
        ("/Applications/Xcode.app/Contents/MacOS", false),
        ("/Applications/Xcode.app", false),
    ] as [(FilePath, Bool)])
    func mainProcess(executable: FilePath, isProtected: Bool) {
        #expect(ProtectedApp(path: "/Applications/Xcode.app").protects(executable) == isProtected)
    }

    @Test("everything inside of an app can be protected", arguments: [
        "/Applications/Xcode.app/Contents/MacOS/Xcode",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/swift-frontend",
        "/Applications/Xcode.app/Contents/Applications/Instruments.app/Contents/MacOS/Instruments",
    ] as [FilePath])
    func allProcesses(executable: FilePath) {
        #expect(ProtectedApp(path: "/Applications/Xcode.app", scope: .allProcesses).protects(executable))
    }

    @Test("an app whose name only begins the same is another one", arguments: [
        "/Applications/Xcode-26.6.0.app/Contents/MacOS/Xcode",
        "/Applications/Xcode.app.backup/Contents/MacOS/Xcode",
        "/Applications/Xcode.appx/Contents/MacOS/Xcode",
        "/Users/someone/Applications/Xcode.app/Contents/MacOS/Xcode",
        "/usr/bin/tail",
    ] as [FilePath], ProtectedApp.Scope.allCases)
    func otherApps(executable: FilePath, scope: ProtectedApp.Scope) {
        #expect(!ProtectedApp(path: "/Applications/Xcode.app", scope: scope).protects(executable))
    }

    @Test("an app inside of another one can be protected alone")
    func nestedApp() {
        let simulator = ProtectedApp(path: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app")
        #expect(simulator.protects("/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator"))
        #expect(!simulator.protects("/Applications/Xcode.app/Contents/MacOS/Xcode"))
    }

    @Test("a downloaded app that the system runs from another place is known by its name", arguments: [
        "/private/var/folders", "/var/folders", "/System/Volumes/Data/private/var/folders",
    ])
    func translocatedApp(folders: String) {
        let place = "\(folders)/ab/cd12/T/AppTranslocation/5C9A4C57-0000-4000-8000-000000000000/d"
        let path: FilePath = "/Users/someone/Downloads/Notes+.app"
        let (mainProcess, allProcesses) = (ProtectedApp(path: path), ProtectedApp(path: path, scope: .allProcesses))
        let (main, helper) = (FilePath("\(place)/Notes+.app/Contents/MacOS/Notes+"), FilePath("\(place)/Notes+.app/Contents/Helpers/Helper"))
        #expect(mainProcess.protects(main))
        #expect(!mainProcess.protects(helper))
        #expect(allProcesses.protects(main))
        #expect(allProcesses.protects(helper))
        for other in ["Notes.app/Contents/MacOS/Notes+", "Notes+.app.backup/Contents/MacOS/Notes+", "Notes+/Contents/MacOS/Notes+"] {
            #expect(!mainProcess.protects(FilePath("\(place)/\(other)")))
            #expect(!allProcesses.protects(FilePath("\(place)/\(other)")))
        }
    }

    @Test("a folder that only looks like the one of the system changes nothing", arguments: [
        "/Users/someone/AppTranslocation/5C9A4C57/d", "/private/tmp/AppTranslocation/5C9A4C57/d",
        "/private/var/folders/ab/cd12/T/Mine/AppTranslocation/5C9A4C57/d", "/private/var/folders/ab/cd12/T/AppTranslocation/5C9A4C57",
        "/private/var/folders/ab/cd12/T/AppTranslocation/5C9A4C57/e", "/private/var/folders/ab/cd12/T",
        "/Users/someone/private/var/folders/ab/cd12/T/AppTranslocation/5C9A4C57/d",
    ], ProtectedApp.Scope.allCases)
    func otherTranslocation(place: String, scope: ProtectedApp.Scope) {
        let app = ProtectedApp(path: "/Applications/Notes+.app", scope: scope)
        #expect(!app.protects(FilePath("\(place)/Notes+.app/Contents/MacOS/Notes+")))
    }

    @Test("both ways to write the place of a system app mean the same", arguments: [
        "/System/Cryptexes", "/System/Volumes/Preboot/Cryptexes",
    ], ["/System/Cryptexes", "/System/Volumes/Preboot/Cryptexes"])
    func cryptexes(ofApp: String, ofExecutable: String) {
        let app = ProtectedApp(path: FilePath("\(ofApp)/App/System/Applications/Safari.app"))
        #expect(app.protects(FilePath("\(ofExecutable)/App/System/Applications/Safari.app/Contents/MacOS/Safari")))
        #expect(!app.protects(FilePath("\(ofExecutable)/App/System/Applications/Other.app/Contents/MacOS/Safari")))
    }

    @Test("the place of an app on the data volume means the same as the usual one")
    func dataVolume() {
        let app = ProtectedApp(path: "/System/Volumes/Data/Applications/Xcode.app")
        #expect(app.canonicalPath == "/Applications/Xcode.app")
        #expect(app.protects("/Applications/Xcode.app/Contents/MacOS/Xcode"))
        #expect(!ProtectedApp(path: "/System/Volumes/Data2/Xcode.app").protects("/Xcode.app/Contents/MacOS/Xcode"))
    }

    // MARK: - Settings

    @Test("a policy comes back from its text as it was")
    func roundTrip() throws {
        let policy = KillPolicy(protectedApps: [
            ProtectedApp(path: "/Applications/Xcode.app"),
            ProtectedApp(path: #"/Applications/Größe "1" 日本.app"#, scope: .allProcesses),
        ])
        #expect(try JSONDecoder().decode(KillPolicy.self, from: JSONEncoder().encode(policy)) == policy)
    }

    @Test("a policy from before there were protected apps has none")
    func earlierPolicy() throws {
        let policy = try JSONDecoder().decode(KillPolicy.self, from: Data(#"{"programLimit": 9}"#.utf8))
        #expect(policy == KillPolicy(programLimit: 9))
        #expect(policy.protectedApps.isEmpty)
    }

    @Test("the path is plain text, so that people can edit it")
    func plainText() throws {
        let app = ProtectedApp(path: "/Applications/Xcode.app", scope: .allProcesses)
        let entry = try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(app))
        #expect(entry == ["path": "/Applications/Xcode.app", "scope": "allProcesses"])
    }
}
