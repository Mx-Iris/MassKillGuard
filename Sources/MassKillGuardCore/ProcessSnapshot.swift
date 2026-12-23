public import Darwin
public import ProcessInformationCore
public import System

/// A process as it was when somebody looked.
public struct RunningProcess: Hashable, Sendable {
    public var identifier: ProcessIdentifier
    public var parentIdentifier: ProcessIdentifier
    public var processGroup: pid_t
    public var realUser: UserIdentifier
    public var effectiveUser: UserIdentifier
    public var realGroup: GroupIdentifier

    /// The device of the terminal that controls the process, if one does.
    public var terminalDevice: dev_t?

    /// The session, which is the number of the process that leads it. Every
    /// terminal has one of its own.
    public var session: pid_t

    /// Seconds since 1970.
    public var startTime: Double

    /// Whether this is a part of the kernel, which `pkill` never touches.
    public var isKernelProcess: Bool

    /// The name the kernel knows, at most 16 bytes long.
    public var shortName: String

    /// The program, or `nil` when it cannot be read.
    public var executablePath: FilePath?

    /// The arguments, empty when they cannot be read.
    public var arguments: [String]

    /// The pane of herdr the process was started in.
    public var herdrPane: String?

    /// Creates a process.
    public init(
        identifier: ProcessIdentifier, parentIdentifier: ProcessIdentifier, processGroup: pid_t,
        realUser: UserIdentifier, effectiveUser: UserIdentifier, realGroup: GroupIdentifier,
        terminalDevice: dev_t?, session: pid_t, startTime: Double, isKernelProcess: Bool, shortName: String,
        executablePath: FilePath?, arguments: [String], herdrPane: String?
    ) {
        self.identifier = identifier
        self.parentIdentifier = parentIdentifier
        self.processGroup = processGroup
        self.realUser = realUser
        self.effectiveUser = effectiveUser
        self.realGroup = realGroup
        self.terminalDevice = terminalDevice
        self.session = session
        self.startTime = startTime
        self.isKernelProcess = isKernelProcess
        self.shortName = shortName
        self.executablePath = executablePath
        self.arguments = arguments
        self.herdrPane = herdrPane
    }

    /// What follows the last slash of the name the program was given, which is
    /// what `pkill` and `killall` compare. `nil` when that is not known.
    public var programName: String? {
        arguments.first.map { String($0[($0.lastIndex(of: "/").map($0.index(after:)) ?? $0.startIndex)...]) }
    }

    /// Whether a process of `user` may send signals to this one.
    ///
    /// Nobody can end `launchd`, not even root.
    public func canBeSignalled(by user: UserIdentifier) -> Bool {
        guard identifier != .launchd else {
            return false
        }
        return user == .root || user == realUser || user == effectiveUser
    }
}

/// All processes at one moment.
public struct ProcessSnapshot: Sendable {
    /// Thrown when the kernel does not return its table of processes.
    public struct Unavailable: Error {}

    /// The processes in the order of the kernel, in which the tools look at them.
    public let processes: [RunningProcess]

    private let processesByIdentifier: [ProcessIdentifier: RunningProcess]

    /// Creates a snapshot from known processes.
    public init(_ processes: some Sequence<RunningProcess>) {
        self.processes = Array(processes)
        processesByIdentifier = Dictionary(processes.map { ($0.identifier, $0) }) { first, _ in first }
    }

    /// Looks at all processes now.
    public static func current() throws -> ProcessSnapshot {
        try ProcessSnapshot(kernelTable().filter { $0.kp_proc.p_stat != SZOMB }.map(RunningProcess.init))
    }

    public subscript(identifier: ProcessIdentifier) -> RunningProcess? {
        processesByIdentifier[identifier]
    }

    /// The parents of a process, the closest first.
    public func ancestors(of identifier: ProcessIdentifier) -> [RunningProcess] {
        var ancestors: [RunningProcess] = []
        var current = processesByIdentifier[identifier]
        // The limit only matters if the table changed while it was read.
        while ancestors.count < 128, let process = current, process.parentIdentifier != process.identifier,
              let parent = processesByIdentifier[process.parentIdentifier] {
            ancestors.append(parent)
            current = parent
        }
        return ancestors
    }

    /// The process and those that led to it within its session: from a `kill`
    /// over `xargs` and a script to the shell of the terminal.
    ///
    /// What one of these has started is their own, and ending it is tidying up.
    /// The session is the limit because the parent of that shell is the
    /// terminal, which has also started all other shells with everything in
    /// them. Only `sudo` does not end it: in a terminal it runs the command in a
    /// new session, on behalf of the one it was started in.
    public func lineage(of identifier: ProcessIdentifier) -> [ProcessIdentifier] {
        var lineage = [identifier]
        var current = processesByIdentifier[identifier]
        for ancestor in ancestors(of: identifier) {
            guard let process = current, ancestor.identifier != .launchd,
                  ancestor.session == process.session
                      || SystemService.isSudo(ancestor.executablePath) && SystemService.isSudo(process.executablePath) else {
                break
            }
            lineage.append(ancestor.identifier)
            current = ancestor
        }
        return lineage
    }

    private static func kernelTable() throws -> [kinfo_proc] {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        // Processes can start between the two calls, so try with some room.
        for _ in 0 ..< 5 {
            var size = 0
            guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else {
                throw Unavailable()
            }
            var table = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 64)
            size = table.count * MemoryLayout<kinfo_proc>.stride
            if sysctl(&name, 3, &table, &size, nil, 0) == 0 {
                return Array(table.prefix(size / MemoryLayout<kinfo_proc>.stride))
            }
        }
        throw Unavailable()
    }
}

extension RunningProcess {
    fileprivate init(_ information: kinfo_proc) {
        let identifier = ProcessIdentifier(rawValue: information.kp_proc.p_pid)
        let arguments = ProcessArguments(of: identifier)
        let start = information.kp_proc.p_un.__p_starttime
        self.init(
            identifier: identifier,
            parentIdentifier: ProcessIdentifier(rawValue: information.kp_eproc.e_ppid),
            processGroup: information.kp_eproc.e_pgid,
            realUser: UserIdentifier(rawValue: information.kp_eproc.e_pcred.p_ruid),
            effectiveUser: UserIdentifier(rawValue: information.kp_eproc.e_ucred.cr_uid),
            realGroup: GroupIdentifier(rawValue: information.kp_eproc.e_pcred.p_rgid),
            terminalDevice: information.kp_proc.p_flag & P_CONTROLT != 0 ? information.kp_eproc.e_tdev : nil,
            session: getsid(information.kp_proc.p_pid),
            startTime: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000,
            isKernelProcess: information.kp_proc.p_flag & P_SYSTEM != 0,
            shortName: withUnsafeBytes(of: information.kp_proc.p_comm) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            },
            executablePath: try? identifier.executablePath(),
            arguments: arguments?.arguments ?? [],
            herdrPane: arguments?.environmentValue(named: "HERDR_PANE_ID")
        )
    }
}
