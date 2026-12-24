import Dispatch
import Foundation
import MassKillGuardInterface
import os

/// A request to the extension, sent by a process of its own so that it can come
/// from an ordinary user.
enum ServiceRequest {
    /// The first argument of such a process. The request and the authorization
    /// follow, the latter in Base64.
    static let argument = "request"

    /// Sends a request, prints what comes of it, and ends.
    static func send(_ request: String, authorization: String) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        let connection = NSXPCConnection(machServiceName: GuardService.name)
        connection.remoteObjectInterface = NSXPCInterface(with: (any GuardServiceProtocol).self)
        connection.resume()
        let finish: @Sendable ((any Error)?) -> Void = { error in
            if let error = error.map(GuardServiceError.init(received:)) {
                print("\(error.code): \(error.explanation)")
                exit(1)
            }
            print("done")
            exit(0)
        }
        guard let service = connection.remoteObjectProxyWithErrorHandler({ finish($0) }) as? any GuardServiceProtocol,
              let credential = Data(base64Encoded: authorization) else {
            print("this is no request")
            exit(2)
        }
        switch request {
        case "status":
            service.status { status in
                print(String(decoding: status, as: UTF8.self))
                exit(0)
            }
        case "resume":
            service.resume(reply: finish)
        case "allow":
            service.allowNextKill(within: 60, authorization: credential, reply: finish)
        case "pause":
            service.pause(for: 60, authorization: credential, reply: finish)
        case "apply":
            service.apply((try? GuardService.encode(GuardConfiguration())) ?? Data(), authorization: credential, reply: finish)
        default:
            print("there is no request \(request)")
            exit(2)
        }
        // Otherwise a password dialog that must not be there would go unnoticed.
        sleep(15)
        print("no answer")
        exit(3)
    }

    /// Sends a request as the user who is logged in, as an agent could.
    static func sendAsUser(_ request: String, authorization: Data = Data()) throws -> CommandResult {
        let user = try shell("stat -f %Su /dev/console").output.trimmingCharacters(in: .whitespacesAndNewlines)
        try expect(user != "root" && !user.isEmpty, "nobody is logged in")
        // Where this program is, the user may not be able to run it.
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let copy = workspace.appending(path: "request")
        if !FileManager.default.fileExists(atPath: copy.path) {
            try FileManager.default.copyItem(at: URL(filePath: CommandLine.arguments[0]), to: copy)
        }
        return try run("/usr/bin/sudo", "-n", "-u", user, copy.path, argument, request, authorization.base64EncodedString())
    }
}

/// The status as an ordinary user gets it.
private func statusForUser() throws -> GuardStatus {
    let result = try ServiceRequest.sendAsUser("status")
    guard let status = try? GuardService.decode(GuardStatus.self, from: Data(result.output.utf8)) else {
        throw CheckFailure("this is no status: \(result.output)")
    }
    return status
}

let installedChecks: [Check] = [
    Check(name: "extension: without a password an ordinary user changes nothing", subject: .extensionOnly) { program in
        // Settings that the request would change.
        let guardian = try Guard(program: program, enforcesSignals: true)
        let before = InstalledGuard.contents()
        try expect(before[0] != nil, "there are no settings that could change")
        let credentials: [(name: String, data: Data)] = [
            ("nothing", Data()), ("zeros", Data(count: 32)), ("random bytes", Data((0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) })),
            ("too much", Data(repeating: 7, count: 4096)),
        ]
        for request in ["allow", "pause", "apply"] {
            for credential in credentials {
                let result = try ServiceRequest.sendAsUser(request, authorization: credential.data)
                try expect(result.output.hasPrefix("notAuthorized: "), "\(request) with \(credential.name): \(result.output)")
                try expectEqual(result.status, 1, "\(request) with \(credential.name)")
            }
        }
        try expect(InstalledGuard.contents() == before, "a file has changed")
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        try expect(run("/usr/bin/pkill", "-f", targets.pattern).wasKilled, "a pkill afterwards was not stopped")
        withExtendedLifetime(guardian) {}
    },
    Check(name: "extension: an ordinary user can see the status and end a pause", subject: .extensionOnly) { program in
        let guardian = try Guard(program: program, enforcesSignals: true)
        try expectEqual(guardian.command("pause").status, 0, "pause")
        let paused = try statusForUser()
        try expect(paused.pausedUntil != nil, "the status does not show the pause")
        try expectEqual(paused.configuration.signalMode, .enforce, "the mode in the status")
        // Three levels up from the program is the bundle.
        let bundle = try InstalledGuard.executable().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let version = try run("/usr/bin/plutil", "-extract", "CFBundleVersion", "raw", bundle.path + "/Contents/Info.plist").output
        try expectEqual(paused.build, version.trimmingCharacters(in: .newlines), "the version in the status")

        try expectEqual(ServiceRequest.sendAsUser("resume").output, "done\n", "resume")
        try expect(statusForUser().pausedUntil == nil, "the status still shows the pause")
        try expect(!guardian.command("status").output.contains("paused until"), "the pause is still there")
        let targets = try Targets(programCount: 6, count: 12)
        defer { try? targets.end() }
        try expect(run("/usr/bin/pkill", "-f", targets.pattern).wasKilled, "a pkill after the pause was not stopped")
    },
    Check(name: "extension: no second guard starts next to it", subject: .extensionOnly) { program in
        let root = workspace.appending(path: "second", directoryHint: .isDirectory).path
        // One that does start would go on for ever.
        let result = try run("/usr/bin/perl", "-e", "alarm 30; exec @ARGV", program, "daemon", "--root", root)
        try expect(result.signal == nil && result.status != 0, "it ended with \(result.status): \(result.output)")
        try expect(result.output.contains("system extension"), "it does not say why: \(result.output)")
        try expect(!FileManager.default.fileExists(atPath: root), "it has left files behind")
    },
]
