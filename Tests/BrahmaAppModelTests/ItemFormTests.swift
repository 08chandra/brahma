import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G10 (spec §6.7, D6): the item editor opens each field redacted when it holds a stored value; a field the redactor
/// can't clean is withheld and read-only (`lockedFields`) and never written back; a save is refused while a placeholder is
/// left in a field it would write.
@MainActor @Suite(.scratch) struct ItemFormTests {
    @Test func redactedFieldsAndLockedFields() async throws {
        let w = try await WorkWorld.make()
        let value = "QzK7p2Lm9Xw4" + "Rt8B"
        let split = value.map(String.init).joined(separator: "\u{200B}")
        let item = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Rotate \(value) today", description: "Old: \(split)", acceptanceCriteria: "done",
            checkSpec: CheckSpec(command: "swift test", timeoutSeconds: 60, paths: [])))
        try w.store.setSecret(companyId: w.company.id, name: "STRIPE_TEST_KEY", value: value, isTest: true, vault: w.model.secretVault)
        let gate = DisplayGate(knownValues: [("STRIPE_TEST_KEY", value)])
        let form = try #require(ItemForm(item: item, handles: w.model.handles, gate: gate))
        #expect(form.title == "Rotate [redacted stored secret STRIPE_TEST_KEY] today")
        #expect(form.lockedFields == [.description])
        #expect(form.description == RefBodies.withheldText)
        #expect(form.checkCommand == "swift test" && form.acceptanceCriteria == "done")
        for field in [form.title, form.description, form.acceptanceCriteria, form.checkCommand, form.touchPaths] {
            #expect(!field.contains(value) && !field.contains(split))
        }
        #expect(form.placeholdersLeft(opened: form) == ["[redacted stored secret STRIPE_TEST_KEY]"])

        // Saving with the placeholder left is refused with the exact text; nothing is written.
        await w.model.refreshDisplayGates(force: true)
        #expect(await w.model.updateItem(key: item.key, form) == nil)
        #expect(w.model.errorMessage == "Remove or replace [redacted stored secret STRIPE_TEST_KEY] before saving: the stored value is never put back.")
        // Without it, the save writes the title; the locked description is never written (it still holds the value).
        var fixed = form
        fixed.title = "Rotate the key today"
        fixed.priority = 1
        let saved = try #require(await w.model.updateItem(key: item.key, fixed))
        #expect(saved.title == "Rotate the key today" && saved.priority == 1)
        #expect(saved.description == item.description, "a locked field is left as stored")
        // A clean item opens raw, with nothing locked.
        let clean = try w.item("Plain title")
        let raw = try #require(ItemForm(item: clean, handles: w.model.handles, gate: gate))
        #expect(raw == ItemForm(item: clean, handles: w.model.handles))
        #expect(raw.lockedFields.isEmpty)
    }
}
