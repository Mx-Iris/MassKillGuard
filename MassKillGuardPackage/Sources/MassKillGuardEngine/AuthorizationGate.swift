public import Foundation
import FoundationToolbox
import MassKillGuardInterface
import os
import Security

/// Tells whether an administrator wants what somebody asks for.
protocol AuthorizationVerifying: Sendable {
    /// Makes sure that the password will be asked for.
    func register() throws

    /// Asks for the password of an administrator, and only returns when it was
    /// right. That can take as long as the user likes.
    ///
    /// - Parameters:
    ///   - authorization: The external form of an `AuthorizationRef`.
    ///   - prompt: What the password is for, as a sentence.
    ///   - allowsInteraction: Whether a dialog may come up. Without one this
    ///     always throws, because no earlier password counts.
    func verify(_ authorization: Data, prompt: String, allowsInteraction: Bool) throws
}

/// Asks for the password of an administrator with a right of its own.
///
/// The extension does this itself: whoever connects to it could claim to have
/// asked already.
@Loggable(subsystem: "local.mass-kill-guard")
public struct AuthorizationGate: AuthorizationVerifying {
    /// Creates a gate.
    public init() {}

    // MARK: - The right

    /// The rule of the right. The password is good for one request: it does not
    /// last (`timeout`), nobody else can use it (`shared`), and being root is
    /// not enough (`allow-root`).
    private static var definition: [String: NSObject] {
        [
            "class": "user" as NSString, "group": "admin" as NSString, "authenticate-user": true as NSNumber,
            "allow-root": false as NSNumber, "session-owner": false as NSNumber,
            "shared": false as NSNumber, "timeout": 0 as NSNumber,
        ]
    }

    /// What the system adds to a rule. None of it makes the rule easier to meet.
    private static let additionalKeys: Set<String> = [
        "comment", "created", "identifier", "modified", "requirement", "tries", "version",
    ]

    /// Writes the rule and reads it back, unless it is there already.
    ///
    /// Everybody may add a right that does not exist yet, so somebody could
    /// have put one that asks for nothing in this place. Needs root to replace
    /// it.
    public func register() throws {
        if let current = Self.currentDefinition() {
            let expectedKeys = Self.additionalKeys.union(Self.definition.keys)
            if Self.matches(current), expectedKeys.isSuperset(of: current.keys) {
                return
            }
            #log(.error, "the right \(GuardService.rightName, privacy: .public) had another rule and is replaced")
        }
        try Self.modifyRights { authorization in
            AuthorizationRightSet(authorization, GuardService.rightName, Self.definition as CFDictionary, nil, nil, nil)
        }
        // Writing replaces everything, so nothing else can be left of the old one.
        guard let current = Self.currentDefinition(), Self.matches(current) else {
            throw GuardServiceError(.failed, "The system does not keep the rule that asks for a password.")
        }
    }

    /// Takes the right away again. Needs root.
    public func remove() throws {
        try Self.modifyRights { AuthorizationRightRemove($0, GuardService.rightName) }
    }

    private static func currentDefinition() -> [String: Any]? {
        var definition: CFDictionary?
        guard AuthorizationRightGet(GuardService.rightName, &definition) == errAuthorizationSuccess else {
            return nil
        }
        return definition as? [String: Any]
    }

    private static func matches(_ current: [String: Any]) -> Bool {
        definition.allSatisfy { key, value in value.isEqual(current[key]) }
    }

    private static func modifyRights(_ modify: (AuthorizationRef) -> OSStatus) throws {
        var authorization: AuthorizationRef?
        var status = AuthorizationCreate(nil, nil, [], &authorization)
        if status == errAuthorizationSuccess, let authorization {
            status = modify(authorization)
            AuthorizationFree(authorization, [])
        }
        guard status == errAuthorizationSuccess else {
            throw GuardServiceError(.failed, "The rule that asks for a password cannot be changed (\(status)).")
        }
    }

    // MARK: - The password

    public func verify(_ authorization: Data, prompt: String, allowsInteraction: Bool) throws {
        var form = AuthorizationExternalForm()
        guard authorization.count == MemoryLayout.size(ofValue: form) else {
            throw GuardServiceError(.notAuthorized, "The request came without a valid authorization.")
        }
        // Without its rule the right would fall under the one for all unknown
        // rights, where an earlier password counts for a while.
        try register()

        withUnsafeMutableBytes(of: &form) { _ = authorization.copyBytes(to: $0) }
        var internalized: AuthorizationRef?
        guard AuthorizationCreateFromExternalForm(&form, &internalized) == errAuthorizationSuccess, let internalized else {
            throw GuardServiceError(.notAuthorized, "The request came without a valid authorization.")
        }
        // Destroying rights here would also lock what the user has unlocked in
        // other apps.
        defer { AuthorizationFree(internalized, []) }

        // Nobody can have the right before the password was asked for here. An
        // authorization can be made in a way that keeps rights in spite of the
        // timeout, and one password would be good for ever.
        guard Self.obtainRight(for: internalized, prompt: prompt, flags: []) != errAuthorizationSuccess else {
            throw GuardServiceError(.notAuthorized, "The request came with a right that nobody was asked for.")
        }
        // What is obtained is not kept, so that the next request asks again.
        var flags: AuthorizationFlags = [.extendRights, .destroyRights]
        if allowsInteraction {
            flags.insert(.interactionAllowed)
        }
        let status = Self.obtainRight(for: internalized, prompt: prompt, flags: flags)
        switch status {
        case errAuthorizationSuccess:
            return
        case errAuthorizationCanceled:
            throw GuardServiceError(.cancelled, "The password was not entered.")
        case errAuthorizationInteractionNotAllowed:
            throw GuardServiceError(.notAuthorized, "The password cannot be asked for here.")
        case errAuthorizationDenied:
            throw GuardServiceError(.notAuthorized, "This needs the password of an administrator.")
        default:
            throw GuardServiceError(.notAuthorized, "The password could not be checked (\(status)).")
        }
    }

    private static func obtainRight(for authorization: AuthorizationRef, prompt: String, flags: AuthorizationFlags) -> OSStatus {
        GuardService.rightName.withCString { rightName in
            kAuthorizationEnvironmentPrompt.withCString { promptName in
                prompt.withCString { text in
                    var right = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
                    var explanation = AuthorizationItem(
                        name: promptName, valueLength: prompt.utf8.count, value: UnsafeMutableRawPointer(mutating: text), flags: 0
                    )
                    return withUnsafeMutablePointer(to: &right) { right in
                        withUnsafeMutablePointer(to: &explanation) { explanation in
                            var rights = AuthorizationRights(count: 1, items: right)
                            var environment = AuthorizationEnvironment(count: 1, items: explanation)
                            return AuthorizationCopyRights(authorization, &rights, &environment, flags, nil)
                        }
                    }
                }
            }
        }
    }
}
