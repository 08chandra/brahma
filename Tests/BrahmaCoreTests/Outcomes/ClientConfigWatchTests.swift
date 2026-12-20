import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O second review item 3 (spec M8, E10): a merge that changes `.mcp.json` or `.claude/**` is held for the owner; one
/// that changes `CLAUDE.md` or `AGENTS.md` lands with one alert per batch.
@Suite(.scratch, .serialized) struct ClientConfigWatchTests {
    @Test func pathMatching() {
        #expect(ClientConfigWatch.heldPaths([".mcp.json", "sub/.mcp.json", "sub/.claude/settings.json", ".Claude/x", ".MCP.JSON",
                                             "a/.cla\u{200B}ude/hooks.sh"]).count == 6)
        #expect(ClientConfigWatch.heldPaths(["src/claude.swift", "mcp.json", "x.mcp.json.bak", "claude/x"]).isEmpty)
        // Fix round 1 (B1): any component, the last one too: a file or link named `.claude`, a directory named `.mcp.json`.
        #expect(ClientConfigWatch.heldPaths(["docs/.claude", ".claude", "a/.mcp.json/b", ".CLAUDE"]).count == 4)
        #expect(ClientConfigWatch.alertPaths(["CLAUDE.md", "docs/CLAUDE.md", "AGENTS.md", "x/agents.MD", "CLAUDE.local.md"]).count == 5)
        #expect(ClientConfigWatch.alertPaths(["CLAUDE.md.bak", "src/main.swift"]).isEmpty)
        // The review-forcing list names the same four paths (Review.swift:208).
        for path in [".mcp.json", "sub/.claude/settings.json", "docs/CLAUDE.md", "AGENTS.md"] {
            #expect(ReviewPolicy.isSensitive(path), "\(path)")
        }
    }

    /// Fix round 1 (B1): symlink and gitlink entries named like a client file are refused outright.
    @Test func linksAreRefused() {
        var stats = ChangeStats()
        stats.paths = [".mcp.json", "sub/.claude", "CLAUDE.md", "vendor/lib", "AGENTS.md"]
        stats.linkPaths = [".mcp.json", "sub/.claude", "CLAUDE.md", "vendor/lib"]
        #expect(ClientConfigWatch.refusedLinks(stats) == [".mcp.json", "sub/.claude", "CLAUDE.md"])
        stats.linkPaths = []
        #expect(ClientConfigWatch.refusedLinks(stats).isEmpty)
    }

    /// Re-review S2: a real `.claude` symlink on the item branch is bounced with an owner alert, even after any hold is approved.
    @Test func SymlinkConfigNeverLands() async throws {
        let m = try MergeFixture()
        let i = try m.item("Link")
        _ = try m.tools(m.eng).call(name: "claim_lease", arguments: ["key": .string(i.key)])
        let wt = m.ws.worktreePath(key: i.key)
        try m.write("src/work.txt", "work", in: wt)
        try FileManager.default.createSymbolicLink(atPath: wt.appending(path: ".claude").path, withDestinationPath: "src")
        _ = try m.tools(m.eng).call(name: "submit_for_review", arguments: ["key": .string(i.key), "summary": .string("did it")])
        try await m.cycle()
        try m.approve(try m.fresh(i), flags: true)
        try await m.cycle()
        for ask in try holdAsks(m) where ask.status == .pendingOwner {
            _ = try m.store.ownerDecide(askId: ask.id, approve: true, owner: .test)
        }
        m.world.clock.advance(120)
        try await m.cycle()
        let item = try m.fresh(i)
        #expect(item.status != .done, "a client-config symlink landed")
        let request = try #require(try m.store.mergeRequests(companyId: m.company.id).first { $0.itemId == i.id })
        #expect(request.status == .bounced, "\(request.status)")
        let alerts = try m.store.asks(companyId: m.company.id).filter { $0.kind == .engineAlert && $0.summary.contains("symlink or submodule") }
        #expect(alerts.count == 1)
        #expect(alerts.first?.summary.contains(".claude") == true)
    }

    /// Re-review S1: a change listing cut short can drop the link entry; the trees are then compared, so the link is still found.
    @Test func truncatedListingStillFindsLinks() throws {
        let (repo, git) = try Self.repo()
        let base = try git(["rev-parse", "HEAD"])
        for n in 0..<40 { try "f\(n)".write(to: repo.appending(path: "a\(n).txt"), atomically: true, encoding: .utf8) }
        try FileManager.default.createSymbolicLink(atPath: repo.appending(path: "zz/.mcp.json").path, withDestinationPath: "/etc/hosts")
        _ = try git(["add", "-A"]); _ = try git(["commit", "-qm", "many"])
        let head = try git(["rev-parse", "HEAD"])
        let ws = GitWorkspace(root: repo)
        let cut = try ws.changeStats(base: base, head: head, rawLimit: 256)
        #expect(cut.truncated)
        #expect(!cut.linkPaths.contains("zz/.mcp.json"), "the forced cut no longer drops the link; raise the file count")
        #expect(try ClientConfigWatch.linksToRefuse(git: ws, base: base, head: head, changed: cut) == ["zz/.mcp.json"])
        // The full listing agrees; an unrelated change refuses nothing.
        #expect(try ClientConfigWatch.linksToRefuse(git: ws, base: base, head: head, changed: try ws.changeStats(base: base, head: head)) == ["zz/.mcp.json"])
        #expect(try ClientConfigWatch.linksToRefuse(git: ws, base: base, head: base, changed: ChangeStats()).isEmpty)
    }

    /// Re-review M1 (ruling: hold): a submodule pointer under an ordinary name is held for the owner when added, and again
    /// when a later item bumps it; the bump lands only after the owner approves.
    @Test func gitlinkBumpIsHeld() async throws {
        let m = try MergeFixture()
        func gitlink(_ i: WorkItem, _ sha: String) async throws {
            _ = try m.tools(m.eng).call(name: "claim_lease", arguments: ["key": .string(i.key)])
            let wt = m.ws.worktreePath(key: i.key)
            try FileManager.default.createDirectory(at: wt.appending(path: "vendor/lib"), withIntermediateDirectories: true)
            // Committed on the item branch by the agent itself (the engine's own commit stages files only).
            for args in [["update-index", "--add", "--cacheinfo", "160000,\(sha),vendor/lib"],
                         ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-qm", "submodule"]] {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.currentDirectoryURL = wt
                p.arguments = args
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                try p.run(); TestReap.wait(p, limit: TestReap.runLimit)
                #expect(p.terminationStatus == 0, "git \(args.first ?? "")")
            }
            try m.write("src/\(i.key).txt", "work", in: wt)
            _ = try m.tools(m.eng).call(name: "submit_for_review", arguments: ["key": .string(i.key), "summary": .string("bump")])
            try await m.cycle()
            try m.approve(try m.fresh(i), flags: true)
        }
        func landAfterApproval(_ i: WorkItem) async throws {
            try await m.cycle()
            #expect(try m.fresh(i).status != .done, "a submodule pointer change landed without the owner")
            let ask = try #require(try holdAsks(m).first { $0.status == .pendingOwner }, "no hold for \(i.key)")
            #expect(ask.summary.contains("vendor/lib"))
            _ = try m.store.ownerDecide(askId: ask.id, approve: true, owner: .test)
            m.world.clock.advance(120)
            try await m.cycle()
            #expect(try m.fresh(i).status == .done)
        }
        let add = try m.item("Add sub")
        try await gitlink(add, String(repeating: "1", count: 40))
        try await landAfterApproval(add)
        let bump = try m.item("Bump sub")
        try await gitlink(bump, String(repeating: "2", count: 40))
        try await landAfterApproval(bump)
        #expect(try holdAsks(m).count == 2)
    }

    /// Re-review 2 (1): a tree too large to list sends back only that request, with a reason the owner sees; its batchmate lands.
    @Test func oversizeTreeBouncesOnlyThatRequest() async throws {
        let m = try MergeFixture()
        let b = MergeBatchTests()
        var big: [String: String] = [:]
        for n in 0..<40 { big["src/p1/f\(n).txt"] = "x\(n)" }
        let items = try await b.threeApproved(m, [big, ["src/p2/a.txt": "a"]])
        let q = b.queue(m)
        await q.setClientLinkLimits(raw: 1024, tree: 64)
        try await b.batch(q, m)
        let bounced = try b.request(m, items[0])
        #expect(bounced.status == .bounced, "\(bounced.status)")
        #expect(bounced.detail?.contains("too large") == true, "\(bounced.detail ?? "nil")")
        #expect(try m.fresh(items[1]).status == .done, "the batchmate failed with the oversize request")
    }

    /// Post-merge (1): in PR mode an instruction file handed to a pull request raises the same alert as a landing.
    @Test func prModeHandoffAlertsOnInstructionFiles() async throws {
        let m = try MergeFixture()
        let p = PRModeQueueTests()
        let i = try m.item("Docs")
        _ = try m.tools(m.eng).call(name: "claim_lease", arguments: ["key": .string(i.key)])
        try m.write("AGENTS.md", "be nice", in: m.ws.worktreePath(key: i.key))
        _ = try m.tools(m.eng).call(name: "submit_for_review", arguments: ["key": .string(i.key), "summary": .string("docs")])
        try await m.cycle()
        try m.approve(try m.fresh(i))
        try p.setPR(m)
        let landing = PRModeQueueTests.FakeLanding()
        let q = await p.queue(m, landing: landing, fetch: PRModeQueueTests.FakeRemoteMain(tip: try p.main(m)))
        let outcome = try #require(await q.runNextBatch(company: try p.company(m)))
        #expect(!outcome.handedToPR.isEmpty, "\(outcome)")
        let alerts = try m.store.asks(companyId: m.company.id).filter { $0.kind == .engineAlert && $0.summary.contains("AGENTS.md") }
        #expect(alerts.count == 1, "a PR hand-off of AGENTS.md raised no alert")
    }

    static func repo() throws -> (URL, ([String]) throws -> String) {
        let repo = try tempDir()
        func git(_ args: [String]) throws -> String {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.currentDirectoryURL = repo
            p.arguments = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": repo.path, "GIT_CONFIG_NOSYSTEM": "1"]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try p.run(); TestReap.wait(p, limit: TestReap.runLimit)
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try git(["init", "-q", "-b", "main"])
        try "x".write(to: repo.appending(path: "README"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: repo.appending(path: "zz"), withIntermediateDirectories: true)
        _ = try git(["add", "README"]); _ = try git(["commit", "-qm", "base"])
        return (repo, git)
    }

    /// The parse: `changeStats` lists a symlink and a gitlink in `linkPaths`, and both are refused.
    @Test func changeStatsListsLinks() throws {
        let repo = try tempDir()
        func git(_ args: [String]) throws -> String {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.currentDirectoryURL = repo
            p.arguments = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": repo.path, "GIT_CONFIG_NOSYSTEM": "1"]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try p.run(); TestReap.wait(p, limit: TestReap.runLimit)
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try git(["init", "-q", "-b", "main"])
        try "x".write(to: repo.appending(path: "README"), atomically: true, encoding: .utf8)
        _ = try git(["add", "README"]); _ = try git(["commit", "-qm", "base"])
        let base = try git(["rev-parse", "HEAD"])
        try FileManager.default.createSymbolicLink(atPath: repo.appending(path: "CLAUDE.md").path, withDestinationPath: "/etc/hosts")
        _ = try git(["add", "CLAUDE.md"])
        _ = try git(["update-index", "--add", "--cacheinfo", "160000,\(base),vendor/.claude"])
        _ = try git(["commit", "-qm", "links"])
        let head = try git(["rev-parse", "HEAD"])
        let stats = try GitWorkspace(root: repo).changeStats(base: base, head: head)
        #expect(Set(stats.linkPaths) == ["CLAUDE.md", "vendor/.claude"])
        #expect(Set(ClientConfigWatch.refusedLinks(stats)) == ["CLAUDE.md", "vendor/.claude"])
    }

    func holdAsks(_ m: MergeFixture) throws -> [Ask] {
        try m.store.asks(companyId: m.company.id).filter { $0.category == ClientConfigWatch.holdCategory && $0.requesterId == "system" }
    }

    /// MergeHoldsOnClientConfig: held with auto-merge on and the preset `auto`, for every client config path.
    @Test(arguments: [".mcp.json", "sub/.claude/settings.json", ".Claude/x"])
    func MergeHoldsOnClientConfig(path: String) async throws {
        let m = try MergeFixture(autoMergeSmall: true)
        try m.store.setAutonomy(companyId: m.company.id, .auto, owner: .test)
        let i = try await m.verified("Config", file: path)
        try m.approve(i, flags: true)
        try await m.cycle()
        try await m.cycle()
        #expect(try m.fresh(i).status != .done, "a client config change landed without the owner")
        let asks = try holdAsks(m)
        #expect(asks.count == 1, "one hold ask, however many ticks")
        let ask = try #require(asks.first)
        #expect(ask.status == .pendingOwner); #expect(ask.fyi == false); #expect(ask.risk == .high)
        #expect(ask.decisionClass == .goalChanging)
        let request = try #require(try m.store.mergeRequests(companyId: m.company.id).first { $0.itemId == i.id })
        #expect(request.status == .queued); #expect(request.requeues == 0, "a hold never counts as a requeue")
        #expect(ask.subjectId == ClientConfigWatch.subject(itemId: i.id, head: request.headCommit))
        #expect(try m.store.hasMergeWork(companyId: m.company.id) == false, "a held request is not work until the owner decides")
    }

    @Test func approvedHoldLands() async throws {
        let m = try MergeFixture()
        let i = try await m.verified("Config", file: ".mcp.json")
        try m.approve(i, flags: true)
        try await m.cycle()
        let ask = try #require(try holdAsks(m).first)
        _ = try m.store.ownerDecide(askId: ask.id, approve: true, owner: .test)
        m.world.clock.advance(120)  // past the queue's retry pause after the hold
        try await m.cycle()
        #expect(try m.fresh(i).status == .done)
        #expect(try holdAsks(m).count == 1)
    }

    @Test func rejectedHoldReturnsItem() async throws {
        let m = try MergeFixture()
        let i = try await m.verified("Config", file: "tools/.claude/hooks.json")
        try m.approve(i, flags: true)
        try await m.cycle()
        let ask = try #require(try holdAsks(m).first)
        _ = try m.store.ownerDecide(askId: ask.id, approve: false, owner: .test)
        m.world.clock.advance(120)  // past the queue's retry pause after the hold
        try await m.cycle()
        let item = try m.fresh(i)
        #expect(item.status == .inProgress); #expect(item.mergeState == .none)
    }

    /// holdBoundToHead: an approval covers exactly the head it was asked about; a new head is held again.
    @Test func holdBoundToHead() async throws {
        let m = try MergeFixture()
        let i = try await m.verified("Config", file: ".mcp.json")
        try m.approve(i, flags: true)
        try await m.cycle()
        let first = try #require(try holdAsks(m).first)
        let request = try #require(try m.store.mergeRequests(companyId: m.company.id).first { $0.itemId == i.id })
        #expect(try m.store.configHoldState(companyId: m.company.id, itemId: i.id, head: request.headCommit) == .pending)
        _ = try m.store.ownerDecide(askId: first.id, approve: true, owner: .test)
        #expect(try m.store.configHoldState(companyId: m.company.id, itemId: i.id, head: request.headCommit) == .approved)
        #expect(try m.store.configHoldState(companyId: m.company.id, itemId: i.id, head: String(repeating: "a", count: 40)) == .none)
    }

    /// A path too long to compare is held, and the ask says that this is why.
    @Test func theAskNamesTheReasonForALongPath() async throws {
        let m = try MergeFixture()
        let i = try await m.verified("Config", file: "a.txt")
        try m.approve(i, flags: true)
        let request = try #require(try m.store.mergeRequests(companyId: m.company.id).first { $0.itemId == i.id })
        try m.store.holdForClientConfig(company: m.company, item: i, request: request, paths: [String(repeating: "d/", count: 600) + "x"], now: m.world.clock.now)
        #expect(try #require(try holdAsks(m).first).summary.contains("longer than 1024 bytes"))
        #expect(ClientConfigWatch.longPathNote([".mcp.json", ".claude/x"]).isEmpty)
    }

    /// MergeAlertsOnInstructionFiles: CLAUDE.md and AGENTS.md land, with one alert per batch.
    @Test func MergeAlertsOnInstructionFiles() async throws {
        let m = try MergeFixture()
        let a = try await m.verified("Docs", file: "docs/CLAUDE.md")
        try m.approve(a, flags: true)
        try await m.cycle()
        #expect(try m.fresh(a).status == .done)
        #expect(try holdAsks(m).isEmpty)
        let alerts = try m.store.asks(companyId: m.company.id).filter { $0.kind == .engineAlert && $0.title.contains("files your own Claude Code may load") }
        #expect(alerts.count == 1)
        #expect(alerts.first?.summary.contains("docs/CLAUDE.md") == true)

        // O5 DoctorFlagsClientConfigInMain: the doctor warns (never fails) until the owner acknowledges main as it is.
        let items = Doctor.workspaceClientConfigItems(store: m.store)
        #expect(items.count == 1); #expect(items.first?.status == .warn)
        #expect(items.first?.detail.contains("docs/CLAUDE.md") == true); #expect(items.first?.detail.contains(m.company.slug) == true)
        let head = try #require(try m.store.company(id: m.company.id)?.mainCommit)
        #expect(throws: (any Error).self) {
            try OwnerPrincipal.simulatingAgentProcess { try m.store.acknowledgeClientConfig(companyId: m.company.id, commit: head, owner: try OwnerPrincipal.test) }
        }
        try m.store.acknowledgeClientConfig(companyId: m.company.id, commit: head, owner: .test)
        #expect(Doctor.workspaceClientConfigItems(store: m.store).isEmpty)
    }

    @Test func noHoldOrAlertOnUnrelated() async throws {
        let m = try MergeFixture()
        let i = try await m.approved("Plain", file: "src/work.txt")
        try await m.cycle()
        #expect(try m.fresh(i).status == .done)
        #expect(try holdAsks(m).isEmpty)
        #expect(try m.store.asks(companyId: m.company.id).filter { $0.title.contains("files your own Claude Code") }.isEmpty)
    }
}
