import Foundation
import BrahmaSafety

public struct BrahmaPaths: Sendable, Equatable {
    public let home: URL
    public let workspaces: URL

    public init(home: URL, workspaces: URL) {
        self.home = home
        self.workspaces = workspaces
    }

    public var database: URL { home.appending(path: "brahma.sqlite") }
    public var runDir: URL { home.appending(path: "run", directoryHint: .isDirectory) }
    /// `<home>/run/exports/<runId>`: the engine-private, `.git`-free export a merge check runs in (`GitWorkspace.exportPath`).
    public func exportDir(runId: String) -> URL { runDir.appending(path: "exports/\(runId)", directoryHint: .isDirectory) }
    /// `<home>/run/checkouts/<runId>`: the engine-private detached checkout a submission's check runs in
    /// (`GitWorkspace.checkoutPath`).
    public func checkoutDir(runId: String) -> URL { runDir.appending(path: "checkouts/\(runId)", directoryHint: .isDirectory) }

    /// `<home>/run/releases`: every company's engine-only deploy folders (`ReleaseLayout`), outside every workspace.
    public var releasesDir: URL { runDir.appending(path: "releases", directoryHint: .isDirectory) }

    /// `<home>/run/.sentinel`: the file whose readability tells the agent shell prefix the sandbox is not active (Task 1b).
    public var sentinel: URL { runDir.appending(path: ".sentinel") }

    /// Plan R Task 15: the engine service's files. `<home>/logs`: its rotated log (0700; left out of data-home snapshots).
    package var logsDir: URL { home.appending(path: "logs", directoryHint: .isDirectory) }
    /// `<home>/run/engine.sock`: the service's socket (`LocalSocket`, 0600 in the 0700 run directory).
    package var serviceSocket: URL { runDir.appending(path: "engine.sock") }
    /// `<home>/run/service.lock`: the service's single-instance lock; it records the holder's pid and start time.
    package var serviceLock: URL { runDir.appending(path: "service.lock") }
    /// `<home>/run/service-starts`: the service's start record (`CrashLoopGuard`).
    package var serviceStarts: URL { runDir.appending(path: "service-starts") }

    /// `<home>/extensions`: the extension store (`store/<id>/<hash12>`), its import staging area and its state.
    public struct ExtensionDirs: Sendable, Equatable {
        public let root: URL
        public var store: URL { root.appending(path: "store", directoryHint: .isDirectory) }
        public var staging: URL { root.appending(path: "staging", directoryHint: .isDirectory) }
        public var state: URL { root.appending(path: "state", directoryHint: .isDirectory) }

        /// Explicit memberwise init: the synthesized one is internal, and BrahmaCore builds these across the module boundary (Plan R SVC-2).
        package init(
            root: URL
        ) {
            self.root = root
        }
    }
    public var extensionsDir: ExtensionDirs { ExtensionDirs(root: home.appending(path: "extensions", directoryHint: .isDirectory)) }

    /// `<home>/tmp`: where the engine stages temporary files (snapshot, export and restore staging). 0700 directory, 0600 files;
    /// never the system temp directory. Created on demand by `ensureTmpDir()`.
    public var tmpDir: URL { home.appending(path: "tmp", directoryHint: .isDirectory) }
    /// `<home>/cache`: what the app may rebuild at will (WebKit's compiled content rule lists), never under `~/Library`.
    package var cacheDir: URL { home.appending(path: "cache", directoryHint: .isDirectory) }
    /// `<home>/backups`: every backup the engine makes (DB snapshots, repo bundles; later the data-home snapshots).
    public var backupsDir: URL { home.appending(path: "backups", directoryHint: .isDirectory) }
    /// Verified DB snapshots (`BackupService.snapshot`).
    public var dbBackups: URL { backupsDir.appending(path: "db", directoryHint: .isDirectory) }
    /// Per-company git bundles (`repoBackups/<companyId>/<yyyyMMdd>.bundle`).
    public var repoBackups: URL { backupsDir.appending(path: "repos", directoryHint: .isDirectory) }

