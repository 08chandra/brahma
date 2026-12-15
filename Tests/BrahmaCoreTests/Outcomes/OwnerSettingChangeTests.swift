import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O1 (owner decision 11): every owner setter writes `ownerSettingChange` in its own transaction, from now on.
@Suite(.scratch) struct OwnerSettingChangeTests {
    struct Rig {
        let store: Store
        let company: Company
        init() throws {
            store = try Store.inMemory()
            company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: try tempDir())
        }
        func rows(_ kind: OwnerSettingChange.SettingKind? = nil) throws -> [OwnerSettingChange] {
            try store.settingChanges(companyId: company.id, since: .distantPast).filter { kind == nil || $0.kind == kind }
        }
    }

    @Test func setAutonomyLogsOnce() throws {
        let r = try Rig()
        try r.store.setAutonomy(companyId: r.company.id, .important, owner: .test)
        let before = try r.rows(.autonomy).count
        try r.store.setAutonomy(companyId: r.company.id, .auto, owner: .test)
        let logged = try r.rows(.autonomy)
        #expect(logged.count == before + 1)
        #expect(logged.last?.fromValue == "important"); #expect(logged.last?.toValue == "auto")
        #expect(logged.last?.companyId == r.company.id)
        // The same value again logs nothing.
        try r.store.setAutonomy(companyId: r.company.id, .auto, owner: .test)
        #expect(try r.rows(.autonomy).count == before + 1)
    }

    @Test func failedSetterLogsNothing() throws {
        let r = try Rig()
        #expect(throws: (any Error).self) { try r.store.setAutonomy(companyId: "no-such-company", .auto, owner: .test) }
        #expect(throws: (any Error).self) { try r.store.setUltraShare(companyId: "no-such-company", percent: 10) }
        #expect(throws: (any Error).self) { try r.store.setUltraShare(companyId: r.company.id, percent: 90) }
        #expect(try r.store.settingChanges(companyId: nil, since: .distantPast).isEmpty)
    }

    @Test func stopAndResumeLogged() throws {
        let r = try Rig()
        try r.store.emergencyStop(note: "lunch", by: "cli", now: Date())
        // A second stop is the same stop: nothing more is logged.
        try r.store.emergencyStop(note: nil, by: "app", now: Date())
        #expect(try r.store.resumeAfterStop(now: Date()))
        #expect(try !r.store.resumeAfterStop(now: Date()))
        let rows = try r.rows()
        #expect(rows.map(\.kind) == [.stop, .resume])
        #expect(rows.allSatisfy { $0.companyId == nil })
        #expect(rows.first?.toValue == "cli")
        // Engine words only: the stop's note never reaches the log.
        #expect(!rows.contains { ($0.fromValue ?? "") + ($0.toValue ?? "") == "lunch" || ($0.toValue ?? "").contains("lunch") })
    }

    @Test func everySetterLogs() throws {
        let r = try Rig()
        try r.store.updateCompany(id: r.company.id) { $0.usageMode = .max }
        try r.store.updateCompany(id: r.company.id) { $0.goal = "new goal" }     // no mode change: nothing logged
        try r.store.setAutoMerge(false)
        try r.store.setAutoMergeSmall(companyId: r.company.id, true)
        try r.store.setUltraShare(companyId: r.company.id, percent: 30)
        let kinds = try r.rows().map(\.kind)
        #expect(kinds == [.usageMode, .autoMerge, .autoMergeSmall, .ultraShare])
        let rows = try r.rows()
        #expect(rows[0].toValue == "max")
        #expect(rows[1].fromValue == "on" && rows[1].toValue == "off" && rows[1].companyId == nil)
        #expect(rows[2].fromValue == "off" && rows[2].toValue == "on")
        #expect(rows[3].toValue == "30")
    }

    @Test func agentProcessCannotLog() throws {
        let r = try Rig()
        let owner = try OwnerPrincipal.test
        try OwnerPrincipal.simulatingAgentProcess {
            #expect(throws: WorkError.self) { try r.store.setAutonomy(companyId: r.company.id, .auto, owner: owner) }
            #expect(throws: WorkError.self) { try r.store.setAutoMerge(false) }
            #expect(throws: WorkError.self) { try r.store.setAutoMergeSmall(companyId: r.company.id, true) }
            #expect(throws: WorkError.self) { try r.store.setUltraShare(companyId: r.company.id, percent: 20) }
            #expect(throws: WorkError.self) { try r.store.updateCompany(id: r.company.id) { $0.usageMode = .max } }
        }
        #expect(try r.store.settingChanges(companyId: nil, since: .distantPast).isEmpty)
    }

    @Test func logHoldsEngineWordsOnly() throws {
        // `fromValue`/`toValue` are enum raw values and numbers: every value the setters can write is one of these.
        let r = try Rig()
        for preset in AutonomyPreset.allCases { try r.store.setAutonomy(companyId: r.company.id, preset, owner: .test) }
        let words = Set(AutonomyPreset.allCases.map(\.rawValue))
        for row in try r.rows(.autonomy) {
            #expect(row.fromValue.map(words.contains) ?? true); #expect(row.toValue.map(words.contains) ?? false)
        }
    }
}
