import ArgumentParser

@main
struct MassKillGuard: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mass-kill-guard",
        abstract: "Stops commands that would end a large part of what is running.",
        subcommands: [
            Check.self, Status.self, Log.self, Allow.self, PauseCommand.self, ResumeCommand.self, Enforce.self, Observe.self,
            Daemon.self, Evaluate.self,
        ]
    )
}
