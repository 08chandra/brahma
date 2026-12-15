import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan O Task O12 (spec §6.5, §9, E3): the approvals page as drawn. Grant values and phrases are gated lines; engine words
/// are the core's constants; revoking goes through the Grants ledger's own path.
@MainActor @Suite(.scratch) struct ApprovalsModelTests {
    struct Rig {
        let store: Store
        let company: Company
        let agent: Agent
        init() throws {
            let (store, paths) = try makeHome()
            let (acme, _, _, eng) = try seedAcme(store, paths)
            self.store = store
            company = acme
            agent = eng
        }

        func addGrant(_ number: Int, value: String, scope: GrantScope = .agent) throws {
            let g = Grant(id: "g\(number)", companyId: company.id, number: number, askId: nil, kind: .webDomain, value: value,
                          scope: scope, scopeRef: scope == .agent ? agent.id : nil, requesterId: agent.id, duration: .always,
                          sprintId: nil, expiresActive: nil, usesLeft: nil, approvedBy: "owner", createdAt: Date(), revokedAt: nil,
                          revokedBy: nil, lastUsedAt: nil)
            try store.writer.write { db in try g.insert(db) }
        }
    }

    @Test func grantValuesGated() async throws {
        let r = try Rig()
        try r.addGrant(1, value: "docs.example.com")
        try r.addGrant(2, value: "plain.example.org")
        let model = ApprovalsModel(store: r.store)
        await model.load(companyId: r.company.id)
        // A stored value equal to one grant's value: that value is withheld, the other is drawn.
        let gate = DisplayGate(knownValues: [("SITE", "docs.example.com")])
        let rows = try #require(model.rows(gate: gate))
        #expect(rows.grants.count == 2)
        #expect(rows.grants[0].value.isWithheld)
        #expect(!rows.grants[1].value.isWithheld)
        #expect(rows.grants[1].value.text == "plain.example.org")
        #expect(rows.grants[1].phrase.text == "For @\(r.agent.name), until you revoke it")
        // A handle that is a stored value withholds the phrase, never the engine ref.
        let byHandle = try #require(model.rows(gate: DisplayGate(knownValues: [("H", "For @\(r.agent.name)")])))
        #expect(byHandle.grants[1].phrase.isWithheld)
        #expect(byHandle.grants[1].ref.text == "G-2")
        // Values not read: every company text withheld (fail closed).
        let unread = try #require(model.rows(gate: .unread))
        #expect(unread.grants.allSatisfy { $0.value.isWithheld && $0.phrase.isWithheld })
    }

    @Test func revokeUsesExistingPath() async throws {
        let r = try Rig()
        try r.addGrant(1, value: "docs.example.com")
        let model = ApprovalsModel(store: r.store)
        await model.load(companyId: r.company.id)
        #expect(model.rows(gate: DisplayGate(knownValues: []))?.grants.count == 1)
        let access = AccessModel(store: r.store)
        access.companyId = r.company.id
        #expect(await model.revoke(number: 1, access: access))
        #expect(try r.store.grants(companyId: r.company.id, includeInactive: true).first?.revokedBy == "owner")
        #expect(model.rows(gate: DisplayGate(knownValues: []))?.grants.isEmpty == true)
    }

    @Test func presetColumnHighlighted() async throws {
        let r = try Rig()
        try r.store.setAutonomy(companyId: r.company.id, .auto, owner: .test)
        let model = ApprovalsModel(store: r.store)
        await model.load(companyId: r.company.id)
        let rows = try #require(model.rows(gate: DisplayGate(knownValues: [])))
        #expect(rows.preset == .auto)
        #expect(rows.columns.filter(\.isCurrent).map(\.preset) == [.auto])
        #expect(rows.matrix.allSatisfy { $0.cells.filter(\.isCurrent).map(\.preset) == [.auto] })
        #expect(rows.settingTitle.text == "Auto")
        // Every cell is the core page's role, drawn in the core's words.
        let page = try ApprovalPolicyText.page(store: r.store, companyId: r.company.id)
        for (row, raw) in zip(rows.matrix, page.matrix) {
            #expect(row.cells.map(\.ownerDecides) == raw.cells.map { $0.role == .approve })
            #expect(row.cells.map(\.text.text) == raw.cells.map(\.text))
        }
    }

    @Test func freshOnGateChange() async throws {
        let r = try Rig()
        try r.addGrant(1, value: "docs.example.com")
        let model = ApprovalsModel(store: r.store)
        await model.load(companyId: r.company.id)
        let clean = DisplayGate(knownValues: [])
        #expect(model.rows(gate: clean)?.grants.first?.value.isWithheld == false)
        // The value is stored after the page was read: the next projection withholds it (a new gate token).
        let later = DisplayGate(knownValues: [("SITE", "docs.example.com")])
        #expect(model.rows(gate: later)?.grants.first?.value.isWithheld == true)
        #expect(model.rows(gate: clean)?.grants.first?.value.isWithheld == false)
    }

