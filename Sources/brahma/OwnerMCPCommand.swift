import ArgumentParser
import Foundation
import BrahmaCore
import BrahmaKeychain

/// Plan O (spec §6.1, §8): `brahma owner-mcp` — the owner's own MCP client's server and its pairing. `pair`, `list`, `revoke`
/// and `allow-weak-profiles` run in the owner's shell; `serve` is what the client starts (spec §6.1.4: no owner key, its own
/// checks instead). No token is ever printed, passed through the environment or written to the client's config.
struct OwnerMCPGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "owner-mcp",
        abstract: "Your own MCP client's read-and-propose server, and its pairing (owner only).",
        subcommands: [OwnerMCPPair.self, OwnerMCPList.self, OwnerMCPRevoke.self, OwnerMCPWeakProfiles.self, OwnerMCPServe.self])
}

/// The client-token store for this process (the Keychain, or a temp home's file store under `BRAHMA_OWNER_KEY_STORE=file`).
func ownerClientKeyStore(for paths: BrahmaPaths) throws -> any OwnerClientKeyStore {
    let selection: PlatformOwnerClientKeyStore.Selection
    do { selection = try PlatformOwnerClientKeyStore.resolve(paths: paths) } catch { throw fail("\(error)") }
    if let warning = selection.warning { FileHandle.standardError.write(Data("brahma: \(safe(warning))\n".utf8)) }
    return selection.store
}

struct OwnerMCPPair: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pair",
        abstract: "Pair an MCP client: its token goes to the Keychain; prints the line to register the server (no secret).")

    @Option(help: "The client's name: lowercase letters, digits and '-'.") var client: String
    @Flag(help: "Re-pair an existing client with a new token (e.g. after brahma was rebuilt).") var replace = false

    func run() throws {
        let owner = try requireOwnerShell()
        let (store, paths) = try openStore()
        let keys = try ownerClientKeyStore(for: paths)
        do {
            try store.pairOwnerClient(name: client, replace: replace, owner: owner, keys: keys, paths: paths)
        } catch let e as OwnerClientRefusal { throw fail(text: e.description) }
        print("Paired client \(client). Its token is in your Keychain only.")
        print("Register the server with your MCP client at user scope, outside any company workspace:")
        print("  claude mcp add --scope user brahma-owner -- brahma owner-mcp serve --client \(client)")
        print("It can read and propose; it can never approve, merge, deploy, grant or read a secret.")
        print("Agent-written text reaches it only as marked data, but your client decides what to do with what it reads.")
    }
}

struct OwnerMCPList: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List paired clients, their last use and today's calls.")

    @Flag(help: "Also list each client's recent calls.") var calls = false

    func run() throws {
        try requireOwnerShell()
        let (store, _) = try openStore()
        let clients = try store.ownerClients()
        if clients.isEmpty { print("(no clients paired)"); return }
        // A client serves every company: its name and its calls are gated against every company's stored values.
        let gate = CLITextGate.of(store).textGate
        func shown(_ s: String) -> String { ResultsText.shown(s, max: 200, gate: gate) ?? "" }
        for c in clients {
            let state = c.revokedAt == nil ? "active" : "revoked"
            let used = c.lastUsedAt.map { "last used \(clock($0))" } ?? "never used"
            print(safe("\(shown(c.name))  \(state)  \(used)  today: \(c.itemsToday) items, \(c.commentsToday) comments, \(c.asksToday) asks, \(c.readsToday) reads"))
            if calls {
                for call in try store.ownerClientCalls(clientId: c.id, limit: 20) {
                    print(safe("  \(clock(call.createdAt))  \(shown(call.tool))  \(call.outcome)\(call.ref.map { "  \(shown($0))" } ?? "")"))
                }
            }
        }
    }
}

struct OwnerMCPRevoke: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "revoke", abstract: "Revoke a client: its token is deleted and its server stops serving.")

    @Argument(help: "The client's name.") var name: String

    func run() throws {
        let owner = try requireOwnerShell()
        let (store, paths) = try openStore()
        let keys = try ownerClientKeyStore(for: paths)
        do { try store.revokeOwnerClient(name: name, owner: owner, keys: keys, paths: paths) } catch let e as OwnerClientRefusal {
            throw fail(text: e.description)
        }
        print(safe("Revoked client \(name)."))
    }
}

struct OwnerMCPWeakProfiles: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "allow-weak-profiles",
        abstract: "Allow owner clients while an agent runs on the Workspace or Full profile (its rows are marked unauthenticated).")

    @Argument(help: "on or off.") var value: String

    func run() throws {
        guard value == "on" || value == "off" else { throw fail("allow-weak-profiles takes on or off") }
        let owner = try requireOwnerShell()
        let (store, _) = try openStore()
        try store.setOwnerClientOnWeakProfiles(value == "on", owner: owner)
        if value == "on" {
            print("Owner clients are allowed while an agent runs on the Workspace or Full profile. Such an agent's shell could start")
            print("the server itself, so everything a client files is marked \"unauthenticated client\" until you confirm it.")
        } else {
            print("Owner clients are refused while an agent runs on the Workspace or Full profile.")
        }
    }
}

