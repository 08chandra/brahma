import ArgumentParser
import Foundation
import BrahmaCore

/// `brahma company profile <co> sandboxed|workspace|full [--role <id>]`: the profile a company's agent turns run under.
struct CompanyProfile: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "profile",
        abstract: "Set the profile a company's agent turns run under: sandboxed (the default), workspace or full.",
        discussion: "sandboxed confines each turn to its own places in the workspace; workspace lets the agent's shell run "
            + "anywhere you can; WARNING: full gives agents access to your whole Mac. With --role, only that role's agents. "
            + "'brahma run --profile' can only narrow these, never widen them.")

    @Argument var company: String
    @Argument(help: "sandboxed, workspace or full.") var profile: PermissionProfile
    @Option(help: "A role id: only this role's agents (overrides the company's profile for them).") var role: String?

    func run() throws {
        try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        if let role {
            let agents = try store.agents(companyId: c.id)
            let known = store.catalog.pack(c.packId)?.role(role) != nil || agents.contains { $0.role == role }
            guard known else { throw fail(text: SandboxEditError.unknownRole(role).description) }
        }
        let before = c
        do { try store.editSandbox(companyId: c.id) { .profile(profile, role: role, company: $0) } } catch { throw fail("\(error)") }
        let updated = try store.company(id: c.id) ?? c
        let target = role.map { "role \($0)" } ?? "every agent"
        print(shownLine("\(updated.name): \(target) runs \(fixed: profile.rawValue)" + (profile == .full ? " (WARNING: the whole Mac)" : "")))
        // M7: what an unconfined turn left behind cannot be ruled out by the first sandboxed one.
        let wasWider = role.map { before.profile(forRole: $0) } ?? before.permissionProfile
        if profile == .sandboxed, wasWider != .sandboxed {
            print("Note: turns that ran \(wasWider.rawValue) were not confined; a process one of them left running (detached from its "
                  + "turn) cannot be ruled out by the sandbox. Check `ps` for strays before relying on it.")
        }
    }
}

/// `brahma network <co>` and its edits: the domains and paths a company's sandboxed turns may reach.
struct Network: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show or change what a company's sandboxed turns may reach.",
        discussion: """
            brahma network <co>                          list the effective lists (defaults marked)
            brahma network <co> add|rm <domain> [--web]  Bash egress domain (--web: WebFetch domain)
            brahma network <co> local on|off             whether agents may listen on this Mac and connect to programs that listen on it
            brahma network <co> toolchain add|rm <path>  an extra read-only toolchain path (absolute or ~/...)
            brahma network <co> close|open               close the network: no host and nothing on this Mac, and offline work marks no session
            """)

    @Argument var company: String
    @Argument(help: "add|rm <domain>, local on|off, toolchain add|rm <path>, close or open.") var words: [String] = []
    @Flag(help: "The WebFetch list instead of Bash egress.") var web = false

    enum Action: Equatable {
        case list
        case domain(SandboxListEdit)
        case local(Bool)
        case toolchain(SandboxListEdit)
        case closed(Bool)
    }

    static func action(_ words: [String], web: Bool) throws -> Action {
        switch words.count {
        case 0: return .list
        case 1 where words[0] == "close" && !web: return .closed(true)
        case 1 where words[0] == "open" && !web: return .closed(false)
        case 2 where words[0] == "add": return .domain(.add(words[1]))
        case 2 where words[0] == "rm": return .domain(.remove(words[1]))
        case 2 where words[0] == "local" && !web:
            switch words[1] {
            case "on": return .local(true)
            case "off": return .local(false)
            default: break
            }
        case 3 where words[0] == "toolchain" && !web:
            switch words[1] {
            case "add": return .toolchain(.add(words[2]))
            case "rm": return .toolchain(.remove(words[2]))
            default: break
            }
        default: break
        }
        throw ValidationError("expected nothing, 'add|rm <domain>', 'local on|off', 'toolchain add|rm <path>', 'close' or 'open'"
                              + (web ? " (--web goes only with add|rm)" : ""))
    }

    func validate() throws { _ = try Self.action(words, web: web) }

    func run() throws {
        let action = try Self.action(words, web: web)
        try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        do {
            switch action {
            case .list:
                try printListing(store, c)
                return
            case .domain(let edit): try store.editSandbox(companyId: c.id) { try .domains(edit, web: web, company: $0) }
            case .local(let on): try store.updateSandbox(companyId: c.id, SandboxPatch(allowLocalBinding: on))
            case .toolchain(let edit): try store.editSandbox(companyId: c.id) { try .toolchain(edit, company: $0) }
            case .closed(let closed): try store.updateSandbox(companyId: c.id, .network(closed: closed))
            }
        } catch {
            throw fail("\(error)")
        }
        let updated = try store.company(id: c.id) ?? c
        try printListing(store, updated)
    }

    /// The company's name, then its listing: the headings are the engine's, the indented hosts and paths are gated. A closed company's
    /// ends with the live grants of a host.
    private func printListing(_ store: Store, _ c: Company) throws {
        let gate = CLITextGate.of(store)
        print(gate.line(gate(c.name)))
        for line in CompanyNetwork.listing(company: c, managedSettings: c.networkClosed && BrahmaCore.Doctor.hasManagedSettings()) {
            print(gate.line(line.hasPrefix("  ") ? "  " + gate(String(line.dropFirst(2))) : line))
        }
        let hosts = c.networkClosed ? try store.grants(companyId: c.id).filter { $0.kind == .networkDomain || $0.kind == .webDomain } : []
        guard !hosts.isEmpty else { return }
        print("Grants that still open a host (brahma grants revoke <company> G-<n>):")
        for g in hosts { print(gate.line("  \(g.ref) \(gate(g.value))")) }
    }
}
