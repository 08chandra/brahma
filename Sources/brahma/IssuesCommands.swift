import ArgumentParser
import Foundation
import BrahmaCore

/// `brahma issues <company> [list | trust <login>… | untrust <login>… | link github <owner/repo> [--label <l>] | link linear <team> |
/// unlink github|linear]` (Plan X8 Tasks 6–8, owner decision 18, spec §8.5.2): the owner's trust list — the GitHub logins whose verified commits,
/// approvals and issues the company trusts — and the trackers the company imports issues from. The company comes first (the
/// brief's shape), so the action is an argument, not an ArgumentParser subcommand. Owner only, every action
/// (`requireOwnerShell`: refused from an agent's shell, `BRAHMA_AGENT_ID`, and without the owner key — the list is the owner's
/// to see too); the Store setters take `by: .owner`. No agent tool reads or edits the list
/// (`IssuesTrustCommandTests.ownerOnlyAndNoAgentTool` scans the catalogue). `link github` needs the channel's read scope on the
/// repository and fails closed on this tree (`NoChannelIssueReadChecker`); `link linear <team>` needs a connected Linear
/// channel (a read-only, non-admin key) and fails closed too (`NoChannelLinearChecker`). A trusted login may be an email
/// address (Linear reports creators by address; Task 8 still imports every Linear issue as outside content).
struct IssuesGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "issues",
        abstract: "A company's trusted logins and linked issue trackers (owner only): list, trust <login>…, untrust <login>…, "
            + "link github <owner/repo> [--label <l>], link linear <team>, unlink github|linear.",
        discussion: """
            brahma issues <company>                                  the trusted logins and the linked trackers (same as `list`)
            brahma issues <company> trust <login>…                   trust one or more GitHub logins or email addresses (compared case-insensitively; web-flow refused)
            brahma issues <company> untrust <login>…                 stop trusting them (items already imported keep the trust they came with)
            brahma issues <company> link github <owner/repo>         import that repository's open issues carrying --label (default \(IssueImport.defaultLabel))
                                                                     as backlog items; needs the github channel's read scope on it
            brahma issues <company> link linear <team>               import that Linear team's open issues as backlog items (always outside
                                                                     content); needs a linear channel with a read-only, non-admin key
            brahma issues <company> unlink github|linear             stop importing; the items already imported stay
            """)

    enum Action: String, ExpressibleByArgument, CaseIterable { case list, trust, untrust, link, unlink }

    @Argument(help: "Company name or slug.") var company: String
    @Argument(help: "list (the default), trust, untrust, link or unlink.") var action: Action = .list
    @Argument(help: "GitHub logins or email addresses for trust and untrust; the provider (and for link its target) for link and unlink.")
    var arguments: [String] = []
    @Option(help: "With link github: only issues carrying this label are imported (default \(IssueImport.defaultLabel)).")
    var label: String?

    func validate() throws {
        switch action {
        case .list: if !arguments.isEmpty { throw ValidationError("list takes no login") }
        case .trust, .untrust: if arguments.isEmpty { throw ValidationError("name at least one login to \(action.rawValue)") }
        case .link:
            guard arguments.count == 2 else { throw ValidationError("link takes a provider and a target: link github <owner/repo> or link linear <team>") }
            guard IssueProvider(rawValue: arguments[0]) != nil else { throw ValidationError("the provider is github or linear") }
        case .unlink:
            guard arguments.count == 1, IssueProvider(rawValue: arguments[0]) != nil else { throw ValidationError("unlink takes one provider: github or linear") }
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
            for login in arguments {
                let key = TrustList.normalize(login)
                guard TrustList.isASCII(login), TrustList.isListable(key) else {
                    throw fail("\(safe(String(login.prefix(60)))) is not a GitHub login (1 to 39 ASCII letters, digits and hyphens) "
                               + "or an email address (ASCII name@domain); nothing was trusted")
                }
                guard !TrustList.isReserved(key) else {
                    throw fail("\(TrustList.webFlowLogin) is GitHub's own committer, never a login to trust; nothing was trusted")
                }
            }
            for login in arguments {
                do { try store.addTrustedLogin(login, companyId: c.id, by: .owner) } catch let e as WorkError { throw fail(e.message) }
            }
            let now = try store.trustedLogins(companyId: c.id)
            print(safe("\(c.name): trusted \(arguments.map { TrustList.normalize($0) }.joined(separator: ", ")); now \(Self.count(now))"))
            // Fix round 1 (M6): an email is listed for Linear, whose issues the import still keeps as outside content.
            if arguments.contains(where: { TrustList.isValidEmail(TrustList.normalize($0)) }) {
                print("note: email addresses are Linear creators; Linear imports stay outside content in v1 whatever the list says")
            }
        case .untrust:
            // Every login must be listed before any is removed.
            let listed = Set(try store.trustedLogins(companyId: c.id).map { TrustList.normalize($0.login) })
            if let missing = arguments.first(where: { !listed.contains(TrustList.normalize($0)) }) {
                throw fail("no trusted login '\(safe(String(missing.prefix(60))))'; nothing was changed")
            }
            for login in arguments {
                do { try store.removeTrustedLogin(login, companyId: c.id, by: .owner) } catch let e as WorkError { throw fail(e.message) }
            }
            let now = try store.trustedLogins(companyId: c.id)
            print(safe("\(c.name): no longer trusts \(arguments.map { TrustList.normalize($0) }.joined(separator: ", ")); now \(Self.count(now))"))
        case .link:
            try link(store, c, provider: arguments[0], target: arguments[1])
        case .unlink:
            guard let provider = IssueProvider(rawValue: arguments[0]) else { throw fail("the provider is github or linear") }
            let link: IssueLink
            do { link = try IssueLinkSwitch.unlink(companyId: c.id, provider: provider, store: store) } catch let e as WorkError { throw fail(e.message) }
            let kept = try store.workItems(companyId: c.id, filter: WorkItemFilter()).filter { $0.originURL != nil }.count
            print(safe("\(c.name): unlinked \(provider.rawValue) (\(link.target)); \(kept) imported item\(kept == 1 ? "" : "s") kept"))
        }
    }

    /// `link github <owner/repo>`: the target is validated first (exactly GitHub's `owner/repo`), then the channel's read scope
    /// on it — none on this tree — then the owner-only write with a fresh cursor. `link linear <team>`: the team key, then a
    /// connected Linear channel — none on this tree — then the same write, with no label.
    private func link(_ store: Store, _ c: Company, provider: String, target: String) throws {
        guard let provider = IssueProvider(rawValue: provider) else { throw fail("the provider is github or linear") }
        if provider == .linear {
            guard label == nil else { throw fail("--label is for link github; a linear link imports the team's open issues") }
            guard LinearImport.validTeam(target) != nil else {
                throw fail("\(safe(String(target.prefix(40)))) is not a Linear team key: a letter, then letters and digits (1 to 10), such as ENG")
            }
            let link: IssueLink
            do {
                link = try IssueLinkSwitch.linkLinear(companyId: c.id, team: target, store: store, checker: NoChannelLinearChecker(store: store))
            } catch let e as WorkError { throw fail(e.message) }
            print(safe("\(c.name): linked linear team \(link.target); its open issues import as backlog items (outside content)"))
            return
        }
        let label = self.label ?? IssueImport.defaultLabel
        guard let repo = GitHubRepoRef.parse(slug: target) else {
            throw fail("\(safe(String(target.prefix(80)))) is not a GitHub repository: name it exactly owner/repo (letters, digits, '-', '.', '_')")
        }
        guard IssueLinkSwitch.validLabel(label) != nil else { throw fail("--label is 1 to 50 characters on one line, without a comma") }
        let link: IssueLink
        do {
            link = try IssueLinkSwitch.link(companyId: c.id, repo: repo, label: label, store: store, checker: NoChannelIssueReadChecker(store: store))
        } catch let e as WorkError { throw fail(e.message) }
        print(safe("\(c.name): linked github \(link.target) · label \(link.label ?? IssueImport.defaultLabel); open issues with that label import as backlog items"))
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
