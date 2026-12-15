import ArgumentParser
import Foundation
import Dispatch
import BrahmaCore

// `brahma ext` (Task 5a): the SDK part agents may run in their lab (`new`, `lint`) and the owner's lifecycle commands, every one
// of which files a PENDING `extension` ask the owner confirms in the app (`brahma approve` refuses extension asks). There is
// no `brahma plugin` alias.

struct ExtGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ext",
        abstract: "Extensions: skill-only Claude Code plugin folders, validated and mounted per role.",
        discussion: "Mutating commands file a pending ask; approve it in the app. `new` and `lint` need no owner key (agents run them in their lab).",
        subcommands: [ExtNew.self, ExtLint.self, ExtAdd.self, ExtImportClaude.self, ExtAddSkill.self, ExtList.self, ExtShow.self,
                      ExtBind.self, ExtUnbind.self, ExtRemove.self, ExtRollback.self, ExtTry.self])
}

/// `brahma ext new skill <id> [--dir <path>] [--bin]`: the embedded template, written straight to the directory.
struct ExtNew: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "new", abstract: "Write a new extension from the embedded template.")

    @Argument(help: "Template: skill.") var template: String
    @Argument(help: "The extension id (^[a-z][a-z0-9-]{0,39}$, never containing anthropic or claude).") var id: String
    @Option(help: "Where to write it (default: ./<id>).") var dir: String?
    @Flag(help: "Include an optional bin/<id>-tool helper.") var bin = false

    func run() throws {
        guard template == "skill" else { throw fail("the only template in this release is 'skill'") }
        let target = URL(fileURLWithPath: dir ?? FileManager.default.currentDirectoryPath + "/" + id, isDirectory: true)
        do { try ExtensionTemplates.write(id: id, to: target, withBin: bin) } catch let e as ExtensionError { throw fail(text: e.message) }
        print("wrote \(safe(target.path)) (lint it with: brahma ext lint \(safe(target.path)))")
    }
}

