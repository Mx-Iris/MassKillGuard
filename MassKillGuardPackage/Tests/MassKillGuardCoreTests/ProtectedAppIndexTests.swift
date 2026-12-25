import MassKillGuardCore
import ProcessInformationCore
import System
import Testing

@Suite("Who may end the processes of a protected app")
struct ProtectedAppIndexTests {
    private let xcode: FilePath = "/Applications/Xcode.app/Contents/MacOS/Xcode"
    private let compiler: FilePath = "/Applications/Xcode.app/Contents/Developer/usr/bin/swift-frontend"
    private let simulator: FilePath = "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator"
    private let simulatorHelper: FilePath = "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/Helpers/Helper"

    private let protectedXcode = ProtectedApp(path: "/Applications/Xcode.app", scope: .allProcesses)
    private let protectedSimulator = ProtectedApp(path: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app")

    /// What protects a process from another one.
    private func protection(
        of target: FilePath, from sender: FilePath, arguments: [String] = [], under policy: KillPolicy
    ) -> FilePath? {
        policy.target(100, executablePath: target, arguments: arguments, herdrPane: nil, sender: sender).protection?.path
    }

    @Test("the main process of a protected app may end what belongs to the app, and nobody else may")
    func ownProcesses() {
        let notes: FilePath = "/Applications/Notes+.app/Contents/MacOS/Notes+"
        let protectedNotes = ProtectedApp(path: "/Applications/Notes+.app")
        let policy = KillPolicy(protectedApps: [protectedXcode, protectedNotes])
        #expect(protection(of: compiler, from: xcode, under: policy) == nil)
        #expect(protection(of: xcode, from: compiler, under: policy) == protectedXcode.path)
        #expect(protection(of: compiler, from: "/bin/zsh", under: policy) == protectedXcode.path)
        #expect(protection(of: notes, from: xcode, under: policy) == protectedNotes.path)
        #expect(protection(of: compiler, from: "/Applications/Xcode-26.6.0.app/Contents/MacOS/Xcode", under: policy) == protectedXcode.path)
        #expect(protection(of: compiler, from: xcode, under: KillPolicy()) == nil)
    }

    @Test("an app that is protected itself is not the business of the app around it")
    func nestedApp() {
        for apps in [[protectedXcode, protectedSimulator], [protectedSimulator, protectedXcode]] {
            let policy = KillPolicy(protectedApps: apps)
            #expect(protection(of: simulator, from: xcode, under: policy) == protectedSimulator.path)
            // Only the outer app protects this one, and either of them may end it.
            #expect(protection(of: simulatorHelper, from: xcode, under: policy) == nil)
            #expect(protection(of: simulatorHelper, from: simulator, under: policy) == nil)
            #expect(protection(of: simulatorHelper, from: "/bin/zsh", under: policy) == protectedXcode.path)
            #expect(protection(of: xcode, from: simulator, under: policy) == protectedXcode.path)
        }
    }

    @Test("the app inside may end its own processes, although the one around it is protected too")
    func processesOfNestedApp() {
        let policy = KillPolicy(protectedApps: [
            protectedXcode, ProtectedApp(path: protectedSimulator.path, scope: .allProcesses),
        ])
        #expect(protection(of: simulatorHelper, from: simulator, under: policy) == nil)
        #expect(protection(of: simulatorHelper, from: xcode, under: policy) == protectedSimulator.path)
    }

    @Test("a command that should never end is not the business of the app that it is in")
    func protectedCommand() {
        let policy = KillPolicy(protectedCommands: [["server", "run"]], protectedApps: [protectedXcode])
        let server: FilePath = "/Applications/Xcode.app/Contents/Helpers/server"
        #expect(protection(of: server, from: xcode, arguments: ["server", "run"], under: policy) == "/Applications/Xcode.app")
        #expect(protection(of: server, from: xcode, arguments: ["server", "stop"], under: policy) == nil)
    }

    @Test("an app that was moved away while it is open is known by the place where it was started")
    func movedApp() {
        let (moved, movedCompiler) = (FilePath("/private/tmp/Old/Xcode.app/Contents/MacOS/Xcode"), FilePath("/private/tmp/Old/swift-frontend"))
        func protection(of target: FilePath, startedAt place: FilePath, from sender: FilePath = "/bin/zsh", _ apps: ProtectedApp...) -> FilePath? {
            self.protection(of: target, from: sender, arguments: [place.string, "--option"], under: KillPolicy(protectedApps: apps))
        }
        #expect(protection(of: moved, startedAt: xcode, protectedXcode) == protectedXcode.path)
        #expect(protection(of: moved, startedAt: xcode, ProtectedApp(path: protectedXcode.path)) == protectedXcode.path)
        // The same rules as for the executable: which processes, and who may.
        #expect(protection(of: movedCompiler, startedAt: compiler, protectedXcode) == protectedXcode.path)
        #expect(protection(of: movedCompiler, startedAt: compiler, ProtectedApp(path: protectedXcode.path)) == nil)
        #expect(protection(of: movedCompiler, startedAt: compiler, from: xcode, protectedXcode) == nil)
        #expect(protection(of: moved, startedAt: "Xcode.app/Contents/MacOS/Xcode", protectedXcode) == nil)
        #expect(protection(of: moved, startedAt: "/Applications/Other.app/Contents/MacOS/Xcode", protectedXcode) == nil)
        #expect(protection(of: moved, startedAt: xcode) == nil)
    }

    @Test("a path that is longer than any real one is not looked at, so that nobody can keep the guard busy with it")
    func endlessPath() {
        let start = "/Applications/Xcode.app/Contents/Frameworks/"
        func protection(of path: String) -> FilePath? {
            self.protection(of: "/usr/bin/tail", from: "/bin/zsh", arguments: [path], under: KillPolicy(protectedApps: [protectedXcode]))
        }
        let longest = start + String(repeating: "a", count: 1024 - start.utf8.count)
        #expect(protection(of: longest) == protectedXcode.path)
        #expect(protection(of: longest + "a") == nil)
        // What somebody would write who wants the guard to be busy.
        #expect(protection(of: start + String(repeating: "a.app/", count: 2000)) == nil)
    }

    @Test("what a process runs counts more than where it says that it was started")
    func executableFirst() {
        let notes = ProtectedApp(path: "/Applications/Notes+.app")
        let policy = KillPolicy(protectedApps: [protectedXcode, notes])
        #expect(protection(of: xcode, from: "/bin/zsh", arguments: ["/Applications/Notes+.app/Contents/MacOS/Notes+"], under: policy)
            == protectedXcode.path)
    }

    @Test("an app that the system runs from another place may end its own processes too")
    func translocatedApp() {
        let place: FilePath = "/private/var/folders/ab/cd12/T/AppTranslocation/5C9A4C57-0000-4000-8000-000000000000/d/Notes+.app/Contents"
        let policy = KillPolicy(protectedApps: [ProtectedApp(path: "/Users/someone/Downloads/Notes+.app", scope: .allProcesses)])
        #expect(protection(of: place.appending("Helpers/Helper"), from: place.appending("MacOS/Notes+"), under: policy) == nil)
        #expect(protection(of: place.appending("MacOS/Notes+"), from: place.appending("Helpers/Helper"), under: policy)
            == "/Users/someone/Downloads/Notes+.app")
    }
}
