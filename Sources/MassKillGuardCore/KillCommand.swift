import Darwin

/// What a command line asks `pkill` or `killall` to do.
public struct KillCommand: Equatable, Sendable {
    /// A program that ends processes by name.
    public enum Tool: String, Sendable {
        case pkill
        case killall
    }

    /// The signal it sends.
    public var signalNumber: Int32

    /// Whom it sends the signal to.
    public var selection: ProcessSelection

    /// The operands that look like options. The tool searches for them, which
    /// is hardly ever what somebody meant.
    public var misplacedOptions: [String]

    /// Reads the arguments the way the tool does.
    ///
    /// - Parameter arguments: The arguments without the name of the program.
    /// - Returns: `nil` when the tool does no harm by itself: it rejects its
    ///   arguments, only lists, asks before each process, or picks a single one
    ///   that a file names.
    public init?(tool: Tool, arguments: [String]) {
        let command = switch tool {
        case .pkill: try? Self.pkill(arguments)
        case .killall: try? Self.killall(arguments)
        }
        guard let command else {
            return nil
        }
        self = command
    }

    private init(signalNumber: Int32, selection: ProcessSelection, operands: [String]) {
        self.signalNumber = signalNumber
        self.selection = selection
        misplacedOptions = operands.filter { $0.count > 1 && $0.hasPrefix("-") }
    }

    /// Why a command line does not end several processes at once.
    private enum Harmless: Error {
        case invalidArguments
        case onlyLists
        case asksFirst
        case picksOne
    }
}

// MARK: - pkill

extension KillCommand {
    private static func pkill(_ arguments: [String]) throws -> KillCommand {
        var arguments = arguments[...]
        var signalNumber = SIGTERM
        // Only the very first argument can name the signal.
        if let first = arguments.first, first.hasPrefix("-") {
            let name = first.dropFirst()
            if let number = name.isEmpty ? 0 : Int32(name) ?? SignalName.number(of: name) {
                signalNumber = number
                arguments.removeFirst()
            }
        }

        var scanner = OptionScanner(arguments, specification: "DF:G:ILP:U:ad:fg:ilnoqt:u:vx")
        var selection = ProcessSelection(name: .programName)
        var isNarrowed = false
        var checksLock = false
        while let (option, value) = try scanner.next() {
            switch option {
            case "D":
                break
            case "F":
                selection.picksUnknownProcess = true
            case "I":
                throw Harmless.asksFirst
            case "L":
                checksLock = true
            case "d", "q":
                throw Harmless.invalidArguments
            case "G":
                try selection.realGroups.formUnion(identifiers(in: value) { getgrnam($0)?.pointee.gr_gid })
            case "U":
                try selection.realUsers.formUnion(identifiers(in: value) { getpwnam($0)?.pointee.pw_uid })
            case "u":
                try selection.effectiveUsers.formUnion(identifiers(in: value) { getpwnam($0)?.pointee.pw_uid })
            case "P":
                try selection.parents.formUnion(identifiers(in: value) { _ in nil })
            case "g":
                try selection.processGroups.formUnion(identifiers(in: value) { _ in nil })
            case "t":
                try selection.terminals.formUnion(split(value).map(terminal(named:)))
            case "a":
                selection.includesAncestors = true
            case "f":
                selection.name = .commandLine
            case "i":
                selection.ignoresCase = true
            case "n":
                selection.age = .newest
            case "o":
                selection.age = .oldest
            case "v":
                selection.isInverted = true
            case "x":
                selection.isExact = true
            default:
                // -l prints and still kills.
                break
            }
            isNarrowed = isNarrowed || "FGUuPgtno".contains(option)
        }
        guard isNarrowed || !scanner.operands.isEmpty else {
            throw Harmless.invalidArguments
        }
        guard !checksLock || selection.picksUnknownProcess else {
            throw Harmless.invalidArguments
        }
        // Everything but the one in the file is a lot. The one alone is not, and
        // nobody knows here which it is.
        if selection.picksUnknownProcess, !selection.isInverted {
            throw Harmless.picksOne
        }
        selection.patterns = scanner.operands
        return KillCommand(signalNumber: signalNumber, selection: selection, operands: scanner.operands)
    }

    private static func split(_ value: String?) throws -> [String] {
        let elements = (value ?? "").split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard !elements.contains("") else {
            throw Harmless.invalidArguments
        }
        return elements
    }

