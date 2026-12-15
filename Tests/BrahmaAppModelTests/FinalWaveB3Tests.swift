import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Final wave B3: the refusal state is never LIVE (item 15, R2-4 with C7a m-2 and C7c m-1), a background show-answer auto-open
/// neither moves the shared CHANGES model nor drops an open review draft (items 17 and 21, C7c I-A), and a cut static diff keeps
/// its warning chip (item 19, C7a m-3). The yields are fed to the model directly (`apply`), so nothing here waits on a stream.
@MainActor @Suite(.scratch) struct FinalWaveB3Tests {
    static let gate = GlobalSearch.TextGate(knownValues: [])

    /// The engine's snapshot of the world's live diff and the app's parse of it, plus a forged copy whose sections disagree.
    static func yields(_ cw: ChangesWorld) throws -> (good: ChangesSnapshot, forged: ChangesSnapshot, parsed: DiffModel) {
        let snapshot = try cw.w.store.changesSnapshot(companyId: cw.w.company.id, key: cw.key, compare: .main, reader: .owner, knownValues: [], now: cw.w.now)
        let parsed = DiffModel.parse(patch: snapshot.patch, gate: gate)
        var forged = snapshot
        forged.sectionPaths = Array(snapshot.sectionPaths.dropLast())
        return (snapshot, forged, parsed)
    }

    // MARK: Item 15 — R2-4

    @Test func refusedYieldIsNeverLive() async throws {
        let cw = try await ChangesWorld.make()
        let app = await cw.w.app()
        let m = try #require(app.changes)
        m.select(cw.key)
        let (good, forged, parsed) = try Self.yields(cw)
        m.apply(good, parsed, gen: m.currentGeneration)
        #expect(m.isLive && m.diff != nil && m.error == nil && m.chips.map(\.text) == ["UNCOMMITTED", "LIVE"])
        // A yield the parse can't be verified against: the refusal, and nothing anywhere says LIVE (or STALE: nothing is shown).
        m.apply(forged, parsed, gen: m.currentGeneration)
        #expect(m.error == ChangesTabModel.unverifiedText && m.diff == nil && !m.isLive)
        let texts = m.chips.map(\.text)
        #expect(!texts.contains("LIVE") && !texts.contains("STALE") && texts.contains("UNVERIFIED"), "\(texts)")
        #expect(texts.first == "UNCOMMITTED", "the worktree warning stays: \(texts)")
        // The OPENED tab's header (the static render's chips plus the model's): the refusal state, never LIVE (C7a m-2).
        let body = try await RefBodies.body(for: try cw.w.resolve("\(cw.key):diff@worktree"), store: cw.w.store, companyId: cw.w.company.id,
                                            context: try cw.w.renderContext())
        let shown = app.liveOpenedBody(body)
        #expect(!shown.header.chips.contains { $0.text == "LIVE" } && shown.header.chips.contains { $0.text == "UNVERIFIED" }, "\(shown.header.chips)")
        // The agent-now card builds its chips over the verified diff only (C7c m-1).
        let now = AgentNowModel.verifiedLiveDiff(parsed, paths: forged.sectionPaths, hunks: forged.sectionHunks,
                                                  chips: ChangesTabModel.chips(for: forged, diff: nil, live: true, gate: Self.gate))
        #expect(now.diff == nil && now.refusal == ChangesTabModel.unverifiedText && !now.chips.contains { $0.text == "LIVE" })
        #expect(now.chips.contains { $0.text == "UNVERIFIED" })
        // The next verified yield is live again.
        m.apply(good, parsed, gen: m.currentGeneration)
        #expect(m.isLive && m.error == nil && m.chips.map(\.text) == ["UNCOMMITTED", "LIVE"])
        // A refused yield after the stream stopped: still never LIVE, whatever `stop()` leaves behind.
        m.stop()
        m.apply(forged, parsed, gen: m.currentGeneration)
        #expect(!m.isLive && !m.chips.contains { $0.text == "LIVE" || $0.text == "STALE" })
    }

    // MARK: Items 17 and 21 — C7c I-A