/// `brahma ext lint [path] [--fix] [--json] [--lock]`: the full validator on a staged copy; exit 0 clean, 1 errors, 2 warnings only.
struct ExtLint: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "lint", abstract: "Validate an extension folder (exit 0 clean, 1 errors, 2 warnings).")

    @Argument(help: "The extension folder (default: the current directory).") var path: String?
    @Flag(help: "Strip allowed-tools/model, prefix bin/ names, fix modes and regenerate ext.lock.json.") var fix = false
    @Flag(help: "Print the issues as JSON.") var json = false
    @Flag(help: "Regenerate ext.lock.json only.") var lock = false
    @Flag(name: .customLong("no-claude"), help: "Skip Claude's own plugin validate/details run.") var noClaude = false

    func run() async throws {
        let source = URL(fileURLWithPath: path ?? FileManager.default.currentDirectoryPath, isDirectory: true)
        let paths = BrahmaPaths.fromEnvironment()
        // S15-R2 round 3: the folder is opened ONCE (no link at it) and every read, write and rename of `--fix`/`--lock` and
        // the staged copy go through that one descriptor, never through the path again.
        // Ruling S15-R5: the owner's path walked by descriptor from `/` (every mode); a link on the way refuses.
        let package: PackageRoot
        do { package = try PackageRoot(ownerPath: source) } catch let e as ExtensionError { throw fail(text: e.message) }
        if lock || fix {
            // Nothing is written into a folder that holds a link (I5): the walk's EXT006 issues refuse both.
            let links = ExtensionValidator.validate(package: package).issues.filter { $0.code == LintCode.linkRefused.rawValue }
            if !links.isEmpty {
                for i in links { FileHandle.standardError.write(Data("\(safe("ERROR  \(i.code)  \(i.path)  \(i.message)"))\n".utf8)) }
                throw fail("refusing to write into a folder that holds a link; remove it first")
            }
        }
        if lock {
            do { try ExtensionValidator.writeLock(package: package) } catch let e as ExtensionError { throw fail(text: e.message) }
            print("wrote \(safe(source.appending(path: ExtensionLock.path).path))")
            return
        }
        if fix {
            // Fixes apply to the folder itself; the lock is written last from the fixed tree.
            let before = ExtensionValidator.validate(package: package)
            let done: [String]
            do { done = try ExtensionValidator.fix(package: package, result: before) } catch let e as ExtensionError { throw fail(text: e.message) }
            if !ExtensionValidator.validate(package: package).errors.isEmpty || !package.exists(ExtensionLock.path) {
                try? ExtensionValidator.writeLock(package: package)
            }
            for d in done { FileHandle.standardError.write(Data("fixed: \(safe(d))\n".utf8)) }
        }
        // A staged copy (never the folder itself) is what the validator and Claude's checks see.
        let scratchRoot: URL
        if let home = try? paths.ensureTmpDir() { scratchRoot = home } else { scratchRoot = FileManager.default.temporaryDirectory }
        let scratch = scratchRoot.appending(path: "ext-lint-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let staged = scratch.appending(path: "staged", directoryHint: .isDirectory)
        do { try ExtensionImporter.copyTree(from: package, to: staged) } catch let e as ExtensionError { throw fail(text: e.message) }
        var result = ExtensionValidator.validate(staged: staged)
        // I1: Claude's own checks run only on a package the validator passed. S-c1: the store is opened first, which installs
        // the tools with every company workspace and the data home as forbidden roots, so a claude planted there is never
        // the one found; a store that does not open leaves the tools uninstalled and the checks skipped.
        let ready = !noClaude && result.errors.isEmpty && result.manifest != nil
        let opened = ready ? try? openStore(lazySecrets: true) : nil
        if ready, let (store, p) = opened, let claude = try Self.claudePath() {
            let runner: any SandboxedRunner = Orchestrator.ownerSandboxRunner(store: store, paths: p)
            let checks = await ExtensionValidator.claudeChecks(staged: staged, check: ClaudeCheck(runner: runner, claudePath: claude,
                                                                                                  scratch: scratch.appending(path: "claude"),
                                                                                                  holdClaudeUpdates: store.holdClaudeUpdatesForSpawn()))
            result.issues += checks.issues
            result.issues.sort()
        } else if !noClaude, !json {
            FileHandle.standardError.write(Data("note: claude not found on PATH; Claude's own plugin checks were skipped\n".utf8))
        }
        if json {
            print(ExtensionValidator.lintJSON(result.issues))
        } else {
            for i in result.issues {
                let where_ = i.path + (i.line.map { ":\($0)" } ?? "")
                print(safe("\(i.severity == .error ? "ERROR" : "WARN ")  \(i.code)  \(where_)  \(i.message)" + (i.fix.map { "  (fix: \($0))" } ?? "")))
            }
            if result.issues.isEmpty { print("clean: \(safe(result.manifest?.name ?? "?")) \(safe(result.manifest?.version ?? ""))") }
        }
        if !result.errors.isEmpty { throw ExitCode(1) }
        if !result.warnings.isEmpty { throw ExitCode(2) }
    }

    /// The `claude` the CLI starts (B9), by absolute path: `BRAHMA_CLAUDE` (the owner's override, for tests and unusual
    /// installs) must be an absolute path (a relative one is refused) to an executable (else none); otherwise the engine's
    /// `ToolPaths` claude, from the safe absolute PATH directories. Nil when there is none. No PATH walk of its own.
    /// Ruling S-c1: only after `openStore` installed the tools with the real forbidden roots (every company workspace and the
    /// data home); asked before, it refuses (`notInstalled`), never a lookup without them.
    static func claudePath() throws -> String? {
        if let p = ProcessInfo.processInfo.environment["BRAHMA_CLAUDE"], !p.isEmpty {
            guard p.hasPrefix("/") else { throw fail("BRAHMA_CLAUDE must be an absolute path to the claude CLI; '\(p)' is not") }
            return FileManager.default.isExecutableFile(atPath: p) ? p : nil
        }
        do { return try ToolPaths.engineTool(named: "claude") } catch { throw fail("\(error)") }
    }
}

// MARK: Owner lifecycle commands (each files a pending ask)

