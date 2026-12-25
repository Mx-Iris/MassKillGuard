import Foundation
@testable import MassKillGuardEngine
import MassKillGuardInterface
import Testing

@Suite("What a notification says when no app shows it")
struct UserNotifierTests {
    @Test("a protected program is named, and only too many programs are a mass kill", arguments: [
        (
            LoggedEvent.Layer.launch, "manyPrograms(2)", ["/bin/cat": 2, "/Applications/Xcode.app": 12], "Mass kill stopped",
            "kill 4711 would have ended 14 processes of 2 programs. herdr pane w2A:p1. To allow it: sudo mass-kill-guard allow"
        ),
        (
            .signal, "protectedProgram(/Applications/Xcode.app)", ["/Applications/Xcode.app": 1], "Protected program not ended",
            "kill 4711 was about to end Xcode. herdr pane w2A:p1. To allow it: sudo mass-kill-guard allow"
        ),
        (
            .launch, "protectedProgram(/opt/homebrew/bin/herdr)", ["/opt/homebrew/bin/herdr": 1], "Protected program not ended",
            "kill 4711 did not run, because it would have ended herdr. herdr pane w2A:p1. To allow it: sudo mass-kill-guard allow"
        ),
    ] as [(LoggedEvent.Layer, String, [String: Int], String, String)])
    func texts(layer: LoggedEvent.Layer, reason: String, programs: [String: Int], title: String, body: String) {
        let texts = UserNotifier.texts(about: LoggedEvent(
            date: Date(timeIntervalSince1970: 1_800_014_400), layer: layer, outcome: .stopped, reason: reason,
            commandLine: ["kill", "4711"], user: 501, workingDirectory: "/tmp", herdrPane: "w2A:p1", ancestors: [], programs: programs
        ))
        #expect(texts.title == title)
        #expect(texts.body == body)
    }
}
