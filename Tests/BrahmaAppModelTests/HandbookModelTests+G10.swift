import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

extension HandbookModelTests {
    /// Plan G10 (D6): a page holding a stored value opens redacted; saving it with the placeholder is refused with the exact
    /// text; once the placeholder is gone it saves, and the stored page holds neither the value nor the placeholder.
    @Test func redactedEditRoundTrip() async throws {
        let w = try world()
        let value = "QzK7p2Lm9Xw4" + "Rt8B"
        try w.write("Ops/Billing", "# Billing\n\nThe test key is \(value) for now.")
        try w.store.setSecret(companyId: w.acme.id, name: "STRIPE_TEST_KEY", value: value, isTest: true, vault: w.app.secretVault)
        let hb = try await w.handbook()
        await hb.select("Ops/Billing")
        let base = try #require(hb.view?.page.revision)
        #expect(hb.canEdit)
        let draft = try #require(hb.editDraft)
        #expect(draft.text.contains("[redacted stored secret STRIPE_TEST_KEY]"))
        #expect(!draft.text.contains(value))
        #expect(draft.placeholders == ["[redacted stored secret STRIPE_TEST_KEY]"])
        #expect(await hb.save(edit: draft.text, baseRevision: base) == false)
        #expect(hb.error == "Remove or replace [redacted stored secret STRIPE_TEST_KEY] before saving: the stored value is never put back.")
        #expect(hb.view?.page.revision == base, "nothing was written")
        // An owner-typed placeholder is refused too.
        #expect(await hb.save(edit: "# Billing\n\n[redacted MINE]", baseRevision: base) == false)
        let edited = draft.text.replacingOccurrences(of: "[redacted stored secret STRIPE_TEST_KEY]", with: "in the vault")
        #expect(await hb.save(edit: edited, baseRevision: base))
        #expect(hb.error == nil)
        let stored = try #require(try w.store.kbRead(companyId: w.acme.id, reader: .owner, path: "Ops/Billing"))
        #expect(!stored.text.contains(value) && !stored.text.contains("[redacted"))
        #expect(stored.text.contains("in the vault"))
        // A conflict is still refused on the revision.
        #expect(await hb.save(edit: edited + "\nmore", baseRevision: base) == false)
        #expect(hb.error?.contains("changed since revision") == true)
    }

    /// A clean page opens on its own text, unchanged.
    @Test func cleanPageEditsRawAsBefore() async throws {
        let w = try world()
        try w.write("Engineering/Notes", "# Notes\n\none \u{2014} two")
        let hb = try await w.handbook()
        await hb.select("Engineering/Notes")
        #expect(hb.canEdit)
        let draft = try #require(hb.editDraft)
        #expect(draft.text == hb.view?.text)
        #expect(draft.placeholders.isEmpty)
        #expect(await hb.save(edit: draft.text + "\n\nthree", baseRevision: 1))
        #expect(hb.view?.revision == 2)
    }

    /// Values that can't be read: no editor opens.
    @Test func nilGateOpensNoEditor() async throws {
        let w = try world()
        try w.write("Engineering/Notes", "# Notes\n\none")
        // A stored secret the blind vault can't read.
        try w.store.setSecret(companyId: w.acme.id, name: "BLIND_KEY", value: "QzK7p2Lm9Xw4Rt8B", isTest: true, vault: w.app.secretVault)
        let blind = HandbookModel(store: w.store, companyId: w.acme.id, paths: w.paths, secretVault: UnreadableVault())
        await blind.reload()
        await blind.select("Engineering/Notes")
        #expect(blind.editDraft == nil)
        #expect(!blind.canEdit)
        let item = try w.store.createWorkItem(companyId: w.acme.id, by: .owner, draft: WorkItemDraft(type: .task, title: "clean"))
        #expect(ItemForm(item: item, handles: [:], gate: .unread) == nil)
    }
}
