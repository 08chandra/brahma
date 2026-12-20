import Foundation
import BrahmaCore

/// The per-home LaunchAgent (Plan R Task 17, spec §6.4.2): its label and its plist, rendered as text a test can read.
public enum LaunchAgentPlist {
    /// The default home's label; any other home's is this plus `.<hex8>` of its canonical path.
    public static let defaultLabel = "dev.brahma.engine"
    /// Ruling 6: the only variables the job (and an unmanaged run, `UnmanagedLauncher`) is given. The plist is 0644, readable
    /// by every local user: never the whole environment, never a login `PATH`, never a secret.
    public static let allowedEnvironment: [String] = [
        "BRAHMA_HOME", "BRAHMA_WORKSPACES", "BRAHMA_OWNER_KEY_STORE", "BRAHMA_SECRET_STORE", "BRAHMA_CLAUDE",
    ]
    /// Exactly the plist's top-level keys (`LaunchAgentPlistTests.renderHasExactKeys`).
    public static let keys: Set<String> = [
        "Label", "ProgramArguments", "EnvironmentVariables", "RunAtLoad", "KeepAlive", "ThrottleInterval", "ExitTimeOut",
        "ProcessType", "LimitLoadToSessionType", "StandardOutPath", "StandardErrorPath", "WorkingDirectory",
    ]
    /// Seconds launchd waits between two starts of a job that exited.
    public static let throttleInterval = 10
    /// Seconds launchd waits after SIGTERM before SIGKILL: more than the service's 15 s stop bound, with a margin.
    public static let exitTimeOut = 30
    /// The program's arguments after its path: the launchd program is `brahma engine serve`.
    public static let serveArguments = ["engine", "serve"]

    /// The default data home (no `BRAHMA_HOME`).
    public static var defaultHome: URL { BrahmaPaths.from(environment: [:]).home }

    /// `paths.home` canonical (ruling 23): resolved through links, a missing tail appended as spelled.
    public static func canonicalHome(_ home: URL) -> String { BrahmaPaths.ownerCanonical(home).path }

    /// `dev.brahma.engine` for the default home, else `dev.brahma.engine.<the first 8 hex digits of fnv1a64(canonical home,
    /// lowercased)>`. Both are taken case-insensitively (the disk is): two spellings of one home never get two jobs.
    public static func label(paths: BrahmaPaths, defaultHome: URL = LaunchAgentPlist.defaultHome) -> String {
        let home = canonicalHome(paths.home)
        if isDefault(home: home, defaultHome: defaultHome) { return defaultLabel }
        return "\(defaultLabel).\(StableHash.fnv1a64(home.lowercased()).prefix(8))"
    }

    /// Whether the canonical `home` is the default home.
    static func isDefault(home: String, defaultHome: URL) -> Bool {
        home.lowercased() == canonicalHome(defaultHome).lowercased()
    }

    /// The `EnvironmentVariables` the job gets (ruling 6), from `environment` (the installer's own) and `paths`:
    /// - `BRAHMA_HOME`: the canonical home, only for a home that is not the default;
    /// - `BRAHMA_WORKSPACES`: the workspaces root of `paths`, canonical, only when `environment` sets one;
    /// - `BRAHMA_OWNER_KEY_STORE`, `BRAHMA_SECRET_STORE`: as set (non-empty);
    /// - `BRAHMA_CLAUDE`: as set, only when it is an absolute path (the path pinned at install, ruling 23).
    /// Every other variable is dropped.
    public static func environment(paths: BrahmaPaths, from environment: [String: String],
                                   defaultHome: URL = LaunchAgentPlist.defaultHome) -> [String: String] {
        var out: [String: String] = [:]
        let home = canonicalHome(paths.home)
        if !isDefault(home: home, defaultHome: defaultHome) { out["BRAHMA_HOME"] = home }
        // SVC-7 review nit: canonical, as `BRAHMA_HOME` is (`BrahmaPaths.ownerCanonical`).
        if let set = environment["BRAHMA_WORKSPACES"], !set.isEmpty { out["BRAHMA_WORKSPACES"] = BrahmaPaths.ownerCanonical(paths.workspaces).path }
        for key in ["BRAHMA_OWNER_KEY_STORE", "BRAHMA_SECRET_STORE"] {
            if let value = environment[key], !value.isEmpty { out[key] = value }
        }
        if let claude = environment["BRAHMA_CLAUDE"], PathBytes.isAbsolute(claude) { out["BRAHMA_CLAUDE"] = claude }
        // Final review F1: whom a test's or a script's service asks for the login `PATH`. Never for the default home: the
        // owner's own engine asks the account's shell, whatever the environment says.
        if let shell = LoginPath.carried(environment[LoginPath.environmentKey], paths: paths, defaultHome: defaultHome) {
            out[LoginPath.environmentKey] = shell
        }
        return out
    }