    @Test func launchTarget() {
        #expect(SelectTarget("approvals") == .approvals)
        #expect(SelectTarget("approvals:standing") == .approvalsSection(.standing))
        #expect(SelectTarget("approvals:limits") == .approvalsSection(.limits))
        #expect(SelectTarget("approvals:nope") == nil)
    }

    /// O11/O12 review: a failed revoke says why on this page.
    @Test func revokeErrorShown() async throws {
        let r = try Rig()
        let model = ApprovalsModel(store: r.store)
        await model.load(companyId: r.company.id)
        let access = AccessModel(store: r.store)
        access.companyId = r.company.id
        #expect(model.shownRevokeError(gate: DisplayGate(knownValues: [])) == nil)
        #expect(await model.revoke(number: 42, access: access) == false)
        let shown = try #require(model.shownRevokeError(gate: DisplayGate(knownValues: [])))
        #expect(!shown.isWithheld && !shown.text.isEmpty)
        // A later good revoke clears it.
        try r.addGrant(1, value: "docs.example.com")
        #expect(await model.revoke(number: 1, access: access))
        #expect(model.shownRevokeError(gate: DisplayGate(knownValues: [])) == nil)
    }

    /// O11/O12 review: the page rereads when grants, access presets, the Ultra share, the reserve or the preset change.
    @Test func reloadKeyTracksTheInputs() async throws {
        let r = try Rig()
        let access = AccessModel(store: r.store, owner: try .test)
        access.companyId = r.company.id
        await access.reload()
        func key() throws -> ApprovalsModel.ReloadKey {
            ApprovalsModel.reloadKey(company: try #require(try r.store.company(id: r.company.id)), access: access)
        }
        let k0 = try key()
        try r.addGrant(1, value: "docs.example.com")
        await access.reload()
        let k1 = try key()
        #expect(k1 != k0)
        try r.store.setUltraShare(companyId: r.company.id, percent: 10)
        let k2 = try key()
        #expect(k2 != k1)
        await access.setPreset(.autoModeLowRisk, enabled: true)
        let k3 = try key()
        #expect(k3 != k2)
        try r.store.setAutonomy(companyId: r.company.id, .auto, owner: .test)
        #expect(try key() != k3)
        #expect(try key() == key())
    }

    /// The engine words the projection draws are the core's constants, word for word.
    @Test func engineWordsMatchCore() async throws {
        var pack = try #require(PackCatalog.builtin.pack("software"))
        pack.reservedCategories += ["clinical"]
        for preset in AutonomyPreset.allCases {
            var c = try Store.inMemory().createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
            c.autonomy = preset
            let page = ApprovalPolicyText.page(company: c, pack: pack, grants: [], presets: [.autoModeLowRisk], sprints: [], now: Date())
            let rows = ShownRows.approvals(page, gate: DisplayGate(knownValues: []))
            let text = ApprovalPolicyText.lines(page)
            #expect(rows.settingMeaning.text == page.setting.meaning)
            #expect(rows.alwaysYours.map(\.text.text) == page.alwaysYours.kinds.map(\.title) + page.alwaysYours.categories.map(\.plain)
                    + [page.alwaysYours.goalChanging, page.alwaysYours.supersedes, page.alwaysYours.outsideContent])
            #expect(ShownRows.autonomyMeaningMatches(page), "the literal for \(preset) is the generated sentence")
            #expect(rows.presets.map(\.meaning.text) == page.standing.presets.map(\.meaning))
            #expect(rows.presets.map(\.code.text) == page.standing.presets.map(\.preset.rawValue))
            for line in rows.limits { #expect(text.contains("  " + line.text.text), "\(line.text.text)") }
            #expect(rows.matrix.map(\.risk.text) == page.matrix.map { "\($0.risk.rawValue) risk" })
        }
        // A pack's own category is company text: a stored value equal to it withholds it.
        let c = try Store.inMemory().createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        let page = ApprovalPolicyText.page(company: c, pack: pack, grants: [], presets: [], sprints: [], now: Date())
        let rows = ShownRows.approvals(page, gate: DisplayGate(knownValues: [("X", "clinical")]))
        #expect(rows.alwaysYours.first { $0.id == "cat:clinical" }?.text.isWithheld == true)
        #expect(rows.alwaysYours.first { $0.id == "cat:money" }?.text.isWithheld == false)
    }
}
