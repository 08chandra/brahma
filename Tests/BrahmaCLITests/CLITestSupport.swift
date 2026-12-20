import Foundation
import Testing
import BrahmaCore
@testable import BrahmaSafety
import BrahmaService

// Plan R Task 17: what the CLI tests share. No process is started here (the unit-tier hygiene scan reads every file that is
// not entirely `.processTier`): the launchers live in `EngineServeCommandTests.swift`, a process-tier file.

/// Ruling S-c1 (as the other targets' twins): tests that look a tool up outside an engine get one install from the process's
/// PATH with no forbidden roots.
let toolPathsInstalled: Bool = {
    ToolPaths.installProcessWide(forbiddenRoots: [])
    return true
}()

/// A directory for this test case under the process root (`TestScratch.swift`), removed when the case ends. This target
/// never links `BrahmaKeychain`: every `brahma` it starts uses the file stores (`cliEnvironment`).
func tempDir() throws -> URL {
    _ = toolPathsInstalled
    return try Scratch.dir()
}

/// The built `brahma` (`BuiltProducts.swift`).
func brahmaExecutableURL() -> URL { builtProduct("brahma") }

/// The data home the `brahma` test helpers use under a scratch directory.
func ownerPaths(_ home: URL) -> BrahmaPaths {
    BrahmaPaths(home: home.appending(path: "home"), workspaces: home.appending(path: "ws"))
}

/// The environment every `brahma` subprocess test uses (as BrahmaCoreTests'): a throwaway data home and the file owner-key
/// and secret stores, so the CLI never touches the login Keychain; and the unmanaged switch, so no `brahma engine` command
/// ever reads the owner's `~/Library/LaunchAgents` or runs `launchctl` (`UnmanagedLauncher.noLaunchd`; pinned by
/// `ServiceGuardTests.testsNeverReachLaunchd`).
func cliEnvironment(home: URL) -> [String: String] {
    let paths = ownerPaths(home)
    return ["BRAHMA_HOME": paths.home.path, "BRAHMA_WORKSPACES": paths.workspaces.path, "PATH": "/usr/bin:/bin",
            "BRAHMA_OWNER_KEY_STORE": "file", "BRAHMA_SECRET_STORE": "file", UnmanagedLauncher.environmentSwitch: "1",
            // Final review F1: a service a test starts never runs the owner's own login shell.
            LoginPath.environmentKey: "none"]
}
