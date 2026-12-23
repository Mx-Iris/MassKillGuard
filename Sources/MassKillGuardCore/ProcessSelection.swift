public import Darwin
public import ProcessInformationCore

/// Which processes `pkill` or `killall` picks.
public struct ProcessSelection: Equatable, Sendable {
    /// What a pattern is compared with.
    public enum Name: Equatable, Sendable {
        /// The last part of the name the program was given.
        case programName
        /// All arguments, joined by spaces.
        case commandLine
    }

    /// Which single process to pick from those that match.
    public enum Age: Equatable, Sendable {
        case newest
        case oldest
    }

    /// A terminal that controls a process.
    public enum Terminal: Hashable, Sendable {
        case none
        case device(dev_t)
    }

    public var name: Name

    /// A process matches when any of these does. Without any, all match.
    public var patterns: [String] = []

    /// Whether the patterns are names and not regular expressions.
    public var isLiteral = false

    /// Whether a pattern has to cover the whole name.
    public var isExact = false
    public var ignoresCase = false

    /// Whether to pick the processes that do not match.
    public var isInverted = false
    public var age: Age?

    /// Whether the processes that led to the command are picked as well.
    public var includesAncestors = false

    /// Whether the only process that matches is named in a file, which nobody
    /// has read here.
    public var picksUnknownProcess = false

    /// The name `killall -c` asks for in addition to the patterns.
    public var requiredName: String?

    /// Whether a process whose arguments cannot be read is left out, rather than
    /// compared by the short name the kernel knows.
    public var needsArguments = false

    /// Whether an invalid expression is taken for a plain name, instead of
    /// making the command give up.
    public var fallsBackToNames = false

    /// Whether only processes of the user who runs the command are picked,
    /// unless that is root.
    public var isLimitedToOwnProcesses = false

    /// Whether the effective user decides whose process one is.
    public var ownsByEffectiveUser = false

    // Empty sets do not restrict anything.
    public var effectiveUsers: Set<UInt32> = []
    public var realUsers: Set<UInt32> = []
    public var realGroups: Set<UInt32> = []
    public var parents: Set<UInt32> = []
    public var processGroups: Set<UInt32> = []
    public var terminals: Set<Terminal> = []

    /// Creates a selection that picks every process.
    public init(name: Name) {
        self.name = name
    }

    /// The processes the command would send its signal to.
    ///
    /// - Parameter command: The process that runs `pkill` or `killall`.
    /// - Returns: `nil` when a pattern is not a valid regular expression and the
    ///   command gives up because of it.
    public func processes(in snapshot: ProcessSnapshot, pickedBy command: ProcessIdentifier) -> [RunningProcess]? {
        let candidates = snapshot.processes.filter { process in
            process.identifier != command && !process.isKernelProcess
                && !(needsArguments && process.arguments.isEmpty)
        }
        // The one process that is not known hardly matters among the others.
        let eligible = picksUnknownProcess ? [] : candidates.filter { satisfiesConditions($0, of: snapshot[command]) }
        guard var picked = matches(among: eligible) else {
            return nil
        }
        if !includesAncestors {
            picked.subtract(snapshot.ancestors(of: command))
        }
        switch age {
        case .newest:
            picked = picked.max { $0.startTime < $1.startTime }.map { [$0] } ?? []
        case .oldest:
            picked = picked.min { $0.startTime < $1.startTime }.map { [$0] } ?? []
        case nil:
            break
        }
        return candidates.filter { picked.contains($0) != isInverted }
    }

    /// The processes whose names match, or `nil` when the command gives up
    /// because of an invalid expression.
    ///
    /// Expressions can take gigabytes and hours. Whoever does not trust the one
    /// who wrote them has to call this in a process that can be ended.
    private func matches(among processes: [RunningProcess]) -> Set<RunningProcess>? {
        if fallsBackToNames {
            return matchesOfKillall(among: processes)
        }
        guard !patterns.isEmpty else {
            return Set(processes)
        }
        var matches: Set<RunningProcess> = []
        for pattern in patterns {
            guard let matcher = try? makeMatcher(pattern) else {
                return nil
            }
            matches.formUnion(processes.filter { matcher.matches(text(of: $0)) })
        }
        return matches
    }

