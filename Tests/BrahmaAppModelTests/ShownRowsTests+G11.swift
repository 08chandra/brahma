import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

extension ShownRowsTests {
    /// Plan G11 (D1): an error whose description quotes a path holding a stored value is drawn withheld, on the app's alert
    /// and on every owner model that draws an error; the engine's own wording passes.
    @Test func errorDescriptionsAreGated() async throws {
        let w = try await WorkWorld.make()
        let value = "QzK7p2Lm9Xw4" + "Rt8B"
        try w.store.setSecret(companyId: w.company.id, name: "G11_KEY", value: value, isTest: true, vault: w.model.secretVault)
        await w.model.refreshDisplayGates(force: true)
        w.model.report("Couldn't read /tmp/\(value)/notes.md: no such file")
        #expect(w.model.shownError == .withheld)
        w.model.dismissError()
        #expect(w.model.shownError == nil)
        w.model.report("Couldn't read /tmp/plain/notes.md")
        #expect(w.model.shownError?.text == "Couldn't read /tmp/plain/notes.md")
        // App-wide text is gated against every company's values.
        #expect(w.model.appWideGate.holds("x \(value) y"))
        let gate = w.model.displayGate(for: w.company.id)
        let settings = SettingsModel(store: w.store, owner: nil)
        settings.error = "Couldn't save \(value)"
        #expect(settings.shownError(gate: gate) == .withheld)
        let backups = BackupsModel(store: w.store, paths: w.paths)
        backups.error = "rclone failed for \(value):crypt"
        #expect(backups.shownError(gate: w.model.appWideGate) == .withheld)
        let storage = StorageModel(store: w.store, paths: w.paths)
        storage.error = "Couldn't size /x/\(value)"
        #expect(storage.shownError(gate: w.model.appWideGate) == .withheld)
        let access = AccessModel(store: w.store)
        access.error = "Couldn't revoke \(value)"
        #expect(access.shownError(gate: gate) == .withheld)
        #expect(settings.shownError(gate: .unread) == .withheld, "values unread: withheld")
    }

    /// Plan G11: a file card's name, publisher and accessibility label are gated (agent-written names).
    @Test func fileCardAccessibilityLabelIsGated() {
        let value = "QzK7p2Lm9Xw4" + "Rt8B"
        let gate = DisplayGate(knownValues: [("K", value)])
        let card = ShownFileCard.make(name: "\(value).step", kind: .cad, bytes: 2048, publishedBy: "@eng-1", gate: gate)
        #expect(card.name == .withheldLine)
        #expect(card.accessibilityLabel.isWithheld)
        #expect(!card.accessibilityLabel.text.contains(value))
        let clean = ShownFileCard.make(name: "part.step", kind: .cad, bytes: 2048, publishedBy: "@eng-1", gate: gate)
        #expect(clean.accessibilityLabel.text == "File part.step, CAD, 2 KB, published by @eng-1")
        #expect(clean.kind.text == "CAD" && clean.publishedBy.text == "@eng-1")
    }
}

extension ShownRowsTests {
    /// Plan G11: the engine sentences drawn as `Shown` are BrahmaCore's constants, letter for letter.
    @Test func engineLabelsMatchTheirConstants() {
        #expect(EngineLabels.stopConfirm.text == EmergencyStop.confirmText)
        #expect(EngineLabels.stopBanner.text == EmergencyStop.bannerText)
        #expect(EngineLabels.stopButton.text == EmergencyStop.buttonTitle)
        #expect(EngineLabels.fullWarning.text == SettingsModel.fullWarning)
        #expect(EngineLabels.testKeyCaption.text == SecretsForm.testKeyCaption)
        #expect(EngineLabels.fullAccessLabel.text == "Full access: " + SettingsModel.fullWarning)
        for p in AutonomyPreset.allCases { #expect(p.shownTitle.text == p.title) }
        for p in HostingProviderID.allCases { #expect(p.shownTitle.text == p.title) }
        for p in PermissionProfile.allCases { #expect("\(p.segmentTitle)" == SettingsModel.profileTitle(p).text) }
        for d in PushDetail.allCases { #expect("\(d.segmentTitle)" == d.rawValue) }
        for g in GrantScope.allCases { #expect("\(g.segmentTitle)" == g.rawValue) }
        for d in GrantDuration.allCases { #expect("\(d.segmentTitle)" == d.rawValue) }
        for m in MapMode.allCases { #expect("\(m.segmentTitle)" == m.title) }
    }
}
