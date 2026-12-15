import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G final fix wave 2: the scoped re-review's minors (the MUST, the HTML scan, is in `WebPreviewGateTests`).
@MainActor @Suite(.scratch) struct FinalFixWave2GTests {
    static let value = "Fw2QzK7p2" + "LmXw4Rt8C"
    static var gate: DisplayGate { DisplayGate(knownValues: [("FW2_KEY", value)]) }

    static func source(_ relative: String) throws -> String {
        try String(contentsOf: DisplayLint.packageRoot.appending(path: relative), encoding: .utf8)
    }

    // MARK: The app-wide gate is built off the main actor, its token kept

    /// With two companies, `refreshDisplayGates` builds the union off the main actor and publishes it with the per-company
    /// gates: `appWideGate` is then a cache hit (nothing built on the main actor), and a quiet refresh keeps its token.
    @Test func appWideUnionIsBuiltWithTheRefresh() async throws {
        let w = try await WorkWorld.make()
        let beta = try w.store.createCompany(name: "Beta", goal: "Build", workspacesRoot: w.paths.workspaces)
        let other = "Bt2QzK7p2" + "LmXw4Rt8D"
        try w.store.setSecret(companyId: w.company.id, name: "FW2_KEY", value: Self.value, isTest: true, vault: w.model.secretVault)
        try w.store.setSecret(companyId: beta.id, name: "FW2_OTHER_KEY", value: other, isTest: true, vault: w.model.secretVault)
        await w.model.tick(forceSnapshot: true)
        await w.model.refreshDisplayGates(force: true)
        #expect(w.model.displayGateCompanyIds.count == 2)
        let cache = try #require(w.model.appWideGateCache, "built with the refresh")
        #expect(cache.key == w.model.appWideGateKey)
        let gate = w.model.appWideGate
        #expect(gate.fingerprint == cache.gate.fingerprint)
        #expect(gate.holds("x \(Self.value) y") && gate.holds("x \(other) y"))
        await w.model.refreshDisplayGates(force: true)
        #expect(w.model.appWideGate.fingerprint == gate.fingerprint, "same values: same token")
    }

    // MARK: A prefilled form opened while the values were unread re-opens once they read

    @Test func formOpenedUnreadReopensWhenTheValuesRead() {
        let stored = MergeSettings(mainCheck: CheckSpec(command: "swift test", timeoutSeconds: 60), batchSize: 2, strategy: .ff)
        let blind = MergeSettingsForm(stored, gate: .unread)
        #expect(blind.lockedFields == [.mainCheckCommand, .timeoutSeconds])
        let reopened = blind.gateChanged(opened: blind, reopened: MergeSettingsForm(stored, gate: Self.gate), gate: Self.gate)
        #expect(reopened.form.lockedFields.isEmpty && reopened.form[.mainCheckCommand] == "swift test")
        #expect(reopened.opened == reopened.form && reopened.notice == nil)
        // Edited since it opened: re-gated, the edit kept, the notice given.
        let held = MergeSettings(mainCheck: CheckSpec(command: "deploy \(Self.value)", timeoutSeconds: 60), batchSize: 2, strategy: .ff)
        let open = MergeSettingsForm(held, gate: DisplayGate(knownValues: []))
        var edited = open
        edited.batchSize = "4"
        let re = edited.gateChanged(opened: open, reopened: MergeSettingsForm(held, gate: Self.gate), gate: Self.gate)
        #expect(re.form.batchSize == "4" && re.form.redactedFields == [.mainCheckCommand] && re.opened == open)
        #expect(re.notice == EngineLabels.redactedMidEdit)
        // The ntfy form the same way.
        var prefs = OwnerPrefs.defaults
        prefs.pushTopic = "alerts-\(Self.value)"
        let ntfyOpen = PushNtfyForm(prefs, gate: DisplayGate(knownValues: []))
        var ntfyEdited = ntfyOpen
        ntfyEdited.server = "https://ntfy.example.com"
        let ntfy = ntfyEdited.gateChanged(opened: ntfyOpen, reopened: PushNtfyForm(prefs, gate: Self.gate), gate: Self.gate)
        #expect(ntfy.notice == EngineLabels.redactedMidEdit && ntfy.form.server == "https://ntfy.example.com")
        let ntfyBlind = PushNtfyForm(prefs, gate: .unread)
        let ntfyRead = ntfyBlind.gateChanged(opened: ntfyBlind, reopened: PushNtfyForm(prefs, gate: Self.gate), gate: Self.gate)
        #expect(ntfyRead.form.lockedFields.isEmpty && ntfyRead.form.redactedFields == [.topic])
    }

    /// The views re-gate on the gate token through `gateChanged` and draw the notice (source pins).
    @Test func settingsViewsRegateOnTheToken() throws {
        let merge = try Self.source("Sources/BrahmaApp/Views/MergeSettingsSheet.swift")
        #expect(merge.contains("form.gateChanged(opened: opened, reopened: model.gatedMergeSettingsForm, gate: model.companyGate)"))
        #expect(merge.contains("opened = change.opened"))
        let hosting = try Self.source("Sources/BrahmaApp/Views/HostingPanel.swift")
        #expect(hosting.contains("form.gateChanged(opened: opened"))
        let settings = try Self.source("Sources/BrahmaApp/Views/CompanySettingsView.swift")
        #expect(settings.contains("ntfy.gateChanged(opened: ntfyOpened"))
        #expect(settings.contains("if let notice = ntfyNotice") && settings.contains("ntfyNotice = change.notice"))
        #expect(!settings.contains("ntfy.regated(by: gate).form"), "the notice is not dropped")
    }

    // MARK: The gated ntfy save

    @Test func setPushNtfyFromTheFormKeepsLockedAndRefusesPlaceholders() async throws {
        let s = try await SettingsModelTests.World.make()
        let topic = "alerts-\(Self.value)"
        #expect(await s.settings.setPushNtfy(topic: topic, server: "", token: nil))
        let stored = try s.w.store.ownerPrefs()
        #expect(stored.pushTopic == topic)
        // Redacted and left: refused, nothing written, the value not in the error.
        let redacted = PushNtfyForm(stored, gate: Self.gate)
        #expect(redacted.redactedFields == [.topic])
        #expect(await s.settings.setPushNtfy(redacted, token: nil) == false)
        #expect(s.settings.error?.contains("[redacted") == true && s.settings.error?.contains(Self.value) == false)
        #expect(try s.w.store.ownerPrefs().pushTopic == topic)
        // Locked (values unread): the locked topic is kept as stored, the server is not written over with the placeholder.
        let locked = PushNtfyForm(stored, gate: .unread)
        #expect(locked.topic == RefBodies.withheldText)
        #expect(await s.settings.setPushNtfy(locked, token: nil))
        #expect(try s.w.store.ownerPrefs().pushTopic == topic && s.settings.prefs.pushServer == stored.pushServer)
        // A clean edit saves.
        var fixed = redacted
        fixed.topic = "brahma-alerts"
        #expect(await s.settings.setPushNtfy(fixed, token: nil))
        #expect(try s.w.store.ownerPrefs().pushTopic == "brahma-alerts")
    }

    // MARK: The dev merge scenario's executable has no default

    @Test func mergeScenarioExecutableHasNoDefault() throws {
        let scenario = try Self.source("Sources/BrahmaCore/Merge/DevMergeScenario.swift")
        #expect(!scenario.contains("executable: String = "), "callers pass the resolved path")
    }
}
