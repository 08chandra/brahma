import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O18 (review minor): the stamp the app's polls compare before they recompute the Results. Which change moves it
/// is tested through the app (`ResultsModelTests.changedDataRefreshes`).
@Suite(.scratch) struct OutcomeStampTests {
    /// The Results read no table the stamp leaves out. A new one belongs in `OutcomeStamp` (and in `changedDataRefreshes`).
    @Test func coversEveryTableRead() throws {
        func tables(_ file: String) throws -> Set<String> {
            let text = try String(contentsOf: planORepoRoot().appending(path: "Sources/BrahmaCore/Outcomes/\(file)"), encoding: .utf8)
            return Set(planOCommentBlanked(text).matches(of: /(?:FROM|JOIN) ([A-Za-z]+)/).map { String($0.1) })
        }
        let stamp = try tables("OutcomeStamp.swift")
        #expect(try tables("OutcomeSummary.swift") == ["workItem", "release", "mainSmokeRun", "previewSurface", "previewState", "turn"])
        #expect(try tables("OutcomeTimeline.swift") == ["workItemEvent", "turn", "release"])
        #expect(try tables("OutcomeSummary.swift").union(tables("OutcomeTimeline.swift")).isSubset(of: stamp))
        // Read through the store's own calls: the pace's inputs, the setting log; the asks are `Store.ownerAskWait`'s.
        #expect(stamp.isSuperset(of: ["company", "ownerSettings", "usageState", "ownerSettingChange"]))
    }

    /// Merges are counted along a chain of stamps from the events added since; other events move nothing.
    @Test func mergesCountedAlongTheChain() throws {
        let r = try OutcomeSummaryTests.Rig()
        let item = try r.store.createWorkItem(companyId: r.c.id, by: .owner, draft: WorkItemDraft(type: .task, title: "A"))
        func stamp(_ after: OutcomeStamp?) throws -> OutcomeStamp {
            try OutcomeStamp.read(store: r.store, companyId: r.c.id, after: after, now: r.now, tz: r.tz)
        }
        func event(_ kind: WorkEventKind) throws {
            try r.store.writer.write { db in try r.store.recordItemEvent(db: db, item: item, actor: "owner", kind: kind, text: "x", now: r.now) }
        }
        try event(.merged)
        let first = try stamp(nil)
        #expect(try stamp(first) == first)
        try event(.commented)
        let second = try stamp(first)
        #expect(second == first)
        try event(.merged)
        let third = try stamp(second)
        #expect(third != second)
        #expect(try stamp(third) == third)
    }
}