/// Stages, validates and files the install ask; prints `A-<n> pending`.
private func proposeInstall(source: ExtensionSource, company: String, roles: [String]) async throws {
    try requireOwnerShell()
    let (store, paths) = try openStore()
    let c = try resolveCompany(store, company)
    let staged: StagedExtension
    do {
        staged = try await ExtensionImporter.stage(source: source, paths: paths, helper: store.helper)
    } catch let e as ExtensionError { throw fail(text: e.message) }
    for n in staged.notices { FileHandle.standardError.write(Data("note: \(safe(n))\n".utf8)) }
    var claude: ClaudeCheck?
    if let path = try ExtLint.claudePath() {
        claude = ClaudeCheck(runner: Orchestrator.ownerSandboxRunner(store: store, paths: paths), claudePath: path,
                             scratch: try paths.ensureTmpDir().appending(path: "ext-check-\(UUID().uuidString)", directoryHint: .isDirectory),
                             holdClaudeUpdates: store.holdClaudeUpdatesForSpawn())
    } else {
        FileHandle.standardError.write(Data("note: claude not found on PATH; Claude's own plugin checks were skipped\n".utf8))
    }
    defer { if let s = claude?.scratch { try? FileManager.default.removeItem(at: s) } }
    do {
        let ask = try await ExtensionLibrary.propose(staged: staged, store: store, paths: paths, companyId: c.id, requester: .system, roles: roles, claude: claude)
        print(shownLine("\(fixed: ask.ref) pending: install \(staged.id) for \(roles.isEmpty ? "no role yet" : roles.joined(separator: ", ")); approve it in the app"))
    } catch let e as ExtensionError {
        try? FileManager.default.removeItem(at: staged.dir)
        throw fail("refused:\n\(e.message)")
    } catch let e as WorkError {
        try? FileManager.default.removeItem(at: staged.dir)
        throw fail(text: e.message)
    }
}

/// Files a non-install extension ask (remove, rollback, bind, unbind) for the owner to confirm in the app.
private func proposeAction(_ action: String, company: String, id: String, role: String? = nil) throws {
    try requireOwnerShell()
    let (store, _) = try openStore()
    let c = try resolveCompany(store, company)
    guard let installed = try store.installedExtensions(companyId: c.id).first(where: { $0.id == id }) else { throw fail("no extension '\(id)' in \(c.name)") }
    guard let package = try store.extensionPackage(hash: installed.hash) else { throw fail("no package record for \(id)") }
    if let role, role.range(of: "^[a-z][a-z0-9-]{0,31}$", options: .regularExpression) == nil { throw fail("'\(role)' is not a role id") }
    let payload = ExtensionAskPayload(action: action, extId: id, hash: installed.hash, publisher: installed.publisher, roles: role.map { [$0] } ?? [],
                                      notices: [], lintSummary: [], executes: package.lintFacts?.executes ?? .init(), alwaysOnTokens: nil,
                                      stagedPath: nil, role: role)
    let encoded = try JSONEncoder().encode(payload)
    let title = "\(action.capitalized) extension \(id)" + (role.map { " for \($0)" } ?? "")
    let ask: Ask
    do {
        ask = try store.propose(companyId: c.id, by: .system, kind: .extension, risk: .high, category: "prompt-change", title: title,
                                summary: "Owner CLI: brahma ext \(action) \(c.slug) \(id)" + (role.map { " --role \($0)" } ?? ""),
                                payload: AskPayload(details: String(decoding: encoded, as: UTF8.self), proposal: "\(action) \(id)"),
                                subjectId: "ext:\(id)", decisionClass: .goalChanging, viaOwner: true)
    } catch let e as WorkError { throw fail(text: e.message) }
    print(shownLine("\(fixed: ask.ref) pending: \(fixed: action) \(id); approve it in the app"))
}

struct ExtAdd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "add", abstract: "Install an extension from a folder or .zip (a pending ask).")
    @Argument(help: "A plugin folder or a .zip of one.") var source: String
    @Argument(help: "Company name or slug.") var company: String
    @Option(help: "Roles to bind it to, comma-separated (ticked on the card).") var roles: String = ""

    func run() async throws {
        let url = URL(fileURLWithPath: source)
        let src: ExtensionSource = source.lowercased().hasSuffix(".zip") ? .zip(url) : .folder(url)
        try await proposeInstall(source: src, company: company, roles: roles.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }
}

