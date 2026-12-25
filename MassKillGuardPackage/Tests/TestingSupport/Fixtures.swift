package import Darwin
package import MassKillGuardCore
package import ProcessInformationCore
package import System

extension RunningProcess {
    /// A process of the user 501 that `launchd` started, unless told otherwise.
    package static func fixture(
        _ identifier: ProcessIdentifier,
        _ commandLine: String...,
        path: FilePath? = nil,
        parent: ProcessIdentifier = 1,
        group: pid_t? = nil,
        user: UInt32 = 501,
        effectiveUser: UInt32? = nil,
        realGroup: UInt32 = 20,
        terminal: dev_t? = nil,
        startTime: Double = 0,
        session: pid_t = 1,
        shortName: String? = nil,
        herdrPane: String? = nil
    ) -> RunningProcess {
        let program = commandLine.first ?? "/sbin/\(shortName ?? "unknown")"
        return RunningProcess(
            identifier: identifier,
            parentIdentifier: parent,
            processGroup: group ?? identifier.rawValue,
            realUser: UserIdentifier(rawValue: user),
            effectiveUser: UserIdentifier(rawValue: effectiveUser ?? user),
            realGroup: GroupIdentifier(rawValue: realGroup),
            terminalDevice: terminal,
            session: session,
            startTime: startTime,
            isKernelProcess: false,
            shortName: shortName ?? String(program.split(separator: "/").last?.prefix(16) ?? ""),
            executablePath: path ?? FilePath(program),
            arguments: commandLine,
            herdrPane: herdrPane
        )
    }
}

extension KillTarget {
    /// A target that only its program tells apart.
    package static func fixture(_ identifier: ProcessIdentifier, _ path: FilePath, isProtected: Bool = false) -> KillTarget {
        let program = ProgramIdentity(executablePath: path)
        return KillTarget(process: identifier, program: program, protection: isProtected ? program : nil)
    }
}
