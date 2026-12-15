import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G8 (D1): the memory browser, the resources library, the pending drops and the Handbook's residue draw only gated
/// `Shown` text; a value stored after the text was written is withheld through the observed gate.
@MainActor @Suite(.scratch) struct G8MemoryResourcesTests {
    static let value = "abcdef" + "123456"
    static let gate = DisplayGate(knownValues: [("K", value)])

    static func memoryRow(ref: String = "mem:3", fact: String) -> MemoryRow {
        MemoryRow(idText: "m3", ref: ref, number: 3, kind: "SEMANTIC", type: "FACT", scope: "team pay-\(value)", author: "@eng-1",
                  confidence: "0.90", created: "2026-12-12 10:00", fact: fact, key: nil, isContradicted: false, isTainted: true,
                  taintReason: "read F-\(value)", isExpired: false, isInherited: true, isRemoved: false, isPurged: false)
    }

    /// MemoryBrowserModelTests.rowsAndDeleteAlertAreGated.
    @Test func memoryRowsAndDeleteAlertAreGated() throws {
        let row = Self.memoryRow(fact: "the deploy key is \(Self.value)").shown(gate: Self.gate)
        #expect(row.fact.isWithheld && row.factLine.isWithheld && row.scope.isWithheld && row.trust.isWithheld)
        #expect(row.ref.text == "mem:3" && row.author.text == "@eng-1" && row.flags.map(\.text) == ["TAINTED", "INHERITED"])
        #expect(row.deleteConfirm.text == "Delete mem:3? Its text is erased; a tombstone remains.")
        let held = Self.memoryRow(ref: "mem:\(Self.value)", fact: "x").shown(gate: Self.gate)
        #expect(held.ref.isWithheld && !held.deleteConfirm.text.contains(Self.value))
        #expect(Self.memoryRow(fact: "plain").shown(gate: .unread).fact.isWithheld)
        let model = MemoryBrowserModel(store: try Store.inMemory(), companyId: "c", displayGate: { Self.gate })
        model.notice = "copied 1 entry from @\(Self.value) to @b"
        model.error = "Couldn't read memory: \(Self.value)"
        #expect(model.shownNotice?.isWithheld == true && model.shownError?.isWithheld == true)
    }

    static func resourceRow(ref: String = "F-2", name: String, reason: String = "outside content") -> ResourceRow {
        ResourceRow(idText: "r2", ref: ref, number: 2, kind: .file, name: name, kindLabel: "MD", sizeText: "8 B", scopeLabel: "company",
                    readersText: "everyone", trustChip: .external(reason: reason), scanChip: "REDACTED", sha12: "0123456789ab",
                    mirrorPath: nil, addedText: "2026-12-12 10:00", isPurged: false, parentRef: nil)
    }

    /// ResourcesPresentationTests.rowsTooltipsAndPurgeAlertAreGated.
    @Test func resourceRowsTooltipsAndPurgeAlertAreGated() {
        let row = Self.resourceRow(name: "keys-\(Self.value).md", reason: "fetched from \(Self.value).example").shown(gate: Self.gate)
        #expect(row.name.isWithheld && row.trustTooltip.isWithheld && row.ref.text == "F-2" && row.actionRef == "F-2")
        #expect(row.scan == .redacted && row.mirrorPath.text == "—" && row.trustAction.text == "I vouch for this file")
        #expect(row.purgeConfirm.text.hasPrefix("Purge F-2? This deletes the file"))
        let held = Self.resourceRow(ref: "F-\(Self.value)", name: "a").shown(gate: Self.gate)
        #expect(held.ref.isWithheld && !held.purgeConfirm.text.contains(Self.value) && held.actionRef == "F-\(Self.value)")
        #expect(Self.resourceRow(name: "plain.md").shown(gate: .unread).name.isWithheld)
    }

    /// pendingDropChipsAreGated: a link's host and path, the remove label and the trust tooltip.
    @Test func pendingDropChipsAreGated() {
        let drop = PendingDrop(plan: DropPlan(skipped: [".git/\(Self.value)"]), chip: .external(reason: "from \(Self.value)"),
                               link: "https://\(Self.value).example/x")
        let shown = drop.shown(gate: Self.gate)
        #expect(shown.name.isWithheld && shown.trustTooltip.isWithheld && shown.skippedHelp.isWithheld)
        #expect(!shown.removeLabel.text.contains(Self.value) && shown.kindLabel.text == "LINK")
        let clean = PendingDrop(plan: DropPlan(), chip: .fromYou, link: "https://example.com/docs").shown(gate: Self.gate)
        #expect(clean.name.text == "example.com/docs" && clean.removeLabel.text == "Remove example.com/docs")
        #expect(SecretSheetState(id: UUID(), title: "This file looks like it contains a secret (\(Self.value), line 1)",
                                 canStoreAsSecret: true, canUploadRedacted: true, showsUploadAnyway: false)
            .shownTitle(gate: Self.gate).isWithheld)
    }

    /// HandbookModelTests.errorStripIsGated: an error quoting a path that holds a value; the tree, the hits' and the page's
    /// strings typed `Shown`.
    @Test func handbookErrorStripIsGated() async throws {
        let w = try await WorkWorld.make()
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/\(Self.value)", body: "# Keys \(Self.value)\n\nwords\n",
                                knownValues: [])
        let hb = HandbookModel(store: w.store, companyId: w.company.id, paths: w.paths, secretVault: w.model.secretVault,
                               displayGate: { Self.gate }, refreshGate: {})
        await hb.reload()
        await hb.report("Couldn't export to /tmp/\(Self.value)/out")
        let error = try #require(hb.shownError)
        #expect(!error.text.contains(Self.value))
        #expect(hb.shownTreeRows.contains { $0.title.isWithheld })
        #expect(!hb.shownTreeRows.contains { $0.title.text.contains(Self.value) })
        await hb.select("ops/\(Self.value)")
        #expect(hb.shownHeaderLine.isWithheld && hb.shownPageTitle?.isWithheld == true)
        #expect(hb.shownBlocks.allSatisfy { $0.heading?.isWithheld ?? true })
    }
}
