import Darwin
public import ProcessInformationCore
public import System

/// The signals that end a process which does nothing about them, and that
/// people send for that purpose.
public enum DeadlySignal {
    public static let numbers: Set<Int32> = [SIGHUP, SIGINT, SIGQUIT, SIGABRT, SIGKILL, SIGTERM]
}

/// Programs of the system that end others as a part of their work, for
/// instance when somebody logs out.
public enum SystemService {
    public static func contains(_ executablePath: FilePath) -> Bool {
        ["/System", "/usr/libexec", "/usr/sbin", "/sbin"].contains { executablePath.starts(with: FilePath($0)) }
    }
}

extension ProcessIdentifier {
    /// The parents of the process right now, the closest first.
    public func currentAncestors() -> [ProcessIdentifier] {
        var ancestors: [ProcessIdentifier] = []
        var current = self
        while ancestors.count < 128, let parent = current.currentParent(), parent.rawValue > 0, parent != current {
            ancestors.append(parent)
            current = parent
        }
        return ancestors
    }

    /// The parent of the process right now.
    public func currentParent() -> ProcessIdentifier? {
        kernelInformation().map { ProcessIdentifier(rawValue: $0.kp_eproc.e_ppid) }
    }

    /// When the process started, in seconds since 1970. Together with the
    /// number this tells it apart from all others.
    public var startTime: Double? {
        kernelInformation().map { information in
            let start = information.kp_proc.p_un.__p_starttime
            return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        }
    }

    /// The process and those that led to it within its session, right now; see
    /// ``ProcessSnapshot/lineage(of:)``.
    public func currentLineage() -> [ProcessIdentifier] {
        let session = getsid(rawValue)
        return [self] + currentAncestors().prefix { ancestor in
            ancestor != .launchd && session != -1 && getsid(ancestor.rawValue) == session
        }
    }

    private func kernelInformation() -> kinfo_proc? {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, rawValue]
        var information = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &information, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        return information
    }
}
