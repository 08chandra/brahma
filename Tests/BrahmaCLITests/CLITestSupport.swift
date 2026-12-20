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
/// Nothing a test starts plants in the owner's home: the process gets a home of its own beside its data home
/// (`EngineUserHome.variable`: an engine on a data home that is not the account's default one follows it), made here.
func cliEnvironment(home: URL) -> [String: String] {
    let paths = ownerPaths(home)
    let user = home.appending(path: "user", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)   // missing: `ownHomeProblem` says so
    return ["BRAHMA_HOME": paths.home.path, "BRAHMA_WORKSPACES": paths.workspaces.path, "PATH": "/usr/bin:/bin",
            "BRAHMA_OWNER_KEY_STORE": "file", "BRAHMA_SECRET_STORE": "file", UnmanagedLauncher.environmentSwitch: "1",
            // Final review F1: a service a test starts never runs the owner's own login shell.
            LoginPath.environmentKey: "none",
            "CFFIXED_USER_HOME": user.path]
}

/// Why a `brahma` started with `env` could reach the owner's real home, or nil: it needs a user home of its own, an existing
/// folder beside its data home (`cliEnvironment(home:)`), and never the account's.
func ownHomeProblem(_ env: [String: String]) -> String? {
    guard let home = env["CFFIXED_USER_HOME"], !home.isEmpty else { return "no user home of its own" }
    guard let data = env["BRAHMA_HOME"], !data.isEmpty else { return "no data home of its own" }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: home, isDirectory: &isDirectory), isDirectory.boolValue else { return "its user home does not exist" }
    let scratch = SandboxPathLite.resolve(URL(fileURLWithPath: data).deletingLastPathComponent().path)
    guard SandboxPathLite.resolve(home).hasPrefix(scratch + "/") else { return "its user home is not beside its data home" }
    guard let pw = getpwuid(getuid()), let account = pw.pointee.pw_dir else { return "the account's home is unknown" }
    let real = SandboxPathLite.resolve(String(cString: account)).lowercased()
    return scratch.lowercased() == real || SandboxPathLite.resolve(home).lowercased() == real ? "its user home is the owner's" : nil
}
