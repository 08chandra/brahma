import Testing
import Foundation
import BrahmaCore
@testable import BrahmaAppModel

/// Plan G over X6a: Budget › MEASURE draws only `ShownMeasureRow` lines and the gated error. A stored value in a metric's label
/// (a role or model name), its value, its basis (an item title, git's error text) or the report's error is withheld, and every
/// line is withheld while the values can't be read.
@MainActor @Suite(.scratch) struct MeasurePanelGateTests {
    nonisolated static let secret = "mz" + "Q4v9" + "Lk2w" + "Rt7pXc"

    nonisolated static func report(_ companyId: String, _ window: MeasureWindow, _ now: Date) -> MeasureReport {
        let s = secret
        let detail = [
            MetricValue.count(.safety, "role ops-\(s)", 1, basis: "turns by the role"),
            MetricValue.count(.safety, "model claude-\(s)", 2, basis: "turns on the model"),
            MetricValue.count(.safety, "item", 3, basis: "item ACME-4 \"Rotate \(s) today\""),
            MetricValue.count(.safety, "git", 4, basis: "git said: fatal: could not read \(s)/HEAD"),
        ]
        return MeasureReport(companyId: companyId, company: "Acme", window: window, metrics: [
            MetricValue.count(.safety, "Safety refusals", 10, target: 0, basis: "refusals in the window", detail: detail),
            MetricValue.count(.greenMain, "Plain", 0, basis: "nothing stored here"),
        ], generatedAt: now, brahmaBuild: "test")
    }

    static func model() async throws -> MeasureModel {
        let (store, paths) = try makeHome()
        let (acme, _, _, _) = try seedAcme(store, paths)
        let model = MeasureModel(store: store, compute: { _, id, window, now in Self.report(id, window, now) })
        await model.show(companyId: acme.id)
        model.toggle(.safety)
        return model
    }

    @Test func storedValuesInRowsAreWithheld() async throws {
        let model = try await Self.model()
        let gate = DisplayGate(knownValues: [("ACME_KEY", Self.secret)])
        let rows = model.rows(gate)
        let texts = rows.flatMap { [$0.label.text, $0.value.text, $0.basis.text] }
        #expect(!texts.contains { $0.contains(Self.secret) }, "\(texts)")
        let details = rows.filter(\.isDetail)
        #expect(details.count == 4)
        // A role and a model label: withheld.
        #expect(details[0].label == .withheldLine && details[1].label == .withheldLine)
        // An item title and git's error in the basis: withheld.
        #expect(details[2].basis == .withheldLine && details[3].basis == .withheldLine)
        // What holds no value is drawn as written.
        #expect(details[2].label.text == "item" && details[0].basis.text == "turns by the role")
        #expect(rows.first { $0.metric == .greenMain }?.label.text == "Plain")
        #expect(rows.first { $0.metric == .safety && !$0.isDetail }?.expanded == true)
    }

    @Test func everyLineIsWithheldWhenTheValuesCannotBeRead() async throws {
        let model = try await Self.model()
        let rows = model.rows(.unread)
        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0.label == .withheldLine && $0.value == .withheldLine && $0.basis == .withheldLine })
        // Engine text stays drawn.
        #expect(MeasureModel.title.text == "MEASURE" && !MeasureModel.footer.isWithheld)
        #expect(MeasureModel.footer.text == "Definitions: \(MeasureReport.definitionsPath). CLI: brahma measure <company>.")
    }

    @Test func errorMessageIsWithheld() async throws {
        let (store, paths) = try makeHome()
        let (acme, _, _, _) = try seedAcme(store, paths)
        let s = Self.secret
        let model = MeasureModel(store: store, compute: { _, _, _, _ in throw MeasureError.invalid("git: fatal: bad ref \(s)") })
        await model.show(companyId: acme.id)
        let gate = DisplayGate(knownValues: [("ACME_KEY", s)])
        let shown = try #require(model.shownError(gate))
        #expect(shown.isWithheld && !shown.text.contains(s))
        #expect(model.shownError(.unread)?.isWithheld == true)
        // An error without a stored value is the CLI's words.
        let plain = MeasureModel(store: store, compute: { _, _, _, _ in throw MeasureError.invalid("the store said no") })
        await plain.show(companyId: acme.id)
        #expect(plain.shownError(gate)?.text == "the store said no")
        #expect(plain.rows(gate).isEmpty)
    }

    /// Through the app: the panel's rows drawn through the company's observed gate withhold a value stored after the report
    /// was made (the panel draws `measure.rows(model.companyGate)`).
    @Test func appGateWithholdsAValueStoredLater() async throws {
        let w = try await WorkWorld.make()
        let model = MeasureModel(store: w.store, compute: { _, id, window, now in Self.report(id, window, now) })
        await model.show(companyId: w.company.id)
        model.toggle(.safety)
        await w.model.selectCompany(w.company.id)
        await w.model.refreshDisplayGates(force: true)
        #expect(model.rows(w.model.companyGate).filter(\.isDetail).first?.label.text == "role ops-\(Self.secret)",
                "not stored yet: drawn as written")
        try w.store.setSecret(companyId: w.company.id, name: "ACME_KEY", value: Self.secret, isTest: true, vault: w.model.secretVault)
        await w.model.refreshDisplayGates(force: true)
        let gate = w.model.companyGate
        #expect(gate.isRead)
        let texts = model.rows(gate).flatMap { [$0.label.text, $0.value.text, $0.basis.text] }
        #expect(!texts.contains { $0.contains(Self.secret) }, "\(texts)")
        #expect(model.rows(gate).filter(\.isDetail).first?.label == .withheldLine)
    }
}
