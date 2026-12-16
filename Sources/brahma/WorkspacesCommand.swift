import ArgumentParser
import Foundation
import BrahmaCore
import BrahmaEngineClient

/// Ruling S15-R6: company workspace folders.
struct WorkspacesGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "workspaces", abstract: "Company workspace folders (owner only).",
        subcommands: [RepairPaths.self])

    /// The owner's explicit repair of rows stored through a link (never a migration): each row's parent canonical, its
    /// leaf as stored. Without --yes it prints what would change and changes nothing.
    struct RepairPaths: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "repair-paths",
            abstract: "Store each company's workspace path without the links on its way (owner only).",
            discussion: "A workspace stored through a link (for example a workspaces folder behind a symlink, from before Brahma "
                + "stored it real) refuses plan turns; 'brahma doctor' warns about it. This prints old -> new for each such "
                + "company; with --yes it stores the new paths. The folder's own name is kept as stored. Quit the engine first.")
        @Flag(help: "Store the new paths (otherwise only show them).") var yes = false

        func run() throws {
            let owner = try requireOwnerShell()
            let (store, paths) = try openStore()
            let planned = try store.workspacePathRepairs()
            guard !planned.isEmpty else { print("Every workspace path is already stored without links on its way."); return }
            for fix in planned { print(shownLine("\(fix.slug): \(fix.old) -> \(fix.new)")) }
            guard yes else {
                print("Nothing changed. To store the new paths: brahma workspaces repair-paths --yes")
                return
            }
            // Plan R Task 16: a resident service is suspended around the repair; with none, the lock is taken as before.
            let applied: [Store.WorkspacePathRepair]
            do {
                applied = try EngineSuspension.withEngineSuspended(paths: paths, reason: "workspaces repair-paths",
                                                                   ownerKey: { try OwnerProofKey.fromFile(paths: paths) }) { _ in
                    try store.repairWorkspacePaths(owner: owner)
                }
            } catch OrchestratorLockError.alreadyRunning {
                throw fail("the engine is running (the Brahma app or brahma run): quit it, then repair the paths")
            } catch { throw fail("\(error)") }
            print("Stored \(applied.count) workspace path\(applied.count == 1 ? "" : "s").")
        }
    }
}
