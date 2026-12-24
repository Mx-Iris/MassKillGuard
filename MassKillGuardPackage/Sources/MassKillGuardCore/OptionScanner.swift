/// Reads options the way `getopt` of macOS does, without its global state.
///
/// The first argument that is not an option ends the options for good. Every
/// later argument is an operand, even when it begins with a dash. That is what
/// turned `pkill -f cat -u me -n` into a search for four patterns.
struct OptionScanner {
    enum Failure: Error {
        case unknownOption(Character)
        case missingValue(Character)
    }

    private let optionsWithValue: Set<Character>
    private let plainOptions: Set<Character>
    private var remaining: ArraySlice<String>
    private var cluster: Substring = ""

    /// - Parameter specification: The options in the format of `getopt`, where a
    ///   colon follows an option that takes a value.
    init(_ arguments: ArraySlice<String>, specification: String) {
        var optionsWithValue: Set<Character> = []
        var plainOptions: Set<Character> = []
        var previous: Character?
        for character in specification {
            if character == ":" {
                if let previous {
                    plainOptions.remove(previous)
                    optionsWithValue.insert(previous)
                }
            } else {
                plainOptions.insert(character)
                previous = character
            }
        }
        self.optionsWithValue = optionsWithValue
        self.plainOptions = plainOptions
        remaining = arguments
    }

    /// What is left after the options.
    var operands: [String] {
        Array(remaining)
    }

    /// The next option, or `nil` when the options end.
    mutating func next() throws -> (option: Character, value: String?)? {
        if cluster.isEmpty {
            guard let argument = remaining.first, argument.count > 1, argument.hasPrefix("-") else {
                return nil
            }
            remaining.removeFirst()
            guard argument != "--" else {
                return nil
            }
            cluster = argument.dropFirst()
        }
        let option = cluster.removeFirst()
        if plainOptions.contains(option) {
            return (option, nil)
        }
        guard optionsWithValue.contains(option) else {
            throw Failure.unknownOption(option)
        }
        if !cluster.isEmpty {
            defer { cluster = "" }
            return (option, String(cluster))
        }
        guard let value = remaining.popFirst() else {
            throw Failure.missingValue(option)
        }
        return (option, value)
    }
}