/// `brahma owner-mcp serve --client <name>`: the stdio server the owner's MCP client starts (spec §6.1.4). Every start-up check
/// must pass, in this order, before anything is served; any failure writes one line to stderr, nothing to stdout, and exits 1.
/// Checks 1, 3, 4, 6 (roots) and 7 run again before every tool call. stdout carries JSON-RPC only.
struct OwnerMCPServe: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "serve", abstract: "The owner client's stdio MCP server (started by the client).")

    @Option(help: "The paired client's name.") var client: String

    func run() throws {
        func refuse(_ why: String) -> ExitCode {
            let line = why.hasPrefix("brahma owner-mcp:") ? why : "brahma owner-mcp: \(why)"
            FileHandle.standardError.write(Data((safe(line) + "\n").utf8))
            return ExitCode.failure
        }
        // Check 2: the role is set before any Store opens; no owner principal can be minted in this process from here on.
        OwnerPrincipal.enterOwnerClientProcess()
        let paths = BrahmaPaths.fromEnvironment()
        let environment = ProcessInfo.processInfo.environment
        // Check 1: not inside an agent turn.
        if let why = OwnerShellGuard.refusal(environment: environment, ancestors: ProcessAncestry.chain(of: getpid()),
                                             runningTurnPids: Store.recordedTurnLeaders(paths: paths)) {
            throw refuse(why.replacingOccurrences(of: "owner commands", with: "the owner's client server"))
        }
        // Check 3: the database is the data home's own file.
        guard FileManager.default.fileExists(atPath: paths.database.path), OwnerKey.databaseIsInsideHome(paths: paths) else {
            throw refuse("the database is missing, a symlink or outside the data home; refusing to serve")
        }
        let store: Store
        let vault: any SecretVault
        let keys: any OwnerClientKeyStore
        do {
            let selection = try PlatformSecretVault.resolve(paths: paths)
            try PlatformSecretVault.refuseMemory(selection)
            vault = selection.vault
            let keySelection = try PlatformOwnerClientKeyStore.resolve(paths: paths)
            if let warning = keySelection.warning { FileHandle.standardError.write(Data("brahma owner-mcp: \(safe(warning))\n".utf8)) }
            keys = keySelection.store
            // The owner client's process never migrates (DB1-R6): a pending migration refuses, the owner's own `brahma` migrates.
            let catalog = PackCatalog.loadOrBuiltin(directory: paths.packsDir) { FileHandle.standardError.write(Data(("brahma owner-mcp: " + safe($0) + "\n").utf8)) }
            store = try Store(path: paths.database.path, catalog: catalog, migrations: .refuseIfPending)
            // Check 5: the data home lies outside every workspace.
            try DataHomeGuard.validate(paths: paths, workspacePaths: try store.companies().map(\.workspacePath))
        } catch {
            throw refuse(ErrorText.shown(error))
        }
        // Checks 1, 3, 4 and 7, minted inside this process from the key store.
        func mint() throws -> OwnerClientPrincipal {
            try OwnerClientPrincipal.mint(clientName: client, environment: ProcessInfo.processInfo.environment,
                                          ancestors: ProcessAncestry.chain(of: getpid()),
                                          runningTurnPids: Store.recordedTurnLeaders(paths: paths),
                                          paths: paths, store: store, keys: keys)
        }
        let principal: OwnerClientPrincipal
        do { principal = try mint() } catch { throw refuse(ErrorText.shown(error)) }
        // Check 6: the working directory.
        let companies = (try? store.companies()) ?? []
        if let why = OwnerClientWorkspaceCheck.refusal(path: FileManager.default.currentDirectoryPath, companies: companies, paths: paths) {
            throw refuse(why)
        }
        let workspaceRefusal: @Sendable (String) -> String? = { path in
            OwnerClientWorkspaceCheck.refusal(path: path, companies: (try? store.companies()) ?? [], paths: paths)
        }
        let tools: OwnerTools
        do { tools = try OwnerTools(store: store, vault: vault, principal: principal, workspaceRefusal: workspaceRefusal) } catch {
            throw refuse(ErrorText.shown(error))
        }
        let clientName = client
        let check: @Sendable () throws -> Void = {
            do {
                _ = try OwnerClientPrincipal.mint(clientName: clientName, environment: ProcessInfo.processInfo.environment,
                                                  ancestors: ProcessAncestry.chain(of: getpid()),
                                                  runningTurnPids: Store.recordedTurnLeaders(paths: paths),
                                                  paths: paths, store: store, keys: keys)
            } catch {
                FileHandle.standardError.write(Data("brahma owner-mcp: \(safe(ErrorText.shown(error)))\n".utf8))
                throw OwnerMCPServeRefusal()
            }
            try store.prepareForToolCall(vault: vault) { FileHandle.standardError.write(Data("brahma owner-mcp: \(safe($0))\n".utf8)) }
        }
        MCPServer(tools: tools, beforeCall: check).serve(input: .standardInput, output: .standardOutput)
    }
}

/// What a refused tool call answers (the reason goes to stderr only).
struct OwnerMCPServeRefusal: Error, CustomStringConvertible {
    var description: String { "this client is not authorized right now; nothing was served" }
}
