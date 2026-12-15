import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Final wave B4, the B3 re-review carries: a refusal raised by a board or item reload is never LIVE anywhere (I-1, C7a m-2), and a
/// comment on a display path more than one file shows gets no anchor (m-1). The yields are fed to the model directly (`apply`).
@MainActor @Suite(.scratch) struct FinalWaveB4Tests {
    static let gate = GlobalSearch.TextGate(knownValues: [])

    /// A model whose stored-values loader refuses (the vault can't be read): every board and item reload fails.
    static func refusingModel(_ cw: ChangesWorld) throws -> ChangesTabModel {
        let live = LiveChanges(store: cw.w.store, interval: .milliseconds(100), idle: .milliseconds(100))
        let now = cw.w.now
        return ChangesTabModel(store: cw.w.store, live: live, companyId: cw.w.company.id, owner: try cw.w.owner(),
                               knownValues: { throw WorkError.forbidden(Store.refUnavailable) }, defaults: TestDefaults.make("changes-b4"), clock: { now })
    }

    // MARK: B3 I-1

    @Test func reloadRefusalIsNeverLive() async throws {
        let cw = try await ChangesWorld.make()
        let app = await cw.w.app()
        let m = try Self.refusingModel(cw)
        app.changes = m
        m.select(cw.key)
        let (good, _, parsed) = try FinalWaveB3Tests.yields(cw)
        m.apply(good, parsed, gen: m.currentGeneration)
        #expect(m.isLive && m.error == nil && m.chips.map(\.text) == ["UNCOMMITTED", "LIVE"])
        let body = try await RefBodies.body(for: try cw.w.resolve("\(cw.key):diff@worktree"), store: cw.w.store, companyId: cw.w.company.id,
                                            context: try cw.w.renderContext())
        #expect(app.liveOpenedBody(body).header.chips.contains { $0.text == "LIVE" })
        // The board reload refuses: the refusal state — the diff is kept, but nothing says LIVE, in the model's chips or the OPENED header.
        await m.refreshBoard()
        #expect(m.error == Store.refUnavailable && m.diff != nil && !m.isLive, "\(String(describing: m.error))")
        #expect(m.chips.map(\.text) == ["UNCOMMITTED", "STALE"], "\(m.chips.map(\.text))")
        let shown = app.liveOpenedBody(body).header.chips.map(\.text)
        #expect(!shown.contains("LIVE") && shown.contains("STALE"), "\(shown)")
        // The next verified yield is live again; an item reload that refuses ends it again.
        m.apply(good, parsed, gen: m.currentGeneration)
        #expect(m.isLive && m.error == nil && m.chips.map(\.text) == ["UNCOMMITTED", "LIVE"])
        await m.refreshItem()
        #expect(m.error == Store.refUnavailable && !m.isLive && !m.chips.contains { $0.text == "LIVE" })
        #expect(!app.liveOpenedBody(body).header.chips.contains { $0.text == "LIVE" })
        app.changes = nil
    }

    // MARK: B3 m-1

    @Test func ambiguousDisplayPathGetsNoAnchor() async throws {
        let cw = try await ChangesWorld.make()
        let (m, _) = try cw.model()
        m.select(cw.key)
        // Two sections whose display paths collide (both withheld).
        let patch = "diff --git a/one/x.ts b/one/x.ts\n--- a/one/x.ts\n+++ b/one/x.ts\n@@ -1 +1 @@\n-old\n+same\n"
            + "diff --git a/two/x.ts b/two/x.ts\n--- a/two/x.ts\n+++ b/two/x.ts\n@@ -1 +1 @@\n-old\n+same\n"
        let withheld = DiffFile.withheldPath
        let identity = ChangesPatch.identity(patch)
        func snapshot(_ files: [ChangedFile]) -> ChangesSnapshot {
            ChangesSnapshot(key: cw.key, compare: .main, base: "b", target: "worktree", files: files, added: 2, removed: 2, patch: patch,
                            truncated: false, tainted: false, taintReason: nil, lastEdit: nil, patchHash: "h", computedAt: cw.w.now,
                            sectionPaths: identity.paths, sectionHunks: identity.hunks)
        }
        let colliding = snapshot([ChangedFile(path: withheld, status: "M", added: 1, removed: 1, patchIndex: 0),
                                  ChangedFile(path: withheld, status: "M", added: 1, removed: 1, patchIndex: 1)])
        let parsed = DiffModel.parse(patch: patch, gate: Self.gate)
        m.apply(colliding, parsed, gen: m.currentGeneration)
        #expect(m.diff != nil && m.error == nil)
        #expect(m.anchor(fileIndex: 0, hunk: 0, index: 1, side: "new") == nil && m.anchor(fileIndex: 1, hunk: 0, index: 1, side: "new") == nil,
                "no anchor on a path two files show")
        // Distinct display paths: both anchor, each with its own path.
        let distinct = snapshot([ChangedFile(path: "one/x.ts", status: "M", added: 1, removed: 1, patchIndex: 0),
                                 ChangedFile(path: "two/x.ts", status: "M", added: 1, removed: 1, patchIndex: 1)])
        m.apply(distinct, parsed, gen: m.currentGeneration)
        #expect(m.anchor(fileIndex: 0, hunk: 0, index: 1, side: "new")?.path == "one/x.ts")
        #expect(m.anchor(fileIndex: 1, hunk: 0, index: 1, side: "new")?.path == "two/x.ts")
    }
}
