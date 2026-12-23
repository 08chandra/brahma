import ArgumentParser
import Foundation
import BrahmaCore
import BrahmaEngineClient
import BrahmaKeychain

/// Agent-controlled text must never reach the terminal raw.
func safe(_ text: String) -> String { TerminalText.sanitize(text) }

/// A refusal or an error, on stderr: through the gate, so no stored value, no database row (`ErrorText`) and, while a stored secret
/// can't be read, no company text is printed.
func fail(_ message: CLIMessage) -> ExitCode {
    FileHandle.standardError.write(Data("brahma: \(shownLine(message))\n".utf8))
    return .failure
}
/// `fail` for a text composed elsewhere, all of which may be company text.
func fail(text: String) -> ExitCode { fail(CLIMessage(text)) }

/// A line composed around company text, ready to print.
func shownLine(_ message: CLIMessage) -> String { safe(CLITextGate.shown(message)) }

/// The owner's time zone for `clock()`, set by `openStore()`. A CLI process is single-threaded for output.
nonisolated(unsafe) var cliTimeZone: TimeZone = .current

/// `lazySecrets: false` for the engine (`brahma run`): it reloads the secrets in its own Blocking bodies, never through the
/// CLI's loader (which would read the vault on the Orchestrator actor).
func openStore(lazySecrets: Bool = true) throws -> (Store, BrahmaPaths) {
    // Ruling S15-R6: the owner's workspaces root canonical (nothing made: a missing one through its nearest existing
    // ancestor); never in a turn's environment, judged by every variable a turn carries (`OwnerShellGuard.turnVariables`).
    let environment = ProcessInfo.processInfo.environment
    let paths = BrahmaPaths.forOwnerCommand(environment: environment)
    // The secret store is chosen before anything else: a refused choice fails the command, never falls back.
    do { try PlatformSecretVault.refuseMemory(try PlatformSecretVault.resolve(paths: paths)) } catch { throw fail("\(error)") }
    // Plan S step 0: the data home and the workspaces folder are never a source tree; refused before anything is created.
    if let why = SourceTreeGuard.refusal(root: paths.home, what: "the data home", variable: "BRAHMA_HOME") { throw fail(text: why) }
    try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
    let catalog = PackCatalog.loadOrBuiltin(directory: paths.packsDir) { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
    // Plan R Task 19 (ruling 8, carried from the SVC-6 review): while an engine service runs, it is the only migrator; this
    // command never migrates under it (the service migrates when it restarts on this build).
    let service = ServiceLockRecord.live(paths)
    let policy = service != nil ? .refuseIfPending
        : MigrationPolicy.forCLI(environment: ProcessInfo.processInfo.environment, ancestors: ProcessAncestry.chain(of: getpid()),
                                 runningTurnPids: Store.recordedTurnLeaders(paths: paths))
    let store: Store
    do {
        store = try Store(path: paths.database.path, catalog: catalog, backupsDir: paths.backupsDir, migrations: policy)
    } catch StoreError.migrationPending(let count) where service != nil {
        throw fail("the database needs \(count) migration(s) and the engine service (pid \(service?.pid ?? 0)) is running another "
                   + "version: it updates the database when it restarts on this one (brahma engine restart)")
    }
    CLITextGate.opened = store
    cliTimeZone = store.ownerTimeZone()
    // The data home must lie outside every workspace, its private directories 0700 (Task 3).
    let workspacePaths: [String]
    do {
        workspacePaths = try store.companies().map(\.workspacePath)
        try DataHomeGuard.validate(paths: paths, workspacePaths: workspacePaths)
        try SourceTreeGuard.validate(paths: paths, workspacePaths: workspacePaths)
    } catch {
        throw fail("\(error)")
    }
    // B9: the tools this command starts (git, claude, tar …) by absolute path, from the safe PATH directories outside every
    // workspace and the data home, resolved once (`ToolPaths`).
    ToolPaths.installForEngine(paths: paths, workspacePaths: workspacePaths)
    // Plan S Task S10: this command's worktree status checks and diffs run in the helper beside this executable (the engine
    // replaces it with its own, `brahma run`).
    let tools: ToolPaths?
    if case .success(let resolved) = ToolPaths.engine() { tools = resolved } else { tools = nil }
    store.useHelper(Orchestrator.liveHelper(store: store, paths: paths, executable: Bundle.main.executablePath ?? CommandLine.arguments[0],
                                            companyWorkspaces: workspacePaths, tools: tools,
                                            log: { FileHandle.standardError.write(Data("brahma: \($0)\n".utf8)) }).1)
    // A data-home directory that is not private is fixed; one that cannot be (a link, a file) is reported, never followed.
    do { try DataHomeGuard.lockDown(paths: paths) } catch {
        FileHandle.standardError.write(Data("brahma: \(shownLine("\(error)"))\n".utf8))
    }
    // Every write of redactable text fails closed until the redactor has loaded the secrets (`Store.secretsHeld`). The load
    // is lazy: it runs once, non-interactively, on the first redacting write, so read-only commands never touch the vault.
    // An agent's shell (any turn variable) never reads secret values: its writes keep failing closed.
    if lazySecrets, !OwnerShellGuard.isTurnEnvironment(environment) {
        store.redactorLoader = { [store] in
            guard let vault = try? cliSecretVault(interactive: false) else { return }
            _ = try? store.reloadRedactorIfNeeded(vault: vault, logFailures: false)
            guard store.secretsHeld else { return }
            // The same wording by reason as the owner notice and the app banner (names and reasons, never values): a read
            // that needs permission points at `brahma secret load`, anything else at `secret set` / `secret rm`.
            let why = store.secretsHoldText() ?? "secrets are not loaded; run `brahma secret load` in Terminal, then try again"
            FileHandle.standardError.write(Data("brahma: \(safe(why))\n".utf8))
        }
    }
    return (store, paths)
}

/// Final wave B4, item 6: an ask's title as the owner's terminal shows it (`Store.ownerShownTitle`: one line, gated against the
/// stored values, `CLITextGate`; `titleHeldText` when any of them can't be read). Never the stored text.
func cliShownTitle(_ store: Store, _ ask: Ask) -> String {
    Store.ownerShownTitle(ask, knownValues: CLITextGate.of(store).known)
}

nonisolated(unsafe) private var cliSecretWarned = false

/// The secret store for this process (`PlatformSecretVault`: the Keychain, or a dev/demo home's file store chosen by
/// `BRAHMA_SECRET_STORE`, refused for the default data home, for unknown values and, in the CLI, for `memory`).
/// `interactive` only for explicit owner actions (`brahma secret set|rm|load`): every other read never prompts. Prints the
/// dev/demo warning once, the first time a non-production store is used.
func cliSecretVault(interactive: Bool) throws -> any SecretVault {
    do { return try resolvedSecretVault(interactive: interactive) } catch { throw fail("\(error)") }
}

/// `cliSecretVault` for `CLITextGate`: a refusal is thrown, not printed.
/// `environment` and `paths`: the engine service's own, captured when it started (a request's thread never reads the live
/// environment); a command's are read now.
func resolvedSecretVault(interactive: Bool, environment: [String: String]? = nil, paths: BrahmaPaths? = nil) throws -> any SecretVault {
    let selection = try PlatformSecretVault.resolve(environment: environment ?? ProcessInfo.processInfo.environment,
                                                    paths: paths ?? BrahmaPaths.fromEnvironment(), interactive: interactive)
    try PlatformSecretVault.refuseMemory(selection)
    if let warning = selection.warning, !cliSecretWarned {
        cliSecretWarned = true
        FileHandle.standardError.write(Data("brahma: \(safe(warning))\n".utf8))
    }
    return selection.vault
}

/// Resolves a company by name or slug, case-insensitively. Ambiguity lists the matches.
func resolveCompany(_ store: Store, _ query: String) throws -> Company {
    let q = query.lowercased()
    let matches = try store.companies().filter { $0.name.lowercased() == q || $0.slug == q }
    switch matches.count {
    case 1: return matches[0]
    case 0: throw fail("no company named '\(query)'")
    default:
        let list = matches.map { "\($0.name) (\($0.slug))" }.joined(separator: ", ")
        throw fail("'\(query)' is ambiguous: \(list)")
    }
}

func resolveAgent(_ store: Store, company: Company, handle: String) throws -> Agent {
    let h = handle.hasPrefix("@") ? String(handle.dropFirst()) : handle
    guard let agent = try store.agent(companyId: company.id, name: h) else {
        throw fail("no agent @\(h.lowercased()) in \(company.name)")
    }
    return agent
}

/// `names` (agent handles by id) come gated; the rest of a blocker's company text goes through `gate` here.
func describe(_ blocker: Blocker?, names: [String: String], gate: CLITextGate) -> String {
    switch blocker {
    case nil: return ""
    case .agent(let id)?: return "waiting on @\(safe(names[id] ?? String(id.prefix(8))))"
    case .owner(let reason, _)?: return "waiting on owner: \(safe(gate(reason)))"
    case .workItem(_, let key)?: return "waiting on \(safe(key))"
    case .usageLimit(let until)?: return "usage limit until \(clock(until))"
    case .turnBudget(let until)?: return "turn budget until \(clock(until))"
    case .retry(let until, let failures)?: return "retry after failure #\(failures) at \(clock(until))"
    }
}

func clock(_ date: Date, seconds: Bool = false) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = cliTimeZone
    f.dateFormat = seconds ? "HH:mm:ss" : "HH:mm"
    return f.string(from: date)
}

