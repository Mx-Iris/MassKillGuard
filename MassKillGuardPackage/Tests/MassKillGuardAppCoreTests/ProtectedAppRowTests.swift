import MassKillGuardAppCore
import MassKillGuardCore
import MassKillGuardInterface
import System
import Testing

@Suite("A protected app in the settings window")
struct ProtectedAppRowTests {
    @Test("an app that starts with a script may or may not be protected, whether it is applied or not", arguments: [true, false])
    func script(isApplied: Bool) {
        let row = ProtectedAppRow(
            ProtectedApp(path: "/Applications/Script.app"), isApplied: isApplied, place: .doubtful(.startsWithScript)
        )
        #expect(row.remark == "It starts with a script, so it may not be protected.")
        #expect(!row.isGone)
    }
}
