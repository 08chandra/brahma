import ArgumentParser
import Foundation
import BrahmaCore
import BrahmaEngineClient

/// `brahma stop`: the owner's emergency stop (Task 7c). The row is written first; then this command itself signals every
/// process group the engine recorded (`EmergencyStop.signalEngineGroups`: SIGTERM, then SIGKILL after `EmergencyStop.grace`
/// awake seconds), so a wedged or absent engine cannot keep agents running. A running engine also cancels its turns and checks at its next tick. Idempotent.
struct StopCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop every agent, check, preview and deploy in all companies now (owner only). Nothing runs until 'brahma resume'.")
    @Option(help: "Why (kept with the stop).") var note: String?

    func run() throws {
        try requireOwnerShell()
        let store: Store, paths: BrahmaPaths
        do { (store, paths) = try openStore() } catch let error as StoreError {
            switch error {
            case .newerSchema, .migrationPending: try stopWithoutDatabase(error)
            default: throw error
            }
            return
        }
        let row = try store.emergencyStop(note: note, by: "cli", now: Date())
        let signalled = EmergencyStop.signalEngineGroups(store: store, paths: paths)
        print(EmergencyStop.statusLine(row, timeZone: store.ownerTimeZone()))
        if let restore = row.unfinishedRestore { print(shownLine(CLIMessage(restore))) }
        if !signalled.terminated.isEmpty {
            let killed = signalled.killed.isEmpty ? "" : " (\(signalled.killed.count) needed SIGKILL)"
            print("signalled \(signalled.terminated.count) turn process group(s)\(killed)")
        }
        // What the stop could not read (S4 fix round 1): the processes it names could not be vouched for. Engine-composed text
        // (paths and errors), flattened for the terminal.
        for problem in signalled.problems {
            FileHandle.standardError.write(Data("brahma stop: not checked: \(safe(problem))\n".utf8))
        }
        print("Nothing runs until you run 'brahma resume'.")
        // Plan R Task 16 (ruling 17, 18): the resident service is not signalled; it stays up and holds. A bounded, send-only
        // nudge (≈ 0.5 s, nothing awaited) only makes it notice the stop at its next tick now. The output is unchanged.
        EngineSuspension.nudge(paths: paths, build: BuildStamp(version: BuildInfo.version, build: BuildInfo.stamp))
    }

    /// DB1-R16 wave: the database's schema is not this build's (a newer Brahma wrote it, or it needs a migration this shell may
    /// not run), so no stop can be recorded. The agents are still stopped: the engine is asked to quit, and every turn, check
    /// and merge group it recorded is signalled (`EmergencyStop.signalWithoutDatabase`). Exits non-zero: the stop is not kept.
    private func stopWithoutDatabase(_ error: StoreError) throws {
        let paths = BrahmaPaths.fromEnvironment()
        let (signalled, engine) = EmergencyStop.signalWithoutDatabase(paths: paths)
        print("brahma stop: cannot record the stop: \(shownLine("\(error)")).")
        if let engine { print("asked the engine (pid \(engine)) to quit") } else { print("no running engine found") }
        let killed = signalled.killed.isEmpty ? "" : " (\(signalled.killed.count) needed SIGKILL)"
        print("signalled \(signalled.terminated.count) turn, check or merge process group(s)\(killed)")
        print("Agents were stopped, but nothing keeps them stopped: open the Brahma build that matches this database to stop for good.")
        // Plan S final minors (10): additive, on stderr as the database path says it; the lines above are unchanged.
        for problem in signalled.problems {
            FileHandle.standardError.write(Data("brahma stop: not checked: \(safe(problem))\n".utf8))
        }
        throw ExitCode.failure
    }
}

struct ResumeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "resume", abstract: "End the owner's stop: scheduling starts again (owner only).")
    @Flag(help: "Resume although a restore has not finished.") var anyway = false

    func run() throws {
        try requireOwnerShell()
        let (store, _) = try openStore()
        if !anyway, let restore = try store.unfinishedRestore() {
            throw fail("\(CLIMessage(restore)) (nothing was resumed; to resume all the same: brahma resume --anyway)")
        }
        print(try store.resumeAfterStop(now: Date()) ? "Resumed: agents may run again." : "Not stopped.")
    }
}