struct ExtImportClaude: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "import-claude", abstract: "Import a plugin from your Claude Code's plugin cache (a pending ask).")
    @Argument(help: "<marketplace>/<plugin>, as ~/.claude/plugins/cache names it.") var plugin: String
    @Argument(help: "Company name or slug.") var company: String
    @Option(help: "Roles to bind it to, comma-separated.") var roles: String = ""

    func run() async throws {
        let parts = plugin.split(separator: "/").map(String.init)
        guard parts.count == 2 else { throw fail("name the plugin as <marketplace>/<plugin>") }
        try await proposeInstall(source: .claudeCodeInstalled(marketplace: parts[0], plugin: parts[1]), company: company,
                                 roles: roles.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }
}

struct ExtAddSkill: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "add-skill", abstract: "Install a bare SKILL.md folder as an extension (a pending ask).")
    @Argument(help: "A folder holding SKILL.md.") var folder: String
    @Argument(help: "Company name or slug.") var company: String
    @Option(help: "Roles to bind it to, comma-separated.") var roles: String = ""

    func run() async throws {
        try await proposeInstall(source: .bareSkill(URL(fileURLWithPath: folder, isDirectory: true)), company: company,
                                 roles: roles.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }
}

struct ExtList: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "The company's installed extensions and pending extension asks.")
    @Argument(help: "Company name or slug.") var company: String

    func run() throws {
        try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        let installed = try store.installedExtensions(companyId: c.id)
        let bindings = try store.extensionBindings(companyId: c.id)
        let gate = CLITextGate.of(store)
        if installed.isEmpty { print(gate.line("\(gate(c.name)): no extensions installed")) }
        for e in installed {
            let p = try store.extensionPackage(hash: e.hash)
            let roles = bindings.filter { $0.id == e.id && $0.op == "add" && $0.scope == "role" }.map { gate($0.target) }
            let removed = bindings.filter { $0.id == e.id && $0.op == "remove" }.map { "\($0.scope) \(gate($0.target))" }
            print(gate.line("\(gate(e.id))  \(gate(p?.version) ?? "?")  \(e.publisher.isEmpty ? "?" : gate(e.publisher))  \(e.hash.prefix(12))  \(e.enabled ? "enabled" : "disabled")  "
                       + "roles: \(roles.isEmpty ? "(none)" : roles.joined(separator: ", "))" + (removed.isEmpty ? "" : "  removed for: \(removed.joined(separator: ", "))")))
        }
        let pending = try store.asks(companyId: c.id, statuses: [.pendingInternal, .pendingOwner]).filter { $0.kind == .extension }
        for a in pending {
            let p = ExtensionAskPayload.read(a)
            print(gate.line("\(a.ref)  pending  \(gate(p?.action) ?? "?") \(gate(p?.extId) ?? "?")  (approve in the app)"))
        }
    }
}

struct ExtShow: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "One installed extension: its package facts, bindings and events.")
    @Argument(help: "Company name or slug.") var company: String
    @Argument(help: "Extension id.") var id: String

    func run() throws {
        try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        guard let e = try store.installedExtensions(companyId: c.id).first(where: { $0.id == id }) else { throw fail("no extension '\(id)' in \(c.name)") }
        let p = try store.extensionPackage(hash: e.hash)
        let gate = CLITextGate.of(store)
        func list(_ names: [String]) -> String { names.map { gate($0) }.joined(separator: ", ") }
        print(gate.line("\(gate(e.id)) \(gate(p?.version) ?? "?")"))
        // m-1: this company's own publisher and source (set at approve), never the shared package row's.
        print(gate.line("  publisher: \(e.publisher.isEmpty ? "?" : gate(e.publisher))  source: \(e.sourceType.isEmpty ? "?" : e.sourceType) \(gate(e.sourceUrl) ?? "")"))
        print(safe("  tree: \(e.hash)"))
        if let f = p?.lintFacts {
            print(gate.line("  parts: \(f.parts.joined(separator: ", "))  skills: \(list(f.skills))  commands: \(list(f.commands))  agents: \(list(f.agents))"))
            print(safe("  executes: bin \(f.executes.bin), scripts \(f.executes.scripts), ! injection \(f.executes.bangInjection); always-on tokens \(f.alwaysOnTokens)"))
            if !f.hosts.isEmpty { print(gate.line("  hosts: \(list(f.hosts))")) }
        }
        for n in p?.notices ?? [] { print(gate.line("  note: \(gate(n))")) }
        for b in try store.extensionBindings(companyId: c.id).filter({ $0.id == id }) { print(gate.line("  binding: \(b.op) \(b.scope) \(gate(b.target))")) }
        for ev in try store.extensionEvents(companyId: c.id, extId: id).suffix(20) { print(gate.line("  \(ev.kind)  \(gate(ev.detail) ?? "")")) }
    }
}

