import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

@MainActor @Suite(.scratch) struct InboxModelTests {
    /// An FYI: the preset is Auto, an agent proposes, the internal approver approves, and the policy only tells the owner.
    func makeFYI(_ w: WorkWorld, title: String = "Rename the module") async throws -> Ask {
        await w.model.setAutonomy(.auto)
        let ask = try w.store.propose(companyId: w.company.id, by: .agent(w.eng.id), kind: .other, risk: .low, category: "general",
                                      title: title, summary: "tidy")
        let decided = try w.store.internalDecide(askId: ask.id, by: .agent(w.ceo.id), approve: true, note: "fine")
        #expect(decided.fyi && decided.status == .approved)
        await w.refresh()
        return decided
    }

    @Test func rowsPendingThenFYIThenRecent() async throws {
        let w = try await WorkWorld.make()
        let recent = try w.ask(title: "Recent one")
        await w.model.decide(askId: recent.id, approve: true)
        let pending = try w.ask(title: "Pending one")
        let fyi = try await makeFYI(w)
        let rows = w.model.inboxRows
        #expect(rows.map(\.section) == [.pending, .fyi, .recent])
        #expect(rows.map(\.title) == ["Pending one", "Rename the module", "Recent one"])
        #expect(rows.map(\.ref) == [pending.ref, fyi.ref, recent.ref])
        #expect(rows.map(\.canRescind) == [false, true, true])
        #expect(rows.map(\.isFYI) == [false, true, false])
        try #require(rows.count > 2)
        #expect(rows[0].canDecide && !rows[1].canDecide)
        #expect(rows[0].requester == "@eng-1")
        #expect(rows[2].decidedLine == "Approved by owner")
        #expect(w.model.inboxCount == 1)
    }

    /// Final wave B4, item 6: Inbox rows (and the deploy and human-task cards, which read the same map) show the owner-shown title
    /// (`WorkSnapshot.shownTitles`): gated against the stored values the app has loaded, held back while they aren't.
    @Test func inboxRowsShowTheGatedTitle() async throws {
        let w = try await WorkWorld.make()
        let value = "zq8-plain-" + "token-77"
        let hot = try w.ask(title: "Pay with \(value) now")
        let clean = try w.ask(title: "Pick a name")
        let vault = MemoryVault()
        try w.store.setSecret(companyId: w.company.id, name: "PAY_TOKEN", value: value, isTest: false, vault: vault)
        await w.refresh()
        let held = Dictionary(uniqueKeysWithValues: w.model.inboxRows.map { ($0.idText, $0.title) })
        #expect(held[hot.id] == Store.titleHeldText && held[clean.id] == Store.titleHeldText, "not loaded yet: \(held)")
        _ = try w.store.reloadRedactorIfNeeded(vault: vault)
        await w.refresh()
        let rows = Dictionary(uniqueKeysWithValues: w.model.inboxRows.map { ($0.idText, $0.title) })
        #expect(rows[hot.id] == FileRequestCard.withheld && rows[clean.id] == "Pick a name", "\(rows)")
        #expect(!rows.values.joined().contains(value))
        #expect(w.model.work.shownTitles[hot.id] == FileRequestCard.withheld)
    }

    @Test func decideFromApp() async throws {
        let w = try await WorkWorld.make()
        let yes = try w.ask(title: "Yes"), no = try w.ask(title: "No")
        let approved = await w.model.decide(askId: yes.id, approve: true, note: "go")
        let rejected = await w.model.decide(askId: no.id, approve: false, note: "not now")
        #expect(approved?.status == .approved && approved?.decidedBy == "owner" && approved?.ownerNote == "go")
        #expect(rejected?.status == .rejected)
        #expect(w.model.errorMessage == nil)
        #expect(w.model.work.inbox.isEmpty)
        #expect(w.model.work.recentDecided.map(\.id) == [yes.id])
        // A second decision on the same ask is refused with the store's reason.
        let again = await w.model.decide(askId: yes.id, approve: false)
        #expect(again == nil)
        #expect(w.model.errorMessage?.contains("already approved") == true)
    }

