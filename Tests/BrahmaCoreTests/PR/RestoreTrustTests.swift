import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Ruling X8-20: a restore never widens the owner's trust. The trust list is kept at the intersection with the live database,
/// items imported under a removed login read untrusted again, and an issue link keeps the stricter of the two.
@Suite(.scratch) struct RestoreTrustTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Writes an imported item's origin the way Task 3's import will.
    static func setOrigin(_ store: Store, _ item: WorkItem, url: String, author: String, trusted: Bool) throws {
        try store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET originURL = ?, originAuthor = ?, originTrusted = ?, originId = ? WHERE id = ?",
                           arguments: [url, author, trusted, url.split(separator: "/").last.map(String.init), item.id])
        }
    }

    /// Snapshot with login A trusted and an A-origin item marked trusted; A removed live; restore: A is not trusted, the item
    /// reads untrusted, and the report names the login. B, trusted in both, stays; C, added live only, is not re-added.
    @Test func restoreNeverWidensTheTrustList() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme"), beta = try env.company("Beta")
        try env.store.addTrustedLogin("alice", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        try env.store.addTrustedLogin("bob", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        // The same login trusted in another company is that company's decision.
        try env.store.addTrustedLogin("alice", companyId: beta.id, owner: OwnerPrincipal.test, now: Self.now)
        let fromAlice = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "from alice"))
        try Self.setOrigin(env.store, fromAlice, url: "https://github.com/acme/app/issues/7", author: "alice", trusted: true)
        let fromBob = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "from bob"))
        try Self.setOrigin(env.store, fromBob, url: "https://github.com/acme/app/issues/8", author: "bob", trusted: true)
        let betaItem = try env.store.createWorkItem(companyId: beta.id, by: .owner, draft: WorkItemDraft(type: .task, title: "beta"))
        try Self.setOrigin(env.store, betaItem, url: "https://github.com/beta/app/issues/1", author: "alice", trusted: true)
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        // After the snapshot: the owner removes alice from Acme and trusts carol.
        try env.store.removeTrustedLogin("alice", companyId: acme.id, owner: OwnerPrincipal.test)
        try env.store.addTrustedLogin("carol", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        try env.store.close()
        let outcome = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try restored.trustedLogins(companyId: acme.id).map(\.login) == ["bob"], "the restore widened the trust list")
        #expect(try restored.trustedLogins(companyId: beta.id).map(\.login) == ["alice"])
        #expect(try #require(try restored.workItem(id: fromAlice.id)).originTrusted == false, "an item from the removed login stayed trusted")
        #expect(try #require(try restored.workItem(id: fromBob.id)).originTrusted == true)
        #expect(try #require(try restored.workItem(id: betaItem.id)).originTrusted == true)
        let line = "Acme: trusted login alice, removed after the snapshot, stays removed"
        #expect(outcome.warnings.contains { $0.contains(line) }, "\(outcome.warnings)")
        #expect(!outcome.warnings.contains { $0.contains("bob") }, "\(outcome.warnings)")
        #expect(try restored.engineStopped()?.note?.contains(line) == true)
    }

    /// Ruling 25: logins compare case-insensitively in a restore too. A login removed live untrusts the items imported under it
    /// whatever the case their author was recorded in; a login both sides trust (one row written in its typed case before the
    /// ruling) is kept.
    @Test func restoreComparesLoginsCaseInsensitively() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        try env.store.addTrustedLogin("Alice", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        try env.store.writer.write { db in
            try TrustedLogin(companyId: acme.id, login: "Bob", addedBy: "owner", addedAt: Self.now).insert(db)
        }
        let fromAlice = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "from alice"))
        try Self.setOrigin(env.store, fromAlice, url: "https://github.com/acme/app/issues/7", author: "ALICE", trusted: true)
        let fromBob = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "from bob"))
        try Self.setOrigin(env.store, fromBob, url: "https://github.com/acme/app/issues/8", author: "bob", trusted: true)
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        // After the snapshot: alice removed (typed in another case); Bob's row rewritten lowercase, as an add now stores it.
        try env.store.removeTrustedLogin("aLiCe", companyId: acme.id, owner: OwnerPrincipal.test)
        try env.store.removeTrustedLogin("BOB", companyId: acme.id, owner: OwnerPrincipal.test)
        try env.store.addTrustedLogin("Bob", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        try env.store.close()
        let outcome = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try restored.trustedLogins(companyId: acme.id).map { $0.login.lowercased() } == ["bob"], "the restore widened the trust list")
        #expect(try #require(try restored.workItem(id: fromAlice.id)).originTrusted == false, "an item from the removed login stayed trusted")
        #expect(try #require(try restored.workItem(id: fromBob.id)).originTrusted == true)
        #expect(outcome.warnings.contains { $0.contains("Acme: trusted login alice, removed after the snapshot, stays removed") }, "\(outcome.warnings)")
        #expect(!outcome.warnings.contains { $0.lowercased().contains("trusted login bob") }, "\(outcome.warnings)")
    }

    /// No link is stricter than a link; a label filter is stricter than none; a link re-pointed live keeps the live target.
    @Test func restoreKeepsTheStricterIssueLink() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme"), beta = try env.company("Beta"), gamma = try env.company("Gamma")
        try env.store.setIssueLink(IssueLink(companyId: acme.id, provider: .github, target: "acme/app", label: nil, cursor: "c1"), owner: OwnerPrincipal.test)
        try env.store.setIssueLink(IssueLink(companyId: beta.id, provider: .github, target: "beta/app", label: nil, cursor: "c2"), owner: OwnerPrincipal.test)
        try env.store.setIssueLink(IssueLink(companyId: gamma.id, provider: .linear, target: "ENG", label: "brahma", cursor: "c3"), owner: OwnerPrincipal.test)
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        // After the snapshot: Acme's link is cleared, Beta's gets a label, Gamma's is re-pointed and loses its label.
        try env.store.clearIssueLink(companyId: acme.id, provider: .github, owner: OwnerPrincipal.test)
        try env.store.setIssueLink(IssueLink(companyId: beta.id, provider: .github, target: "beta/app", label: "brahma", cursor: "c9"), owner: OwnerPrincipal.test)
        try env.store.setIssueLink(IssueLink(companyId: gamma.id, provider: .linear, target: "OPS", label: nil, cursor: "c4"), owner: OwnerPrincipal.test)
        try env.store.close()
        let outcome = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try restored.issueLink(companyId: acme.id, provider: .github) == nil, "the restore re-linked a cleared issue source")
        let betaLink = try #require(try restored.issueLink(companyId: beta.id, provider: .github))
        #expect(betaLink.target == "beta/app"); #expect(betaLink.label == "brahma"); #expect(betaLink.cursor == nil, "the cursor belongs to the wider filter")
        let gammaLink = try #require(try restored.issueLink(companyId: gamma.id, provider: .linear))
        #expect(gammaLink.target == "OPS"); #expect(gammaLink.label == "brahma", "the snapshot's label filter is the narrower one"); #expect(gammaLink.cursor == nil)
        for line in ["Acme: github issue link acme/app, cleared after the snapshot, stays cleared",
                     "Beta: github issue link kept at beta/app label brahma (the snapshot had beta/app, no label)",
                     "Gamma: linear issue link kept at OPS label brahma (the snapshot had ENG label brahma)"] {
            #expect(outcome.warnings.contains { $0.contains(line) }, "\(line): \(outcome.warnings)")
        }
        // The rule itself.
        typealias L = RestoreCarry.Settings.IssueLinkSetting
        #expect(RestoreCarry.Settings.stricterIssueLink(live: nil, restored: L(target: "a", label: nil)) == nil)
        #expect(RestoreCarry.Settings.stricterIssueLink(live: L(target: "a", label: "x"), restored: nil) == nil)
        #expect(RestoreCarry.Settings.stricterIssueLink(live: L(target: "a", label: nil), restored: L(target: "a", label: "x")) == L(target: "a", label: "x"))
        #expect(RestoreCarry.Settings.stricterIssueLink(live: L(target: "a", label: "y"), restored: L(target: "a", label: "x")) == L(target: "a", label: "y"))
        #expect(RestoreCarry.Settings.stricterIssueLink(live: L(target: "b", label: nil), restored: L(target: "a", label: nil)) == L(target: "b", label: nil))
    }

    /// Ruling 46 (Task 7 fix round 1): a restore re-applies every live downgrade. An item trusted in the snapshot that the import
    /// downgraded live (Ruling X8-43: an unlisted editor, `originTrusted = 0`, `originEditor`) stays untrusted after restoring the
    /// older snapshot, names the same editor, and still taints its reader (`carriesTaint`); the trust list is untouched (the
    /// login is still listed), so this is the item-level carry alone. An item trusted in both stays trusted.
    @Test func restoreKeepsALiveDowngrade() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        try env.store.addTrustedLogin("alice", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        let downgraded = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "edited later"))
        try Self.setOrigin(env.store, downgraded, url: "https://github.com/acme/app/issues/7", author: "alice", trusted: true)
        let kept = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "still fine"))
        try Self.setOrigin(env.store, kept, url: "https://github.com/acme/app/issues/8", author: "alice", trusted: true)
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        // After the snapshot: mallory's edit surfaced and the import downgraded the item (what `recheckImportedIssue` writes).
        try env.store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET originTrusted = 0, taintedOrigin = 1, originEditor = 'mallory' WHERE id = ?", arguments: [downgraded.id])
        }
        try env.store.close()
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try restored.trustedLogins(companyId: acme.id).map(\.login) == ["alice"], "the login was never removed")
        let after = try #require(try restored.workItem(id: downgraded.id))
        #expect(!after.originTrusted, "the restore re-widened a live-downgraded item")
        #expect(after.originEditor == "mallory" && after.carriesTaint && after.taintSource == "github issue #7 by alice (edited by mallory)", "\(after)")
        #expect(try #require(try restored.workItem(id: kept.id)).originTrusted == true)
    }

    /// Ruling 24's case: a restore narrowed an item (its login removed live), the owner then re-trusts the login, and the same
    /// older snapshot (item trusted, login listed) is restored again. The item stays untrusted — the live `originTrusted = 0` is
    /// carried whatever the trust list says — so its reader is still tainted (the predicate `originURL != nil AND
    /// originTrusted = 0`), and `taintedOrigin` is not needed for that.
    @Test func restoreNarrowedItemStaysUntrustedAfterTheLoginIsReTrusted() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        try env.store.addTrustedLogin("alice", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        let item = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "from alice"))
        try Self.setOrigin(env.store, item, url: "https://github.com/acme/app/issues/7", author: "alice", trusted: true)
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        // 1. alice removed live; the snapshot restored: the item is narrowed (Ruling X8-20).
        try env.store.removeTrustedLogin("alice", companyId: acme.id, owner: OwnerPrincipal.test)
        try env.store.close()
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let once = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        let narrowed = try #require(try once.workItem(id: item.id))
        #expect(!narrowed.originTrusted && !narrowed.taintedOrigin && narrowed.carriesTaint)
        #expect(try once.trustedLogins(companyId: acme.id).isEmpty)
        // 2. The owner re-trusts alice; the same snapshot is restored again: the trust list agrees on both sides now, and the
        //    snapshot has the item trusted — the live downgrade must still win.
        try once.addTrustedLogin("alice", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        try once.close()
        _ = try env.service(start: Date(timeIntervalSince1970: 1_781_200_000)).restore(try service.planRestore(snapshot: snapshot))
        let twice = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try twice.trustedLogins(companyId: acme.id).map(\.login) == ["alice"])
        let still = try #require(try twice.workItem(id: item.id))
        #expect(!still.originTrusted, "the second restore re-widened the narrowed item")
        #expect(still.carriesTaint && still.taintSource == "github issue #7 by alice", "\(still)")
    }

    /// Ruling 47: a restore that narrows an item's trust marks its memory doc tainted at once — before any re-ingest, a
    /// `search_memory` hit on it shows `(untrusted)` and none of its text, and only `recall` (opening it) taints the reader.
    @Test func narrowingRestoreTaintsTheItemsMemoryDoc() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        try env.store.addTrustedLogin("alice", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        var draft = WorkItemDraft(type: .task, title: "Quokka budget")
        draft.description = "The quokka budget plan for the spring launch."
        let item = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: draft)
        try Self.setOrigin(env.store, item, url: "https://github.com/acme/app/issues/7", author: "alice", trusted: true)
        try MemoryIngest.run(store: env.store, companyId: acme.id, paths: env.paths, now: Self.now)
        // Its completion episode, recorded while it was trusted (its title in clear).
        let owner = try env.store.hire(companyId: acme.id, name: "eng-0", role: "engineer", model: "sonnet")
        try env.store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET ownerId = ? WHERE id = ?", arguments: [owner.id, item.id])
            var done = try #require(try WorkItem.fetchOne(db, key: item.id))
            done.doneAt = Self.now
            try EpisodeObserver().itemCompleted(done, db: db)
        }
        func docTainted(_ store: Store) throws -> Bool? {
            try store.writer.read { db in
                try Bool.fetchOne(db, sql: "SELECT tainted FROM memoryDoc WHERE source = 'item' AND sourceId = ?", arguments: [item.id])
            }
        }
        #expect(try docTainted(env.store) == false)
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        // Live: the item's trust drops (Ruling 24's predicate only: `originTrusted = 0`, `taintedOrigin` untouched).
        try env.store.writer.write { db in
            try db.execute(sql: "UPDATE workItem SET originTrusted = 0, originEditor = 'mallory' WHERE id = ?", arguments: [item.id])
        }
        try env.store.close()
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try #require(try restored.workItem(id: item.id)).carriesTaint)
        #expect(try docTainted(restored) == true, "the snapshot's untainted doc of a narrowed item survived the restore")
        // Fix round 3: an episode naming the item (recorded clean before the snapshot) is marked too.
        let episodeTainted = try restored.writer.read { db in
            try Bool.fetchAll(db, sql: "SELECT tainted FROM memoryDoc WHERE source = 'memory' AND itemId = ?", arguments: [item.id])
            + Bool.fetchAll(db, sql: "SELECT tainted FROM memoryEntry WHERE itemId = ?", arguments: [item.id])
        }
        #expect(episodeTainted.count == 2 && episodeTainted.allSatisfy { $0 }, "\(episodeTainted)")
        // No re-ingest has run: search shows the hit as untrusted, no text, and does not taint; recall does.
        let vault = MemoryVault()
        _ = try restored.reloadRedactorIfNeeded(vault: vault, logFailures: false, force: true)
        let reader = try restored.hire(companyId: acme.id, name: "eng-1", role: "engineer", model: "sonnet")
        let tools = CompanyTools(store: restored, companyId: acme.id, agentId: reader.id, paths: env.paths, vault: vault, diagnostics: { _ in })
        let found = try tools.call(name: "search_memory", arguments: ["query": .string("quokka budget")]).text
        #expect(found.contains("(untrusted)") && !found.lowercased().contains("spring launch"), "\(found)")
        #expect(try #require(try restored.agent(id: reader.id)).sessionTainted == false)
        _ = try tools.call(name: "recall", arguments: ["ref": .string(MemoryRefs.canonicalItemRef(item.key))])
        #expect(try #require(try restored.agent(id: reader.id)).sessionTainted, "opening the doc taints")
    }

    /// When the live database cannot be read, nothing it held can be trusted: the trust list is emptied and every imported item
    /// reads untrusted.
    @Test func unreadableLiveDatabaseEmptiesTheTrustList() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        try env.store.addTrustedLogin("alice", companyId: acme.id, owner: OwnerPrincipal.test, now: Self.now)
        let item = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "from alice"))
        try Self.setOrigin(env.store, item, url: "https://github.com/acme/app/issues/7", author: "alice", trusted: true)
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: env.paths.database.path + suffix) {
            try FileManager.default.removeItem(atPath: env.paths.database.path + suffix)
        }
        try Data(repeating: 0x5a, count: 8192).write(to: env.paths.database)
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try restored.trustedLogins(companyId: acme.id).isEmpty)
        #expect(try #require(try restored.workItem(id: item.id)).originTrusted == false)
    }

    /// Plan X8 Task 2 (Ruling 22's rule): a PR landing keeps its live state and a snapshot-only one is dropped, so a restore
    /// never resumes a landing the owner abandoned; one started after the snapshot is kept for its item.
    @Test func restoreKeepsLivePRLandingState() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        func item(_ t: String) throws -> WorkItem {
            try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: t))
        }
        let abandoned = try item("abandoned live"), gone = try item("gone live"), later = try item("started later"), same = try item("same")
        func landing(_ i: WorkItem, _ state: PRLandingState) -> PRLanding {
            PRLanding(itemId: i.id, companyId: acme.id, branch: "brahma/\(i.key)", pushedSHA: String(repeating: "a", count: 40),
                      prNumber: 7, state: state, updatedAt: Self.now)
        }
        try env.store.upsertPRLanding(landing(abandoned, .open))
        try env.store.upsertPRLanding(landing(gone, .open))
        try env.store.upsertPRLanding(landing(same, .checksFailed))
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        // After the snapshot: the owner abandons one, another's row goes, a new landing starts.
        try env.store.upsertPRLanding(landing(abandoned, .abandoned))
        try env.store.writer.write { db in try db.execute(sql: "DELETE FROM prLanding WHERE itemId = ?", arguments: [gone.id]) }
        try env.store.upsertPRLanding(landing(later, .pushed))
        try env.store.close()
        let outcome = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try restored.prLanding(itemId: abandoned.id)?.state == .abandoned, "the restore resumed an abandoned landing")
        #expect(try restored.prLanding(itemId: gone.id) == nil, "a snapshot-only landing came back")
        #expect(try restored.prLanding(itemId: later.id)?.state == .pushed)
        #expect(try restored.prLanding(itemId: same.id)?.state == .checksFailed)
        #expect(try restored.openPRLandings(companyId: acme.id).map(\.itemId).sorted() == [later.id, same.id].sorted())
        for line in ["Acme: the PR landing of brahma/\(abandoned.key) stays abandoned (the snapshot had open)",
                     "Acme: the PR landing of brahma/\(gone.key), gone after the snapshot, is not resumed"] {
            #expect(outcome.warnings.contains { $0.contains(line) }, "\(line): \(outcome.warnings)")
        }
    }

    /// An unreadable live database leaves no landing state to keep: none of the snapshot's landings is resumed.
    @Test func unreadableLiveDatabaseResumesNoPRLanding() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        let item = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "t"))
        try env.store.upsertPRLanding(PRLanding(itemId: item.id, companyId: acme.id, branch: "brahma/\(item.key)",
                                                pushedSHA: String(repeating: "b", count: 40), state: .open, updatedAt: Self.now))
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: env.paths.database.path + suffix) {
            try FileManager.default.removeItem(atPath: env.paths.database.path + suffix)
        }
        try Data(repeating: 0x5a, count: 8192).write(to: env.paths.database)
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try restored.openPRLandings(companyId: acme.id).isEmpty)
    }

    /// Plan X8 Ruling 26: a restore never widens the owner's approval of a GitHub action. Live wins and a snapshot-only row is
    /// dropped (its landing's cards were voided live); one used live stays used; one pending in the snapshot stays unapproved
    /// though approved live (the owner sees the card again); one approved and unused in both stays usable.
    @Test func restoreDropsASnapshotOnlyApproval() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        func card(_ title: String, _ sha: String) throws -> (WorkItem, Ask) {
            let item = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: title))
            let ask = try env.store.filePRActionCard(companyId: acme.id, itemId: item.id, action: .pushBranch, sha: sha, reason: "first push", digest: "d",
                                                     card: PRActionCard(title: "push-branch \(title)", summary: "first push",
                                                                        payload: AskPayload(details: "Action: push-branch")), now: Self.now)
            return (item, ask)
        }
        let (a, b, c, d) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40), String(repeating: "c", count: 40),
                            String(repeating: "d", count: 40))
        let (gone, goneAsk) = try card("gone", a), (_, usedAsk) = try card("used", b), (later, laterAsk) = try card("later", c)
        let (_, keptAsk) = try card("kept", d)
        for ask in [goneAsk, usedAsk, keptAsk] { try env.store.ownerDecide(askId: ask.id, approve: true, owner: .test) }
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        // After the snapshot: gone's cards are voided (its landing abandoned), used's approval runs, later's card is approved.
        try env.store.writer.write { db in try env.store.voidPRActionCards(db, itemId: gone.id, keepingSHA: nil, now: Self.now) }
        try env.store.consumePRActionApproval(askId: usedAsk.id)
        try env.store.ownerDecide(askId: laterAsk.id, approve: true, owner: .test)
        try env.store.close()
        let outcome = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        let rows = try restored.writer.read { db in Dictionary(uniqueKeysWithValues: try PRActionApproval.fetchAll(db).map { ($0.askId, $0) }) }
        #expect(rows[goneAsk.id] == nil, "a snapshot-only approval came back")
        #expect(rows[usedAsk.id]?.consumedAt != nil && rows[usedAsk.id]?.isUsable == false, "a used approval came back unused")
        #expect(rows[laterAsk.id] != nil && rows[laterAsk.id]?.approvedAt == nil, "an approval given after the snapshot was widened into it")
        #expect(rows[keptAsk.id]?.isUsable == true)
        #expect(try restored.prActionCardState(companyId: acme.id, itemId: gone.id, action: .pushBranch, sha: a) == .none)
        #expect(try restored.prActionCardState(companyId: acme.id, itemId: later.id, action: .pushBranch, sha: c) == .waiting(reason: "first push"))
        for line in ["Acme: your approval of push-branch at aaaaaaa, gone after the snapshot, is not carried over",
                     "Acme: your approval of push-branch at bbbbbbb, used after the snapshot, is not carried over"] {
            #expect(outcome.warnings.contains { $0.contains(line) }, "\(line): \(outcome.warnings)")
        }
        #expect(!outcome.warnings.contains { $0.contains("ddddddd") || $0.contains("ccccccc") }, "\(outcome.warnings)")
    }

    /// An unreadable live database: no approval of a GitHub action can be checked, so none is kept.
    @Test func unreadableLiveDatabaseKeepsNoApproval() throws {
        let env = try BackupEnv()
        let acme = try env.company("Acme")
        let item = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "t"))
        let ask = try env.store.filePRActionCard(companyId: acme.id, itemId: item.id, action: .openPR, sha: String(repeating: "e", count: 40),
                                                 reason: "tainted", digest: "d", card: PRActionCard(title: "open-pr t", summary: "tainted",
                                                                                       payload: AskPayload(details: "Action: open-pr")), now: Self.now)
        try env.store.ownerDecide(askId: ask.id, approve: true, owner: .test)
        let waiting = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "w"))
        let pendingCard = PRActionCard(title: "push-branch w", summary: "first push", payload: AskPayload(details: "Action: push-branch"))
        let pending = try env.store.filePRActionCard(companyId: acme.id, itemId: waiting.id, action: .pushBranch, sha: String(repeating: "f", count: 40),
                                                     reason: "first push", digest: "d", card: pendingCard, now: Self.now)
        let service = env.service()
        let snapshot = try service.snapshot(reason: .manual)
        try env.store.close()
        for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: env.paths.database.path + suffix) {
            try FileManager.default.removeItem(atPath: env.paths.database.path + suffix)
        }
        try Data(repeating: 0x5a, count: 8192).write(to: env.paths.database)
        _ = try service.restore(try service.planRestore(snapshot: snapshot))
        let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
        #expect(try restored.writer.read { db in try PRActionApproval.fetchCount(db) } == 0)
        // Asked again: the approved card does not count (a new card, its request id numbered), and the card still pending is
        // the owner's open card again (no second one).
        #expect(try restored.prActionCardState(companyId: acme.id, itemId: item.id, action: .openPR, sha: String(repeating: "e", count: 40)) == .none)
        let again = try restored.filePRActionCard(companyId: acme.id, itemId: item.id, action: .openPR, sha: String(repeating: "e", count: 40),
                                                  reason: "tainted", digest: "d", card: PRActionCard(title: "open-pr t", summary: "tainted",
                                                                                        payload: AskPayload(details: "Action: open-pr")), now: Self.now)
        #expect(again.id != ask.id && again.status == .pendingOwner)
        #expect(again.requestId == "pr-open-pr-\(item.id)-\(String(repeating: "e", count: 40))-2")
        // The card still pending lost its record: nothing says what it showed, so it is superseded and a fresh one is filed.
        let same = try restored.filePRActionCard(companyId: acme.id, itemId: waiting.id, action: .pushBranch, sha: String(repeating: "f", count: 40),
                                                 reason: "first push", digest: "d", card: pendingCard, now: Self.now)
        #expect(same.id != pending.id && same.status == .pendingOwner)
        #expect(try restored.ask(id: pending.id)?.status == .superseded)
        #expect(try restored.prActionCardState(companyId: acme.id, itemId: waiting.id, action: .pushBranch,
                                               sha: String(repeating: "f", count: 40)) == .waiting(reason: "first push"))
    }

    /// Fix round 2 (N1): a card still pending when a restore drops its record (an unreadable live database, or a record only the
    /// snapshot had) can answer nothing. Asked again — here after the item was renamed — the old card is superseded and a
    /// fresh one shows the new title; approving the old one is refused, so it runs nothing.
    @Test func stalePendingCardIsSupersededAfterARestore() throws {
        for unreadable in [true, false] {
            let env = try BackupEnv()
            let acme = try env.company("Acme")
            let item = try env.store.createWorkItem(companyId: acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Old title"))
            let sha = String(repeating: "a", count: 40)
            func card(_ title: String) -> PRActionCard {
                PRActionCard(title: "open-pr \(item.key)", summary: "open-pr asks",
                             payload: AskPayload(details: "Title (from the item: agent-influenced, untrusted): \(item.key): \(title)"))
            }
            let old = try env.store.filePRActionCard(companyId: acme.id, itemId: item.id, action: .openPR, sha: sha, reason: "open-pr asks",
                                                     digest: "digest-old", card: card("Old title"), now: Self.now)
            let service = env.service()
            let snapshot = try service.snapshot(reason: .manual)
            if unreadable {
                try env.store.close()
                for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: env.paths.database.path + suffix) {
                    try FileManager.default.removeItem(atPath: env.paths.database.path + suffix)
                }
                try Data(repeating: 0x5a, count: 8192).write(to: env.paths.database)
            } else {
                // Live, the card's record went (its landing moved to another commit): the snapshot alone has it.
                try env.store.writer.write { db in try env.store.voidPRActionCards(db, itemId: item.id, keepingSHA: nil, now: Self.now) }
                try env.store.close()
            }
            _ = try service.restore(try service.planRestore(snapshot: snapshot))
            let restored = try Store(path: env.paths.database.path, backupsDir: env.paths.backupsDir, migrations: .apply)
            #expect(try restored.ask(id: old.id)?.status == .pendingOwner, "the snapshot's card is back, pending")
            #expect(try restored.prActionCardState(companyId: acme.id, itemId: item.id, action: .openPR, sha: sha) == .none, "with no record")
            _ = try restored.updateWorkItem(id: item.id, by: .owner, patch: WorkItemPatch(title: "New title"))
            let fresh = try restored.filePRActionCard(companyId: acme.id, itemId: item.id, action: .openPR, sha: sha, reason: "open-pr asks",
                                                      digest: "digest-new", card: card("New title"), now: Self.now)
            #expect(fresh.id != old.id && fresh.status == .pendingOwner, "unreadable \(unreadable)")
            #expect(fresh.payload?.details?.contains("\(item.key): New title") == true)
            #expect(try restored.ask(id: old.id)?.status == .superseded)
            #expect(throws: WorkError.self) { try restored.ownerDecide(askId: old.id, approve: true, owner: .test) }
            let rows = try restored.writer.read { db in try PRActionApproval.fetchAll(db) }
            #expect(rows.map(\.askId) == [fresh.id] && rows.map(\.digest) == ["digest-new"] && rows.allSatisfy { $0.approvedAt == nil })
            try restored.ownerDecide(askId: fresh.id, approve: true, owner: .test)
            #expect(try restored.prActionCardState(companyId: acme.id, itemId: item.id, action: .openPR, sha: sha)
                    == .approved(askId: fresh.id, digest: "digest-new"))
        }
    }
}
