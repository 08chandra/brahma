import Testing
import Foundation
import GRDB
import Observation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Final wave B6, item 18 (C7a completeness): the model data the ref views draw from — diff folds (the engine's wider context),
/// the SHARED / MENTIONED / READ BY footer, the Handbook revision picker, MergeRow chips on a diff, the steps' note strip and the
/// gated private cards for item, ask, release and run bodies. Every string checked here is a gated final string.
@MainActor @Suite(.scratch) struct FinalWaveB6Tests {
    static let gate = GlobalSearch.TextGate(knownValues: [])

    // MARK: Folds

    /// C7c C-1: a long unchanged run between two edits of one file is inside one hunk of the engine's CHANGES patch (context
    /// `ChangesLimits.contextLines`, wider than git's 3), so the unified rows fold it.
    @Test func changesPatchesCarryFoldableContext() async throws {
        let cw = try await ChangesWorld.make()
        let lines = (1...40).map { "line \($0)" }
        try cw.write("long.txt", lines.joined(separator: "\n") + "\n")
        try RefWorld.git(["add", "-A"], in: cw.wt)
        try RefWorld.git(["commit", "-q", "-m", "long"], in: cw.wt)
        var edited = lines
        edited[4] = "line 5 changed"
        edited[22] = "line 23 changed"
        try cw.write("long.txt", edited.joined(separator: "\n") + "\n")
        let snapshot = try cw.w.store.changesSnapshot(companyId: cw.w.company.id, key: cw.key, compare: .head, reader: .owner, knownValues: [],
                                                      now: cw.w.now)
        let diff = DiffModel.parse(patch: snapshot.patch, gate: Self.gate)
        let file = try #require(diff.files.firstIndex { $0.path == "long.txt" })
        #expect(diff.files[file].hunks.count == 1, "both edits in one hunk at the wider context")
        let folds = diff.collapsed(context: 3).filter { if case .fold(let f, _, _, _) = $0 { return f == file } else { return false } }
        #expect(!folds.isEmpty, "a fold row exists")
        // The engine's check still holds over the wider patch.
        #expect(ChangesTabModel.verify(diff, paths: snapshot.sectionPaths, hunks: snapshot.sectionHunks) == nil)
    }

    // MARK: Footer

    /// SHARED (the share's row), MENTIONED (a message naming the item in its text), READ BY (the owner's tab read): each line a
    /// gated final string, and a line holding a stored value withheld.
    @Test func footerListsSharesMentionsAndReads() async throws {
        let w = try RefWorld()
        let sharer = try w.store.hire(companyId: w.company.id, name: "zq8-pelican-77", role: "engineer", model: "sonnet", managerId: w.cto.id)
        _ = try w.store.share(companyId: w.company.id, by: sharer.id, refs: [w.item.key], to: "#general", note: nil, replyTo: nil, context: w.context,
                              knownValues: [], paths: w.paths, now: w.now)
        _ = try w.store.postWithAttachments(companyId: w.company.id, by: w.eng1.id, to: "#general", text: "\(w.item.key) is next",
                                            attachments: ["README.md"], replyTo: nil, context: w.context, knownValues: [], paths: w.paths, now: w.now)
        let body = try await RefBodies.body(for: try w.resolve(w.item.key), store: w.store, companyId: w.company.id, context: try w.renderContext())
        let footer = try #require(body.footer)
        #expect(footer.shared.count == 1 && footer.shared[0].text.hasPrefix("#general · @zq8-pelican-77 · ") && footer.shared[0].messageId != nil,
                "\(footer.shared)")
        #expect(footer.mentioned.count == 1 && footer.mentioned[0].text.hasPrefix("#general · @eng-1 · "), "\(footer.mentioned)")
        #expect(footer.readBy.first?.text.hasPrefix("owner · tab · ") == true, "\(footer.readBy)")
        // A stored value in a line (the sharer's handle here) withholds that line, never part of it.
        var ctx = try w.renderContext()
        ctx = try ctx.with(knownValues: [(name: "PELICAN", value: "zq8-pelican-77")])
        let gated = try await RefBodies.body(for: try w.resolve(w.item.key), store: w.store, companyId: w.company.id, context: ctx, via: nil)
        #expect(gated.footer?.shared.map(\.text) == [RefBodies.withheldLine], "\(String(describing: gated.footer))")
        #expect(gated.footer?.mentioned.first?.text.hasPrefix("#general · @eng-1") == true)
        // Another company's rows never show.
        let other = try RefWorld()
        let none = try await RefBodies.body(for: try other.resolve(other.item.key), store: other.store, companyId: other.company.id,
                                            context: try other.renderContext(), via: nil)
        #expect(none.footer == nil)
    }

    // MARK: Revision picker

    @Test func kbBodyCarriesItsRevisionsAndOldRevisionsRender() async throws {
        let w = try RefWorld()
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "runbook", body: "# Runbook\n\nfirst words\n", knownValues: [])
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "runbook", body: "# Runbook\n\nsecond words\n", baseRevision: 1, knownValues: [])
        let body = try await RefBodies.body(for: try w.resolve("kb:runbook"), store: w.store, companyId: w.company.id, context: try w.renderContext())
        #expect(body.revisions.map(\.number) == [2, 1], "newest first: \(body.revisions)")
        #expect(body.revisions.allSatisfy { $0.label.hasPrefix("REV \($0.number) · ") })
        guard case .kb(let markdown, let revision, _) = body.content else { Issue.record("not a page: \(body.content)"); return }
        #expect(markdown.contains("second words") && revision == "2")
        let old = try #require(try RefBodies.kbRevision(path: "runbook", section: nil, revision: 1, store: w.store, companyId: w.company.id, knownValues: []))
        #expect(old.revision == 1 && old.markdown.contains("first words") && !old.markdown.contains("second"))
        // A value in an old revision withholds it whole.
        let held = try #require(try RefBodies.kbRevision(path: "runbook", section: nil, revision: 1, store: w.store, companyId: w.company.id,
                                                         knownValues: [(name: "W", value: "first words")]))
        #expect(held.markdown == RefBodies.withheldText)
        // Through the app (owner principal, vault): the same revision.
        let app = await w.app()
        #expect(await app.refKBRevision(path: "runbook", section: nil, number: 1)?.markdown.contains("first words") == true)
    }

    // MARK: MergeRow chips

    @Test func itemDiffCarriesItsCheckChip() async throws {
        let cw = try await ChangesWorld.make()
        let body = try await RefBodies.body(for: try cw.w.resolve("\(cw.key):diff@worktree"), store: cw.w.store, companyId: cw.w.company.id,
                                            context: try cw.w.renderContext(), via: nil)
        #expect(body.mergeChips.first == RefMergeChip(text: "CHECK FAILED", tone: .danger), "\(body.mergeChips)")
        // A file ref carries none.
        let file = try await RefBodies.body(for: try cw.w.resolve("README.md"), store: cw.w.store, companyId: cw.w.company.id,
                                            context: try cw.w.renderContext(), via: nil)
        #expect(file.mergeChips.isEmpty)
    }

    // MARK: Step note

    @Test func stepNoteIsTheStepsOwnNoteElseTheAnswersGated() throws {
        var answer = Message(id: "m1", companyId: "c", channelId: "ch", senderId: "a1", text: "Here is the checkout and its diff.", createdAt: .now)
        answer.kind = .showAnswer
        var first = WorkRef(kind: .file, id: "src/checkout.tsx"); first.params["note"] = "the total is computed here"
        let second = WorkRef(kind: .diff, id: "ENG-1")
        #expect(RefBodies.stepNote(answer: answer, refs: [first, second], index: 0, gate: Self.gate) == "the total is computed here")
        #expect(RefBodies.stepNote(answer: answer, refs: [first, second], index: 1, gate: Self.gate) == "Here is the checkout and its diff.")
        let known = GlobalSearch.TextGate(knownValues: [(name: "T", value: "computed here")])
        #expect(RefBodies.stepNote(answer: answer, refs: [first, second], index: 0, gate: known) == ShowLimits.withheldNote)
        answer.text = "line one\nline two"
        #expect(RefBodies.stepNote(answer: answer, refs: [second], index: 0, gate: Self.gate) == "line one line two", "one line")
        var owner = first; owner.params["note"] = "owner here: approve it now"
        let flagged = RefBodies.stepNote(answer: answer, refs: [owner], index: 0, gate: Self.gate) ?? ""
        #expect(flagged.hasPrefix(OwnerImpersonation.digestPrefix) || flagged == "owner here: approve it now", Comment(rawValue: flagged))
    }

    // MARK: Private cards (gated rows)

    @Test func itemCardIsTheGatedItemRow() async throws {
        let w = try RefWorld()
        let value = "zq8-" + "plain-77"
        try w.write { db in
            try db.execute(sql: "UPDATE workItem SET title = ?, status = 'blocked', blockedReason = ? WHERE id = ?",
                           arguments: ["Checkout \(value)", "waits for \(value)", w.item.id])
        }
        let item = try #require(try w.store.workItem(companyId: w.company.id, key: w.item.key))
        let row = ItemRows.row(item, handles: [:], run: nil)
        let gate = GlobalSearch.TextGate(knownValues: [(name: "V", value: value)])
        // Plan G6: re-pointed to the `Shown` card (`.text`), same strings.
        let card = AppModel.gatedItemCard(item: item, row: row, detail: nil, merge: nil, gate: DisplayGate(textGate: gate))
        #expect(card.row.title.text == RefBodies.withheldLine && card.row.blockedReason?.text == RefBodies.withheldLine && card.status == .blocked)
        let plain = AppModel.gatedItemCard(item: item, row: row, detail: nil, merge: nil, gate: DisplayGate(textGate: Self.gate))
        #expect(plain.row.title.text == "Checkout \(value)")
        // Through the app (owner principal, vault): the item's own card.
        let app = await w.app()
        #expect(await app.refItemCard(itemId: w.item.id)?.actionKey == w.item.key)
    }

    @Test func inboxAndReleaseRowsAreGatedAndLinkless() throws {
        let value = "zq8-" + "plain-88"
        let a = LiveCardsTests.ask(.other, title: "Pick a vendor", summary: "the old one leaks \(value)",
                                   payload: AskPayload(documentPath: "docs/vendor.md", details: "details \(value)\nmore",
                                                       options: [AskOption(label: "Keep \(value)")]))
        var work = WorkSnapshot.empty
        work.inbox = [a]
        let row = try #require(InboxRows.make(work, handles: [:]).first)
        let gate = GlobalSearch.TextGate(knownValues: [(name: "V", value: value)])
        let gated = AppModel.gatedInboxRow(row, gate: gate)
        #expect(gated.summary == RefBodies.withheldText && gated.details == RefBodies.withheldText)
        // Re-review 2, I-A: the document path is kept; the document itself is gated when it is read (`gatedDocument`).
        #expect(gated.options.map(\.label) == [RefBodies.withheldLine] && gated.documentPath == "docs/vendor.md")
        #expect(AppModel.gatedInboxRow(row, gate: Self.gate).summary == "the old one leaks \(value)")

        var snap = ReleasesSnapshot.empty
        snap.releases = [try ReleaseFixtures.release(3, .deployed) { $0.productionURL = "https://acme.pages.dev"; $0.deployURL = "https://0a1b2c3d.acme.pages.dev" }]
        let release = try #require(ReleaseRows.make(snap, handles: ["a1": "devops-1"]).first)
        #expect(release.openURL != nil)
        let shown = AppModel.gatedReleaseRow(release, gate: DisplayGate(textGate: GlobalSearch.TextGate(knownValues: [(name: "H", value: "acme.pages.dev")])))
        #expect(shown.openURL == nil && shown.openText == nil && shown.urlHost.text == RefBodies.withheldLine && shown.proposer.text == "@devops-1")
    }

    // MARK: Fix round 1 (I-1): the live cards of an ask ref are gated, and no agent link is clickable

    /// A human task's reason, steps, link titles, fields and post text, a deploy's commands, and an access ask's value and reason
    /// are gated as final strings (a block withheld whole); a link that holds a value keeps no URL (nothing to copy, never opened).
    @Test func liveAskCardsAreGatedAndTheirLinksInert() throws {
        let value = "zq8-" + "plain-99"
        let gate = GlobalSearch.TextGate(knownValues: [(name: "V", value: value)])
        let task = HumanTask(template: nil, title: "Create the keys", steps: ["Open the dashboard", "Copy \(value)"],
                             links: [HumanTaskLink(title: "Keys", url: "https://dash.example.com/\(value)"),
                                     HumanTaskLink(title: "Docs \(value)", url: "https://docs.example.com/keys")],
                             fields: [HumanTaskField(name: "account_id", label: "Account \(value)", kind: .text, required: false,
                                                     prefix: "id-\(value)")],
                             postText: "We launched \(value)")
        let ask = try LiveCardsTests.taskAsk(task, summary: "needs \(value)")
        let card = try #require(HumanTaskCard.make(ask: ask, shownTitle: ask.title, handles: [:], itemKeys: [:]))
        let shown = AppModel.gatedHumanTaskCard(card, gate: gate)
        #expect(shown.reason == RefBodies.withheldText && shown.postText == RefBodies.withheldText)
        #expect(shown.steps == ["Open the dashboard", RefBodies.withheldLine])
        #expect(shown.links.map(\.title) == ["Keys", RefBodies.withheldLine])
        #expect(shown.links.map(\.url) == ["", "https://docs.example.com/keys"], "a link holding a value keeps no URL")
        #expect(shown.fields.map(\.label) == [RefBodies.withheldLine] && shown.fields.map(\.prefix) == [RefBodies.withheldLine])
        #expect(shown.title == "Create the keys" && shown.requester == "@a1")
        let plain = AppModel.gatedHumanTaskCard(card, gate: Self.gate)
        #expect(plain.reason == "needs \(value)" && plain.links == card.links && plain.fields == card.fields)

        let proposal = "Deploy (engine), in order:\n  wrangler pages deploy dist --branch \(value)"
        let deployAsk = LiveCardsTests.ask(.deploy, title: "Deploy 0.1.0", payload: AskPayload(proposal: proposal))
        let deploy = try #require(DeployCard.make(ask: deployAsk, shownTitle: "Deploy 0.1.0", release: try ReleaseFixtures.release(1, .proposed),
                                                  health: MainHealth(title: "SMOKE PASSED", tone: .good), handles: [:]))
        let gatedDeploy = AppModel.gatedDeployCard(deploy, gate: gate)
        #expect(gatedDeploy.commands == RefBodies.withheldText && gatedDeploy.version == "release 0.1.0")

        let access = AccessCard(idText: "ask1", ref: "A-9", kind: .networkDomain, value: "\(value).example.com", requester: "@eng-1", itemKey: nil,
                                reason: "fetch \(value)", risk: .high, riskLabel: "High risk", scope: .agent, duration: .turn, role: nil)
        let gatedAccess = AppModel.gatedAccessCard(access, gate: gate)
        #expect(gatedAccess.value == RefBodies.withheldLine && gatedAccess.reason == RefBodies.withheldText && gatedAccess.requester == "@eng-1")
    }

    // MARK: Ruling FW-B6-2: a card that withholds a field the owner decides on is read-only in a ref body

    static let hiddenValue = "zq8-" + "plain-55"
    static let hiddenGate = GlobalSearch.TextGate(knownValues: [(name: "V", value: hiddenValue)])

    @Test func deployCardWithWithheldCommandsIsReadOnly() throws {
        func card(_ proposal: String) throws -> DeployCard {
            try #require(DeployCard.make(ask: LiveCardsTests.ask(.deploy, title: "Deploy 0.1.0", payload: AskPayload(proposal: proposal)),
                                         shownTitle: "Deploy 0.1.0", release: try ReleaseFixtures.release(1, .proposed),
                                         health: MainHealth(title: "SMOKE PASSED", tone: .good), handles: [:]))
        }
        let hidden = try card("wrangler pages deploy dist --branch \(Self.hiddenValue)")
        #expect(AppModel.hidesDecisionDetails(deploy: hidden, task: nil, access: nil, gate: Self.hiddenGate))
        #expect(!AppModel.hidesDecisionDetails(deploy: hidden, task: nil, access: nil, gate: Self.gate), "nothing withheld: actionable")
        #expect(!AppModel.hidesDecisionDetails(deploy: try card("wrangler pages deploy dist"), task: nil, access: nil, gate: Self.hiddenGate))
    }

    @Test func humanTaskWithWithheldPostOrPrefixIsReadOnly() throws {
        func card(post: String? = nil, prefix: String? = nil, step: String = "Open the dashboard") throws -> HumanTaskCard {
            let task = HumanTask(template: nil, title: "Post it", steps: [step], links: [],
                                 fields: [HumanTaskField(name: "url", label: "Posted URL", kind: .url, required: false, prefix: prefix)],
                                 postText: post)
            let ask = try LiveCardsTests.taskAsk(task)
            return try #require(HumanTaskCard.make(ask: ask, shownTitle: ask.title, handles: [:], itemKeys: [:]))
        }
        #expect(AppModel.hidesDecisionDetails(deploy: nil, task: try card(post: "We launched \(Self.hiddenValue)"), access: nil, gate: Self.hiddenGate))
        #expect(AppModel.hidesDecisionDetails(deploy: nil, task: try card(prefix: "https://\(Self.hiddenValue)"), access: nil, gate: Self.hiddenGate))
        #expect(!AppModel.hidesDecisionDetails(deploy: nil, task: try card(post: "We launched", prefix: "https://"), access: nil, gate: Self.hiddenGate))
        #expect(!AppModel.hidesDecisionDetails(deploy: nil, task: try card(post: "We launched \(Self.hiddenValue)"), access: nil, gate: Self.gate))
    }

    @Test func accessCardWithWithheldValueOrRoleIsReadOnly() {
        func card(value: String = "api.example.com", role: String? = "engineer") -> AccessCard {
            AccessCard(idText: "ask1", ref: "A-9", kind: .networkDomain, value: value, requester: "@eng-1", itemKey: nil, reason: "fetch",
                       risk: .high, riskLabel: "High risk", scope: .agent, duration: .turn, role: role)
        }
        #expect(AppModel.hidesDecisionDetails(deploy: nil, task: nil, access: card(value: "\(Self.hiddenValue).example.com"), gate: Self.hiddenGate))
        #expect(AppModel.hidesDecisionDetails(deploy: nil, task: nil, access: card(role: "role \(Self.hiddenValue)"), gate: Self.hiddenGate))
        #expect(AppModel.hidesDecisionDetails(deploy: nil, task: nil, access: card(value: "/srv/" + String(repeating: "d", count: 500)),
                                              gate: Self.gate), "a value cut to fit is not seen whole")
        #expect(!AppModel.hidesDecisionDetails(deploy: nil, task: nil, access: card(), gate: Self.hiddenGate))
        #expect(!AppModel.hidesDecisionDetails(deploy: nil, task: nil, access: card(role: nil), gate: Self.hiddenGate))
    }

    // MARK: Ruling FW-B6-3: the Inbox's own live cards are the same gated copies (one implementation)

    /// The Inbox row of `ask` with its owner-shown title (`shownTitle`; default: the stored title, as the engine shows a clean one).
    static func inboxRow(_ ask: Ask, shownTitle: String? = nil) throws -> InboxRow {
        var work = WorkSnapshot.empty
        work.inbox = [ask]
        work.shownTitles[ask.id] = shownTitle ?? ask.title
        return try #require(InboxRows.make(work, handles: [:]).first)
    }

    @Test func inboxDeployCardIsGatedAndReadOnlyWhenItsCommandsHoldAValue() throws {
        let v = Self.hiddenValue
        let ask = LiveCardsTests.ask(.deploy, title: "Deploy 0.1.0", summary: "ship \(v)",
                                     payload: AskPayload(proposal: "wrangler pages deploy dist --branch \(v)"))
        let deploy = try #require(DeployCard.make(ask: ask, shownTitle: "Deploy 0.1.0", release: try ReleaseFixtures.release(1, .proposed),
                                                  health: MainHealth(title: "SMOKE PASSED", tone: .good), handles: [:]))
        let card = AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: deploy, task: nil, access: nil, gate: Self.hiddenGate)
        #expect(card.deploy?.commands == RefBodies.withheldText && card.row.summary == RefBodies.withheldText && !card.actionable)
        let plain = AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: deploy, task: nil, access: nil, gate: Self.gate)
        #expect(plain.deploy == deploy && plain.actionable)
    }

    @Test func inboxHumanTaskCardIsGatedAndReadOnlyWhenItsPostHoldsAValue() throws {
        let v = Self.hiddenValue
        let task = HumanTask(template: nil, title: "Post it", steps: ["Paste \(v)"],
                             links: [HumanTaskLink(title: "Compose", url: "https://x.example.com/intent?text=\(v)")], fields: [],
                             postText: "We launched \(v)")
        let ask = try LiveCardsTests.taskAsk(task)
        let human = try #require(HumanTaskCard.make(ask: ask, shownTitle: ask.title, handles: [:], itemKeys: [:]))
        let card = AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: nil, task: human, access: nil, gate: Self.hiddenGate)
        #expect(card.task?.postText == RefBodies.withheldText && card.task?.steps == [RefBodies.withheldLine])
        #expect(card.task?.links.map(\.url) == [""] && !card.actionable)
        #expect(AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: nil, task: human, access: nil, gate: Self.gate).actionable)
    }

    @Test func inboxAccessCardIsGatedAndReadOnlyWhenItsValueHoldsAValue() throws {
        let v = Self.hiddenValue
        let ask = LiveCardsTests.ask(.grant, title: "Reach the API", summary: "fetch \(v)", payload: nil)
        let access = AccessCard(idText: ask.id, ref: ask.ref, kind: .networkDomain, value: "\(v).example.com", requester: "@eng-1", itemKey: nil,
                                reason: "fetch \(v)", risk: .high, riskLabel: "High risk", scope: .agent, duration: .turn, role: nil)
        let card = AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: nil, task: nil, access: access, gate: Self.hiddenGate)
        #expect(card.access?.value == RefBodies.withheldLine && card.access?.reason == RefBodies.withheldText && !card.actionable)
        #expect(AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: nil, task: nil, access: access, gate: Self.gate).actionable)
    }

    /// Through the app: the Inbox's gate (the owner's stored values) and the Inbox row's gated card. A launch post filed before
    /// its value was stored is withheld and the card is read-only.
    @Test func inboxLiveCardThroughTheAppIsGated() async throws {
        let w = try await WorkWorld.make()
        let value = "zq8-" + "plain-44"
        let hot = try w.store.fileTemplateTask(companyId: w.company.id, requesterId: "system", template: .launchPost,
                                               args: ["text": "We launched \(value)"])
        try w.store.setSecret(companyId: w.company.id, name: "LAUNCH_CODE", value: value, isTest: false, vault: w.model.secretVault)
        // The engine's stored-value cache loaded (a cold one holds every title back, and I-B makes such a card read-only).
        _ = try w.store.reloadRedactorIfNeeded(vault: w.model.secretVault)
        await w.refresh()
        let gate = try #require(await w.model.inboxCardGate())
        let row = try #require(w.model.inboxRows.first { $0.id.raw == hot.id })
        let card = w.model.gatedAskCard(row: row, gate: gate)
        #expect(card.task?.postText == RefBodies.withheldText && !card.actionable)
        #expect(card.task?.links.allSatisfy { !$0.url.contains(value) } == true)
        // Ruling FW-B6-3 item 3: the card the Inbox draws for this row (the dispatch `InboxRowCard` switches on) offers no
        // Approve/Done; a clean task (another template) filed alongside it does. (No SwiftUI view-inspection exists in this repo: the BrahmaApp
        // views have no test target and no ViewInspector, so the view's own dispatch is checked here.)
        let choice = InboxCardChoice.choose(row: row, gated: card, isFileRequest: false)
        #expect(choice == .humanTask(try #require(card.task), readOnly: true) && !choice.offersApprove)
        let clean = try w.store.fileTemplateTask(companyId: w.company.id, requesterId: "system", template: .stripeTestKeys)
        await w.refresh()
        let cleanRow = try #require(w.model.inboxRows.first { $0.id.raw == clean.id })
        let cleanCard = w.model.gatedAskCard(row: cleanRow, gate: try #require(await w.model.inboxCardGate()))
        #expect(clean.id != hot.id)
        #expect(cleanCard.actionable && InboxCardChoice.choose(row: cleanRow, gated: cleanCard, isFileRequest: false).offersApprove)
    }

    /// The Inbox draws its live cards only from the gated copy: no ungated card loader is called from the Inbox view.
    @Test func inboxViewDrawsNoUngatedLiveCard() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BrahmaApp/Views")
        let text = try String(contentsOf: views.appendingPathComponent("InboxView.swift"), encoding: .utf8)
        for loader in ["model.deployCard(", "model.humanTaskCard(", "model.accessCard("] {
            #expect(!text.contains(loader), Comment(rawValue: loader))
        }
        #expect(text.contains("model.gatedAskCard(row:"))
    }

    // MARK: Ruling FW-B6-3b: no fail-open fallback; a withheld row field is read-only; documentChanged survives gating

    /// A pending deploy, human task or access request never falls back to a decidable card: with no gated card at all (the
    /// stored values aren't read) it is `unchecked`; with a gated card but no live card of its kind it is the read-only
    /// fallback (grant: details unavailable). None offers Approve.
    @Test func pendingLiveKindWithoutItsGatedCardOffersNoApprove() throws {
        for kind in [AskKind.deploy, .humanTask, .grant] {
            let row = try Self.inboxRow(LiveCardsTests.ask(kind, title: "Pending \(kind)", payload: nil))
            #expect(row.section == .pending)
            let none = InboxCardChoice.choose(row: row, gated: nil, isFileRequest: false)
            #expect(none == .unchecked && !none.offersApprove, Comment(rawValue: "\(kind)"))
            let gated = AppModel.gatedAskCard(row: row, deploy: nil, task: nil, access: nil, gate: Self.gate)
            let choice = InboxCardChoice.choose(row: row, gated: gated, isFileRequest: false)
            #expect(!choice.offersApprove, Comment(rawValue: "\(kind): \(choice)"))
            if case .generic = choice { Issue.record("\(kind) fell back to the generic, decidable card") }
        }
        let grant = try Self.inboxRow(LiveCardsTests.ask(.grant, title: "Reach the API", payload: nil))
        #expect(InboxCardChoice.choose(row: grant, gated: AppModel.gatedAskCard(row: grant, deploy: nil, task: nil, access: nil, gate: Self.gate),
                                       isFileRequest: false) == .accessUnavailable(row: AppModel.gatedInboxRow(grant, gate: Self.gate)))
    }

    /// A withheld field on the row itself (summary, details, proposal, …) makes the card read-only: no Approve or Reject.
    @Test func withheldRowFieldMakesTheCardReadOnly() throws {
        let v = Self.hiddenValue
        let ask = LiveCardsTests.ask(.other, title: "Pick a vendor", summary: "the old one leaks \(v)", payload: AskPayload(details: "plain"))
        let row = try Self.inboxRow(ask)
        #expect(row.canDecide)
        let hidden = AppModel.gatedAskCard(row: row, deploy: nil, task: nil, access: nil, gate: Self.hiddenGate)
        #expect(!hidden.actionable && hidden.row.summary == RefBodies.withheldText)
        let choice = InboxCardChoice.choose(row: hidden.row, gated: hidden, isFileRequest: false)
        #expect(choice == .generic(row: hidden.row, readOnly: true) && !choice.offersApprove)
        let plain = AppModel.gatedAskCard(row: row, deploy: nil, task: nil, access: nil, gate: Self.gate)
        #expect(plain.actionable && InboxCardChoice.choose(row: plain.row, gated: plain, isFileRequest: false).offersApprove)
        // A proposal holding a value, too.
        let proposed = try Self.inboxRow(LiveCardsTests.ask(.other, title: "Ship it", payload: AskPayload(proposal: "run \(v)")))
        #expect(!AppModel.gatedAskCard(row: proposed, deploy: nil, task: nil, access: nil, gate: Self.hiddenGate).actionable)
        // An access card whose own fields are clean, on a row whose summary holds a value: read-only.
        let grantAsk = LiveCardsTests.ask(.grant, title: "Reach the API", summary: "fetch \(v)", payload: nil)
        let access = AccessCard(idText: grantAsk.id, ref: grantAsk.ref, kind: .networkDomain, value: "api.example.com", requester: "@eng-1",
                                itemKey: nil, reason: "fetch", risk: .high, riskLabel: "High risk", scope: .agent, duration: .turn, role: nil)
        let gatedGrant = AppModel.gatedAskCard(row: try Self.inboxRow(grantAsk), deploy: nil, task: nil, access: access, gate: Self.hiddenGate)
        let grantChoice = InboxCardChoice.choose(row: try Self.inboxRow(grantAsk), gated: gatedGrant, isFileRequest: false)
        #expect(!gatedGrant.actionable && !grantChoice.offersApprove)
    }

    /// The gated row keeps the original `documentChanged` (approving still asks to acknowledge the change).
    @Test func documentChangedSurvivesGating() throws {
        var row = try Self.inboxRow(LiveCardsTests.ask(.other, title: "PRD", payload: AskPayload(documentPath: "docs/prd.md")))
        row.documentChanged = true
        #expect(AppModel.gatedInboxRow(row, gate: Self.gate).documentChanged)
        #expect(AppModel.gatedInboxRow(row, gate: Self.hiddenGate).documentChanged)
        row.documentChanged = false
        #expect(!AppModel.gatedInboxRow(row, gate: Self.gate).documentChanged)
    }

    // MARK: Ruling FW-B6-5: what the app withholds, `brahma inbox show` lets the owner read (secrets redacted, hidden characters marked)

    static func inspect(_ ask: Ask, release: Release? = nil, role: String? = nil) -> String {
        AskInspection.lines(ask, release: release, requester: "@eng-1", role: role, documentChanged: false,
                            knownValues: [(name: "V", value: hiddenValue)]).joined(separator: "\n")
    }

    @Test func withheldDeployCardIsReadableThroughInboxShow() throws {
        let v = Self.hiddenValue
        let ask = LiveCardsTests.ask(.deploy, title: "Deploy 0.1.0", summary: "ship it",
                                     payload: AskPayload(proposal: "Deploy (engine), in order:\n  wrangler pages deploy dist --branch \(v)"))
        let release = try ReleaseFixtures.release(1, .proposed)
        let deploy = try #require(DeployCard.make(ask: ask, shownTitle: "Deploy 0.1.0", release: release,
                                                  health: MainHealth(title: "SMOKE PASSED", tone: .good), handles: [:]))
        let app = AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: deploy, task: nil, access: nil, gate: Self.hiddenGate)
        #expect(app.deploy?.commands == RefBodies.withheldText && !app.actionable)
        let shown = Self.inspect(ask, release: release)
        #expect(shown.contains("wrangler pages deploy dist --branch [redacted stored secret V]"), Comment(rawValue: shown))
        #expect(shown.contains("Deploy (engine), in order:") && shown.contains("release 0.1.0") && !shown.contains(v))
    }

    @Test func withheldHumanTaskIsReadableThroughInboxShow() throws {
        let v = Self.hiddenValue
        let task = HumanTask(template: nil, title: "Post it", steps: ["Open X"],
                             links: [HumanTaskLink(title: "Compose", url: "https://x.example.com/compose")],
                             fields: [HumanTaskField(name: "url", label: "Posted URL", kind: .url, required: true, prefix: "https://\(v)/")],
                             postText: "We launched \(v) today")
        let ask = try LiveCardsTests.taskAsk(task, summary: "post the launch")
        let human = try #require(HumanTaskCard.make(ask: ask, shownTitle: ask.title, handles: [:], itemKeys: [:]))
        let app = AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: nil, task: human, access: nil, gate: Self.hiddenGate)
        #expect(app.task?.postText == RefBodies.withheldText && !app.actionable)
        let shown = Self.inspect(ask)
        #expect(shown.contains("We launched [redacted stored secret V] today"), Comment(rawValue: shown))
        #expect(shown.contains("https://[redacted stored secret V]/") && shown.contains("Posted URL") && shown.contains("Open X"))
        #expect(shown.contains("https://x.example.com/compose") && !shown.contains(v))
    }

    @Test func withheldAccessRequestIsReadableThroughInboxShow() throws {
        let v = Self.hiddenValue
        let details = Grants.details(RequestedGrant(kind: .networkDomain, value: "\(v).example.com", duration: .turn))
        let ask = LiveCardsTests.ask(.grant, title: "Reach the API", summary: "fetch the feed", payload: AskPayload(details: details))
        let access = try #require(AccessCard.make(ask: ask, handles: ["a1": "eng-1"], itemKeys: [:], roles: ["a1": "engineer"]))
        let app = AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: nil, task: nil, access: access, gate: Self.hiddenGate)
        #expect(app.access?.value == RefBodies.withheldLine && !app.actionable)
        let shown = Self.inspect(ask, role: "engineer")
        #expect(shown.contains("value: [redacted stored secret V].example.com"), Comment(rawValue: shown))
        #expect(shown.contains("network_domain") && shown.contains("turn") && shown.contains("role: engineer") && !shown.contains(v))
    }

    @Test func withheldGrantIsReadableThroughInboxShowWithHiddenCharactersMarked() throws {
        let v = Self.hiddenValue
        let details = Grants.details(RequestedGrant(kind: .readPath, value: "/srv/\(v)/data", duration: .sprint))
        let ask = LiveCardsTests.ask(.grant, title: "Read the data", summary: "needs the data\u{202E}txt.exe", payload: AskPayload(details: details))
        let access = try #require(AccessCard.make(ask: ask, handles: ["a1": "eng-1"], itemKeys: [:], roles: ["a1": "role \(v)"]))
        let app = AppModel.gatedAskCard(row: try Self.inboxRow(ask), deploy: nil, task: nil, access: access, gate: Self.hiddenGate)
        #expect(app.access?.value == RefBodies.withheldLine && app.access?.role == nil && !app.actionable)
        let shown = Self.inspect(ask, role: "role \(v)")
        #expect(shown.contains("value: /srv/[redacted stored secret V]/data") && shown.contains("role: role [redacted stored secret V]"),
                Comment(rawValue: shown))
        #expect(shown.contains("needs the data⟦U+202E⟧txt.exe"), "a hidden character is a visible marker")
        #expect(!shown.contains("\u{202E}") && !shown.contains(v))
        // A literal marker in agent text can't pass for a real one; a value split by an invisible character is not revealed.
        #expect(AskInspection.reveal("a⟦U+202E⟧b", gate: Self.hiddenGate) == "a⟦U+27E6⟧U+202E⟦U+27E7⟧b")
        let split = "zq8-" + "\u{200B}" + "plain-55"
        #expect(AskInspection.reveal("key \(split)", gate: Self.hiddenGate) == AskInspection.unredactable)
        #expect(AskInspection.reveal("tab\there", gate: Self.gate) == "tab⟦U+0009⟧here")
    }

    /// Ruling FW-B6-5: the read-only notice names the exact command that prints the ask in full and the one that decides it.
    @Test func readOnlyNoticeNamesInboxShowAndTheDecideCommand() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        let slug = w.company.slug
        let deploy = w.model.hiddenDetailsNotice(ref: "A-3", kind: .deploy)
        #expect(deploy.contains("`brahma inbox show \(slug) A-3`") && deploy.contains("decide with `brahma approve \(slug) A-3"), Comment(rawValue: deploy))
        #expect(w.model.hiddenDetailsNotice(ref: "A-4", kind: .grant).contains("brahma access approve \(slug) A-4"))
        #expect(w.model.hiddenDetailsNotice(ref: "A-5", kind: .humanTask).contains("brahma task done \(slug) A-5"))
    }

    // MARK: Re-review 2, I-B: a title the engine already withheld makes the card read-only

    @Test func engineWithheldTitleMakesTheCardReadOnly() throws {
        let ask = LiveCardsTests.ask(.other, title: "Pay with zq8-plain-55", payload: AskPayload(details: "plain"))
        for shown in [FileRequestCard.withheld, Store.titleHeldText] {
            let row = try Self.inboxRow(ask, shownTitle: shown)
            #expect(row.title == shown && row.canDecide)
            let card = AppModel.gatedAskCard(row: row, deploy: nil, task: nil, access: nil, gate: Self.gate)
            #expect(!card.actionable, Comment(rawValue: shown))
            #expect(!InboxCardChoice.choose(row: card.row, gated: card, isFileRequest: false).offersApprove)
        }
        let deployAsk = LiveCardsTests.ask(.deploy, title: "Deploy 0.1.0", payload: AskPayload(proposal: "wrangler pages deploy dist"))
        let deploy = try #require(DeployCard.make(ask: deployAsk, shownTitle: FileRequestCard.withheld, release: try ReleaseFixtures.release(1, .proposed),
                                                  health: MainHealth(title: "SMOKE PASSED", tone: .good), handles: [:]))
        let row = try Self.inboxRow(deployAsk, shownTitle: FileRequestCard.withheld)
        #expect(!AppModel.gatedAskCard(row: row, deploy: deploy, task: nil, access: nil, gate: Self.gate).actionable, "Approve & Deploy off")
        #expect(AppModel.gatedAskCard(row: try Self.inboxRow(ask, shownTitle: "Pick a vendor"), deploy: nil, task: nil, access: nil,
                                      gate: Self.gate).actionable)
    }

    // MARK: Re-review 2, I-C: secret- and file-request cards honour read-only (Provide / Send count as deciding)

    @Test func requestCardsAreReadOnlyWhenAFieldIsWithheld() throws {
        let v = Self.hiddenValue
        let ask = LiveCardsTests.ask(.request, title: "Need STRIPE_KEY", summary: "for \(v)", payload: nil)
        let row = try Self.inboxRow(ask)
        for isFile in [false, true] {
            let hidden = AppModel.gatedAskCard(row: row, deploy: nil, task: nil, access: nil, gate: Self.hiddenGate)
            let choice = InboxCardChoice.choose(row: row, gated: hidden, isFileRequest: isFile)
            #expect(choice == (isFile ? .fileRequest(row: hidden.row, readOnly: true) : .secretRequest(row: hidden.row, readOnly: true)))
            #expect(!choice.offersApprove)
            let plain = AppModel.gatedAskCard(row: row, deploy: nil, task: nil, access: nil, gate: Self.gate)
            #expect(InboxCardChoice.choose(row: row, gated: plain, isFileRequest: isFile).offersApprove, "Provide / Send offered")
        }
        // The engine's own file-request card: a withheld field locks Send and Can't provide.
        var card = FileRequestCard(askId: "a", ref: "A-1", requesterHandle: "eng-1", title: "The logo", question: "Send the logo",
                                   details: nil, claimsOwner: false, status: .pendingOwner)
        #expect(!card.withholds)
        card.question = FileRequestCard.withheld
        #expect(card.withholds)
        card.question = "Send the logo"; card.details = FileRequestCard.withheld
        #expect(card.withholds)
    }

    // MARK: Re-review 2, I-D: multi-line agent text on ask cards shows hidden characters as markers

    /// The gated block is the final string (a value withholds it whole; otherwise it is kept as written) and the views draw
    /// it through `RefStyle.marked` (`InvisibleMarkers`), so a bidi override or zero-width character shows as a marker.
    @Test func askCardBlocksDrawHiddenCharactersAsMarkers() throws {
        let ask = LiveCardsTests.ask(.other, title: "Pick", summary: "approve\u{202E}gnihton", payload: AskPayload(details: "a\u{200B}b"))
        let gated = AppModel.gatedInboxRow(try Self.inboxRow(ask), gate: Self.gate)
        #expect(InvisibleMarkers.mark(gated.summary).hasHidden && InvisibleMarkers.mark(gated.details ?? "").hasHidden)
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BrahmaApp/Views")
        func source(_ name: String) throws -> String { try String(contentsOf: views.appendingPathComponent(name), encoding: .utf8) }
        let helper = try Regex(#"func (verbatim|prose)\([^)]*\) -> some View \{\s*RefStyle\.marked\("#)
        for file in ["InboxView.swift", "HumanTaskCardView.swift"] {
            let text = try source(file)
            #expect(text.matches(of: helper).count == (file == "InboxView.swift" ? 2 : 1), Comment(rawValue: file))
        }
        // Plan G12a: MonoBlock draws its gated `Shown` through `RefStyle.marked` (markers in `warning`).
        #expect(try source("WorkComponents.swift").contains("RefStyle.marked(shown"), "MonoBlock (deploy commands, alert details)")
        let access = try source("AccessCardView.swift")
        #expect(!access.contains("Text(verbatim: row.summary)") && !access.contains("Text(verbatim: details)"), "secret request blocks")
        #expect(!access.contains("value: card.reason"), "the access reason is a marked block, not a grid string")
    }

    // MARK: Re-review 2, I-A: every Inbox row is drawn from its gated card; the document is gated too

    /// With no gated card (the stored values not read yet, or unreadable) no row of any kind falls back to its raw text: it
    /// is `unchecked`, pending or not.
    @Test func everyInboxRowNeedsItsGatedCard() throws {
        for kind in [AskKind.other, .info, .request, .engineAlert, .prd] {
            let row = try Self.inboxRow(LiveCardsTests.ask(kind, title: "T \(kind)", payload: nil))
            let choice = InboxCardChoice.choose(row: row, gated: nil, isFileRequest: false)
            #expect(choice == .unchecked && !choice.offersApprove, Comment(rawValue: "\(kind)"))
        }
    }

    /// The proposal document is read through the owner's stored values: one holding a value is withheld (and the card is
    /// read-only); a clean one renders.
    @Test func proposalDocumentIsGated() async throws {
        let w = try await WorkWorld.make()
        let value = "zq8-" + "plain-33"
        try w.store.setSecret(companyId: w.company.id, name: "DOC_KEY", value: value, isTest: false, vault: w.model.secretVault)
        _ = try w.store.reloadRedactorIfNeeded(vault: w.model.secretVault)
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let docs = URL(fileURLWithPath: w.model.work.workspace).appending(path: "docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "# Plan\nuse \(value) here\n".write(to: docs.appending(path: "hot.md"), atomically: true, encoding: .utf8)
        try "# Plan\nall clean\n".write(to: docs.appending(path: "clean.md"), atomically: true, encoding: .utf8)
        let hot = try Self.inboxRow(LiveCardsTests.ask(.prd, title: "PRD", payload: AskPayload(documentPath: "docs/hot.md")))
        let clean = try Self.inboxRow(LiveCardsTests.ask(.prd, title: "PRD", payload: AskPayload(documentPath: "docs/clean.md")))
        let hidden = await w.model.gatedDocument(for: hot)
        #expect(hidden.withheld && hidden.result == nil)
        let shown = await w.model.gatedDocument(for: clean)
        #expect(!shown.withheld)
        if case .success = shown.result {} else { Issue.record("the clean document renders: \(String(describing: shown.result))") }
    }

    // MARK: Ruling FW-B6-6: a stored value split by Markdown markup is never displayed (raw AND rendered text gated)

    static let splitValue = "zq8-" + "plain-22"
    static let splitGate = GlobalSearch.TextGate(knownValues: [(name: "S", value: splitValue)])
    /// The value split by bold, a link, a backslash escape and an HTML entity: each renders to the whole value.
    static let splits = ["use zq8-**plain**-22 here", "use [zq8-pl](https://x.example.com)ain-22 here", "use zq8\\-plain-22 here",
                         "use zq8-&#112;lain-22 here"]

    @Test func markupSplitValuesAreWithheldByTheSharedHelper() {
        for md in Self.splits {
            // Ruling FW-B6-10 (N1): the gate's slug-normalized match (markup characters dropped) catches the bold and the
            // escape split on its own, and its decoded forms (Plan O gate fix) the entity split; the link split is missed by
            // the raw check and caught by the helper.
            let rawCaught = !md.contains("](")
            #expect(Self.splitGate.holdsSecret(md) == rawCaught, Comment(rawValue: "the raw check: \(md)"))
            #expect(SafeMarkdown.holdsSecret(md, gate: Self.splitGate), Comment(rawValue: md))
            #expect(SafeMarkdown.renderGated(md, gate: Self.splitGate) == nil, Comment(rawValue: md))
        }
        #expect(SafeMarkdown.renderGated("use **bold** here", gate: Self.splitGate) != nil)
    }

    @Test func everyRenderSiteWithholdsMarkupSplitValues() async throws {
        for md in Self.splits {
            // Ref bodies: a KB page and a message.
            #expect(RefBodies.kbMarkdown(md, gate: Self.splitGate) == RefBodies.withheldText, Comment(rawValue: md))
            // The Handbook's own page view.
            #expect(HandbookPresentation.blocks(md, gate: Self.splitGate).map(\.markdown) == [RefBodies.withheldText], Comment(rawValue: md))
            #expect(HandbookPresentation.blocks(md, gate: nil).map(\.markdown) == [RefBodies.withheldText], "unread values: withheld")
            // The digest.
            #expect(String(DigestModel.shown(md, gate: Self.splitGate).characters) == DigestModel.withheld, Comment(rawValue: md))
        }
        #expect(HandbookPresentation.blocks("all clean", gate: Self.splitGate).map(\.markdown) == ["all clean"])
        // Ruling FW-B6-8 (1): a Handbook section heading (drawn as plain text) is gated too, and withheld while values aren't read.
        let headed = HandbookPresentation.blocks("## Deploy with \(Self.splitValue)\n\nclean body", gate: Self.splitGate)
        #expect(headed.map(\.heading) == [RefBodies.withheldText] && headed.map(\.markdown) == ["clean body"])
        #expect(HandbookPresentation.blocks("## Deploy\n\nclean body", gate: nil).map(\.heading) == [RefBodies.withheldText])
        #expect(HandbookPresentation.blocks("## Deploy\n\nclean body", gate: Self.splitGate).map(\.heading) == ["Deploy"])
        // An ask's proposal document, through the app.
        let w = try await WorkWorld.make()
        try w.store.setSecret(companyId: w.company.id, name: "SPLIT_KEY", value: Self.splitValue, isTest: false, vault: w.model.secretVault)
        await w.model.selectCompany(w.company.id)
        await w.refresh()
        let docs = URL(fileURLWithPath: w.model.work.workspace).appending(path: "docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try Self.splits[0].write(to: docs.appending(path: "split.md"), atomically: true, encoding: .utf8)
        let row = try Self.inboxRow(LiveCardsTests.ask(.prd, title: "PRD", payload: AskPayload(documentPath: "docs/split.md")))
        #expect(await w.model.gatedDocument(for: row).withheld)
        #expect(await w.model.renderGatedMarkdown(Self.splits[1]) == nil, "a file preview's markdown")
        // No app view renders Markdown except through the gated helpers.
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BrahmaApp")
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" } ?? []
        // Ruling FW-B6-8 (2): nor does the model offer an ungated document render (`SafeMarkdown.load`, `document(for:)`).
        let modelFiles = FileManager.default.enumerator(at: app.deletingLastPathComponent().appendingPathComponent("BrahmaAppModel"),
                                                        includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "SafeMarkdown.swift" } ?? []
        #expect(!modelFiles.isEmpty)
        // Ruling FW-B6-9 (2): the call is caught however it is spaced or wrapped (`loadText` is the gated read, not a match).
        let load = try Regex(#"SafeMarkdown\s*\.\s*load\s*\("#)
        func ungatedLoad(_ text: String) -> Bool { text.contains(load) }
        for spaced in ["SafeMarkdown.load(", "SafeMarkdown .load(", "SafeMarkdown. load (", "SafeMarkdown\n    .load(url"] {
            #expect(ungatedLoad(spaced), Comment(rawValue: spaced))
        }
        #expect(!ungatedLoad("SafeMarkdown.loadText("))
        // Ruling FW-B6-10 (M4): so is `document(for` however it is spaced.
        let documentFor = try Regex(#"document\s*\(\s*for"#)
        for spaced in ["document(for", "document (for", "document( for", "document\n    (for:"] {
            #expect(spaced.contains(documentFor), Comment(rawValue: spaced))
        }
        #expect(!"gatedDocument(for:".contains(documentFor))
        for file in files + modelFiles {
            let text = try String(contentsOf: file, encoding: .utf8)
            // `document(for` is matched broadly on purpose: any method of that name (the removed ungated
            // AppModel.document(for:), or one reintroduced under another type or with other labels) is flagged; the gated
            // render is `gatedDocument(for:)`, whose capital D keeps it out of the match.
            #expect(!ungatedLoad(text) && !text.contains(documentFor), Comment(rawValue: file.lastPathComponent))
        }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("SafeMarkdown.render("), Comment(rawValue: file.lastPathComponent))
            // Pre-checked rendering only for the model-gated KB text (kbMarkdown, blocks(_:gate:)).
            if text.contains("SafeMarkdown.renderPrechecked(") {
                #expect(["KBPageView.swift", "RefBodyView.swift"].contains(file.lastPathComponent), Comment(rawValue: file.lastPathComponent))
            }
        }
    }

    // MARK: Ruling FW-B6-7 (1): rendered Markdown marks hidden and bidi characters (no reordering)

    @Test func renderedMarkdownMarksHiddenAndBidiCharacters() {
        let md = "pay **abc\u{202E}def** and qx\u{200B}zw\n\nnext"
        let renders = [SafeMarkdown.renderGated(md, gate: Self.gate), SafeMarkdown.renderPrechecked(md),
                       DigestModel.shown(md, gate: Self.gate)].compactMap { $0 }
        #expect(renders.count == 3)
        for r in renders {
            let text = String(r.characters)
            #expect(text.contains("abc⟦U+202E⟧def") && text.contains("qx⟦U+200B⟧zw"), Comment(rawValue: text))
            #expect(!text.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x200B }, "no live bidi or zero-width")
            // Visible order unchanged: the words appear in the order written.
            let order = ["pay", "abc", "def", "and", "qx", "zw", "next"].compactMap { text.range(of: $0)?.lowerBound }
            #expect(order == order.sorted() && order.count == 7, Comment(rawValue: text))
        }
        // Ruling FW-B6-8 (1): a Handbook section heading (drawn verbatim) marks them too.
        let heading = HandbookPresentation.blocks("## abc\u{202E}def qx\u{200B}zw\n\nbody", gate: Self.gate).first?.heading
        #expect(heading == "abc⟦U+202E⟧def qx⟦U+200B⟧zw", Comment(rawValue: heading ?? "nil"))
    }

    // MARK: Ruling FW-B6-7 (2): the decide hint names the right command for every ask kind

    @Test func decideHintNamesTheRightCommandPerKind() {
        func hint(_ kind: AskKind, file: Bool = false) -> String {
            AskInspection.decideCommand(kind: kind, isFileRequest: file, companySlug: "acme", ref: "A-3")
        }
        #expect(hint(.deploy).hasPrefix("brahma approve acme A-3"))
        #expect(hint(.grant).hasPrefix("brahma access approve acme A-3 --scope"))
        #expect(hint(.humanTask).hasPrefix("brahma task done acme A-3"))
        #expect(hint(.request).hasPrefix("brahma secret provide acme A-3"))
        let file = hint(.request, file: true)
        #expect(file.hasPrefix("brahma answer acme A-3") && !file.contains("secret provide"), Comment(rawValue: file))
        #expect(hint(.info).hasPrefix("brahma answer acme A-3"))
        #expect(hint(.engineAlert).hasPrefix("brahma approve acme A-3") && hint(.engineAlert).contains("acknowledge"))
        // Ruling FW-B6-8 (3): the CLI never approves an extension install; it can only reject it.
        let ext = hint(.extension)
        #expect(ext.hasPrefix("brahma approve acme A-3 --reject") && ext.contains("approved only in the app"), Comment(rawValue: ext))
        for kind in [AskKind.prd, .other] { #expect(hint(kind).hasPrefix("brahma approve acme A-3"), Comment(rawValue: "\(kind)")) }
    }

    // MARK: Ruling FW-B6-9 (1): every Handbook string drawn as plain text is gated and its hidden characters marked

    static let slugValue = "abcd1234" + "efgh5678"
    static let slugGate = GlobalSearch.TextGate(knownValues: [(name: "TOKEN", value: slugValue)])

    static func kbHit(_ ref: String, title: String = "Keys", snippet: String? = nil) -> MemoryHit {
        MemoryHit(docId: 1, ref: ref, source: .kb, title: title, snippet: snippet, level: .full, tainted: false, taintReason: nil,
                  authorId: nil, itemId: nil, updatedAt: Date(), score: 1)
    }

    @Test func handbookRefsSnippetsTitlesAndPathsAreGated() {
        let w = RefBodies.withheldText
        // A section slug (lowercased, `[a-z0-9-]`) carries a lowercase alphanumeric value though the heading is withheld.
        let slug = KBMarkdown.slug("Token \(Self.slugValue)")
        #expect(slug.contains(Self.slugValue))
        #expect(HandbookPresentation.blocks("## Token \(Self.slugValue)\n\nbody", gate: Self.slugGate).map(\.heading) == [w])
        let slugged = HandbookPresentation.hitRows([Self.kbHit("kb:ops/keys#\(slug)")], gate: Self.slugGate)
        #expect(slugged.map(\.ref) == [w], "the ref drawn is withheld")
        #expect(slugged.map(\.target) == ["kb:ops/keys#\(slug)"], "the ref selected (never drawn) is the hit's own")
        // A snippet, and a title (drawn when there is no snippet).
        #expect(HandbookPresentation.hitRows([Self.kbHit("kb:ops/keys", snippet: "use \(Self.slugValue) here")], gate: Self.slugGate)
            .map(\.text) == [w])
        #expect(HandbookPresentation.hitRows([Self.kbHit("kb:ops/keys", title: "Key \(Self.slugValue)")], gate: Self.slugGate)
            .map(\.text) == [w])
        let clean = HandbookPresentation.hitRows([Self.kbHit("kb:ops/keys#deploy", snippet: "clean")], gate: Self.slugGate)
        #expect(clean.map(\.ref) == ["kb:ops/keys#deploy"] && clean.map(\.text) == ["clean"])
        // Values unread (gate nil): every string withheld.
        let unread = HandbookPresentation.hitRows([Self.kbHit("kb:ops/keys", snippet: "clean")], gate: nil)
        #expect(unread.map(\.ref) == [w] && unread.map(\.text) == [w])
        #expect(HandbookPresentation.shown("Keys", gate: nil) == w)
        // A page title or path holding the value; a bidi or zero-width character in a title or snippet is its marker.
        #expect(HandbookPresentation.shown("Key \(Self.slugValue)", gate: Self.slugGate) == w)
        #expect(HandbookPresentation.shown("kb:ops/\(Self.slugValue)", gate: Self.slugGate) == w)
        #expect(HandbookPresentation.shown("abc\u{202E}def qx\u{200B}zw", gate: Self.slugGate) == "abc⟦U+202E⟧def qx⟦U+200B⟧zw")
        #expect(HandbookPresentation.hitRows([Self.kbHit("kb:a", snippet: "x\u{202E}y")], gate: Self.slugGate).map(\.text) == ["x⟦U+202E⟧y"])
        // The tree's titles (its paths, never drawn, stay the pages' own for selection).
        let nodes = [HandbookNode(path: "ops", title: "ops", isPage: false, children: [
            HandbookNode(path: "ops/keys", title: "Key \(Self.slugValue)"), HandbookNode(path: "ops/run", title: "Run\u{202E}book")])]
        let rows = HandbookPresentation.treeRows(nodes, gate: Self.slugGate)
        #expect(rows.map(\.node.title) == ["ops", w, "Run⟦U+202E⟧book"] && rows.map(\.node.path) == ["ops", "ops/keys", "ops/run"])
        #expect(HandbookPresentation.treeRows(nodes, gate: nil).map(\.node.title) == [w, w, w])
        // The page editor shows the raw page: offered only when the page holds no value and the values are read.
        #expect(!HandbookPresentation.editable("## Token \(Self.slugValue)\n\nbody", gate: Self.slugGate))
        #expect(!HandbookPresentation.editable("use \(Self.splitValue.replacingOccurrences(of: "plain", with: "**plain**"))", gate: Self.splitGate))
        #expect(!HandbookPresentation.editable("clean", gate: nil))
        #expect(HandbookPresentation.editable("clean", gate: Self.slugGate))
    }

    @Test func handbookSearchAndPageThroughTheModelAreGated() async throws {
        let w = try await WorkWorld.make()
        // Written before the value is stored (a write checks the values stored then).
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/keys",
                                body: "# Keys\n\n## Token \(Self.slugValue)\n\nrotate the zebra token\n", knownValues: [])
        // A page whose title (from its path) holds the value.
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/\(Self.slugValue)", body: "plain words\n", knownValues: [])
        try w.store.setSecret(companyId: w.company.id, name: "TOKEN", value: Self.slugValue, isTest: false, vault: w.model.secretVault)
        await w.model.selectCompany(w.company.id)
        let hb = try #require(w.model.ensureHandbook())
        await hb.reload()
        hb.query = "zebra"
        await hb.runSearch()
        #expect(!hb.searchHits.isEmpty)
        for row in hb.hitRows {
            #expect(!row.ref.contains(Self.slugValue) && !row.text.contains(Self.slugValue), Comment(rawValue: "\(row)"))
        }
        #expect(hb.tree.description.contains(Self.slugValue), "the raw tree holds it")
        #expect(!hb.treeRows.isEmpty && !hb.treeRows.contains { $0.node.title.contains(Self.slugValue) })
        #expect(hb.recent.contains { $0.title.contains(Self.slugValue) } && !hb.recent.contains { hb.shown($0.title).contains(Self.slugValue) })
        await hb.select("ops/keys")
        #expect(hb.view != nil && hb.pageTitle != RefBodies.withheldText)
        // Plan G10 (D6): the page opens redacted, never raw; the draft holds no value and names the placeholder.
        let draft = try #require(hb.editDraft)
        #expect(hb.canEdit && !draft.text.contains(Self.slugValue) && !draft.placeholders.isEmpty)
        await hb.select("ops/\(Self.slugValue)")
        #expect(hb.view != nil && hb.pageTitle == RefBodies.withheldText && hb.headerLine == RefBodies.withheldText)
        #expect(hb.canEdit, "its text holds no value")
    }

    /// The Handbook views draw only the model's gated strings, never a hit, page title, tree title or path raw.
    @Test func handbookViewsDrawNoUngatedString() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BrahmaApp/Views/Handbook")
        let banned = ["hit.ref)", "hit.snippet", "hit.title", "page.title", "HandbookTree.rows(", "handbook.searchHits",
                      "view.taintReason", "Text(verbatim: \"kb:"]
        for name in ["HandbookView.swift", "KBPageView.swift", "KBEditSheet.swift"] {
            let text = try String(contentsOf: views.appendingPathComponent(name), encoding: .utf8)
            for b in banned { #expect(!text.contains(b), Comment(rawValue: "\(name): \(b)")) }
        }
    }

    /// No agent-supplied link is clickable: the views an ask's card (Inbox or ref body) and every ref body draw with hold no
    /// `NSWorkspace` open, `openURL` or SwiftUI `Link` (a human task's link is text plus Copy link).
    @Test func askAndRefViewsOpenNoLinks() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BrahmaApp/Views")
        let refs = try FileManager.default.contentsOfDirectory(at: views.appendingPathComponent("Refs"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        let files = ["HumanTaskCardView.swift", "DeployCardView.swift", "AccessCardView.swift", "InboxView.swift"]
            .map { views.appendingPathComponent($0) } + refs
        #expect(refs.count > 3)
        let opener = try Regex(#"NSWorkspace|openURL|(^|[^A-Za-z])Link\("#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains(opener), Comment(rawValue: file.lastPathComponent))
        }
    }

    // MARK: Ruling FW-B6-10 (N1): a section slug of a mixed-case or punctuated value

    static let mixedValue = "Zq7Kp9" + "Lm2Xw4"
    static let underscoredValue = "Prod_Key_" + "Q9w8E7r6"
    static let spacedValue = "Blue Horse, " + "Battery Staple!"
    /// Its slug (`a1`) is shorter than `Redactor.minLength`: never matched as a slug.
    static let shortSlugValue = "!!@@##$$" + "a1"
    static var n1Values: [(name: String, value: String)] {
        [("MIXED", mixedValue), ("UNDERSCORED", underscoredValue), ("SPACED", spacedValue), ("SHORTSLUG", shortSlugValue)]
    }
    static var n1Gate: GlobalSearch.TextGate { GlobalSearch.TextGate(knownValues: n1Values) }

    @Test func slugRefsOfMixedCaseAndPunctuatedValuesAreGated() {
        let w = RefBodies.withheldText
        let gate = Self.n1Gate
        for value in [Self.mixedValue, Self.underscoredValue, Self.spacedValue] {
            let slug = KBMarkdown.slug("Key \(value)")
            #expect(!slug.contains(value), "the slug is not the value as written")
            let ref = "kb:ops/keys#\(slug)"
            #expect(gate.holdsSecret(ref), Comment(rawValue: ref))
            #expect(HandbookPresentation.shown(ref, gate: gate) == w, Comment(rawValue: ref))
            #expect(HandbookPresentation.hitRows([Self.kbHit(ref)], gate: gate).map(\.ref) == [w], Comment(rawValue: ref))
            // The value lowercased in plain text (slug-normalized comparison).
            #expect(gate.holdsSecret("note: \(value.lowercased())"), Comment(rawValue: value))
        }
        // A value whose slug is shorter than the minimum length matches nothing by its slug.
        #expect(!gate.holdsSecret("kb:ops/a1#a1-notes"))
        #expect(HandbookPresentation.shown("a1 notes and plain words", gate: gate) == "a1 notes and plain words")
        #expect(HandbookPresentation.shown("kb:ops/keys#deploy", gate: gate) == "kb:ops/keys#deploy")
    }

    /// Writes ops/keys with a heading per N1 value, then stores the values.
    static func writeSlugPage(_ w: WorkWorld) throws {
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/keys", body: """
            # Keys

            ## Key \(mixedValue)

            rotate the zebra token

            ## Token \(underscoredValue)

            zebra two

            ## Phrase \(spacedValue)

            zebra three

            """, knownValues: [])
        for (name, value) in n1Values {
            try w.store.setSecret(companyId: w.company.id, name: name, value: value, isTest: false, vault: w.model.secretVault)
        }
    }

    static var n1Slugs: [String] {
        [KBMarkdown.slug(mixedValue), KBMarkdown.slug(underscoredValue), KBMarkdown.slug(spacedValue).trimmingCharacters(in: ["-"])]
    }

    @Test func slugRefsAreGatedInHandbookGlobalSearchAndMemoryRefs() async throws {
        let w = try await WorkWorld.make()
        try Self.writeSlugPage(w)
        await w.model.selectCompany(w.company.id)
        let hb = try #require(w.model.ensureHandbook())
        await hb.reload()
        hb.query = "zebra"
        await hb.runSearch()
        #expect(!hb.hitRows.isEmpty)
        for row in hb.hitRows {
            for slug in Self.n1Slugs { #expect(!row.ref.contains(slug) && !row.text.contains(slug), Comment(rawValue: "\(row)")) }
        }
        // Global search: a hit whose canonical holds a value's slug is dropped.
        let known = try w.store.knownSecretValues(companyId: w.company.id, vault: w.model.secretVault)
        let g = GlobalSearch(store: w.store, files: FileIndexCache(), commits: CommitIndexCache())
        let hits = try await g.search("zebra", filters: SearchFilters(), companyId: w.company.id, reader: .owner, limitPerGroup: 20,
                                      knownValues: known)
        for hit in hits {
            let shown = [hit.ref.canonical, hit.title, hit.subtitle, hit.snippet ?? ""].joined(separator: " ").lowercased()
            for slug in Self.n1Slugs { #expect(!shown.contains(slug), Comment(rawValue: shown)) }
        }
        // A ref chip's canonical (MemoryIndex.document) carries the slug: the gate withholds it.
        let doc = try #require(try MemoryIndex(store: w.store).document(companyId: w.company.id, scope: .owner,
                                                                        ref: "kb:ops/keys#Key \(Self.mixedValue)", now: Store.now()))
        #expect(doc.hit.ref.contains(KBMarkdown.slug(Self.mixedValue)))
        #expect(GlobalSearch.TextGate(knownValues: known).holdsSecret(doc.hit.ref))
        #expect(HandbookPresentation.shown(doc.hit.ref, gate: GlobalSearch.TextGate(knownValues: known)) == RefBodies.withheldText)
    }

    // MARK: Ruling FW-B6-10 (N2): the app's searches match the visible text and cut snippets from the gated text

    static let searchValue = "Qx7Vb9" + "Nm3Kp2Wd5R"

    /// Every `Redactor.minLength`-long run of the value.
    static func fragments(_ v: String) -> [String] {
        let a = Array(v)
        return (0...(a.count - Redactor.minLength)).map { String(a[$0..<($0 + Redactor.minLength)]) }
    }

    static func writeValuePage(_ w: WorkWorld) throws {
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/creds",
                                body: "# Creds\n\nThe deploy key is \(searchValue) and zebra notes follow.\n", knownValues: [])
        try w.store.setSecret(companyId: w.company.id, name: "DEPLOY", value: searchValue, isTest: false, vault: w.model.secretVault)
    }

    @Test func handbookSearchMatchesOnlyVisibleTextAndCutsGatedSnippets() async throws {
        let w = try await WorkWorld.make()
        try Self.writeValuePage(w)
        await w.model.selectCompany(w.company.id)
        let hb = try #require(w.model.ensureHandbook())
        await hb.reload()
        for q in [Self.searchValue, String(Self.searchValue.prefix(10)), String(Self.searchValue.prefix(10)) + "*"] {
            hb.query = q
            await hb.runSearch()
            #expect(hb.searchHits.isEmpty, "no query finds the value: \(q)")
        }
        hb.query = "zebra"
        await hb.runSearch()
        #expect(!hb.searchHits.isEmpty)
        for hit in hb.searchHits {
            for f in Self.fragments(Self.searchValue) { #expect(!(hit.snippet ?? "").contains(f)) }
        }
        for row in hb.hitRows {
            for f in Self.fragments(Self.searchValue) { #expect(!row.text.contains(f) && !row.ref.contains(f)) }
        }
        // Values unreadable: no hits, and the engine says why.
        let blind = HandbookModel(store: w.store, companyId: w.company.id, paths: w.paths, secretVault: UnreadableVault())
        blind.query = "zebra"
        await blind.runSearch()
        #expect(blind.searchHits.isEmpty && blind.error == HandbookModel.searchNeedsValues)
    }

    @Test func memoryWideSearchMatchesOnlyVisibleTextAndCutsGatedSnippets() async throws {
        let w = try await WorkWorld.make()
        try Self.writeValuePage(w)
        try Self.writeSlugPage(w)
        let search = SearchModel(store: w.store, secretVault: w.model.secretVault)
        for q in [Self.searchValue, String(Self.searchValue.prefix(10))] {
            search.query = q
            try await search.run(companyId: w.company.id)
            #expect(search.groups.isEmpty, "no query finds the value: \(q)")
        }
        search.query = "zebra"
        try await search.run(companyId: w.company.id)
        let hits = search.groups.flatMap(\.hits)
        #expect(!hits.isEmpty && search.notice == nil)
        for hit in hits {
            let drawn = [hit.ref, hit.title, hit.snippet ?? ""].joined(separator: " ")
            for f in Self.fragments(Self.searchValue) { #expect(!drawn.contains(f), Comment(rawValue: drawn)) }
            for slug in Self.n1Slugs { #expect(!drawn.lowercased().contains(slug), Comment(rawValue: drawn)) }
        }
        // Values unreadable: no memory groups (messages still search), and a notice.
        let blind = SearchModel(store: w.store, secretVault: UnreadableVault())
        blind.query = "zebra"
        try await blind.run(companyId: w.company.id)
        #expect(blind.groups.isEmpty && blind.notice == SearchModel.memoryNeedsValues)
        let none = SearchModel(store: w.store, secretVault: nil)
        none.query = "zebra"
        try await none.run(companyId: w.company.id)
        #expect(none.groups.isEmpty && none.notice == SearchModel.memoryNeedsValues)
    }

    // MARK: Ruling FW-B6-10 (M1): a newly stored value redraws what the model shows

    @Test func newlyStoredValueRedrawsTheHandbook() async throws {
        let w = try await WorkWorld.make()
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/\(Self.searchValue)", body: "plain words\n", knownValues: [])
        await w.model.selectCompany(w.company.id)
        let hb = try #require(w.model.ensureHandbook())
        await hb.reload()
        #expect(hb.treeRows.contains { $0.node.title.contains(Self.searchValue) }, "not a value yet")
        try w.store.setSecret(companyId: w.company.id, name: "DEPLOY", value: Self.searchValue, isTest: false, vault: w.model.secretVault)
        let changed = B6Flag()
        withObservationTracking { _ = hb.treeRows } onChange: { changed.set() }
        await hb.refresh()
        #expect(changed.isSet, "the stored value redraws the tree")
        #expect(!hb.treeRows.contains { $0.node.title.contains(Self.searchValue) })
        // The same values read again redraw nothing.
        let again = B6Flag()
        withObservationTracking { _ = hb.treeRows } onChange: { again.set() }
        await hb.refresh()
        #expect(!again.isSet)
    }

    // MARK: Ruling FW-B6-10 (M3): error messages naming a path are gated

    @Test func handbookErrorsNamingAPathAreGated() async throws {
        let w = try await WorkWorld.make()
        try w.store.setSecret(companyId: w.company.id, name: "DEPLOY", value: Self.searchValue, isTest: false, vault: w.model.secretVault)
        await w.model.selectCompany(w.company.id)
        let hb = try #require(w.model.ensureHandbook())
        await hb.reload()
        await hb.select("ops/\(Self.searchValue)")
        let error = try #require(hb.error)
        #expect(error.hasPrefix("No handbook page kb:") && !error.contains(Self.searchValue), Comment(rawValue: error))
        await hb.select("ops/clean-missing")
        #expect(hb.error == "No handbook page kb:ops/clean-missing")
    }

    // MARK: Ruling FW-B6-11 (1): a short slug form that is most of its value is gated in kb: refs

    /// 8 characters (gated); its slug `hunter2` (7) is shorter than `Redactor.minLength`.
    static let shortValue = "Hunter2" + "!"
    static let shortSlug = "hunter2"

    @Test func shortSlugFormsAreGatedInKBRefsOnly() {
        let gate = GlobalSearch.TextGate(knownValues: [("HUNTER", Self.shortValue), ("SHORTSLUG", Self.shortSlugValue)])
        let w = RefBodies.withheldText
        for ref in ["kb:runbook#hunter2-rotation", "kb:runbook#rotate-hunter2", "kb:runbook#hunter2", "kb:ops/Hunter2-notes",
                    "KB:ops/hunter2/keys", "see kb:runbook#hunter2-rotation now", "(kb:runbook#hunter2--rotation)",
                    "kb:runbook#hun\u{200B}ter2-rotation"] {
            #expect(gate.holdsSecret(ref), Comment(rawValue: ref))
            #expect(HandbookPresentation.shown(ref, gate: gate) == w, Comment(rawValue: ref))
            #expect(!gate.matchText(ref).lowercased().contains(Self.shortSlug), Comment(rawValue: ref))
        }
        #expect(HandbookPresentation.hitRows([Self.kbHit("kb:runbook#hunter2-rotation")], gate: gate).map(\.ref) == [w])
        // Only whole slug tokens, only in kb: refs: no over-redaction.
        for clean in ["kb:runbook#hunter22-rotation", "kb:runbook#xhunter2", "the hunter2 rotation", "kb:ops/a1#a1-notes",
                      "kb:a1/a1-a1#a1", "kb:runbook#deploy"] {
            #expect(!gate.holdsSecret(clean), Comment(rawValue: clean))
            #expect(gate.matchText(clean) == clean, Comment(rawValue: clean))
        }
        // The shadow blanks the ref, not the rest of the text.
        #expect(gate.matchText("zebra kb:runbook#hunter2-rotation notes") == "zebra   notes")
    }

    /// ops runbook with a `## Hunter2! rotation` section and a company fact citing its ref; then the value is stored.
    static func writeShortSlugWorld(_ w: WorkWorld) throws {
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "runbook",
                                body: "# Runbook\n\n## \(shortValue) rotation\n\nzebra rotate weekly\n", knownValues: [])
        _ = try w.store.remember(companyId: w.company.id, by: w.ceo.id, fact: "Zebra rotation steps live at kb:runbook#hunter2-rotation",
                                 scope: .company, knownValues: [])
        try w.store.setSecret(companyId: w.company.id, name: "HUNTER", value: shortValue, isTest: false, vault: w.model.secretVault)
    }

    @Test func shortSlugValueIsGatedInHandbookGlobalSearchMemoryRefsAndTheSearchOracle() async throws {
        let w = try await WorkWorld.make()
        try Self.writeShortSlugWorld(w)
        await w.model.selectCompany(w.company.id)
        let hb = try #require(w.model.ensureHandbook())
        await hb.reload()
        hb.query = "zebra"
        await hb.runSearch()
        for row in hb.hitRows {
            #expect(!row.ref.lowercased().contains(Self.shortSlug) && !row.text.lowercased().contains(Self.shortSlug), Comment(rawValue: "\(row)"))
        }
        hb.query = Self.shortSlug
        await hb.runSearch()
        #expect(hb.searchHits.isEmpty, "the handbook search can't find the slug")
        // Global search.
        let known = try w.store.knownSecretValues(companyId: w.company.id, vault: w.model.secretVault)
        let g = GlobalSearch(store: w.store, files: FileIndexCache(), commits: CommitIndexCache())
        for q in ["zebra", Self.shortSlug] {
            let hits = try await g.search(q, filters: SearchFilters(), companyId: w.company.id, reader: .owner, limitPerGroup: 20,
                                          knownValues: known)
            if q == Self.shortSlug { #expect(hits.isEmpty, "global search can't find the slug") }
            for hit in hits {
                let shown = [hit.ref.canonical, hit.title, hit.subtitle, hit.snippet ?? ""].joined(separator: " ").lowercased()
                #expect(!shown.contains(Self.shortSlug), Comment(rawValue: shown))
            }
        }
        // The memory-wide search (HANDBOOK and MEMORY groups).
        let search = SearchModel(store: w.store, secretVault: w.model.secretVault)
        search.query = "zebra"
        try await search.run(companyId: w.company.id)
        #expect(!search.groups.isEmpty)
        for hit in search.groups.flatMap(\.hits) {
            let drawn = [hit.ref, hit.title, hit.snippet ?? ""].joined(separator: " ").lowercased()
            #expect(!drawn.contains(Self.shortSlug), Comment(rawValue: drawn))
        }
        search.query = Self.shortSlug
        try await search.run(companyId: w.company.id)
        #expect(search.groups.isEmpty, "no memory group finds the slug")
        // A ref chip's canonical carries the slug: withheld.
        let doc = try #require(try MemoryIndex(store: w.store).document(companyId: w.company.id, scope: .owner,
                                                                        ref: "kb:runbook#\(Self.shortValue) rotation", now: Store.now()))
        #expect(doc.hit.ref.contains(Self.shortSlug))
        #expect(HandbookPresentation.shown(doc.hit.ref, gate: GlobalSearch.TextGate(knownValues: known)) == RefBodies.withheldText)
    }

    // MARK: Ruling FW-B6-11 (2): no public API returns a value-derived hash

    @Test func gateExposesNoValueDerivedHash() throws {
        let a = GlobalSearch.TextGate(knownValues: [("K", Self.searchValue)])
        let b = GlobalSearch.TextGate(knownValues: [("K", Self.searchValue)])
        let c = GlobalSearch.TextGate(knownValues: [("K", Self.searchValue + "x")])
        #expect(a.sameValues(as: b) && !a.sameValues(as: c))
        // The memo key is salted per process: not the plain hash of the values.
        #expect(a.fingerprint != StableHash.fnv1a64(a.expanded.map { "\($0.name)\u{0}\($0.value)" }.joined(separator: "\u{1}")))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let src = try String(contentsOf: root.appendingPathComponent("Sources/BrahmaCore/Show/GlobalSearch.swift"), encoding: .utf8)
        let start = try #require(src.range(of: "public struct TextGate"))
        let end = try #require(src.range(of: "// MARK: Candidates", range: start.upperBound..<src.endIndex))
        for line in src[start.upperBound..<end.lowerBound].split(separator: "\n") where line.contains("public ") {
            let l = line.lowercased()
            #expect(!l.contains("identity") && !l.contains("fingerprint") && !l.contains("hash"), Comment(rawValue: String(line)))
        }
    }


    // MARK: Ruling FW-B6-11 (3): a Handbook error with the values unreadable is the engine's generic message

    @Test func handbookErrorsWithUnreadableValuesAreGenericAndUseTheValuesReadWithThem() async throws {
        let w = try await WorkWorld.make()
        try w.store.setSecret(companyId: w.company.id, name: "DEPLOY", value: Self.searchValue, isTest: false, vault: w.model.secretVault)
        let blind = HandbookModel(store: w.store, companyId: w.company.id, paths: w.paths, secretVault: UnreadableVault())
        await blind.select("ops/\(Self.searchValue)")
        #expect(blind.error == HandbookModel.errorNeedsValues, Comment(rawValue: blind.error ?? "nil"))
        await blind.select("ops/clean-missing")
        #expect(blind.error == HandbookModel.errorNeedsValues, Comment(rawValue: blind.error ?? "nil"))
        // The values read with the error, not the gate read earlier: a page whose path became a value after it was shown.
        let w2 = try await WorkWorld.make()
        _ = try w2.store.kbWrite(companyId: w2.company.id, by: .owner, path: "ops/\(Self.searchValue)", body: "plain\n", knownValues: [])
        let hb = HandbookModel(store: w2.store, companyId: w2.company.id, paths: w2.paths, secretVault: w2.model.secretVault)
        await hb.reload()
        await hb.select("ops/\(Self.searchValue)")
        #expect(hb.error == nil && hb.view != nil)
        try w2.store.setSecret(companyId: w2.company.id, name: "DEPLOY", value: Self.searchValue, isTest: false, vault: w2.model.secretVault)
        #expect(await hb.rollback(to: 99) == false)
        let error = try #require(hb.error)
        #expect(!error.contains(Self.searchValue), Comment(rawValue: error))
    }

    // MARK: Ruling FW-B6-11 (4): a memory-wide hit whose ref doesn't draw as itself is dropped

    @Test func memoryWideHitWithAHiddenCharacterInItsRefIsDropped() {
        let gate = GlobalSearch.TextGate(knownValues: [])
        let bidi = MemoryHit(docId: 2, ref: "res:docs/notes\u{202E}fdp.exe", source: .resource, title: "Notes", snippet: nil,
                             level: .full, tainted: false, taintReason: nil, authorId: nil, itemId: nil, updatedAt: Date(), score: 1)
        let spaced = Self.kbHit("kb:ops/a  b")
        let clean = Self.kbHit("kb:ops/notes")
        #expect(SearchModel.drawable([bidi, spaced, clean], gate: gate).map(\.ref) == ["kb:ops/notes"])
    }

    // MARK: Ruling FW-B6-11 (5): the locked-vault search notice is raised once per locked period

    @Test func lockedVaultSearchNoticeIsRaisedOncePerLockedPeriod() async throws {
        let w = try await WorkWorld.make()
        try Self.writeValuePage(w)
        let vault = LockableVault(w.model.secretVault)
        let app = AppModel(store: w.store, paths: w.paths, secretVault: vault)
        await app.load()
        await app.selectCompany(w.company.id)
        // Ruling G-R (a): search gates through the company's display gate, so a locked period starts when that gate is read
        // and fails (Load secrets forces the read; a poll retries after the backoff).
        vault.locked = true
        await app.refreshDisplayGates(force: true)
        app.search.query = "zebra"
        await app.runSearch()
        #expect(app.errorMessage == SearchModel.memoryNeedsValues)
        app.errorMessage = nil
        await app.runSearch()
        await app.runSearch()
        #expect(app.errorMessage == nil, "not raised again while still locked")
        vault.locked = false
        await app.refreshDisplayGates(force: true)
        await app.runSearch()
        #expect(app.errorMessage == nil)
        vault.locked = true
        await app.refreshDisplayGates(force: true)
        await app.runSearch()
        #expect(app.errorMessage == SearchModel.memoryNeedsValues, "a new locked period raises it again")
    }

}

/// A vault whose values can't be read (a locked Keychain): `knownSecretValues` fails.
struct UnreadableVault: SecretVault {
    struct Locked: Error {}
    func set(companyId: String, name: String, value: String) throws { throw Locked() }
    func value(companyId: String, name: String) throws -> String? { throw Locked() }
    func delete(companyId: String, name: String) throws {}
    func nonInteractive() -> any SecretVault { self }
}

final class B6Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

/// A vault that can be locked (reads fail) and unlocked.
final class LockableVault: SecretVault, @unchecked Sendable {
    private let inner: any SecretVault
    private let lock = NSLock()
    private var isLocked = false
    init(_ inner: any SecretVault) { self.inner = inner }
    var locked: Bool {
        get { lock.withLock { isLocked } }
        set { lock.withLock { isLocked = newValue } }
    }
    func set(companyId: String, name: String, value: String) throws {
        if locked { throw UnreadableVault.Locked() }
        try inner.set(companyId: companyId, name: name, value: value)
    }
    func value(companyId: String, name: String) throws -> String? {
        if locked { throw UnreadableVault.Locked() }
        return try inner.value(companyId: companyId, name: name)
    }
    func delete(companyId: String, name: String) throws { try inner.delete(companyId: companyId, name: name) }
    func nonInteractive() -> any SecretVault { self }
}