    /// A2: the app's Approve on Brahma's quarantine ask is the owner's accept: the recorded commit is merged into main.
    @Test func approvingTheQuarantineAskMergesTheRecordedCommit() async throws {
        let w = try await WorkWorld.make()
        let ws = URL(fileURLWithPath: w.company.workspacePath, isDirectory: true)
        let git = w.store.gitWorkspace(root: ws, companyId: w.company.id)
        let before = try #require(try w.store.company(id: w.company.id)?.mainCommit)
        try "the owner was here\n".write(to: ws.appending(path: "scratch.txt"), atomically: true, encoding: .utf8)
        try w.store.quarantineRoot(company: try #require(try w.store.company(id: w.company.id)), git: git, expectedMain: before, now: Date())
        await w.refresh()
        let ask = try #require(w.model.work.inbox.first { $0.title == Store.quarantineTitle })
        let row = try #require(w.model.inboxRows.first { $0.id.raw == ask.id })
        #expect(row.canDecide); #expect(row.approveLabel == "Merge into main")
        let decided = await w.model.decide(askId: ask.id, approve: true)
        #expect(w.model.errorMessage == nil, "\(w.model.errorMessage ?? "")")
        #expect(decided?.status == .approved)
        let head = try #require(try git.head(of: GitWorkspace.mainRef))
        #expect(head != before); #expect(try git.isAncestor(before, of: head))
        #expect(try w.store.company(id: w.company.id)?.mainCommit == head)
        #expect(try String(contentsOf: ws.appending(path: "scratch.txt"), encoding: .utf8) == "the owner was here\n")
    }

    /// Plan C P2 breaker fix B-3 (Ruling 26): the restore alert of a company with an uncleared restore epoch offers the owner's
    /// vouch; it calls `Store.vouchRestoredCommits` (the epoch and its rows cleared, an owner activity line). No other alert
    /// offers it, the action refuses any other ask, and once nothing is left to clear the restore alert no longer offers it.
    @Test func restoreAlertOffersTheRestoreVouch() async throws {
        let w = try await WorkWorld.make()
        let sha = String(repeating: "f6", count: 20)
        let company = w.company
        try await w.store.writer.write { db in
            try RestoreEpoch(id: "epoch-app", companyId: company.id, mainCommit: nil, listed: false,
                             source: RestoreCarry.unreadableCommitTaintSource, createdAt: Date(), clearedBy: nil, clearedAt: nil).insert(db)
            try db.execute(sql: "INSERT INTO taintedCommit (companyId, sha, source, createdAt, restoreEpoch) VALUES (?, ?, ?, ?, 'epoch-app')",
                           arguments: [company.id, sha, RestoreCarry.unreadableCommitTaintSource, Date()])
            try RestoreCarry.raiseRestoreAlert(db, snapshot: "snap.sqlite", summary: "nothing you had turned off was rolled back", now: Date())
            try Store.fileEngineAlert(db, company: company, reason: "other-alert",
                                      text: "something else", now: Date())
        }
        await w.refresh()
        let alert = try #require(w.model.inboxRows.first { $0.kind == .engineAlert && $0.title.contains("was restored from") })
        let other = try #require(w.model.inboxRows.first { $0.kind == .engineAlert && $0.title.contains("something else") })
        #expect(alert.canVouchRestore, "the restore alert does not offer the vouch")
        #expect(!other.canVouchRestore)
        #expect(alert.restoreEpochIds == ["epoch-app"])
        // Ruling 28: an epoch that opens after the row was read is not the row's: the row's vouch leaves it open.
        try await w.store.writer.write { db in
            try RestoreEpoch(id: "epoch-later", companyId: company.id, mainCommit: nil, listed: false,
                             source: RestoreCarry.unreadableCommitTaintSource, createdAt: Date(), clearedBy: nil, clearedAt: nil).insert(db)
        }
        // Another ask: refused, nothing cleared.
        await w.model.vouchRestoredCommits(askId: other.id.raw, epochIds: alert.restoreEpochIds)
        #expect(w.model.errorMessage != nil)
        #expect(try w.store.refTaint(WorkRef(kind: .commit, id: sha), companyId: w.company.id).tainted)
        w.model.errorMessage = nil
        await w.model.vouchRestoredCommits(askId: alert.id.raw, epochIds: alert.restoreEpochIds)
        #expect(w.model.errorMessage == nil, "\(w.model.errorMessage ?? "")")
        #expect(try await w.store.writer.read { db in
            try String.fetchOne(db, sql: "SELECT clearedBy FROM restoreEpoch WHERE id = 'epoch-later'")
        } == nil, "the row's vouch cleared an epoch it never showed")
        // The refreshed row shows the later epoch; its vouch clears that one.
        await w.refresh()
        let refreshed = try #require(w.model.inboxRows.first { $0.id == alert.id })
        #expect(refreshed.restoreEpochIds == ["epoch-later"] && refreshed.canVouchRestore)
        await w.model.vouchRestoredCommits(askId: alert.id.raw, epochIds: refreshed.restoreEpochIds)
        let (epoch, commit) = try await w.store.writer.read { db in
            (try String.fetchOne(db, sql: "SELECT clearedBy FROM restoreEpoch WHERE id = 'epoch-app'"),
             try String.fetchOne(db, sql: "SELECT clearedBy FROM taintedCommit WHERE companyId = ? AND sha = ?", arguments: [company.id, sha]))
        }
        #expect(epoch == "owner" && commit == "owner")
        #expect(try !w.store.refTaint(WorkRef(kind: .commit, id: sha), companyId: w.company.id).tainted)
        let lines = try await w.store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT text FROM activityEvent WHERE companyId = ? AND kind = 'access'", arguments: [company.id])
        }
        #expect(lines.contains { $0.contains("Owner vouched for the commits a restore could not place") })
        let after = try #require(w.model.inboxRows.first { $0.id == alert.id })
        #expect(!after.canVouchRestore, "the vouch is still offered with nothing left to clear")
    }

    /// C2b fix round 5 (Ruling 38, R5-3): the alert the gate raises for a file it refused for its structure offers the
    /// owner's vouch for that exact file (`AppModel.vouchFile`, the same path as `brahma vouch file`): the refused bytes are
    /// vouched, an owner activity line is written, the alert is closed, and the gate then passes the same bytes. No other
    /// alert offers it, and the action refuses any other ask.
    @Test func fileRefusalAlertOffersTheFileVouch() async throws {
        let w = try await WorkWorld.make()
        let store = w.store, company = w.company
        let pdf = Data("%PDF-1.7 flagged in the app".utf8)
        func check() throws -> ScanVerdict {
            try SecretGate.check(pdf, ext: "pdf", canonical: "docs/app.pdf", archives: FlaggedPDFReader(), knownValues: [], store: store,
                                 companyId: company.id)
        }
        #expect(throws: WorkError.self) { try check() }
        try await w.store.writer.write { db in
            try Store.fileEngineAlert(db, company: company, reason: "other-alert", text: "something else", now: Date())
        }
        await w.refresh()
        let alert = try #require(w.model.inboxRows.first { $0.kind == .engineAlert && $0.title.contains("docs/app.pdf") })
        let other = try #require(w.model.inboxRows.first { $0.kind == .engineAlert && $0.title.contains("something else") })
        #expect(alert.canVouchFile, "the structure refusal alert does not offer the vouch")
        #expect(!other.canVouchFile)
        await w.model.vouchFile(askId: other.id)
        #expect(w.model.errorMessage != nil)
        #expect(throws: WorkError.self) { try check() }
        w.model.errorMessage = nil
        await w.model.vouchFile(askId: alert.id)
        #expect(w.model.errorMessage == nil, "\(w.model.errorMessage ?? "")")
        // C2b-carry (c): the vouched PDF is served as its flattened copy (the original never passes as it is).
        #expect(throws: WorkError.self) { try check() }
        let served = try store.gatedBytes(pdf, ext: "pdf", canonical: "docs/app.pdf", companyId: company.id, archives: FlaggedPDFReader(),
                                          knownValues: [], paths: w.paths)
        #expect(served.isFlattenedCopy && served.verdict == .clean && served.data.starts(with: FlaggedPDFReader.copyMark))
        let lines = try await w.store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT text FROM activityEvent WHERE companyId = ? AND kind = 'access'", arguments: [company.id])
        }
        #expect(lines.contains { $0.contains("Owner vouched for docs/app.pdf") }, "\(lines)")
        #expect(!(w.model.inboxRows.first { $0.id == alert.id }?.canVouchFile ?? false), "the vouch is still offered once done")
    }

    /// C2b-carry (b): the Inbox action for a file whose shown name collides with another refused file's (here B is named
    /// exactly as A's refusal shows A) vouches nothing without the owner's explicit confirmation.
    @Test func collidingFileVouchNeedsConfirmation() async throws {
        let w = try await WorkWorld.make()
        let store = w.store, company = w.company
        let nameA = "docs/" + String(repeating: "a", count: 260) + "-one.pdf"
        let nameB = SecretGate.shown(nameA, knownValues: [])
        let a = Data("%PDF-1.7 file A in the app".utf8), b = Data("%PDF-1.7 file B in the app".utf8)
        for (name, data) in [(nameA, a), (nameB, b)] {
            #expect(throws: WorkError.self) {
                try SecretGate.check(data, ext: "pdf", canonical: name, archives: FlaggedPDFReader(), knownValues: [], store: store,
                                     companyId: company.id)
            }
        }
        await w.refresh()
        let alertA = try #require(w.model.inboxRows.first { $0.kind == .engineAlert && $0.summary.contains(SHA256.hex(a)) })
        func vouched() async throws -> [String] {
            try await store.writer.read { db in
                try String.fetchAll(db, sql: "SELECT sha256 FROM fileVouch WHERE companyId = ? AND vouchedAt IS NOT NULL", arguments: [company.id])
            }
        }
        #expect(alertA.canVouchFile)
        await w.model.vouchFile(askId: alertA.id)
        #expect(w.model.errorMessage != nil, "a colliding file was vouched without confirmation")
        #expect(try await vouched().isEmpty)
        // The row shows both files side by side (this alert's first) and asks for confirmation; confirmed, it vouches A only.
        #expect(alertA.fileVouchNeedsConfirmation)
        #expect(alertA.fileVouchSides.map(\.sha256) == [SHA256.hex(a), SHA256.hex(b)], "\(alertA.fileVouchSides)")
        #expect(alertA.fileVouchSides.map(\.id.raw) == [Store.canonicalHash(nameA), Store.canonicalHash(nameB)])
        #expect(alertA.fileVouchSides.first?.isThisAlert == true && alertA.fileVouchSides.last?.isThisAlert == false)
        w.model.errorMessage = nil
        await w.model.vouchFile(askId: alertA.id, acknowledgeAmbiguity: true)
        #expect(w.model.errorMessage == nil, "\(w.model.errorMessage ?? "")")
        #expect(try await vouched() == [SHA256.hex(a)])
        // A file with no collision needs no confirmation.
        let plain = Data("%PDF-1.7 a plain file".utf8)
        #expect(throws: WorkError.self) {
            try SecretGate.check(plain, ext: "pdf", canonical: "docs/plain.pdf", archives: FlaggedPDFReader(), knownValues: [], store: store,
                                 companyId: company.id)
        }
        await w.refresh()
        let plainAlert = try #require(w.model.inboxRows.first { $0.kind == .engineAlert && $0.summary.contains(SHA256.hex(plain)) })
        #expect(plainAlert.canVouchFile && !plainAlert.fileVouchNeedsConfirmation)
    }

    @Test func changedDocumentRequiresAck() async throws {
        let w = try await WorkWorld.make()
        try w.writeDoc("docs/prd.md", "# Plan\n\nOriginal.")
        let ask = try w.ask(.prd, title: "The PRD", category: nil, risk: nil, payload: AskPayload(documentPath: "docs/prd.md"))
        await w.refresh()
        #expect(w.model.inboxRows.first?.documentChanged == false)
        #expect(w.model.inboxRows.first?.documentPath == "docs/prd.md")
        try w.writeDoc("docs/prd.md", "# Plan\n\nQuietly rewritten.")
        await w.refresh()
        #expect(w.model.inboxRows.first?.documentChanged == true)
        let refused = await w.model.decide(askId: ask.id, approve: true)
        #expect(refused == nil)
        #expect(w.model.errorMessage?.contains("changed since it was proposed") == true)
        #expect(try w.store.ask(id: ask.id)?.status == .pendingOwner)
        w.model.errorMessage = nil
        let ok = await w.model.decide(askId: ask.id, approve: true, acknowledgeChange: true)
        #expect(ok?.status == .approved)
    }

    @Test func rescindFromApp() async throws {
        let w = try await WorkWorld.make()
        let ask = try w.ask()
        await w.model.decide(askId: ask.id, approve: true)
        #expect(w.model.inboxRows.first?.canRescind == true)
        let rescinded = await w.model.rescind(askId: ask.id, note: "changed my mind")
        #expect(rescinded?.status == .rescinded)
        #expect(w.model.inboxRows.isEmpty)
        // Only approved asks can be rescinded.
        #expect(await w.model.rescind(askId: ask.id) == nil)
        #expect(w.model.errorMessage?.contains("already rescinded") == true)
    }

    @Test func answerFromApp() async throws {
        let w = try await WorkWorld.make()
        let q = try w.store.requestFromOwner(companyId: w.company.id, by: .agent(w.eng.id), title: "Which database?",
                                             question: "Postgres or SQLite?")
        await w.refresh()
        let row = try #require(w.model.inboxRows.first)
        #expect(row.canAnswer && !row.canDecide && row.question == "Postgres or SQLite?" && row.kindTitle == "Question")
        let answered = await w.model.answer(askId: q.id, text: "SQLite")
        #expect(answered?.status == .answered && answered?.ownerAnswer == "SQLite")
        #expect(w.model.work.inbox.isEmpty)
        // A decision cannot be answered.
        let decision = try w.ask()
        #expect(await w.model.answer(askId: decision.id, text: "x") == nil)
        #expect(w.model.errorMessage?.contains("not a question") == true)
    }

    @Test func acknowledgeClearsFYI() async throws {
        let w = try await WorkWorld.make()
        let fyi = try await makeFYI(w)
        #expect(w.model.work.fyi.map(\.id) == [fyi.id])
        let acked = await w.model.acknowledge(askId: fyi.id)
        #expect(acked?.acknowledgedAt != nil)
        #expect(w.model.work.fyi.isEmpty)
        // An engine alert is acknowledged the same way and then counts as answered.
        try EngineAlerts.raise(store: w.store, text: "Claude Code is logged out.", now: Date(), reason: "account",
                               scope: HoldReason.account.alertScope)
        await w.refresh()
        let alert = try #require(w.model.inboxRows.first { $0.kind == .engineAlert })
        #expect(alert.canAcknowledge && !alert.canDecide && alert.requester == "Brahma")
        let done = await w.model.acknowledge(askId: alert.id)
        #expect(done?.status == .answered)
    }

    @Test func reservedRowsMarked() async throws {
        let w = try await WorkWorld.make()
        try w.ask(.other, title: "Pay the vendor", category: "money")
        try w.ask(.other, title: "Rename a thing", category: "general")
        try w.ask(.deploy, title: "Ship it", category: nil)
        await w.refresh()
        let rows = Dictionary(uniqueKeysWithValues: w.model.inboxRows.map { ($0.title, $0) })
        #expect(rows["Pay the vendor"]?.isReserved == true && rows["Pay the vendor"]?.categoryLabel == "Money")
        #expect(rows["Rename a thing"]?.isReserved == false)
        #expect(rows["Ship it"]?.isReserved == true && rows["Ship it"]?.kindTitle == "Deploy")
        #expect(rows["Pay the vendor"]?.riskLabel == "High risk")
    }

    @Test func decisionBriefFieldsSurface() async throws {
        let w = try await WorkWorld.make()
        let brief = AskPayload(question: nil, details: "Long form details", options: [
            AskOption(label: "Postgres", pros: "scales", cons: "ops", effort: "2d", risk: "low"),
            AskOption(label: "SQLite", pros: "simple", cons: "limits", effort: "1d", risk: "low"),
        ], recommendation: "SQLite", stakes: "Data layer for a year", reversible: .oneWay, proposal: "Adopt SQLite")
        try w.ask(.architecture, title: "Storage", category: nil, risk: .medium, payload: brief)
        await w.refresh()
        let row = try #require(w.model.inboxRows.first)
        #expect(row.options.map(\.label) == ["Postgres", "SQLite"])
        #expect(row.recommendation == "SQLite" && row.stakes == "Data layer for a year" && row.proposal == "Adopt SQLite")
        #expect(row.reversibleLabel == "One way: can't be undone" && row.details == "Long form details")
        #expect(row.kindTitle == "Architecture" || row.kindTitle == "Brief & architecture")
    }

    @Test func boostCardAndPlanTierAlert() async throws {
        let w = try await WorkWorld.make()
        let item = try w.item("Payment migration")
        try w.store.propose(companyId: w.company.id, by: .agent(w.eng.id), kind: .boost, risk: .medium, title: "ENG wants an Ultra run",
                            summary: "4 failed checks", payload: AskPayload(options: [
                                AskOption(label: "Run Ultra once"), AskOption(label: "Thorough instead"), AskOption(label: "No, keep going"),
                            ], recommendation: "Thorough instead"), itemId: item.id, viaOwner: true)
        // The CLI reports a Pro plan while Brahma is set to Max 5x.
        try w.store.saveProbe(DoctorReport(cliVersion: "2.1.306", items: [DoctorItem(name: "probe", status: .pass, detail: "ok")],
                                           checkedAt: Date(), reportedSubscription: "pro"))
        await w.refresh()
        let row = try #require(w.model.inboxRows.first)
        #expect(row.kind == .boost && row.kindTitle == "Mode boost" && row.canDecide && !row.isReserved)
        #expect(row.options.count == 3 && row.recommendation == "Thorough instead")
        #expect(w.model.planMismatchAlert == "Claude reports a Pro plan, but Brahma is set to Max 5x. Brahma keeps the lower plan's limits "
                + "until you confirm your plan in Settings.")
        try w.store.setPlanTier(.pro)
        await w.refresh()
        #expect(w.model.planMismatchAlert == nil)
    }

    @Test func setAutonomyKeepsFreshFields() async throws {
        let w = try await WorkWorld.make()
        // Another process (the CLI) changes the mode after the app's last snapshot.
        let other = try Store(path: w.paths.database.path, migrations: .apply)
        try other.updateCompany(id: w.company.id) { $0.usageMode = .max; $0.priorityWeight = 7 }
        #expect(w.model.selectedCompany?.company.usageMode == .balanced)
        await w.model.setAutonomy(.auto)
        let stored = try #require(try w.store.company(id: w.company.id))
        #expect(stored.autonomy == .auto && stored.usageMode == .max && stored.priorityWeight == 7)
        #expect(w.model.autonomy == .auto)
    }

    /// Final cross-lane review, low 2: on an ask that carries taint, the internal approver's note is shown with the engine's
    /// words saying it was written after reading outside content (a relay-exempt approver may have written it); a clean ask's
    /// note, or a tainted ask's empty one, is shown as before.
    @Test func approversNoteOnATaintedAskSaysItFollowedOutsideContent() async throws {
        let w = try await WorkWorld.make()
        func filed(_ title: String) throws -> Ask {
            try w.store.propose(companyId: w.company.id, by: .agent(w.eng.id), kind: .other, risk: .high, category: "general",
                                title: title, summary: "why")
        }
        let tainted = try filed("Tainted"), clean = try filed("Clean"), silent = try filed("Silent")
        for a in [tainted, clean, silent] {
            let approver = try #require(a.internalApproverId)
            try w.store.internalDecide(askId: a.id, by: .agent(approver), approve: true, note: a.id == silent.id ? "" : "looks fine")
        }
        try await w.store.writer.write { db in
            try db.execute(sql: "UPDATE ask SET taintedOrigin = 1 WHERE id IN (?, ?)", arguments: [tainted.id, silent.id])
        }
        await w.refresh()
        let rows = InboxRows.make(w.model.work, handles: w.model.handles)
        func line(_ a: Ask) throws -> String { try #require(rows.first { $0.id.raw == a.id }).internalLine }
        let who = "@" + (w.model.handles[try #require(tainted.internalApproverId)] ?? "?")
        #expect(try line(tainted) == "Reviewed by \(who) (written after reading outside content): looks fine")
        #expect(try line(clean) == "Approved by \(who): looks fine")
        #expect(try line(silent) == "Reviewed by \(who)")
    }

    @Test func badgeIncludesInbox() async throws {
        let w = try await WorkWorld.make()
        try w.ask(title: "One"); try w.ask(title: "Two")
        await w.refresh()
        let summary = try #require(w.model.selectedCompany)
        #expect(summary.inboxCount == 2)
        #expect(summary.badge == summary.unread + summary.waitingOnOwner + 2)
    }
}

/// A PDF reader whose helper found a structural anomaly and read nothing more (`UnverifiedPDF` with no parts).
struct FlaggedPDFReader: ArchiveReader {
    func members(of data: Data, wanted: @Sendable (String) -> Bool, limits: ArchiveLimits) throws -> [(name: String, data: Data)] {
        throw ArchiveReadError.refused("no archives here")
    }

    static let copyMark = Data("%PDF-1.3 flattened in the app ".utf8)

    func pdfParts(of data: Data, maxBytes: Int, timeout: Duration) throws -> [PDFPart] {
        if data.starts(with: Self.copyMark) { return [PDFPart(kind: .pageText, data: Data("hello".utf8))] }
        throw UnverifiedPDF(parts: [])
    }

    /// C2b-carry (c): a stand-in flattened copy, which it then reads as a verified PDF.
    func flattenPDF(of data: Data, maxBytes: Int, timeout: Duration) throws -> Data { Self.copyMark + Data(SHA256.hex(data).utf8) }
}
