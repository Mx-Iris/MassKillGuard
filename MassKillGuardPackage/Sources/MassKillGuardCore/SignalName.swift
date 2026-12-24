import Darwin

/// Finds signals by the names `pkill` and `killall` accept.
enum SignalName {
    /// The number of a signal, with or without `SIG` and in any case.
    static func number(of name: some StringProtocol) -> Int32? {
        var name = name.lowercased()
        if name.hasPrefix("sig") {
            name.removeFirst(3)
        }
        return numbers[name]
    }

    private static let numbers: [String: Int32] = [
        "hup": SIGHUP, "int": SIGINT, "quit": SIGQUIT, "ill": SIGILL, "trap": SIGTRAP, "abrt": SIGABRT,
        "emt": SIGEMT, "fpe": SIGFPE, "kill": SIGKILL, "bus": SIGBUS, "segv": SIGSEGV, "sys": SIGSYS,
        "pipe": SIGPIPE, "alrm": SIGALRM, "term": SIGTERM, "urg": SIGURG, "stop": SIGSTOP, "tstp": SIGTSTP,
        "cont": SIGCONT, "chld": SIGCHLD, "ttin": SIGTTIN, "ttou": SIGTTOU, "io": SIGIO, "xcpu": SIGXCPU,
        "xfsz": SIGXFSZ, "vtalrm": SIGVTALRM, "prof": SIGPROF, "winch": SIGWINCH, "info": SIGINFO,
        "usr1": SIGUSR1, "usr2": SIGUSR2,
    ]
}