    @Test func showKeepsTheDraftAndSelectKeepsItsOwn() async throws {
        let cw = try await ChangesWorld.make()
        let (m, _) = try cw.model()
        m.select(cw.key)
        let (good, _, parsed) = try Self.yields(cw)
        m.apply(good, parsed, gen: m.currentGeneration)
        let anchor = try #require(m.anchor(fileIndex: 1, hunk: 0, index: 0, side: "new"))
        #expect(m.beginReview(anchor))
        m.setReviewText("Why three?")
        // A show of another item (an auto-open, the OPENED tab's re-show) moves the model but never the draft.
        m.show(key: "ENG-9", compare: .head)
        #expect(m.selectedKey == "ENG-9" && m.review?.draft.text == "Why three?" && m.review?.key == cw.key)
        #expect(!m.canPostReview, "it posts only against the item and compare it was started on")
        // The owner selects the draft's own item again on the board: the draft is still there, and can post once a yield is shown.
        m.select(cw.key)
        #expect(m.review?.draft.text == "Why three?")
        m.apply(good, parsed, gen: m.currentGeneration)
        #expect(m.canPostReview)
        // An explicit board select of a THIRD item is the owner's choice: the draft goes.
        m.select("ENG-8")
        #expect(m.review == nil)
    }

    @Test func backgroundAutoOpenLeavesTheChangesModelAlone() async throws {
        let cw = try await ChangesWorld.make()
        let app = await cw.w.app()
        let m = try #require(app.changes)
        // The owner is on the CHANGES tab, writing a review on the world's item.
        app.selectPreviewTab(PreviewTabID.changes)
        m.select(cw.key)
        try await eventually { m.diff != nil }
        let anchor = try #require(m.anchor(fileIndex: 1, hunk: 0, index: 0, side: "new"))
        #expect(m.beginReview(anchor))
        m.setReviewText("Keep me")
        // An agent's answer to an earlier request arrives: its first ref is ANOTHER item's live diff (a second leased worktree). It
        // opens in the background (the OPENED tab is hidden): the slot takes it, the badge counts it, the body is the live-diff
        // body — and the shared model stays on the owner's item.
        let second = try cw.w.store.createWorkItem(companyId: cw.w.company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "Other work"))
        _ = try GitWorkspace(root: cw.w.workspace).addWorktree(key: second.key)
        let other = WorkRef(kind: .diff, id: second.key, branch: "worktree:\(second.key)")
        let auto = AutoOpen(requestId: "r1", answerMessageId: "m1", refs: [other], by: "@eng-1")
        await app.applyAutoOpen(auto, decision: .openInBackground, title: "Checkout · answered")
        #expect(app.previewNav.opened?.ref.canonical == other.canonical && app.autoOpenBadge == 1)
        #expect(app.selectedPreviewTab == PreviewTabID.changes)
        try await eventually { app.openedBody != nil }
        #expect(app.openedBody?.content == .changes(key: second.key, compare: .main), "\(String(describing: app.openedBody?.content))")
        #expect(m.selectedKey == cw.key && m.compare == .main, "item 21: the hidden OPENED tab never moves the shared model")
        #expect(m.review?.draft.text == "Keep me", "item 17: the draft survives")
        #expect(!app.defersAutoOpen(.openInBackground), "nothing visible would change: no need to queue")
        // The owner looks at the OPENED tab: now, and only now, the model follows the opened live diff — the draft still intact.
        app.selectPreviewTab(PreviewTabID.ref)
        #expect(m.selectedKey == second.key && m.review?.draft.text == "Keep me" && m.review?.key == cw.key)
        // With the OPENED tab visible and a draft with text, the next background answer is queued (left pending for the next poll).
        #expect(app.defersAutoOpen(.openInBackground))
        #expect(!app.defersAutoOpen(.openAndSelect) && !app.defersAutoOpen(.cardOnly), "an owner-awaited answer still opens")
        m.cancelReview()
        #expect(!app.defersAutoOpen(.openInBackground))
        app.selectPreviewTab(nil)
    }

    // MARK: Item 16 — markers keyed by the engine's file identity (C6b N-2, C7c m-3)

    @Test func markersAreKeyedBySection() throws {
        // Two sections whose display paths collide (both withheld); the same text at the same line in each.
        let patch = "diff --git a/one/x.ts b/one/x.ts\n--- a/one/x.ts\n+++ b/one/x.ts\n@@ -1 +1 @@\n-old\n+same\n"
            + "diff --git a/two/x.ts b/two/x.ts\n--- a/two/x.ts\n+++ b/two/x.ts\n@@ -1 +1 @@\n-old\n+same\n"
        let withheld = DiffFile.withheldPath
        let files = [ChangedFile(path: withheld, status: "M", added: 1, removed: 1, patchIndex: 0),
                     ChangedFile(path: withheld, status: "M", added: 1, removed: 1, patchIndex: 1)]
        let identity = ChangesPatch.identity(patch)
        let snapshot = ChangesSnapshot(key: "ENG-1", compare: .main, base: "b", target: "worktree", files: files, added: 2, removed: 2, patch: patch,
                                       truncated: false, tainted: false, taintReason: nil, lastEdit: nil, patchHash: "h", computedAt: Date(),
                                       sectionPaths: identity.paths, sectionHunks: identity.hunks)
        let diff = DiffModel.parse(patch: patch, gate: Self.gate)
        #expect(ChangesTabModel.verify(diff, against: snapshot) == nil)
        let canonical = CompareMode.main.ref(key: "ENG-1").canonical
        let comment = DiffComment(companyId: "c", itemId: "i", kind: DiffComment.comment, path: withheld, side: "new", line: 1,
                                  lineHash: StableHash.fnv1a64("same"), hunkHeader: "@@ -1 +1 @@", compare: canonical, baseSha: "b", text: "t",
                                  eventId: nil, createdAt: Date())
        let (markers, outdated) = ChangesTabModel.place([comment], snapshot: snapshot, diff: diff, compare: .main)
        // Final wave B4 (B3 re-review m-1): a display path two files share names neither; the comment counts as outdated under
        // it — never a marker per file that shares the path, and never a guess at the first.
        #expect(markers.isEmpty && outdated == [withheld: 1], "\(markers.keys) \(outdated)")
        // With one file under that path the marker is keyed by the engine's section.
        var single = snapshot
        single.files = [files[0]]
        let (one, noneStale) = ChangesTabModel.place([comment], snapshot: single, diff: diff, compare: .main)
        #expect(noneStale.isEmpty && one.count == 1 && one[DiffMarkerKey(section: 0, side: "new", line: 1)]?.map(\.id) == [comment.id], "\(one.keys)")
        #expect(one[DiffMarkerKey(section: 1, side: "new", line: 1)] == nil)
        // A comment whose line is gone counts as outdated under its (display) path.
        var stale = comment
        stale.lineHash = StableHash.fnv1a64("nothing like this")
        let (none, gone) = ChangesTabModel.place([stale], snapshot: single, diff: diff, compare: .main)
        #expect(none.isEmpty && gone == [withheld: 1])
    }

    // MARK: Item 27 — C7a M5 (fact and answer ref chips showed the kind only)

    @Test func factAndAnswerRefChipsCarryGatedLabels() throws {
        let w = try RefWorld()
        let secret = "kx-4821-vq-" + "secret"
        let known = [(name: "K", value: secret)]
        let gate = GlobalSearch.TextGate(knownValues: known)
        // The one label rule (the model's, never the view's): the ref's canonical as a final display string (inert mapping, cut),
        // and the kind alone when it holds a stored value.
        #expect(RefChipLabel.text(for: try w.ref("src/a.ts"), gate: gate) == "src/a.ts")
        #expect(RefChipLabel.text(for: WorkRef(kind: .item, id: "ENG-1"), gate: gate) == "ENG-1")
        #expect(RefChipLabel.text(for: try w.ref("src/a.ts:1-20"), gate: gate) == "src/a.ts:1-20")
        #expect(RefChipLabel.text(for: WorkRef(kind: .file, id: "src/\(secret).ts"), gate: gate) == "FILE")
        #expect(RefChipLabel.text(for: WorkRef(kind: .file, id: "src/[1] evil.ts"), gate: gate).contains("evil") == true)
        #expect(!RefChipLabel.text(for: WorkRef(kind: .file, id: "src/[1] evil.ts"), gate: gate).contains("[1]"), "inert: never a citation look-alike")
        #expect(RefChipLabel.text(for: WorkRef(kind: .file, id: String(repeating: "a", count: 400)), gate: gate).count <= RefChipLabel.max + 1)
        // An answer body carries one label per ref, in order.
        let refs = [try w.ref("ENG-1"), try w.ref("src/a.ts"), WorkRef(kind: .file, id: "src/\(secret).ts")]
        var m = Message(id: "m1", companyId: w.company.id, channelId: "ch", senderId: w.eng1.id, text: "See [1] and [2].", createdAt: w.now)
        m.kind = .showAnswer
        let body = RefBodies.answerBody(message: m, refs: refs, by: "@eng-1", knownValues: known)
        guard case .answer(_, _, let shownRefs, _, _, _, _, let labels) = body.content else { Issue.record("not an answer: \(body.content)"); return }
        #expect(shownRefs.count == 3 && labels == ["ENG-1", "src/a.ts", "FILE"], "\(labels)")
        // A fact line built by the resolver's rule carries labels for its refs; one decoded from before the field reads none.
        let line = FactLine(text: "ENG-1 blocked", refs: refs, gate: gate)
        #expect(line.refLabels == ["ENG-1", "src/a.ts", "FILE"])
        let refJSON = String(decoding: try JSONEncoder().encode(WorkRef(kind: .item, id: "ENG-1")), as: UTF8.self)
        let old = try JSONDecoder().decode(FactLine.self, from: Data(("{\"text\":\"t\",\"refs\":[" + refJSON + "]}").utf8))
        #expect(old.refLabels.isEmpty && old.refs.count == 1)
        let again = try JSONDecoder().decode(FactLine.self, from: try JSONEncoder().encode(line))
        #expect(again == line)
    }

    // MARK: Item 19 — C7a m-3

    @Test func cutStaticDiffKeepsItsWarningChip() async throws {
        let cw = try await ChangesWorld.make()
        // 6 000 added lines: the engine cuts the patch at `SafeGit.maxDiffLines`; the body is marked cut and warns in its header.
        try RefWorld.write("src/big.ts", (1...6_000).map { "line \($0)" }.joined(separator: "\n") + "\n", in: cw.wt)
        let body = try RefBodies.bodyNow(for: try cw.w.resolve("\(cw.key):diff@worktree"), store: cw.w.store, companyId: cw.w.company.id,
                                         context: try cw.w.renderContext(), via: nil)
        guard case .diff(let model, _, _) = body.content else { Issue.record("not a diff: \(body.content)"); return }
        #expect(model.truncated, "the cut is the model's flag, so the pane's note shows")
        #expect(body.header.chips.contains { $0.text == "TRUNCATED" && $0.tone == .warn }, "\(body.header.chips)")
        // The live model's chips warn the same way when the parse (not only the engine) cut the diff.
        let snapshot = try cw.w.store.changesSnapshot(companyId: cw.w.company.id, key: cw.key, compare: .main, reader: .owner, knownValues: [], now: cw.w.now)
        var cut = DiffModel()
        cut.truncated = true
        #expect(ChangesTabModel.chips(for: snapshot, diff: cut, live: true, gate: Self.gate).contains { $0.text == "TRUNCATED" })
        // An uncut diff carries no such chip.
        try RefWorld.write("src/big.ts", "one\n", in: cw.wt)
        let small = try RefBodies.bodyNow(for: try cw.w.resolve("\(cw.key):diff@worktree"), store: cw.w.store, companyId: cw.w.company.id,
                                          context: try cw.w.renderContext(), via: nil)
        #expect(!small.header.chips.contains { $0.text == "TRUNCATED" })
    }
}
