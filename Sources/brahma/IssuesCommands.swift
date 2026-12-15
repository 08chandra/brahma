import ArgumentParser
import Foundation
import BrahmaCore

/// `brahma issues <company> [list | trust <login>… | untrust <login>… | link github <owner/repo> [--label <l>] | link linear <team> |
/// unlink github|linear | skip-comment <requestId>]` (Plan X8 Tasks 6–8, owner decision 18, spec §8.5.2): the owner's trust list — the GitHub logins whose verified commits,
/// approvals and issues the company trusts — and the trackers the company imports issues from. The company comes first (the
/// brief's shape), so the action is an argument, not an ArgumentParser subcommand. Owner only, every action
/// (`requireOwnerShell`: refused from an agent's shell, `BRAHMA_AGENT_ID`, and without the owner key — the list is the owner's
/// to see too); the Store setters take the principal `requireOwnerShell` minted (Task 10 fix round 1, X8-50). No agent tool reads or edits the list
/// (`IssuesTrustCommandTests.ownerOnlyAndNoAgentTool` scans the catalogue). `link github` needs the channel's read scope on the
/// repository and fails closed on this tree (`NoChannelIssueReadChecker`); `link linear <team>` needs a connected Linear
/// channel (a read-only, non-admin key) and fails closed too (`NoChannelLinearChecker`). A trusted login may be an email
/// address (Linear reports creators by address; Task 8 still imports every Linear issue as outside content).
struct IssuesGroup: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "issues",
        abstract: "A company's trusted logins and linked issue trackers (owner only): list, trust <login>…, untrust <login>…, "
            + "link github <owner/repo> [--label <l>], link linear <team>, unlink github|linear, skip-comment <requestId>.",
        discussion: """
            brahma issues <company>                                  the trusted logins and the linked trackers (same as `list`)
            brahma issues <company> trust <login>…                   trust one or more GitHub logins or email addresses (compared case-insensitively; web-flow refused)
            brahma issues <company> untrust <login>…                 stop trusting them (items already imported keep the trust they came with)
            brahma issues <company> link github <owner/repo>         import that repository's open issues carrying --label (default \(IssueImport.defaultLabel))
                                                                     as backlog items; needs the github channel's read scope on it
            brahma issues <company> link linear <team>               import that Linear team's open issues as backlog items (always outside
                                                                     content); needs a linear channel with a read-only, non-admin key
            brahma issues <company> unlink github|linear             stop importing; the items already imported stay
            brahma issues <company> skip-comment <requestId>         never send a held status comment (`list` shows the held ones)
            """)

    enum Action: String, ExpressibleByArgument, CaseIterable { case list, trust, untrust, link, unlink, skipComment = "skip-comment" }

    @Argument(help: "Company name or slug.") var company: String
    @Argument(help: "list (the default), trust, untrust, link, unlink or skip-comment.") var action: Action = .list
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
        case .skipComment:
            guard arguments.count == 1 else { throw ValidationError("skip-comment takes one request id (`list` shows the held comments)") }
        }
    }

    func run() throws {
        let owner = try requireOwnerShell()
        let (store, _) = try openStore()
        let c = try resolveCompany(store, company)
        let gate = CLITextGate.of(store)
        switch action {
        case .list:
            try list(store, c, gate)
        case .trust:
            // Every login is checked before any is written: `trust a web-flow b` adds nothing (Task 10: the app's check too).
            if let why = TrustList.trustRefusal(arguments) { throw fail(text: why) }
            for login in arguments {
                do { try store.addTrustedLogin(login, companyId: c.id, owner: owner) } catch let e as WorkError { throw fail(text: e.message) }
            }
            print(gate.line(TrustList.trustedText(company: gate(c.name), logins: gate.isHeld ? [CLITextGate.held] : arguments, now: try store.trustedLogins(companyId: c.id))))
            if TrustList.listsEmail(arguments) { print(TrustList.emailNote) }
        case .untrust:
            // Every login must be listed before any is removed.
            if let why = TrustList.untrustRefusal(arguments, listed: try store.trustedLogins(companyId: c.id)) { throw fail(text: why) }
            for login in arguments {
                do { try store.removeTrustedLogin(login, companyId: c.id, owner: owner) } catch let e as WorkError { throw fail(text: e.message) }
            }
            print(gate.line(TrustList.untrustedText(company: gate(c.name), logins: gate.isHeld ? [CLITextGate.held] : arguments, now: try store.trustedLogins(companyId: c.id))))
        case .link:
            try link(store, c, provider: arguments[0], target: arguments[1], owner: owner)
        case .unlink:
            guard let provider = IssueProvider(rawValue: arguments[0]) else { throw fail("the provider is github or linear") }
            let link: IssueLink
            do { link = try IssueLinkSwitch.unlink(companyId: c.id, provider: provider, store: store, owner: owner) } catch let e as WorkError { throw fail(text: e.message) }
            let kept = try store.workItems(companyId: c.id, filter: WorkItemFilter()).filter { $0.originURL != nil }.count
            print(gate.line("\(gate(c.name)): unlinked \(provider.rawValue) (\(gate(link.target))); \(kept) imported item\(kept == 1 ? "" : "s") kept"))
        case .skipComment:
            // Task 10 fix round 1 (X8-54): the owner drops a held status comment; it is never sent. Fix round 2: one whose POST
            // went out with no known answer is never sent again, and may already be on GitHub.
            let skipped: IssueComment
            do { skipped = try store.skipIssueComment(companyId: c.id, requestId: arguments[0], owner: owner) } catch let e as WorkError { throw fail(text: e.message) }
            if skipped.lastError == IssueComment.skippedUnknownText {
                print(shownLine("\(c.name): skipped issue comment \(arguments[0]); outcome unknown — it may already be on GitHub, it is never sent again"))
            } else {
                print(shownLine("\(c.name): skipped issue comment \(arguments[0]); it is never sent"))
            }
        }
    }

    /// `link github <owner/repo>`: the target is validated first (exactly GitHub's `owner/repo`), then the channel's read scope
    /// on it — none on this tree — then the owner-only write with a fresh cursor. `link linear <team>`: the team key, then a
    /// connected Linear channel — none on this tree — then the same write, with no label.
    private func link(_ store: Store, _ c: Company, provider: String, target: String, owner: OwnerPrincipal) throws {
        guard let provider = IssueProvider(rawValue: provider) else { throw fail("the provider is github or linear") }
        if provider == .linear {
            guard label == nil else { throw fail("--label is for link github; a linear link imports the team's open issues") }
            guard LinearImport.validTeam(target) != nil else {
                throw fail("\(safe(String(target.prefix(40)))) is not a Linear team key: a letter, then letters and digits (1 to 10), such as ENG")
            }
            let link: IssueLink
            do {
                link = try IssueLinkSwitch.linkLinear(companyId: c.id, team: target, store: store, checker: NoChannelLinearChecker(store: store), owner: owner)
            } catch let e as WorkError { throw fail(text: e.message) }
            print(shownLine("\(c.name): linked linear team \(link.target); its open issues import as backlog items (outside content)"))
            return
        }
        let label = self.label ?? IssueImport.defaultLabel
        guard let repo = GitHubRepoRef.parse(slug: target) else {
            throw fail("\(safe(String(target.prefix(80)))) is not a GitHub repository: name it exactly owner/repo (letters, digits, '-', '.', '_')")
        }
        guard IssueLinkSwitch.validLabel(label) != nil else { throw fail("--label is 1 to 50 characters on one line, without a comma") }
        let link: IssueLink
        do {
            link = try IssueLinkSwitch.link(companyId: c.id, repo: repo, label: label, store: store, checker: NoChannelIssueReadChecker(store: store), owner: owner)
        } catch let e as WorkError { throw fail(text: e.message) }
        print(shownLine("\(c.name): linked github \(link.target) · label \(link.label ?? IssueImport.defaultLabel); open issues with that label import as backlog items"))
    }

    /// The trusted logins (one per line, who added each) and the linked trackers.
    private func list(_ store: Store, _ c: Company, _ gate: CLITextGate) throws {
        let logins = try store.trustedLogins(companyId: c.id)
        print(gate.line("\(gate(c.name)): \(TrustList.countText(logins))"))
        for login in logins { print(gate.line("  \(gate(login.login))  (added by \(gate(login.addedBy)))")) }
        var links: [String] = []
        for provider in IssueProvider.allCases {
            guard let link = try store.issueLink(companyId: c.id, provider: provider) else { continue }
            let label = gate(link.label).map { " · label \($0)" } ?? ""
            links.append("  \(provider.rawValue): \(gate(link.target))\(label)")
        }
        print(links.isEmpty ? "linked trackers: none" : "linked trackers:")
        for line in links { print(gate.line(line)) }
        // X8-54: the status comments that wait, with why (skip one with `skip-comment <requestId>`).
        let held = try store.heldIssueComments(companyId: c.id)
        if !held.isEmpty {
            print("held issue comments:")
            for comment in held { print(gate.line("  \(comment.requestId)  \(gate(comment.repo))#\(comment.issueNumber): \(gate(comment.lastError) ?? "")")) }
        }
    }
}
