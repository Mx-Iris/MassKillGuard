import MassKillGuardInterface
import Testing

@Suite("How commands and names are written")
struct CommandTextTests {
    @Test("words with spaces are in quotation marks, and commas separate commands", arguments: [
        ([["herdr", "server"]], "herdr server"),
        ([["my program", "run"], ["tmux"]], "'my program' run, tmux"),
        ([["it's"]], #"'it'\''s'"#),
        ([["a,b"], [""]], "'a,b', ''"),
        ([], ""),
    ] as [([[String]], String)])
    func commands(commands: [[String]], text: String) throws {
        #expect(CommandText.text(of: commands) == text)
        #expect(try CommandText.commands(in: text) == commands)
    }

    @Test("reading a text that was made here gives back the same words", arguments: [
        " ", "  a  ", "'", "''", "\"", "\\", "a\\", "\\'", ",", ", ", "a\nb", "\r\n", "\u{A0}", "\u{2028}",
        // An accent without a letter would become one with the space before it.
        "\u{301}a", "a\u{301}", "👩‍👩‍👧", "--flag=\"a b\"", "it's, 'fine'", "‘curly’",
    ])
    func roundTrip(word: String) throws {
        let commands = [[word], ["program", word, word], [word, "", word]]
        #expect(try CommandText.commands(in: CommandText.text(of: commands)) == commands)
        #expect(try CommandText.names(in: CommandText.text(ofNames: [word, "claude"])).sorted() == [word, "claude"].sorted())
    }

    @Test("what people write is understood", arguments: [
        (#"  "my program"   run ,, tmux,"#, [["my program", "run"], ["tmux"]]),
        ("herdr server\ntmux", [["herdr", "server"], ["tmux"]]),
        (#"my\ program run"#, [["my program", "run"]]),
        (#"/Applications/'My App'/run"#, [["/Applications/My App/run"]]),
        (#"a\"#, [[#"a\"#]]),
        (" , ", []),
    ] as [(String, [[String]])])
    func input(text: String, commands: [[String]]) throws {
        #expect(try CommandText.commands(in: text) == commands)
    }

    @Test("a quotation mark without its partner is a mistake", arguments: ["'", "a 'b", #"a "b' c"#, "it's"])
    func missingQuotationMark(text: String) {
        #expect(throws: CommandText.MissingQuotationMark.self) { try CommandText.commands(in: text) }
        #expect(throws: CommandText.MissingQuotationMark.self) { try CommandText.names(in: text) }
    }

    @Test("names need quotation marks only when they could not be read otherwise")
    func names() throws {
        #expect(CommandText.text(ofNames: ["codex", "my agent", "claude"]) == "claude, codex, my agent")
        #expect(CommandText.text(ofNames: ["a,b", "", "a  b", "it's"]) == #"'', 'a  b', 'a,b', 'it'\''s'"#)
        #expect(try CommandText.names(in: "claude, my agent , 'a,b'") == ["claude", "my agent", "a,b"])
    }

    @Test("an empty command is nothing that could be entered")
    func emptyCommands() {
        #expect(CommandText.text(of: [[], ["tmux"], []]) == "tmux")
    }
}
