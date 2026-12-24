import Darwin
public import ProcessInformationCore

/// The arguments and the environment of a running process.
///
/// Root can read them of every process, others only of their own.
public struct ProcessArguments: Equatable, Sendable {
    /// The arguments, beginning with the name the program was given.
    public var arguments: [String]

    /// The environment as it was when the program started.
    public var environment: [String]

    /// Creates arguments.
    public init(arguments: [String], environment: [String] = []) {
        self.arguments = arguments
        self.environment = environment
    }

    /// Reads them from the kernel, or returns `nil` when it does not tell.
    public init?(of process: ProcessIdentifier) {
        var name = [CTL_KERN, KERN_PROCARGS2, process.rawValue]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0 else {
            return nil
        }
        self.init(kernelBytes: bytes.prefix(size))
    }

    /// Takes apart what the kernel returns: the number of arguments, the path
    /// of the program, zeros, the arguments, and the environment.
    init?(kernelBytes bytes: ArraySlice<UInt8>) {
        guard bytes.count > MemoryLayout<Int32>.size else {
            return nil
        }
        let count = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var rest = bytes.dropFirst(MemoryLayout<Int32>.size).drop { $0 != 0 }.drop { $0 == 0 }
        func nextString() -> String? {
            guard !rest.isEmpty else {
                return nil
            }
            let characters = rest.prefix { $0 != 0 }
            rest = rest.dropFirst(characters.count + 1)
            return String(decoding: characters, as: UTF8.self)
        }
        arguments = []
        while arguments.count < count, let argument = nextString() {
            arguments.append(argument)
        }
        environment = []
        while let variable = nextString(), !variable.isEmpty {
            environment.append(variable)
        }
    }

    /// The value of an environment variable.
    public func environmentValue(named name: String) -> String? {
        environment.first { $0.utf8.starts(with: (name + "=").utf8) }.map { String($0.dropFirst(name.count + 1)) }
    }
}