struct ExtBind: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "bind", abstract: "Bind an installed extension to a role (a pending ask).")
    @Argument(help: "Company name or slug.") var company: String
    @Argument(help: "Extension id.") var id: String
    @Option(help: "The role.") var role: String
    func run() throws { try proposeAction("bind", company: company, id: id, role: role) }
}

struct ExtUnbind: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "unbind", abstract: "Unbind an extension from a role (a pending ask).")
    @Argument(help: "Company name or slug.") var company: String
    @Argument(help: "Extension id.") var id: String
    @Option(help: "The role.") var role: String
    func run() throws { try proposeAction("unbind", company: company, id: id, role: role) }
}

struct ExtRemove: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rm", abstract: "Remove an installed extension (a pending ask).")
    @Argument(help: "Company name or slug.") var company: String
    @Argument(help: "Extension id.") var id: String
    func run() throws { try proposeAction("remove", company: company, id: id) }
}

struct ExtRollback: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rollback", abstract: "Roll an extension back to its previous approved version (a pending ask).")
    @Argument(help: "Company name or slug.") var company: String
    @Argument(help: "Extension id.") var id: String
    func run() throws { try proposeAction("rollback", company: company, id: id) }
}

/// `brahma ext try <path> --company <co> --role <r> --prompt <text>` (Task 10b): one throwaway Quick turn (haiku) of the role
/// with the folder mounted as `<id>@dev`, on the Sandboxed profile only. No ask is filed and nobody joins the team; the run is
/// recorded in the extension log and everything it made is removed.
struct ExtTry: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "try",
                                                    abstract: "Try an extension folder in one throwaway Quick turn (Sandboxed only; files no ask).")
    @Argument(help: "The extension folder.") var path: String
    @Option(help: "Company name or slug.") var company: String
    @Option(help: "The role whose template the turn runs with.") var role: String
    @Option(help: "What to ask the turn to do.") var prompt: String

    func run() async throws {
        try requireOwnerShell()
        let (store, paths) = try openStore(lazySecrets: false)
        let c = try resolveCompany(store, company)
        let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let orchestrator = Orchestrator(store: store, runner: ClaudeProcessRunner(), paths: paths, mcpExecutable: executable,
                                        vault: try cliSecretVault(interactive: false),
                                        transcripts: TranscriptCapture(paths: paths, source: .fromEnvironment()))
        // M2: Ctrl-C, a closed Terminal or SIGTERM cancels the trial, which ends its process and removes its places (a kill
        // that leaves them is swept by the next trial or engine start).
        signal(SIGPIPE, SIG_IGN)
        let (folder, companyId, role, prompt) = (URL(fileURLWithPath: path, isDirectory: true), c.id, self.role, self.prompt)
        let trial = Task {
            try await ExtensionTry.run(path: folder, companyId: companyId, role: role, prompt: prompt, orchestrator: orchestrator)
        }
        let sources = [SIGINT, SIGTERM, SIGHUP].map { sig in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            // M7: the first signal cancels (the clean-up runs); the default disposition is back, so a second one ends the CLI
            // (the stale sweep removes what is left).
            source.setEventHandler {
                trial.cancel()
                for s in [SIGINT, SIGTERM, SIGHUP] { signal(s, SIG_DFL) }
            }
            source.resume()
            return source
        }
        defer { sources.forEach { $0.cancel() } }
        do {
            let result = try await trial.value
            // It quotes the agent's reply.
            let gate = CLITextGate.of(store)
            print(gate.line(gate(ExtensionTry.summary(result))))
        } catch is CancellationError {
            throw fail("interrupted; the trial was stopped and cleaned up")
        } catch let e as ExtensionError {
            throw fail(text: e.issues.isEmpty ? e.message : "refused (lint errors):\n\(e.message)")
        } catch let e as WorkError {
            throw fail(text: e.message)
        }
    }
}
