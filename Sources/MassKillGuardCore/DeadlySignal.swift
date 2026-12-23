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

    private func currentParent() -> ProcessIdentifier? {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, rawValue]
        var information = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &information, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        return ProcessIdentifier(rawValue: information.kp_eproc.e_ppid)
    }
}