    /// `<home>/transcripts/<companyId>/<agentId>/<sessionId>/<turnId>.jsonl.<zst|gz>`: the redacted, compressed record of every
    /// turn (`TranscriptCapture`). Part of the data-home backup set.
    public var transcriptsDir: URL { home.appending(path: "transcripts", directoryHint: .isDirectory) }
    /// `<home>/archive/<companySlug>/`: the company archive Memory-lite writes (notes and SQLite files). Part of the backup set.
    public var archiveDir: URL { home.appending(path: "archive", directoryHint: .isDirectory) }
    /// Data-home snapshots (`HomeSnapshot`): `<backups>/home/home-<stamp>/{tree,MANIFEST.json}`.
    public var homeSnapshots: URL { backupsDir.appending(path: "home", directoryHint: .isDirectory) }

    /// `<home>/vault`: the engine-only store of owner resources (`ContentVault`), outside every workspace. 0700.
    public var vaultDir: URL { home.appending(path: "vault", directoryHint: .isDirectory) }
    /// `<home>/vault/<companyId>`: one company's vault root (`resources/F-<n>.<ext>` below it). 0700.
    public func vaultDir(companyId: String) -> URL { vaultDir.appending(path: companyId, directoryHint: .isDirectory) }

    /// Creates `url` (and parents) as a 0700 directory, and tightens an existing one.
    public static func ensurePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        chmod(url.path, 0o700)
    }

    @discardableResult
    public func ensureTmpDir() throws -> URL {
        try Self.ensurePrivateDirectory(tmpDir)
        return tmpDir
    }

    public var packsDir: URL { home.appending(path: "packs", directoryHint: .isDirectory) }
    /// Not used for checks: their saved scripts live in the workspace under `.brahma/checks` (`CheckPaths`), submission
    /// checkouts under `run/checkouts` (`checkoutDir(runId:)`) and merge-check exports under `run/exports` (`exportDir(runId:)`).
    public var checksDir: URL { home.appending(path: "checks", directoryHint: .isDirectory) }
    public func companyDir(_ id: String) -> URL { home.appending(path: "companies/\(id)", directoryHint: .isDirectory) }

    /// Ruling S15-R6: the owner's config as the engine reads it at its start (the app's boot, the owner CLI's `openStore`):
    /// the workspaces root canonical (realpath) when it exists, so a root behind the owner's own link is the real place.
    /// Never at turn time, never in an agent process, and never the leaf of a company's workspace. Nothing is created here
    /// (the source-tree guard runs before any folder is made; `Store.createCompany` makes the root): a root missing at boot is
    /// its nearest existing ancestor canonical with the missing parts appended as spelled, which is the path
    /// `createCompany`'s realpath gives once it has made it, so `workspaces` matches the stored rows from the first start.
    public func ownerCanonical() -> BrahmaPaths {
        BrahmaPaths(home: home, workspaces: Self.ownerCanonical(workspaces))
    }

    /// `ownerCanonical`'s spelling of one folder that may not exist yet: its deepest existing ancestor canonical (realpath),
    /// the missing tail appended as given; `folder` itself when an ancestor cannot be judged or resolved.
    public static func ownerCanonical(_ folder: URL) -> URL {
        var existing = folder.standardizedFileURL
        var tail: [String] = []
        // Only `ENOENT` is missing: a part `lstat` cannot judge (`EACCES` under a directory the owner cannot search) keeps
        // the configured paths, as an unresolvable ancestor does, never a canonical spelling guessed past it.
        while !PathBytes.equal(existing.path, "/") {
            guard let kind = SandboxPath.judgedKind(existing.path) else { return folder }
            guard kind == .missing else { break }
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        guard let real = SandboxPath.canonical(existing.path) else { return folder }
        return tail.reduce(URL(fileURLWithPath: real, isDirectory: true)) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }

    /// The paths an owner command opens with (the CLI's `openStore`): `ownerCanonical()` unless `environment` carries any
    /// variable of a turn (`TurnEnvironment.isTurn`), where they stay as configured and nothing is made.
    public static func forOwnerCommand(environment: [String: String]) -> BrahmaPaths {
        let configured = from(environment: environment)
        return TurnEnvironment.isTurn(environment) ? configured : configured.ownerCanonical()
    }

    public static func fromEnvironment() -> BrahmaPaths {
        from(environment: ProcessInfo.processInfo.environment)
    }

    /// The default data home of the user whose home folder is `userHome`.
    package static func defaultHome(of userHome: URL) -> URL {
        userHome.appending(path: "Library/Application Support/Brahma", directoryHint: .isDirectory)
    }

    /// The default workspaces root of the user whose home folder is `userHome`.
    package static func defaultWorkspaces(of userHome: URL) -> URL { userHome.appending(path: "Brahma", directoryHint: .isDirectory) }

    public static func from(environment env: [String: String]) -> BrahmaPaths {
        let userHome = FileManager.default.homeDirectoryForCurrentUser
        let home = env["BRAHMA_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? defaultHome(of: userHome)
        let workspaces = env["BRAHMA_WORKSPACES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? defaultWorkspaces(of: userHome)
        return BrahmaPaths(home: home, workspaces: workspaces)
    }
}

extension BrahmaPaths {
    /// Where sandboxed turns write outside every workspace: the owner's temp folder (builds stage there, whatever `TMPDIR` says)
    /// and the root of the agents' own temp folders.
    package static var placesTurnsWrite: [URL] {
        #if canImport(Darwin)
        return [SandboxBaseline.darwinDirectory(_CS_DARWIN_USER_TEMP_DIR)].compactMap { $0 } + [SandboxBaseline.defaultClaudeTmpRoot]
        #else
        return [SandboxBaseline.defaultClaudeTmpRoot]
        #endif
    }
}

extension ToolPaths {
    /// The engine's tools (B9, spec §6.5), resolved once from this process's `PATH` with every company workspace and the data
    /// home (and the default workspaces directory) and the places turns write outside them (`BrahmaPaths.placesTurnsWrite`; a
    /// link there that leads elsewhere is judged by where it leads) as forbidden roots, and installed as `ToolPaths.engine()`: the
    /// orchestrator at its start, the CLI when it opens the store, the app at launch and again once the login shell's `PATH`
    /// is in. Until one of them ran, nothing is looked up (Ruling S-c1: `ToolPathsError.notInstalled`).
    @discardableResult
    public static func installForEngine(paths: BrahmaPaths, workspacePaths: [String],
                                        path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> Result<ToolPaths, ToolPathsError> {
        install(forbiddenRoots: [paths.home, paths.workspaces] + workspacePaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
                    + BrahmaPaths.placesTurnsWrite,
                path: path)
    }

    /// `brahma mcp`'s tools (Ruling S5-4): only the git the engine passed (`--git`), re-checked against the data home, the
    /// database's own home, the workspaces directory, the company's workspace and the places turns write outside it
    /// (`installFromEngine`). No git given, no
    /// company workspace known, or a refused one: every git of the server refuses (`gitMissing`); never a `PATH` walk.
    @discardableResult
    public static func installForMCPServer(git: String?, paths: BrahmaPaths, databaseHome: URL,
                                           companyWorkspace: String?) -> Result<ToolPaths, ToolPathsError> {
        let roots = [paths.home, databaseHome, paths.workspaces] + (companyWorkspace.map { [URL(fileURLWithPath: $0, isDirectory: true)] } ?? [])
            + BrahmaPaths.placesTurnsWrite
        return installFromEngine(git: companyWorkspace == nil ? nil : git, forbiddenRoots: roots)
    }
}
