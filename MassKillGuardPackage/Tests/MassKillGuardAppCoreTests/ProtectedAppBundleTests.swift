import Darwin
import Foundation
import MassKillGuardAppCore
import MassKillGuardCore
import System
import Testing

@Suite("Apps that the user chooses")
struct ProtectedAppBundleTests {
    @Test("an app is found at its own path, with the scope that was asked for")
    func app() throws {
        let directory = try AppDirectory("My App 1.2.app/Contents/MacOS")
        let path = directory.path.appending("My App 1.2.app")
        #expect(ProtectedApp(at: directory.url("My App 1.2.app")) == ProtectedApp(path: path))
        #expect(ProtectedApp(at: directory.url("My App 1.2.app"), scope: .allProcesses) == ProtectedApp(path: path, scope: .allProcesses))
    }

    @Test("an app for the iPhone is one too, and so is an app inside of another one")
    func unusualApps() throws {
        let directory = try AppDirectory("Game.app/Wrapper/Game.app", "Outer.app/Contents/Applications/Inner.app/Contents/MacOS")
        for name in ["Game.app", "Outer.app/Contents/Applications/Inner.app"] {
            #expect(ProtectedApp(at: directory.url(name))?.path == directory.path.appending(name))
        }
    }

    @Test("links and aliases lead to the real place of the app")
    func detours() throws {
        let directory = try AppDirectory("Real.app/Contents/MacOS")
        try directory.link("Link.app", to: "Real.app")
        try directory.alias("Real.app alias", to: "Real.app")
        try directory.link("Link to alias", to: "Real.app alias")
        for name in ["Link.app", "Real.app alias", "Link to alias"] {
            #expect(ProtectedApp(at: directory.url(name))?.path == directory.path.appending("Real.app"), "\(name)")
        }
    }

    @Test("Safari is a link to another volume, and its real path protects it")
    func safari() throws {
        let app = try #require(ProtectedApp(at: URL(filePath: "/Applications/Safari.app")))
        #expect(app.path == "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        #expect(app.protects("/System/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari"))
    }

    @Test("the path on the data volume turns into the one that the system tells for processes")
    func dataVolume() throws {
        let directory = try AppDirectory("Real.app/Contents/MacOS")
        let path = directory.path.appending("Real.app")
        let url = URL(filePath: "/System/Volumes/Data\(path.string)")
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        #expect(ProtectedApp(at: url)?.path == path)
    }

    @Test("everything else is no app", arguments: [
        "Folder", "Empty.app", "File.app", "Missing.app", "Real.app/Contents", "Real.app/Contents/MacOS", "Real.app/Contents/MacOS/Real",
        "Link to folder.app", "Broken link.app", "Broken alias", "Pipe.app",
    ])
    func otherFiles(name: String) throws {
        let directory = try AppDirectory(
            "Folder/Contents/MacOS", "Empty.app/Contents", "Real.app/Contents/MacOS", "Gone.app/Contents/MacOS"
        )
        for file in ["File.app", "Real.app/Contents/MacOS/Real"] {
            try Data().write(to: directory.url(file))
        }
        try directory.link("Link to folder.app", to: "Folder")
        try directory.link("Broken link.app", to: "Missing.app")
        try directory.alias("Broken alias", to: "Gone.app")
        try FileManager.default.removeItem(at: directory.url("Gone.app"))
        #expect(mkfifo(directory.path.appending("Pipe.app").string, 0o600) == 0)
        #expect(ProtectedApp(at: directory.url(name)) == nil)
    }

    @Test("something on the web is no app, even when its path is the one of an app")
    func webAddress() throws {
        let url = try #require(URL(string: "https://example.com/Applications/Safari.app"))
        #expect(ProtectedApp(at: url) == nil)
    }
}
