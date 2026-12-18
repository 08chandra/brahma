import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// `brahma` as the owner runs it, with the test home's file stores (never the Keychain).
private func linkCLI(_ args: [String], home: URL, env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
    let url = brahmaExecutableURL()
    try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
    let p = Process()
    p.executableURL = url
    p.arguments = args
    var e = cliEnvironment(home: home)
    e.merge(env) { _, new in new }
    p.environment = e
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile(), r = err.fileHandleForReading.readDataToEndOfFile()
    TestReap.wait(p, limit: TestReap.runLimit)
    return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: r, as: UTF8.self))
}

/// A channel core's answer, as a test gives it (there is none on this tree).
private struct StubIssueReadChecker: IssueReadGrantChecking {
    var readable: Set<String>
    func issuesReadable(companyId: String, repo: GitHubRepoRef) throws -> Bool { readable.contains("\(repo.owner)/\(repo.name)") }
}

/// A channel core's answer for Linear, as a test gives it.
private struct StubLinearChecker: LinearChannelChecking {
    var connected: Bool
    func linearConnected(companyId: String) throws -> Bool { connected }
}

/// `brahma issues <company> link github <owner/repo> [--label <l>]` and `unlink github|linear` (Plan X8 Task 7, spec §8.5.2):
/// owner shell only; `link` needs the github channel's read scope on that repository and fails closed without a channel core;
/// `unlink` stops the polling and keeps the items.
@Suite(.scratch) struct IssuesLinkCommandTests {
    static let repo = GitHubRepoRef(owner: "acme", name: "app")

