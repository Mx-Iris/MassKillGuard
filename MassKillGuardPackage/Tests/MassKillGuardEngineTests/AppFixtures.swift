import Foundation
import System

/// Makes apps, or what looks like them from outside, in a directory without symbolic
/// links in its path. The usual one for temporary files has some.
func withApps(_ names: String..., body: (_ directory: FilePath) throws -> Void) throws {
    let directory = FilePath("/private/tmp/MassKillGuardEngineTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(atPath: directory.string) }
    for name in names {
        try FileManager.default.createDirectory(atPath: directory.appending(name).string, withIntermediateDirectories: true)
    }
    try body(directory)
}

/// Gives an app a script as its main program.
func writeScript(into app: FilePath) throws {
    let contents = app.appending("Contents")
    try write(["CFBundleExecutable": "launcher"], to: contents.appending("Info.plist"))
    try write("#!/bin/sh\nexec java", to: contents.appending("MacOS/launcher"))
}

func write(_ text: String, to file: FilePath) throws {
    try Data(text.utf8).write(to: URL(filePath: file.string))
}

func write(_ properties: [String: String], to file: FilePath) throws {
    try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0).write(to: URL(filePath: file.string))
}
