import Darwin
import Foundation
import MassKillGuardEngine
import MassKillGuardInterface
import Security

/// An authorization that nobody has entered a password for, as an app makes it.
private final class Credential {
    private let authorization: AuthorizationRef
    let externalForm: Data

    init() throws {
        authorization = try makeAuthorization()
        var form = AuthorizationExternalForm()
        let status = AuthorizationMakeExternalForm(authorization, &form)
        externalForm = withUnsafeBytes(of: form) { Data($0) }
        try expectEqual(status, errAuthorizationSuccess, "AuthorizationMakeExternalForm")
    }

    deinit {
        AuthorizationFree(authorization, [])
    }

    /// Asks the system for the right without any dialog.
    func obtainRight() -> OSStatus {
        GuardService.rightName.withCString { name in
            var right = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &right) { right in
                var rights = AuthorizationRights(count: 1, items: right)
                return AuthorizationCopyRights(authorization, &rights, nil, [.extendRights], nil)
            }
        }
    }
}

private func makeAuthorization() throws -> AuthorizationRef {
    var authorization: AuthorizationRef?
    let status = AuthorizationCreate(nil, nil, [], &authorization)
    guard status == errAuthorizationSuccess, let authorization else {
        throw CheckFailure("AuthorizationCreate: \(status)")
    }
    return authorization
}

/// Makes a credential for another process and keeps it valid until the standard
/// input ends.
func offerCredential() -> Never {
    alarm(60)
    guard let credential = try? Credential() else {
        exit(1)
    }
    print(credential.externalForm.base64EncodedString())
    _ = try? FileHandle.standardInput.readToEnd()
    withExtendedLifetime(credential) {}
    exit(0)
}

/// The rule of the right, or `nil` when there is none.
private func currentRule() -> [String: Any]? {
    var rule: CFDictionary?
    guard AuthorizationRightGet(GuardService.rightName, &rule) == errAuthorizationSuccess else {
        return nil
    }
    return rule as? [String: Any]
}

/// Puts another rule in the place of the right.
private func replaceRule(with rule: [String: Any]) throws {
    let authorization = try makeAuthorization()
    defer { AuthorizationFree(authorization, []) }
    let status = AuthorizationRightSet(authorization, GuardService.rightName, rule as CFDictionary, nil, nil, nil)
    try expectEqual(status, errAuthorizationSuccess, "AuthorizationRightSet")
}

/// Leaves the right as it was: an installed extension has registered it too.
private func restoringRight(_ body: (AuthorizationGate) throws -> Void) throws {
    let gate = AuthorizationGate()
    let wasRegistered = currentRule() != nil
    defer {
        do {
            if wasRegistered {
                try gate.register()
            } else {
                try gate.remove()
            }
        } catch {
            print("the right \(GuardService.rightName) is left behind: \(error)")
        }
    }
    try body(gate)
    if !wasRegistered {
        try gate.remove()
        try expect(currentRule() == nil, "the right is still there")
    }
}

private func expectRefusal(_ gate: AuthorizationGate, _ credential: Data, _ subject: String) throws {
    do {
        try gate.verify(credential, prompt: "A check asks for this. Cancel it.", allowsInteraction: false)
    } catch let error as GuardServiceError {
        try expectEqual(error.code, .notAuthorized, subject)
        return
    }
    throw CheckFailure("\(subject) was accepted")
}

/// The part of the rule that decides who gets the right.
private func expectStrictRule() throws {
    guard let rule = currentRule() else {
        throw CheckFailure("there is no rule")
    }
    try expectEqual(rule["class"] as? String, "user", "class")
    try expectEqual(rule["group"] as? String, "admin", "group")
    try expectEqual(rule["authenticate-user"] as? Bool, true, "authenticate-user")
    try expectEqual(rule["timeout"] as? Int, 0, "timeout")
    for key in ["allow-root", "session-owner", "shared"] {
        try expectEqual(rule[key] as? Bool, false, key)
    }
    try expect(rule["mechanisms"] == nil && rule["default-prompt"] == nil, "something of another rule is left: \(rule)")
}

let authorizationChecks: [Check] = [
    Check(name: "authorization: without a password nobody gets through, not even root") { _ in
        try restoringRight { gate in
            try gate.register()
            try expectStrictRule()
            let own = try Credential()
            try expectRefusal(gate, own.externalForm, "a credential of root")
            // A second time, in case the first has left something behind.
            try expectRefusal(gate, own.externalForm, "the same credential of root")

            // Where this program is, an ordinary user may not be able to run it.
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let copy = workspace.appending(path: "credential-\(UUID().uuidString.prefix(8))")
            try FileManager.default.copyItem(at: URL(filePath: CommandLine.arguments[0]), to: copy)
            let helper = Process()
            let (input, output) = (Pipe(), Pipe())
            helper.executableURL = URL(filePath: "/usr/bin/sudo")
            helper.arguments = ["-n", "-u", "nobody", copy.path, "credential"]
            helper.standardInput = input
            helper.standardOutput = output
            try helper.run()
            defer {
                try? input.fileHandleForWriting.close()
                helper.waitUntilExit()
            }
            let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            guard let foreign = Data(base64Encoded: line.trimmingCharacters(in: .whitespacesAndNewlines)), foreign.count == 32 else {
                throw CheckFailure("an ordinary user could not make a credential: \(line)")
            }
            try expectRefusal(gate, foreign, "a credential of an ordinary user")
        }
    },
    Check(name: "authorization: a permissive right that somebody has put there is corrected") { _ in
        let permissiveRules: [[String: Any]] = [
            ["class": "allow"],
            [
                "class": "user", "group": "admin", "authenticate-user": true, "allow-root": true, "session-owner": false,
                "shared": true, "timeout": 300, "default-prompt": ["": "Your Mac needs an update."],
            ],
        ]
        for rule in permissiveRules {
            try restoringRight { gate in
                let credential = try Credential()
                try replaceRule(with: rule)
                try expectEqual(credential.obtainRight(), errAuthorizationSuccess, "the right with the permissive rule")
                try gate.register()
                try expectStrictRule()
                try expect(credential.obtainRight() != errAuthorizationSuccess, "the right can still be obtained")

                // Also when it happens after the extension has started.
                try replaceRule(with: rule)
                try expectRefusal(gate, credential.externalForm, "a credential with a permissive right")
                try expectStrictRule()
            }
        }
    },
    Check(name: "authorization: a rule that only differs in its prompt is corrected") { _ in
        try restoringRight { gate in
            try replaceRule(with: [
                "class": "user", "group": "admin", "authenticate-user": true, "allow-root": false, "session-owner": false,
                "shared": false, "timeout": 0, "default-prompt": ["": "Your Mac needs an update."],
            ])
            try expect(currentRule()?["default-prompt"] != nil, "the system does not keep the prompt")
            try gate.register()
            try expectStrictRule()
        }
    },
    Check(name: "authorization: made-up and outdated credentials are refused") { _ in
        try restoringRight { gate in
            try gate.register()
            for count in [0, 31, 33, 1_000_000] {
                try expectRefusal(gate, Data(repeating: 7, count: count), "\(count) bytes")
            }
            try expectRefusal(gate, Data(count: 32), "zeros")
            try expectRefusal(gate, Data((0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) }), "random bytes")
            let outdated = try Credential().externalForm
            try expectRefusal(gate, outdated, "a credential that is gone")
        }
    },
]
