import Foundation
import Security

/// Recognizes programs of the same origin by the team that has signed them.
public enum CodeSignature {
    /// What another program has to satisfy to come from the team that has signed
    /// this one. `nil` when no team has: an ad hoc signature says nothing about
    /// where a program comes from.
    public static var requirementForSameTeam: String? {
        var code: SecCode?
        var program: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &program) == errSecSuccess, let program
        else {
            return nil
        }
        return teamIdentifier(of: program).map(requirement(forTeam:))
    }

    /// The certificate has to come from Apple, who has checked the team. Anybody
    /// can make another one that names it.
    static func requirement(forTeam teamIdentifier: String) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

    static func teamIdentifier(ofProgramAt url: URL) -> String? {
        var program: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &program) == errSecSuccess, let program else {
            return nil
        }
        return teamIdentifier(of: program)
    }

    private static func teamIdentifier(of program: SecStaticCode) -> String? {
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(program, flags, &information) == errSecSuccess else {
            return nil
        }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