    /// Numbers as `strtol` reads them, or names.
    private static func identifiers(
        in value: String?, named lookUp: (String) -> UInt32?
    ) throws -> Set<UInt32> {
        try Set(split(value).map { element in
            guard let identifier = number(in: element, base: 0) ?? lookUp(element) else {
                throw Harmless.invalidArguments
            }
            return identifier
        })
    }

    /// A number the way `strtol` reads it, for instance after blanks. With base
    /// 0 it can be octal or hexadecimal.
    private static func number(in text: String, base: Int32) -> UInt32? {
        text.withCString { start in
            var end: UnsafeMutablePointer<CChar>?
            let number = strtol(start, &end, base)
            return start.pointee != 0 && end?.pointee == 0 ? UInt32(truncatingIfNeeded: number) : nil
        }
    }

    private static func terminal(named name: String) throws -> ProcessSelection.Terminal {
        guard name != "-" else {
            return .none
        }
        let name = name == "co" ? "console" : name
        for path in ["/dev/\(name)", "/dev/tty\(name)"] {
            var status = stat()
            if stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFCHR {
                return .device(status.st_rdev)
            }
        }
        throw Harmless.invalidArguments
    }
}

// MARK: - killall

extension KillCommand {
    private static let killallOptions = "c:dej:Ilmqst:u:vz"

    private static func killall(_ arguments: [String]) throws -> KillCommand {
        var signalNumber = SIGTERM
        var others: [String] = []
        // Signals can stand anywhere before "--" and are taken out first.
        var areSignalsOver = false
        for argument in arguments {
            areSignalsOver = areSignalsOver || argument == "--"
            guard !areSignalsOver, argument.hasPrefix("-"), let first = argument.dropFirst().first else {
                others.append(argument)
                continue
            }
            let name = argument.dropFirst()
            if first.isASCII, first.isLetter {
                if let number = SignalName.number(of: name) {
                    signalNumber = number
                } else if killallOptions.contains(first), name != "help" {
                    others.append(argument)
                } else {
                    throw Harmless.invalidArguments
                }
            } else if let number = Int32(name), 0 ..< NSIG ~= number {
                signalNumber = number
            } else {
                throw Harmless.invalidArguments
            }
        }

        var scanner = OptionScanner(others[...], specification: killallOptions)
        var selection = ProcessSelection(name: .programName)
        selection.isExact = true
        selection.isLiteral = true
        selection.needsArguments = true
        selection.fallsBackToNames = true
        // killall leaves out itself and nobody else.
        selection.includesAncestors = true
        var user: UInt32?
        var usesEffectiveUser = false
        var isNarrowed = false
        while let (option, value) = try scanner.next() {
            switch option {
            case "I":
                throw Harmless.asksFirst
            case "d", "l", "s":
                throw Harmless.onlyLists
            case "j":
                throw Harmless.invalidArguments
            case "c":
                selection.requiredName = value
                isNarrowed = true
            case "e":
                usesEffectiveUser = true
            case "m":
                selection.isLiteral = false
                selection.isExact = false
            case "t":
                var name = value ?? ""
                if name.hasPrefix("/dev/") {
                    name.removeFirst("/dev/".count)
                } else if !name.hasPrefix("tty") {
                    name = "tty" + name
                }
                selection.terminals = try [terminal(named: name)]
                isNarrowed = true
            case "u":
                guard let value, let identifier = number(in: value, base: 10) ?? getpwnam(value)?.pointee.pw_uid else {
                    throw Harmless.invalidArguments
                }
                user = identifier
                isNarrowed = true
            default:
                break
            }
        }
        guard isNarrowed || !scanner.operands.isEmpty else {
            throw Harmless.invalidArguments
        }
        if let user {
            if usesEffectiveUser {
                selection.effectiveUsers = [user]
            } else {
                selection.realUsers = [user]
            }
        } else {
            // Without -u it only looks at the processes of whoever runs it,
            // unless that is root.
            selection.isLimitedToOwnProcesses = true
            selection.ownsByEffectiveUser = usesEffectiveUser
        }
        selection.patterns = scanner.operands
        return KillCommand(signalNumber: signalNumber, selection: selection, operands: scanner.operands)
    }
}
