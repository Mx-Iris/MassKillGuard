import ArgumentParser
import Darwin
import MassKillGuardCore
import MassKillGuardEngine
import MassKillGuardInterface
import ProcessInformationCore
import System

/// Tells what a command would end, without running it.
struct Check: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Shows whom a pkill or killall would end, without running it.",
        usage: "mass-kill-guard check [--list] pkill <arguments>"
    )

    @OptionGroup var common: CommonOptions

    @Flag(help: "Print only the process identifiers.")
    var list = false

    @Argument(parsing: .captureForPassthrough, help: "The command, beginning with pkill or killall.")
    var command: [String]

    func run() throws {
        guard let name = command.first.flatMap({ FilePath($0).lastComponent?.string }), let tool = KillCommand.Tool(rawValue: name) else {
            throw ValidationError("The command has to begin with pkill or killall.")
        }
        guard let killCommand = KillCommand(tool: tool, arguments: Array(command.dropFirst())) else {
            print(list ? "" : "harmless: it does not end several processes at once", terminator: list ? "" : "\n")
            return
        }
        // The tools compare names in the language of whoever runs them.
        setlocale(LC_ALL, "")
        let snapshot = try ProcessSnapshot.current()
        if list {
            let processes = killCommand.selection.processes(in: snapshot, pickedBy: .current) ?? []
            print(processes.map(\.identifier.rawValue).sorted().map(String.init).joined(separator: "\n"))
            return
        }
        guard DeadlySignal.numbers.contains(killCommand.signalNumber) else {
            print("harmless: signal \(killCommand.signalNumber) is not one that is sent to end processes")
            return
        }
        let policy = ConfigurationStore(url: common.paths.configuration).current.policy
        guard let plan = KillPlan(killCommand, runBy: .current, in: snapshot, policy: policy) else {
            print("cannot tell: a pattern is not a valid regular expression, or too large to try")
            return
        }
        let programs = Dictionary(grouping: plan.targets, by: \.program).sorted { ($1.value.count, $0.key.description) < ($0.value.count, $1.key.description) }
        let summary = "ends \(plan.targets.count) processes of \(programs.count) programs"
        switch plan.verdict {
        case .allow:
            print("would be allowed: \(summary)")
        case .deny(let reason):
            print("would be denied: \(summary)")
            print(VerdictText.explanation(of: reason, under: policy))
        }
        for (program, targets) in programs.prefix(20) {
            print("  \(targets.count)\t\(program)")
        }
        if !killCommand.misplacedOptions.isEmpty {
            let options = killCommand.misplacedOptions.joined(separator: " ")
            print("\(name) searches for \(options) too: it reads no options after the first pattern")
        }
    }
}