    /// The read scope: without a channel core the CLI refuses (nothing stored, the text names the channel); with a checker
    /// that reports the scope the link is stored by the owner with the label (default `brahma`); a checker that does not
    /// refuses; a target outside GitHub's naming is refused before any check; `unlink` keeps the imported items.
    @Test(.tags(.process)) func needsReadScope() throws {
        let (owner, store, company) = try IssuesTrustCommandTests.home()
        // Fail closed on this tree: no channel, no read scope.
        let refused = try linkCLI(["issues", "Acme", "link", "github", "acme/app"], home: owner.url)
        #expect(refused.status == 1, "\(refused.stdout)")
        #expect(refused.stderr.contains(IssueImport.needsChannelText(repo: Self.repo)), "\(refused.stderr)")
        #expect(refused.stderr.contains("read") && refused.stderr.contains("acme/app"), "\(refused.stderr)")
        #expect(try store.issueLink(companyId: company.id, provider: .github) == nil)
        #expect(try NoChannelIssueReadChecker(store: store).issuesReadable(companyId: company.id, repo: Self.repo) == false)
        // The seam a channel core fills in: the scope reported → stored via the owner-only setter; not reported → refused.
        #expect(throws: WorkError.forbidden(IssueImport.needsChannelText(repo: Self.repo))) {
            try IssueLinkSwitch.link(companyId: company.id, repo: Self.repo, label: "brahma", store: store, checker: StubIssueReadChecker(readable: ["acme/other"]), owner: OwnerPrincipal.test)
        }
        #expect(try store.issueLink(companyId: company.id, provider: .github) == nil)
        let linked = try IssueLinkSwitch.link(companyId: company.id, repo: Self.repo, label: "brahma", store: store, checker: StubIssueReadChecker(readable: ["acme/app"]), owner: OwnerPrincipal.test)
        #expect(linked == IssueLink(companyId: company.id, provider: .github, target: "acme/app", label: "brahma"))
        #expect(try store.issueLink(companyId: company.id, provider: .github) == linked)
        // Re-linking another repository replaces the link and clears the cursor; the label is validated.
        try store.recordIssuePoll(companyId: company.id, provider: .github, target: "acme/app", label: "brahma", cursor: "2026-01-01T00:00:00Z#1",
                                  lastPolled: Date(), by: .system)
        let relinked = try IssueLinkSwitch.link(companyId: company.id, repo: GitHubRepoRef(owner: "acme", name: "web"), label: "needs-brahma", store: store,
                                                checker: StubIssueReadChecker(readable: ["acme/web"]), owner: OwnerPrincipal.test)
        #expect(relinked.target == "acme/web" && relinked.label == "needs-brahma" && relinked.cursor == nil)
        // Fix round 1: a `,` would make GitHub's `labels=` filter a list of labels.
        for bad in ["", " ", "a\nb", String(repeating: "l", count: 51), "brahma,bug", ","] {
            #expect(throws: WorkError.self, "label \(bad.debugDescription)") {
                try IssueLinkSwitch.link(companyId: company.id, repo: Self.repo, label: bad, store: store, checker: StubIssueReadChecker(readable: ["acme/app"]), owner: OwnerPrincipal.test)
            }
        }
        // Targets: exactly `owner/repo` in GitHub's charset.
        for bad in ["acme", "acme/app/x", "../x", "acme/app.git", "-acme/app", "acme/", "/app", "https://github.com/acme/app", "acme/app?x=1"] {
            #expect(GitHubRepoRef.parse(slug: bad) == nil, "slug \(bad)")
            // (`-acme/app` is refused by the parser as an unknown option, exit 64; the rest by the slug check, exit 1.)
            let r = try linkCLI(["issues", "Acme", "link", "github", bad], home: owner.url)
            #expect(r.status != 0 && !r.stderr.contains("read scope"), "\(bad): \(r.stderr)")
        }
        #expect(GitHubRepoRef.parse(slug: "Acme-Co/my.app_1") == GitHubRepoRef(owner: "Acme-Co", name: "my.app_1"))
        // Linear needs its own channel (Task 8, `linearNeedsChannel`): fails closed on this tree.
        let linear = try linkCLI(["issues", "Acme", "link", "linear", "ENG"], home: owner.url)
        #expect(linear.status == 1 && linear.stderr.contains("linear"), "\(linear.stderr)")
        #expect(try store.issueLink(companyId: company.id, provider: .linear) == nil)
        // The parser: a provider and a target are required, nothing more.
        #expect(try linkCLI(["issues", "Acme", "link"], home: owner.url).status != 0)
        #expect(try linkCLI(["issues", "Acme", "link", "github"], home: owner.url).status != 0)
        #expect(try linkCLI(["issues", "Acme", "link", "github", "acme/app", "extra"], home: owner.url).status != 0)
        #expect(try linkCLI(["issues", "Acme", "link", "svn", "acme/app"], home: owner.url).status != 0)
        // `unlink github` stops the polling and keeps the items (the link is the owner's; `acme/web` is linked now).
        let item = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "imported"))
        try store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET originURL = ?, originAuthor = ?, originTrusted = 0, originId = ? WHERE id = ?",
                           arguments: ["https://github.com/acme/web/issues/4", "mallory", "4", item.id])
        }
        let unlinked = try linkCLI(["issues", "Acme", "unlink", "github"], home: owner.url)
        #expect(unlinked.status == 0 && unlinked.stdout.contains("unlinked github") && unlinked.stdout.contains("acme/web"), "\(unlinked.stdout) \(unlinked.stderr)")
        #expect(try store.issueLink(companyId: company.id, provider: .github) == nil)
        #expect(try store.workItem(id: item.id)?.originURL == "https://github.com/acme/web/issues/4", "the item was removed")
        let none = try linkCLI(["issues", "Acme", "unlink", "linear"], home: owner.url)
        #expect(none.status == 1 && none.stderr.contains("not linked"), "\(none.stderr)")
        #expect(try linkCLI(["issues", "Acme", "unlink"], home: owner.url).status != 0)
        #expect(try linkCLI(["issues", "Acme", "unlink", "github", "extra"], home: owner.url).status != 0)
        // The group's help names the new actions.
        let help = try linkCLI(["issues", "--help"], home: owner.url)
        #expect(help.stdout.contains("link github") && help.stdout.contains("unlink"), "\(help.stdout)")
    }

    /// Plan X8 Task 8: `link linear <team>` needs a connected linear channel (a read-only, non-admin key) and fails closed
    /// without a channel core — nothing stored, the text names the channel; with a checker that reports one the owner's link is
    /// stored (team key uppercased, no label, fresh cursor); a team key outside Linear's syntax, or `--label`, is refused
    /// before any check; `unlink linear` keeps the items; from an agent's shell it is refused; and `trust` takes an email
    /// (ASCII, stored lowercased) besides a GitHub login.
    @Test(.tags(.process)) func linearNeedsChannel() throws {
        let (owner, store, company) = try IssuesTrustCommandTests.home()
        let refused = try linkCLI(["issues", "Acme", "link", "linear", "ENG"], home: owner.url)
        #expect(refused.status == 1, "\(refused.stdout)")
        #expect(refused.stderr.contains(LinearImport.needsChannelText(team: "ENG")), "\(refused.stderr)")
        #expect(refused.stderr.contains("read-only") && refused.stderr.contains("linear"), "\(refused.stderr)")
        #expect(try store.issueLink(companyId: company.id, provider: .linear) == nil)
        #expect(try NoChannelLinearChecker(store: store).linearConnected(companyId: company.id) == false)
        // The seam a channel core fills in.
        #expect(throws: WorkError.forbidden(LinearImport.needsChannelText(team: "ENG"))) {
            try IssueLinkSwitch.linkLinear(companyId: company.id, team: "ENG", store: store, checker: StubLinearChecker(connected: false), owner: OwnerPrincipal.test)
        }
        #expect(try store.issueLink(companyId: company.id, provider: .linear) == nil)
        let linked = try IssueLinkSwitch.linkLinear(companyId: company.id, team: "eng", store: store, checker: StubLinearChecker(connected: true), owner: OwnerPrincipal.test)
        #expect(linked == IssueLink(companyId: company.id, provider: .linear, target: "ENG"))
        #expect(try store.issueLink(companyId: company.id, provider: .linear) == linked)
        #expect(try store.issueLink(companyId: company.id, provider: .github) == nil, "a linear link is no github link")
        // Team keys: a letter, then letters and digits, at most 10; refused before any check.
        for bad in ["", "E NG", "ENG-1", "1ENG", "ENGINEERING1", "../x", "eng\n", "ÉNG"] {
            #expect(LinearImport.validTeam(bad) == nil, "\(bad.debugDescription)")
            #expect(throws: WorkError.self, "\(bad.debugDescription)") {
                try IssueLinkSwitch.linkLinear(companyId: company.id, team: bad, store: store, checker: StubLinearChecker(connected: true), owner: OwnerPrincipal.test)
            }
        }
        let badTeam = try linkCLI(["issues", "Acme", "link", "linear", "E/NG"], home: owner.url)
        #expect(badTeam.status == 1 && badTeam.stderr.contains("team key") && !badTeam.stderr.contains("read-only"), "\(badTeam.stderr)")
        let labelled = try linkCLI(["issues", "Acme", "link", "linear", "ENG", "--label", "brahma"], home: owner.url)
        #expect(labelled.status == 1 && labelled.stderr.contains("label"), "\(labelled.stderr)")
        // From an agent's shell: refused before anything.
        let agent = try linkCLI(["issues", "Acme", "link", "linear", "ENG"], home: owner.url, env: ["BRAHMA_AGENT_ID": "eng-1"])
        #expect(agent.status == 1 && agent.stderr.contains("owner commands can't run inside an agent turn"), "\(agent.stderr)")
        // `unlink linear` stops the polling (the link is gone) and keeps the items.
        let item = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "imported"))
        try store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET originURL = ?, originAuthor = ?, originTrusted = 0, originId = ? WHERE id = ?",
                           arguments: ["https://linear.app/acme/issue/ENG-4", "mallory@evil.test", "ENG-4", item.id])
        }
        let listed = try linkCLI(["issues", "Acme", "list"], home: owner.url)
        #expect(listed.status == 0 && listed.stdout.contains("linear: ENG"), "\(listed.stdout)")
        let unlinked = try linkCLI(["issues", "Acme", "unlink", "linear"], home: owner.url)
        #expect(unlinked.status == 0 && unlinked.stdout.contains("unlinked linear (ENG)"), "\(unlinked.stdout) \(unlinked.stderr)")
        #expect(try store.issueLink(companyId: company.id, provider: .linear) == nil)
        #expect(try store.workItem(id: item.id)?.originURL == "https://linear.app/acme/issue/ENG-4")
        // An email is a login the owner may trust (Linear reports creators by address), stored lowercased.
        let trusted = try linkCLI(["issues", "Acme", "trust", "Alice@Example.COM"], home: owner.url)
        #expect(trusted.status == 0 && trusted.stdout.contains("alice@example.com"), "\(trusted.stdout) \(trusted.stderr)")
        // Fix round 1 (M6): the owner is told an email changes nothing for Linear in v1.
        #expect(trusted.stdout.contains("Linear imports stay outside content in v1"), "\(trusted.stdout)")
        #expect(try store.trustedLogins(companyId: company.id).map(\.login) == ["alice@example.com"])
        for bad in ["a@b@c", "@example.com", "alice@", "al ice@example.com", "ali\u{212A}e@example.com", "a@exa_mple.com",
                    String(repeating: "a", count: 250) + "@b.cd"] {
            let r = try linkCLI(["issues", "Acme", "trust", bad], home: owner.url)
            #expect(r.status == 1, "\(bad): \(r.stdout)")
        }
        #expect(try store.trustedLogins(companyId: company.id).map(\.login) == ["alice@example.com"])
        // The help names the new action.
        let help = try linkCLI(["issues", "--help"], home: owner.url)
        #expect(help.stdout.contains("link linear"), "\(help.stdout)")
    }

    /// From an agent's shell every `link`/`unlink` is refused before any read or write.
    @Test(.tags(.process)) func refusedInsideAgentTurn() throws {
        let (owner, store, company) = try IssuesTrustCommandTests.home()
        try store.setIssueLink(IssueLink(companyId: company.id, provider: .github, target: "acme/app", label: "brahma"), owner: OwnerPrincipal.test)
        for args in [["issues", "Acme", "link", "github", "acme/evil"], ["issues", "Acme", "link", "github", "acme/evil", "--label", "x"],
                     ["issues", "Acme", "unlink", "github"]] {
            let r = try linkCLI(args, home: owner.url, env: ["BRAHMA_AGENT_ID": "eng-1"])
            #expect(r.status == 1, "\(args): \(r.stdout)")
            #expect(r.stderr.contains("owner commands can't run inside an agent turn"), "\(args): \(r.stderr)")
        }
        #expect(try store.issueLink(companyId: company.id, provider: .github)?.target == "acme/app", "the link changed")
        // Without the owner key: refused too.
        let nokey = try OwnerTestHome(initOwner: false)
        let paths = ownerPaths(nokey.url)
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.workspaces, withIntermediateDirectories: true)
        let other = try Store(path: paths.database.path, migrations: .apply)
        let c2 = try other.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
        for args in [["issues", "Acme", "link", "github", "acme/app"], ["issues", "Acme", "unlink", "github"]] {
            let r = try linkCLI(args, home: nokey.url)
            #expect(r.status == 1 && r.stderr.contains("owner key missing or invalid"), "\(args): \(r.stderr)")
        }
        #expect(try other.issueLink(companyId: c2.id, provider: .github) == nil)
    }
}
