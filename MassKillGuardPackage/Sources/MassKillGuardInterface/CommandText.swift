/// How the names in the settings are written for people: in the settings window,
/// where they enter them, and in the password dialog, which tells what changes.
///
/// It is what a shell understands. A word with spaces is in quotation marks:
/// `'my program' run`. Commas separate one command from the next. Reading a text
/// that was made here gives back exactly the same names, whatever is in them.
public enum CommandText {
    /// Thrown when a quotation mark has no partner.
    public struct MissingQuotationMark: Error, Equatable, Sendable {}

    // MARK: - Commands

    /// Writes a command with its arguments.
    public static func text(of command: [String]) -> String {
        command.map(quoteIfNeeded).joined(separator: " ")
    }

    /// Writes several commands. One without any word is left out.
    public static func text(of commands: [[String]]) -> String {
        commands.filter { !$0.isEmpty }.map { text(of: $0) }.joined(separator: ", ")
    }

    /// Reads commands. Besides commas, the end of a line separates them too, and
    /// both kinds of quotation marks work. Outside of them a backslash takes away
    /// the meaning of the next character.
    public static func commands(in text: String) throws(MissingQuotationMark) -> [[String]] {
        var commands: [[String]] = []
        var command: [String] = []
        /// `nil` between two words, because a word can be empty.
        var word: String.UnicodeScalarView?
        var openQuotationMark: Unicode.Scalar?
        var isEscaped = false

        func add(_ scalar: Unicode.Scalar) {
            if word == nil {
                word = String.UnicodeScalarView()
            }
            word?.append(scalar)
        }
        func endWord() {
            if let endedWord = word {
                command.append(String(endedWord))
                word = nil
            }
        }
        func endCommand() {
            endWord()
            if !command.isEmpty {
                commands.append(command)
                command = []
            }
        }

        // Not character by character: an accent at the beginning of a word would
        // become one with the space before it.
        for scalar in text.unicodeScalars {
            if isEscaped {
                add(scalar)
                isEscaped = false
            } else if let quotationMark = openQuotationMark {
                if scalar == quotationMark {
                    openQuotationMark = nil
                } else {
                    add(scalar)
                }
            } else if scalar == "'" || scalar == "\"" {
                openQuotationMark = scalar
                word = word ?? String.UnicodeScalarView()
            } else if scalar == "\\" {
                isEscaped = true
            } else if scalar == "," || scalar == "\n" || scalar == "\r" {
                endCommand()
            } else if scalar.properties.isWhitespace {
                endWord()
            } else {
                add(scalar)
            }
        }
        if isEscaped {
            add("\\")
        }
        guard openQuotationMark == nil else {
            throw MissingQuotationMark()
        }
        endCommand()
        return commands
    }

    // MARK: - Names

    /// Writes names, in alphabetical order. Spaces need no quotation marks here.
    public static func text(ofNames names: some Sequence<String>) -> String {
        names.sorted().map { name in
            // A backslash at the end would take in the comma after the name.
            let isPlain = !name.unicodeScalars.contains("\\") && (try? self.names(in: name)) == [name]
            return isPlain ? name : quote(name)
        }.joined(separator: ", ")
    }

    /// Reads names with commas between them.
    public static func names(in text: String) throws(MissingQuotationMark) -> [String] {
        try commands(in: text).map { $0.joined(separator: " ") }
    }

    // MARK: - Quotation marks

    private static func quoteIfNeeded(_ word: String) -> String {
        let isPlain = !word.isEmpty && word.unicodeScalars.allSatisfy { scalar in
            !scalar.properties.isWhitespace && !["'", "\"", "\\", ","].contains(scalar)
        }
        return isPlain ? word : quote(word)
    }

    private static func quote(_ word: String) -> String {
        // Nothing has a meaning within these marks but the mark itself, which has
        // to stand outside of them.
        let parts = word.unicodeScalars.split(separator: "'", omittingEmptySubsequences: false).map { String($0) }
        return "'" + parts.joined(separator: #"'\''"#) + "'"
    }
}