/// The owner-key store for this process: the Keychain, or (dev/demo homes only) the file store chosen by
/// `BRAHMA_OWNER_KEY_STORE=file`, which is refused for the default data home and for unknown values.
func ownerKeyStore(for paths: BrahmaPaths, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> any OwnerKeyStore {
    let selection: PlatformOwnerKeyStore.Selection
    do { selection = try PlatformOwnerKeyStore.resolve(environment: environment, paths: paths) } catch { throw fail("\(error)") }
    if let warning = selection.warning { FileHandle.standardError.write(Data("brahma: \(safe(warning))\n".utf8)) }
    return selection.store
}

/// Owner-write commands must not run from an agent's shell: the engine sets BRAHMA_AGENT_ID for every turn, and
/// `<home>/owner.key` must hash to the value held in the Keychain (default deny). No owner command ever creates the
/// key; only the app and `brahma owner init` do. Nothing skips this check; `BRAHMA_OWNER_KEY_STORE=file` only moves
/// the hash into a temp/demo data home.
///
/// Task 3: a turn is refused by its environment and by its ancestry: a process whose ancestor is a running turn's process
/// (`Store.recordedTurnLeaders`: the runner's turn records, read without opening the database) is inside that turn. On the
/// Sandboxed profile the sandbox denies the data home and the files of the login keychain anyway; on the Workspace profile
/// this check is a deterrent, not a security boundary (README).
///
/// `quietly` (Plan 4b): the same checks, but a refusal throws without printing, for a command any caller may run that only
/// shows owner-only detail to the owner (`brahma org vacancies` and its notes). Key-store warnings and errors still print.
///
/// `environment`: the engine service's own, as its process started (`ServiceEnvironment.atStart`), because it asks again while its
/// sockets are open; a command's is read now.
@discardableResult
func requireOwnerShell(quietly: Bool = false, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> OwnerPrincipal {
    func refuse(_ why: String) -> ExitCode { quietly ? ExitCode.failure : fail(CLIMessage(fixed: why)) }
    let paths = BrahmaPaths.from(environment: environment)
    let running = Store.recordedTurnLeaders(paths: paths)
    if let why = agentTurnRefusal(runningTurnPids: running, environment: environment) { throw refuse(why) }
    switch OwnerKey.check(paths: paths, store: try ownerKeyStore(for: paths, environment: environment)) {
    case .valid: break
    case .invalid: throw refuse("owner key missing or invalid; run 'brahma owner init' in Terminal or open the app")
    case .unreadable(let why): throw refuse(OwnerKey.unreadableText(why))
    }
    // The key is keyed on the canonical data home; the database we are about to open must really live in it.
    guard OwnerKey.databaseIsInsideHome(paths: paths) else {
        throw refuse("the database is a symlink or lies outside the data home; refusing owner command")
    }
    // Controller Ruling C6-3: the owner principal the owner-only Store APIs take, minted only here and in the app.
    OwnerPrincipal.enterOwnerProcess()
    do { return try OwnerPrincipal.mint(runningTurnPids: running, environment: environment) } catch { throw refuse(ErrorText.shown(error)) }
}

/// Why this process is inside an agent turn (its environment, or an ancestor that is one of `running`), or nil.
func agentTurnRefusal(runningTurnPids running: Set<Int32>, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
    OwnerShellGuard.refusal(environment: environment, ancestors: ProcessAncestry.chain(of: getpid()),
                            runningTurnPids: running)
}

/// Plan X1 Task 18: runs a shared owner write (`BillingSettings`), printing its refusal (`SettingsError.invalid`) as the
/// command's error; other errors propagate.
@discardableResult
func owned<T>(_ body: () throws -> T) throws -> T {
    do { return try body() } catch SettingsError.invalid(let why) { throw fail(text: why) }
}

/// Plan X1 Ruling 21: a read-only owner command refuses inside an agent turn (its environment or its ancestry), with no owner
/// key needed; a state-changing one calls `requireOwnerShell()` instead.
func refuseInsideAgentTurn(environment: [String: String] = ProcessInfo.processInfo.environment) throws {
    let running = Store.recordedTurnLeaders(paths: BrahmaPaths.from(environment: environment))
    if let why = agentTurnRefusal(runningTurnPids: running, environment: environment) {
        throw fail(CLIMessage(fixed: why))
    }
}