    /// `killall` tries the patterns one by one for each process and stops at the
    /// first that matches. When it comes across an invalid expression it takes
    /// that one, and everything it looks at later, for plain names.
    private func matchesOfKillall(among processes: [RunningProcess]) -> Set<RunningProcess> {
        var takesNames = isLiteral
        var expressions: [String: any NameMatcher] = [:]
        func matches(_ pattern: String, _ name: String, literal: any NameMatcher) -> Bool {
            if !takesNames, expressions[pattern] == nil {
                expressions[pattern] = try? RegularExpression(pattern, ignoresCase: false, isExact: false)
                takesNames = expressions[pattern] == nil
            }
            return (takesNames ? literal : expressions[pattern] ?? literal).matches(name)
        }
        return Set(processes.filter { process in
            let name = text(of: process)
            // -c only compares the first 16 bytes of a plain name.
            if let requiredName,
               !matches(requiredName, name, literal: NamePrefix(name: requiredName, length: Int(MAXCOMLEN))) {
                return false
            }
            return patterns.isEmpty || patterns.contains { matches($0, name, literal: LiteralName(name: $0)) }
        })
    }

    private func satisfiesConditions(_ process: RunningProcess, of command: RunningProcess?) -> Bool {
        func isMet(_ allowed: Set<UInt32>, _ value: UInt32) -> Bool {
            allowed.isEmpty || allowed.contains(value)
        }
        if isLimitedToOwnProcesses, let command, command.realUser != .root,
           command.realUser != (ownsByEffectiveUser ? process.effectiveUser : process.realUser) {
            return false
        }
        // 0 stands for the process group of the command itself.
        let groups = processGroups.contains(0)
            ? processGroups.subtracting([0]).union([UInt32(bitPattern: command?.processGroup ?? 0)]) : processGroups
        return isMet(effectiveUsers, process.effectiveUser.rawValue)
            && isMet(realUsers, process.realUser.rawValue)
            && isMet(realGroups, process.realGroup.rawValue)
            && isMet(parents, UInt32(bitPattern: process.parentIdentifier.rawValue))
            && isMet(groups, UInt32(bitPattern: process.processGroup))
            && (terminals.isEmpty || terminals.contains(process.terminalDevice.map(Terminal.device) ?? .none))
    }

    private func text(of process: RunningProcess) -> String {
        let shortName = process.shortName
        return switch name {
        case .programName: process.programName.flatMap { $0.isEmpty ? nil : $0 } ?? shortName
        case .commandLine: process.arguments.isEmpty ? shortName : process.arguments.joined(separator: " ")
        }
    }

    private func makeMatcher(_ pattern: String) throws -> any NameMatcher {
        try RegularExpression(pattern, ignoresCase: ignoresCase, isExact: isExact)
    }
}

private protocol NameMatcher {
    func matches(_ name: String) -> Bool
}

private struct LiteralName: NameMatcher {
    var name: String

    func matches(_ name: String) -> Bool {
        name == self.name
    }
}

private struct NamePrefix: NameMatcher {
    var name: String
    var length: Int

    func matches(_ name: String) -> Bool {
        name.utf8.prefix(length).elementsEqual(self.name.utf8.prefix(length))
    }
}

/// An extended regular expression of the C library, the one the tools use.
private final class RegularExpression: NameMatcher {
    struct Invalid: Error {}

    private var expression = regex_t()
    private let isExact: Bool

    init(_ pattern: String, ignoresCase: Bool, isExact: Bool) throws {
        self.isExact = isExact
        guard regcomp(&expression, pattern, REG_EXTENDED | (ignoresCase ? REG_ICASE : 0)) == 0 else {
            throw Invalid()
        }
    }

    deinit {
        regfree(&expression)
    }

    func matches(_ name: String) -> Bool {
        var match = regmatch_t()
        guard regexec(&expression, name, 1, &match, 0) == 0 else {
            return false
        }
        return !isExact || (match.rm_so == 0 && match.rm_eo == name.utf8.count)
    }
}
