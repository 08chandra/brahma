import ArgumentParser
import Foundation
import BrahmaCore

/// `brahma issues <company> [list | trust <login>… | untrust <login>…]` (Plan X8 Task 6, owner decision 18): the owner's trust
/// list — the GitHub logins whose verified commits, approvals and issues the company trusts — and the trackers the company is
/// linked to. The company comes first (the brief's shape), so the action is an argument, not an ArgumentParser subcommand.
/// Owner only, every action (`requireOwnerShell`: refused from an agent's shell, `BRAHMA_AGENT_ID`, and without the owner key —
/// the list is the owner's to see too); the Store setters take `by: .owner`. No agent tool reads or edits the list
/// (`IssuesTrustCommandTests.ownerOnlyAndNoAgentTool` scans the catalogue). `link`/`unlink` come with Tasks 7–8.
struct IssuesGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "issues",
        abstract: "A company's trusted logins and linked issue trackers (owner only): list, trust <login>…, untrust <login>….",
        discussion: """
            brahma issues <company>                   the trusted logins and the linked trackers (same as `list`)
            brahma issues <company> trust <login>…    trust one or more GitHub logins (compared case-insensitively; web-flow refused)
            brahma issues <company> untrust <login>…  stop trusting them (items already imported keep the trust they came with)
            """)

    enum Action: String, ExpressibleByArgument, CaseIterable { case list, trust, untrust }

    @Argument(help: "Company name or slug.") var company: String
    @Argument(help: "list (the default), trust or untrust.") var action: Action = .list
    @Argument(help: "GitHub logins, for trust and untrust.") var logins: [String] = []

    func validate() throws {
        switch action {
        case .list: if !logins.isEmpty { throw ValidationError("list takes no login") }
        case .trust, .untrust: if logins.isEmpty { throw ValidationError("name at least one login to \(action.rawValue)") }
        }
    }

    func run() throws {
        try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        switch action {
        case .list:
            try list(store, c)
        case .trust:
            // Every login is checked before any is written: `trust a web-flow b` adds nothing.
            for login in logins {
                let key = TrustList.normalize(login)
                guard TrustList.isASCII(login), TrustList.isValidLogin(key) else {
                    throw fail("\(safe(String(login.prefix(60)))) is not a GitHub login (1 to 39 ASCII letters, digits and hyphens); nothing was trusted")
                }
                guard !TrustList.isReserved(key) else {
                    throw fail("\(TrustList.webFlowLogin) is GitHub's own committer, never a login to trust; nothing was trusted")
                }
            }
            for login in logins {
                do { try store.addTrustedLogin(login, companyId: c.id, by: .owner) } catch let e as WorkError { throw fail(e.message) }
            }
            let now = try store.trustedLogins(companyId: c.id)
            print(safe("\(c.name): trusted \(logins.map { TrustList.normalize($0) }.joined(separator: ", ")); now \(Self.count(now))"))
        case .untrust:
            // Every login must be listed before any is removed.
            let listed = Set(try store.trustedLogins(companyId: c.id).map { TrustList.normalize($0.login) })
            if let missing = logins.first(where: { !listed.contains(TrustList.normalize($0)) }) {
                throw fail("no trusted login '\(safe(String(missing.prefix(60))))'; nothing was changed")
            }
            for login in logins {
                do { try store.removeTrustedLogin(login, companyId: c.id, by: .owner) } catch let e as WorkError { throw fail(e.message) }
            }
            let now = try store.trustedLogins(companyId: c.id)
            print(safe("\(c.name): no longer trusts \(logins.map { TrustList.normalize($0) }.joined(separator: ", ")); now \(Self.count(now))"))
        }
    }

    /// The trusted logins (one per line, who added each) and the linked trackers.
    private func list(_ store: Store, _ c: Company) throws {
        let logins = try store.trustedLogins(companyId: c.id)
        print(safe("\(c.name): \(Self.count(logins))"))
        for login in logins { print(safe("  \(login.login)  (added by \(login.addedBy))")) }
        var links: [String] = []
        for provider in IssueProvider.allCases {
            guard let link = try store.issueLink(companyId: c.id, provider: provider) else { continue }
            let label = link.label.map { " · label \($0)" } ?? ""
            links.append("  \(provider.rawValue): \(link.target)\(label)")
        }
        print(links.isEmpty ? "linked trackers: none" : "linked trackers:")
        for line in links { print(safe(line)) }
    }

    static func count(_ logins: [TrustedLogin]) -> String { "\(logins.count) trusted login\(logins.count == 1 ? "" : "s")" }
}
