import MassKillGuardCore
import MassKillGuardInterface
import System
import Testing

@Suite("Why a kill is denied, for a terminal")
struct VerdictTextTests {
    @Test("every reason says what was too much", arguments: [
        (.manyPrograms(14), "because these are 14 different programs, and 5 are too many"),
        (.severalAgentSessions(3), "because 3 agent sessions would end, and 2 are too many"),
        (
            .protectedProgram(ProgramIdentity(executablePath: "/Applications/Xcode.app/Contents/MacOS/Xcode")),
            "because this is protected: /Applications/Xcode.app"
        ),
        // A name cannot change what the terminal shows.
        (.protectedProgram(ProgramIdentity(executablePath: "/opt/a\u{1B}[2J")), "because this is protected: /opt/a\\u{1b}[2J"),
    ] as [(Verdict.Reason, String)])
    func reasons(reason: Verdict.Reason, text: String) {
        #expect(VerdictText.explanation(of: reason, under: KillPolicy()) == text)
    }
}