    /// Why `program` cannot be the job's program, or nil: it must be an absolute path.
    static func programRefusal(_ program: URL) -> String? {
        PathBytes.isAbsolute(program.path) ? nil : "the engine program must be an absolute path, not '\(program.path)'"
    }

    /// Why the engine may not run from where `program` lies, or nil (`ToolPaths`' rules, as for every tool Brahma runs): an
    /// agent can write inside the data home's and the workspaces root's places, and what runs as the engine holds the owner's
    /// key and secrets.
    static func placeRefusal(_ program: URL, paths: BrahmaPaths) -> String? {
        let name = program.lastPathComponent, dir = program.deletingLastPathComponent().path
        func usable(outside roots: [URL]) -> Bool { ToolPaths.lookup(name, path: dir, forbiddenRoots: roots) != nil }
        if usable(outside: [paths.home, paths.workspaces]) { return nil }
        let move = "copy Brahma.app to /Applications and open it from there"
        for (what, root) in [("data folder", paths.home), ("workspaces folder", paths.workspaces)]
        where usable(outside: []) && !usable(outside: [root]) {
            return "the engine program \(program.path) is inside Brahma's \(what) \(root.path), where agents work; \(move)"
        }
        return "the engine program \(program.path) is not one Brahma can trust: it and its folder must belong to you or the system, "
            + "and no one else may be able to write to them; \(move)"
    }

    /// The plist (XML): `ProgramArguments` = `[program, engine, serve]`; `EnvironmentVariables` = `environment(paths:from:)`
    /// of what it is given, so a variable outside the allowlist never reaches the file; `RunAtLoad` true and
    /// `KeepAlive.SuccessfulExit = false` (restarted after a crash or the upgrade exit 75, never after a clean stop; it implies
    /// `RunAtLoad` anyway, launchd.plist(5), so whether the job starts at login is where the plist lives, `ServiceInstaller`);
    /// stdout and stderr appended to `<home>/logs/engine.stderr.log` (`ServiceLog.captureFileName`: launchd's descriptor,
    /// never the file `ServiceLog` rotates); the home as the working directory.
    public static func render(program: URL, paths: BrahmaPaths, environment: [String: String],
                              defaultHome: URL = LaunchAgentPlist.defaultHome) throws -> Data {
        if let why = programRefusal(program) { throw ServiceInstallerError.invalid(why) }
        let home = canonicalHome(paths.home)
        let log = URL(fileURLWithPath: home, isDirectory: true).appending(path: "logs").appending(path: ServiceLog.captureFileName).path
        let plist: [String: Any] = [
            "Label": label(paths: paths, defaultHome: defaultHome),
            "ProgramArguments": [program.path] + serveArguments,
            "EnvironmentVariables": Self.environment(paths: paths, from: environment, defaultHome: defaultHome),
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": throttleInterval,
            "ExitTimeOut": exitTimeOut,
            "ProcessType": "Standard",
            "LimitLoadToSessionType": "Aqua",
            "StandardOutPath": log,
            "StandardErrorPath": log,
            "WorkingDirectory": home,
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    /// The plist's dictionary, or nil when `data` is not one.
    static func decode(_ data: Data) -> [String: Any]? {
        do {
            return try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        } catch {
            return nil
        }
    }

    /// The program a plist names (`ProgramArguments[0]`), or nil.
    static func program(of plist: [String: Any]) -> URL? {
        guard let arguments = plist["ProgramArguments"] as? [String], let first = arguments.first, PathBytes.isAbsolute(first) else {
            return nil
        }
        return URL(fileURLWithPath: first)
    }
}
