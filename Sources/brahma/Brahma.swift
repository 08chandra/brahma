import ArgumentParser
import BrahmaCore

@main
struct Brahma: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "brahma",
        abstract: "Brahma command line.",
        subcommands: [
            CompanyGroup.self, Hire.self, Say.self, Log.self, Search.self, Status.self,
            Kill.self, Pause.self, Wake.self, Run.self, MCP.self, OrgGroup.self, Doctor.self, OwnerGroup.self, SettingsGroup.self, ItemsGroup.self, Timers.self,
            Inbox.self, Approve.self, Answer.self, Rescind.self, Why.self, MainGroup.self, SprintGroup.self, DevGroup.self, PerfGroup.self, HookGroup.self,
            PrefsGroup.self, PushGroup.self, Notices.self, SecretGroup.self, Network.self, BackupGroup.self, RestoreCommand.self, ExportCommand.self, TranscriptCommand.self, DigestCommand.self, AccessGroup.self, GrantsGroup.self, Presets.self, ExtGroup.self, LabGroup.self,
            StopCommand.self, ResumeCommand.self, ModeGroup.self, CanaryGroup.self, PreviewGroup.self, HostingCommand.self, ReleaseGroup.self, HumanTaskGroup.self, MilestonesCommand.self,
            MemoryCommand.self, KBCommand.self, ResourceCommand.self, ReplayCommand.self, MergeGroup.self, ArtifactsGroup.self, VouchGroup.self, IssuesGroup.self,
            WorkspacesGroup.self, ProvidersGroup.self, AgentGroup.self, BillingCommand.self, MeasureCommand.self,
            OwnerMCPGroup.self,
            ReplayExportCommand.self,  // Plan O Task O9
            ApprovalsCommand.self,
            NextCommand.self,
            SetupCommand.self,
            ResultsCommand.self,
            EngineGroup.self,  // Plan R Task 17
        ]
    )

    /// ArgumentParser's own `main`, with an error no command caught printed as `fail` prints one (`CLITextGate.uncaught`).
    static func main() async {
        if Array(CommandLine.arguments.dropFirst()) == SecretHandoff.arguments {
            do { try runSecretHandoff() } catch { exit(withError: CLITextGate.uncaught(error)) }
            return
        }
        let command: any ParsableCommand
        do { command = try await asyncParseAsRoot() } catch { exit(withError: error) }
        do {
            if var command = command as? any AsyncParsableCommand {
                try await command.run()
            } else {
                var command = command
                try command.run()
            }
        } catch { exit(withError: CLITextGate.uncaught(error)) }
    }
}
