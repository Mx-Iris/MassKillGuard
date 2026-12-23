@testable import MassKillGuardCore
import Testing

@Suite("The size of an expression")
struct ExpressionSizeTests {
    @Test("repetitions multiply what they apply to", arguments: [
        ("abc", 3), ("a{10}", 10), ("ab{10}", 11), ("(ab){10}", 20), ("((ab){10}c){3}", 63), ("a{2,5}", 5), ("a{7,}", 7),
        ("[]a{3}]{4}", 4), ("[^]x]{4}", 4), (#"\({5}"#, 5), ("a|(b|c){3}", 11), ("", 0), ("{3}", 0), (")a", 2), ("(a", 1),
    ])
    func sizes(pattern: String, size: Int) {
        #expect(ExpressionSize.estimate(pattern) == size)
    }

    @Test("what takes gigabytes or minutes is recognized", arguments: [
        "((((a{255}){255}){255}){255})", "(((a{255}){255}){255})", "(a{255}b{255}){255}", "((a?){50}){40}", "((a*){50}){40}",
    ])
    func huge(pattern: String) {
        #expect(ExpressionSize.estimate(pattern) > ExpressionSize.limit)
    }
}
