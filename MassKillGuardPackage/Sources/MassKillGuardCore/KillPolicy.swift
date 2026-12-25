public import ProcessInformationCore
public import System

/// Processes that count as one program: everything in an app, or everything
/// that runs the same executable.
public struct ProgramIdentity: Hashable, Sendable, CustomStringConvertible {
    /// The app or the executable.
    public var path: FilePath

    /// Finds the outermost app around an executable.
    public init(executablePath: FilePath) {
        var path = FilePath(root: executablePath.root)
        for component in executablePath.components {
            path.append(component)
            if component.extension == "app" {
                self.path = path
                return
            }
        }
        self.path = executablePath
    }

    /// The app that somebody protects, even when it is inside of another one.
    init(_ app: ProtectedApp) {
        path = app.path
    }

    public var description: String {
        path.string
    }
}

/// A conversation with an agent, which dies with its process.
public enum AgentSession: Hashable, Sendable {
    /// All that runs in one pane of herdr.
    case pane(String)
    /// An agent somewhere else.
    case process(ProcessIdentifier)
}

/// A process that is about to end.
public struct KillTarget: Hashable, Sendable {
    public var process: ProcessIdentifier
    public var program: ProgramIdentity
    public var agentSession: AgentSession?

    /// What makes ending this one alone too much, or `nil` when nothing does: the
    /// app that is protected, or the program of the protected command.
    public var protection: ProgramIdentity?

    /// Whether ending this one alone is too much.
    public var isProtected: Bool {
        protection != nil
    }

    /// Creates a target.
    public init(
        process: ProcessIdentifier, program: ProgramIdentity, agentSession: AgentSession? = nil, protection: ProgramIdentity? = nil
    ) {
        self.process = process
        self.program = program
        self.agentSession = agentSession
        self.protection = protection
    }
}

/// How much may end at once.
public struct KillPolicy: Codable, Equatable, Sendable {
    /// Ending this many different programs is too much. 0 turns this off.
    public var programLimit: Int

    /// Ending this many different conversations with agents is too much. 0
    /// turns this off.
    public var agentSessionLimit: Int

    /// Signals of one source count together when they are this close.
    public var windowSeconds: Double

    /// The programs that hold a conversation.
    public var agentProgramNames: Set<String>

    /// The programs that nobody should end by accident, as the arguments they
    /// run with. `herdr server` holds all panes with everything in them.
    public var protectedCommands: [[String]]

    /// The apps that nobody should end by accident. None by default.
    public var protectedApps: [ProtectedApp]

    /// Creates a policy.
    public init(
        programLimit: Int = 5, agentSessionLimit: Int = 2, windowSeconds: Double = 1,
        agentProgramNames: Set<String> = ["claude", "codex", "agy"], protectedCommands: [[String]] = [["herdr", "server"]],
        protectedApps: [ProtectedApp] = []
    ) {
        self.programLimit = programLimit
        self.agentSessionLimit = agentSessionLimit
        self.windowSeconds = windowSeconds
        self.agentProgramNames = agentProgramNames
        self.protectedCommands = protectedCommands
        self.protectedApps = protectedApps
    }

    /// Describes a process as a target.
    ///
    /// An app is known by the place of its executable, and also by the place that its
    /// first argument tells. That is where it was started: when an update moves the
    /// old app away while it is open and puts the new one there, the system tells the
    /// place to which it was moved. A process can write anything into its arguments,
    /// but all it gets from that is protection for itself.
    ///
    /// - Parameter sender: The executable of the process that wants to end it, if
    ///   that is known. The main process of a protected app may end the others.
    public func target(
        _ process: ProcessIdentifier, executablePath: FilePath, arguments: [String], herdrPane: String?, sender: FilePath? = nil
    ) -> KillTarget {
        target(
            process, executablePath: executablePath, arguments: arguments, herdrPane: herdrPane, sender: sender,
            protectedAppIndex: ProtectedAppIndex(protectedApps)
        )
    }

    /// Describes one of many processes as a target.
    ///
    /// - Parameter protectedAppIndex: The protected apps of this policy, so that they
    ///   are not arranged again for each process.
    package func target(
        _ process: ProcessIdentifier, executablePath: FilePath, arguments: [String], herdrPane: String?, sender: FilePath? = nil,
        protectedAppIndex: ProtectedAppIndex
    ) -> KillTarget {
        let programName = arguments.first.flatMap { FilePath($0).lastComponent?.string }
        let isAgent = programName.map(agentProgramNames.contains) ?? false
        let command = [programName].compactMap(\.self) + arguments.dropFirst()
        let program = ProgramIdentity(executablePath: executablePath)
        let isProtectedCommand = protectedCommands.contains { !$0.isEmpty && command.starts(with: $0) }
        let startPath = arguments.first.map { FilePath($0) }.flatMap { $0.isAbsolute && $0 != executablePath ? $0 : nil }
        let protectedApp = protectedAppIndex.app(protecting: executablePath, from: sender)
            ?? startPath.flatMap { protectedAppIndex.app(protecting: $0, from: sender) }
        return KillTarget(
            process: process,
            program: program,
            agentSession: isAgent ? herdrPane.map(AgentSession.pane) ?? .process(process) : nil,
            protection: protectedApp.map { ProgramIdentity($0) } ?? (isProtectedCommand ? program : nil)
        )
    }

    /// Whether these processes may end together.
    public func verdict(ending targets: some Sequence<KillTarget>) -> Verdict {
        let targets = Array(targets)
        if let protection = targets.lazy.compactMap(\.protection).first {
            return .deny(.protectedProgram(protection))
        }
        let sessionCount = Set(targets.compactMap(\.agentSession)).count
        if agentSessionLimit > 0, sessionCount >= agentSessionLimit {
            return .deny(.severalAgentSessions(sessionCount))
        }
        let programCount = Set(targets.map(\.program)).count
        if programLimit > 0, programCount >= programLimit {
            return .deny(.manyPrograms(programCount))
        }
        return .allow
    }
}

/// Whether a kill may go ahead.
public enum Verdict: Equatable, Sendable {
    case allow
    case deny(Reason)

    /// What is too much about it.
    public enum Reason: Equatable, Sendable {
        case manyPrograms(Int)
        case severalAgentSessions(Int)
        case protectedProgram(ProgramIdentity)
    }
}

extension KillPolicy {
    /// Reads a policy in which any part may be missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = KillPolicy()
        try self.init(
            programLimit: container.decodeIfPresent(Int.self, forKey: .programLimit) ?? standard.programLimit,
            agentSessionLimit: container.decodeIfPresent(Int.self, forKey: .agentSessionLimit) ?? standard.agentSessionLimit,
            windowSeconds: container.decodeIfPresent(Double.self, forKey: .windowSeconds) ?? standard.windowSeconds,
            agentProgramNames: container.decodeIfPresent(Set<String>.self, forKey: .agentProgramNames) ?? standard.agentProgramNames,
            protectedCommands: container.decodeIfPresent([[String]].self, forKey: .protectedCommands) ?? standard.protectedCommands,
            protectedApps: container.decodeIfPresent([ProtectedApp].self, forKey: .protectedApps) ?? standard.protectedApps
        )
    }
}
