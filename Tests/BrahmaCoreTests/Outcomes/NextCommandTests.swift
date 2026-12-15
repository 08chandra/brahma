import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O13 (spec §6.6, §8): `brahma next` and `brahma inbox choose`, run as the CLI. Owner shell only; the existing
/// `brahma inbox` output is pinned by O0's golden.
@Suite(.scratch) struct NextCommandTests {
    static func home() throws -> OwnerTestHome {
        let owner = try OwnerTestHome()
        let made = try planOBrahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url)
        try #require(made.status == 0, "\(made.stderr)")
        return owner
    }

    @Test func nextIsOwnerShellOnly() throws {
        let owner = try Self.home()
        let refused = try planOBrahma(["next", "Acme"], home: owner.url, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(refused.status != 0)
        #expect(refused.stderr.contains("owner commands can't run inside an agent turn"), "\(refused.stderr)")
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        #expect(try store.openNextTasks(companyId: c.id) == nil)
        let ok = try planOBrahma(["next", "Acme"], home: owner.url)
        #expect(ok.status == 0, "\(ok.stderr)")
        #expect(ok.stdout.range(of: #"^asked the concierge; the options will arrive in your Inbox \(S-[0-9]+\)\n$"#, options: .regularExpression) != nil,
                "\(ok.stdout)")
        let again = try planOBrahma(["next", "Acme"], home: owner.url)
        #expect(again.status != 0)
        #expect(again.stderr.contains("What next is already open (S-"), "\(again.stderr)")
    }

    @Test func chooseRefusesOutOfRangeAndCreatesOnPick() throws {
        let owner = try Self.home()
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        let item = try store.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Checkout"))
        let r = try store.requestNextTasks(companyId: c.id, owner: .test)
        _ = try #require(try store.beginConciergeRun(r, now: Date()))
        let options = (1...2).map { NextTasks.Option(title: "Option \($0)", why: "Checkout is the blocker [1].", refs: [item.key]) }
        _ = try store.answerProposeNext(companyId: c.id, requestId: r.id, options: options, recommended: 1, knownValues: [], now: Date())
        let ask = try #require(try store.asks(companyId: c.id).first { $0.kind == .next })

        let agent = try planOBrahma(["inbox", "choose", "Acme", ask.ref, "1"], home: owner.url, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(agent.status != 0 && agent.stdout.isEmpty)
        let out = try planOBrahma(["inbox", "choose", "Acme", ask.ref, "3"], home: owner.url)
        #expect(out.status != 0)
        #expect(out.stderr.contains("choose 1 to 2"), "\(out.stderr)")
        let both = try planOBrahma(["inbox", "choose", "Acme", ask.ref, "1", "--none"], home: owner.url)
        #expect(both.status != 0)
        #expect(try store.ask(id: ask.id)?.status == .pendingOwner)
        // The Inbox shows it with the choose command.
        let shown = try planOBrahma(["inbox", "show", "Acme", ask.ref], home: owner.url)
        #expect(shown.stdout.contains("Decide: brahma inbox choose acme \(ask.ref) <1-3>"), "\(shown.stdout)")
        let picked = try planOBrahma(["inbox", "choose", "Acme", ask.ref, "2"], home: owner.url)
        #expect(picked.status == 0, "\(picked.stderr)")
        #expect(picked.stdout.range(of: #"^ACME-[0-9]+ created from A-[0-9]+\n$"#, options: .regularExpression) != nil, "\(picked.stdout)")
        #expect(try store.workItems(companyId: c.id).contains { $0.title == "Option 2" && $0.authorId == ConciergeCaps.agentId })
    }

    @Test func noneRejectsAll() throws {
        let owner = try Self.home()
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let c = try #require(try store.companies().first)
        let item = try store.createWorkItem(companyId: c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Checkout"))
        let r = try store.requestNextTasks(companyId: c.id, owner: .test)
        _ = try #require(try store.beginConciergeRun(r, now: Date()))
        let options = (1...2).map { NextTasks.Option(title: "Option \($0)", why: "Checkout is the blocker [1].", refs: [item.key]) }
        _ = try store.answerProposeNext(companyId: c.id, requestId: r.id, options: options, recommended: 2, knownValues: [], now: Date())
        let ask = try #require(try store.asks(companyId: c.id).first { $0.kind == .next })
        let before = try store.workItems(companyId: c.id).count
        let r2 = try planOBrahma(["inbox", "choose", "Acme", ask.ref, "--none"], home: owner.url)
        #expect(r2.status == 0, "\(r2.stderr)")
        #expect(r2.stdout == "\(ask.ref) rejected; nothing was created\n")
        #expect(try store.workItems(companyId: c.id).count == before)
    }
}
