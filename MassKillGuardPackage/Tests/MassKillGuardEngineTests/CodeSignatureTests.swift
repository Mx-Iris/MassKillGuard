import Foundation
@testable import MassKillGuardEngine
import Security
import Testing

@Suite("Recognizing programs by the team that has signed them")
struct CodeSignatureTests {
    /// Whether a program satisfies a requirement, by the rules of the system.
    private func program(at path: String, satisfies text: String) throws -> Bool {
        var requirement: SecRequirement?
        try #require(SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess)
        var program: SecStaticCode?
        try #require(SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &program) == errSecSuccess)
        return SecStaticCodeCheckValidity(try #require(program), [], requirement) == errSecSuccess
    }

    @Test("a requirement can be understood by the system, and a program of somebody else does not satisfy it")
    func requirement() throws {
        #expect(try !program(at: "/bin/ls", satisfies: CodeSignature.requirement(forTeam: "A1B2C3D4E5")))
        // So that a program that cannot be looked at does not pass for one of somebody else.
        #expect(try program(at: "/bin/ls", satisfies: "anchor apple"))
    }

    @Test("a program of the system comes from no team, and neither does one that does not exist")
    func noTeam() {
        #expect(CodeSignature.teamIdentifier(ofProgramAt: URL(filePath: "/bin/ls")) == nil)
        #expect(CodeSignature.teamIdentifier(ofProgramAt: URL(filePath: "/nothing/here")) == nil)
    }
}
