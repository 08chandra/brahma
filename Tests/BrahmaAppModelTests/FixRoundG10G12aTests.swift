import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// G10–G12a fix round 1: the engine's banners draw while values can't be read (MUST 1); a value stored while an editor is
/// open is never saved back (MUST 2); a theme component takes no raw `String` (MUST 3, `DisplayLintTests`).
@MainActor @Suite(.scratch) struct FixRoundG10G12aTests {
    static let value = "QzK7p2Lm9Xw4" + "Rt8B"

    /// MUST 1: with the values unread (the app-wide gate `.unread`), the secrets, stop, sandbox and hold banners are the
    /// engine's sentences, never withheld; a banner naming secrets drops the names rather than the banner.
    @Test func bannersDrawUnderAnUnreadGate() async throws {
        let (store, paths) = try makeHome()
        let company = try store.createCompany(name: "Acme", goal: "Build", workspacesRoot: paths.workspaces)
        try store.setSecret(companyId: company.id, name: "KEY_1", value: Self.value, isTest: false, vault: MemoryVault())
        let model = AppModel(store: store, paths: paths, secretVault: UnreadableVault())
        model.navDefaults = TestDefaults.make("fixround-banners")
        // Minor: before the first snapshot there is no company to union: unread, not a gate over no values.
        #expect(model.appWideGate == .unread)
        await model.load()
        await model.selectCompany(company.id)
        await model.tick(forceSnapshot: true)
        #expect(model.appWideGate == .unread)
        #expect(model.shownSecretsBanner == EngineLabels.valuesUnreadBanner)
        #expect(model.shownSecretsBanner?.isWithheld == false)
        model.secretsBanner = "Brahma can't read 1 secret(s) without your permission (KEY_1); agents are paused."
        #expect(model.shownSecretsBanner == EngineLabels.secretsHeldBanner)
        model.secretsBanner = AppModel.noSecretStoreBanner
        #expect(model.shownSecretsBanner == EngineLabels.noSecretStoreBanner)
        await model.stopEverything()
        #expect(model.shownStopBanner == EngineLabels.stopBanner)
        #expect(model.shownStopBanner?.isWithheld == false)
        await model.resumeAfterStop()
        #expect(model.shownStopBanner == nil)
        // SVC-10: what to do about a restore that has not finished is said all the same; only its path is not.
        let date = Date(timeIntervalSince1970: 1_781_107_200.25)
        for files in ["home-x", nil] {
            for path in ["/b/x.sqlite", nil] {
                let restore = UnfinishedRestore(snapshot: "x.sqlite", path: path, time: date, files: files), note = try restore.note()
                try await store.writer.write { db in
                    try db.execute(sql: "DELETE FROM engineStop")
                    try EngineStopRow(since: Date(), by: "unfinished restore", note: note).insert(db)
                }
                await model.tick(forceSnapshot: true)
                let shown = try #require(model.shownUnfinishedRestore)
                #expect(shown == model.shownStopBanner && !shown.isWithheld && !shown.text.contains("x.sqlite"))
                let words = restore.sentence.components(separatedBy: " has not finished. ")[1]
                #expect(shown.text.contains(words.replacingOccurrences(of: "/b/x.sqlite", with: "<snapshot>")), "\(shown.text)")
            }
        }
        await model.resumeAfterStop()
        for reason in [HoldReason.network, .account, .cli, .disk] {
            let hold = EngineHold(reason: reason, detail: "2.1.0", since: Date(timeIntervalSince1970: 0))
            let shown = HoldText.shownBanner(hold, gate: .unread)
            #expect(!shown.isWithheld, "\(reason)")
            #expect(!shown.text.contains("2.1.0"), "the detail is dropped when it can't be gated")
            let read = HoldText.shownBanner(hold, gate: DisplayGate(knownValues: []))
            #expect(read.text == HoldText.banner(hold), "a read gate draws the banner as written")
        }
        #expect(EngineLabels.valuesUnreadBanner.text == AppModel.displayGateUnreadBanner)
        #expect(EngineLabels.noSecretStoreBanner.text == AppModel.noSecretStoreBanner)
    }

