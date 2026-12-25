import MassKillGuardCore
import MassKillGuardInterface
import System
import Testing

@Suite("Where a protected app is")
struct ProtectedAppPlaceTests {
    @Test("a script is only noticed in the folders whose files may be opened")
    func script() throws {
        let names = ["someone/Applications", "someone/Applications/Tools", "someone/Downloads", "Applications", "someone/Applications 2"]
        try withApps(
            "someone/Applications/Script.app/Contents/MacOS", "someone/Applications/Tools/Script.app/Contents/MacOS",
            "someone/Downloads/Script.app/Contents/MacOS", "Applications/Script.app/Contents/MacOS",
            "someone/Applications 2/Script.app/Contents/MacOS"
        ) { directory in
            func places(readableFolders: String...) -> [ProtectedAppPlace] {
                names.map { name in
                    ProtectedAppPlace(
                        of: ProtectedApp(path: directory.appending(name).appending("Script.app")),
                        readableFolders: readableFolders.map { directory.appending($0) }
                    )
                }
            }
            for name in names {
                try writeScript(into: directory.appending(name).appending("Script.app"))
            }
            let script = ProtectedAppPlace.doubtful(.startsWithScript)
            #expect(places(readableFolders: "*/Applications") == [script, script, .asWritten, .asWritten, .asWritten])
            #expect(places(readableFolders: "Applications", "someone/Downloads") == [.asWritten, .asWritten, script, script, .asWritten])
            #expect(places() == Array(repeating: .asWritten, count: 5))
        }
    }

    @Test("files are opened where apps usually are, but not where the system asks the user or a network can hang", arguments: [
        ("/Applications/Xcode.app", true),
        ("/Applications/Utilities/Tool.app", true),
        ("/System/Applications/Mail.app", true),
        ("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app", true),
        ("/Users/someone/Applications/Tool.app", true),
        ("/System/Volumes/Data/Applications/Xcode.app", true),
        ("/Users/someone/Downloads/Tool.app", false),
        ("/Users/someone/Desktop/Applications/Tool.app", false),
        ("/Users/someone/Documents/Tool.app", false),
        // In `/System` only at first sight.
        ("/System/Volumes/Data/Users/someone/Downloads/Tool.app", false),
        ("/Volumes/Server/Applications/Tool.app", false),
        ("/private/tmp/Tool.app", false),
    ] as [(FilePath, Bool)])
    func usualFolders(path: FilePath, mayOpen: Bool) {
        #expect(ProtectedAppPlace.mayOpenFiles(of: ProtectedApp(path: path)) == mayOpen)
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
            let app = ProtectedApp(path: directory.appending("App.app"))
            #expect(ProtectedAppPlace(of: app, readableFolders: [directory]) == .asWritten)
        }
    }

    @Test("an app that starts with a script is said to be doubtful, together with its scope")
    func textAboutScript() {
        func text(_ scope: ProtectedApp.Scope) -> String {
            ProtectedAppText.text(of: ProtectedApp(path: "/Applications/Script.app", scope: scope), at: .doubtful(.startsWithScript))
        }
        #expect(text(.mainProcess) == "Script (may not be protected, it starts with a script)")
        #expect(text(.allProcesses) == "Script (all processes, may not be protected, it starts with a script)")
    }
}