    /// MUST 2: a value stored after the item form opened (its text then drawn raw) is refused when a changed field holds it,
    /// with the values read at save time; an untouched field is never written.
    @Test func updateItemRefusesAValueStoredAfterTheFormOpened() async throws {
        let w = try await WorkWorld.make()
        let item = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Rotate \(Self.value) today", description: "plain", acceptanceCriteria: "done"))
        await w.model.refreshDisplayGates(force: true)
        let before = w.model.displayGate(for: w.company.id)
        let opened = try #require(ItemForm(item: item, handles: w.model.handles, gate: before))
        #expect(opened.title.contains(Self.value), "not a value yet: drawn raw")
        try w.store.setSecret(companyId: w.company.id, name: "LATE_KEY", value: Self.value, isTest: true, vault: w.model.secretVault)
        await w.model.refreshDisplayGates(force: true)
        #expect(w.model.displayGate(for: w.company.id).fingerprint != before.fingerprint, "the form's task key changes")
        var edited = opened
        edited.title = "Rotate \(Self.value) today, please"
        #expect(await w.model.updateItem(key: item.key, edited) == nil)
        #expect(w.model.errorMessage == ItemForm.holdsValueRefusal([.title]))
        #expect(w.model.errorMessage?.contains(Self.value) == false)
        // The untouched title is not written back; another field saves.
        var other = opened
        other.description = "rotated"
        let saved = try #require(await w.model.updateItem(key: item.key, other))
        #expect(saved.description == "rotated" && saved.title == item.title)
        // Reopened through the new gate, the form is redacted.
        let reopened = try #require(ItemForm(item: saved, handles: w.model.handles, gate: w.model.displayGate(for: w.company.id)))
        #expect(!reopened.title.contains(Self.value) && reopened.redactedFields == [.title])
    }

    /// Minor: a placeholder the engine wrote into a clean field blocks the save only once that field is changed, as the
    /// model checks; a field that opened redacted blocks it untouched.
    @Test func placeholdersBlockOnlyFieldsTheSaveWrites() async throws {
        let w = try await WorkWorld.make()
        let item = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Key was [redacted stored secret OLD]", description: "plain", acceptanceCriteria: "done"))
        await w.model.refreshDisplayGates(force: true)
        let gate = w.model.displayGate(for: w.company.id)
        let opened = try #require(ItemForm(item: item, handles: w.model.handles, gate: gate))
        #expect(opened.redactedFields.isEmpty)
        var form = opened
        form.description = "changed"
        #expect(form.placeholdersLeft(opened: opened).isEmpty)
        #expect(form.saveRefusal(opened: opened, gate: gate) == nil)
        #expect(await w.model.updateItem(key: item.key, form)?.description == "changed")
        form.title = "Key was [redacted stored secret OLD] (rotated)"
        #expect(form.placeholdersLeft(opened: opened) == ["[redacted stored secret OLD]"])
        #expect(form.saveRefusal(opened: opened, gate: gate) != nil)
    }

    /// Minor: a draft says whether the gate redacted it, not whether placeholders are in it.
    @Test func redactedDraftKnowsWhetherTheGateRedacted() {
        let gate = DisplayGate(knownValues: [("K", Self.value)])
        let engineWritten = gate.redacted("was [redacted stored secret K]")
        #expect(engineWritten?.heldValue == false && engineWritten?.placeholders == ["[redacted stored secret K]"])
        #expect(gate.redacted("now \(Self.value)")?.heldValue == true)
    }
}

extension ShownRowsTests {
    /// Plan G12a: the ref kind chips and Show group titles drawn as `Shown` are the model's strings, letter for letter.
    @Test func kindChipsAndGroupTitlesMatch() {
        for k in WorkRefKind.allCases { #expect(k.shownChip.text == k.rawValue.uppercased()) }
        for g in ShowGroup.allCases { #expect(g.shownTitle.text == ShowBarModel.groupTitle(g)) }
        #expect(StorageModel.shownTitle.text == StorageModel.title)
        #expect(PreviewBodies.shownCantShowTitle.text == PreviewBodies.cantShowTitle && PreviewBodies.shownTookTooLong.text == PreviewBodies.tookTooLong)
        #expect(ArtifactScripts.shownOnChip.text == ArtifactScripts.onChip && ArtifactScripts.shownOffChip.text == ArtifactScripts.offChip)
        #expect(BudgetModel.shownPanels.map(\.text) == BudgetModel.panels)
    }
}

extension HandbookModelTests {
    /// MUST 2: a value stored while the page editor is open changes the gate's token, and the editor's text is redacted
    /// again (`redraft`).
    @Test func openEditorRedactsAValueStoredWhileOpen() async throws {
        let w = try world()
        let value = FixRoundG10G12aTests.value
        try w.write("Ops/Notes", "# Notes\n\nThe key is \(value) for now.")
        let hb = try await w.handbook()
        await hb.select("Ops/Notes")
        let draft = try #require(hb.editDraft)
        #expect(draft.text.contains(value) && !draft.heldValue)
        let token = hb.gateToken
        try w.store.setSecret(companyId: w.acme.id, name: "LATE_KEY", value: value, isTest: true, vault: w.app.secretVault)
        await w.app.refreshDisplayGates(force: true)
        #expect(hb.gateToken != token)
        let again = try #require(hb.redraft(draft.text))
        #expect(!again.text.contains(value) && again.heldValue)
    }
}
