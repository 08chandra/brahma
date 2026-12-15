import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G5 (H7): every memory search is matched on the visible text (FW-B6-10 (N2)) and drawn through the gate; a hit that
/// can't be drawn is one withheld row; a company switch forgets the results and the locked notice.
extension SearchModelTests {
    static let g5Value = "abcdef" + "123456"

    @Test func memorySearchIsVisibleOnly() async throws {
        let w = try world()
        let paths = w.model.paths
        let vault = MemoryVault()
        try w.store.kbWrite(companyId: w.acme.id, by: .owner, path: "Ops/Keys", body: "# Keys\n\nThe deploy key is \(Self.g5Value) today.",
                            knownValues: [], paths: paths)
        _ = try MemoryIngest.run(store: w.store, companyId: w.acme.id, paths: paths, now: Store.now())
        // Stored after the doc was indexed: the oracle is a query for the value's characters.
        try w.store.setSecret(companyId: w.acme.id, name: "DEPLOY_KEY", value: Self.g5Value, isTest: false, vault: vault)
        let search = SearchModel(store: w.store, secretVault: vault)
        for q in [Self.g5Value, "abcdef12", "deploy key"] {
            search.query = q
            try await search.run(companyId: w.acme.id)
            let drawn = search.groups.flatMap(\.hits).map { "\($0.ref) \($0.title) \($0.snippet ?? "")" }.joined()
            #expect(!drawn.contains(Self.g5Value), Comment(rawValue: q))
            if q != "deploy key" { #expect(search.groups.flatMap(\.hits).isEmpty, Comment(rawValue: q)) }
        }
    }

    @Test func undrawableHitIsAWithheldRowAndSwitchResets() async throws {
        let w = try world()
        let paths = w.model.paths
        let vault = MemoryVault()
        try w.store.kbWrite(companyId: w.acme.id, by: .owner, path: "Ops/\(Self.g5Value)", body: "# Runbook\n\ncheckout runbook",
                            knownValues: [], paths: paths)
        _ = try MemoryIngest.run(store: w.store, companyId: w.acme.id, paths: paths, now: Store.now())
        try w.store.setSecret(companyId: w.acme.id, name: "KEY_1", value: Self.g5Value, isTest: false, vault: vault)
        let search = SearchModel(store: w.store, secretVault: vault)
        search.query = "checkout runbook"
        try await search.run(companyId: w.acme.id)
        let handbook = search.groups.first { $0.title == "HANDBOOK" }
        #expect(handbook?.hits.isEmpty == true && handbook?.withheld == 1, "found, not drawn, and said so")
        #expect(SearchModel.withheldHitsText(1).text.hasPrefix("1 result withheld"))
        // A locked vault: the notice; a reset (a company switch) forgets it with the results.
        let locked = SearchModel(store: w.store, secretVault: nil)
        locked.query = "checkout"
        try await locked.run(companyId: w.acme.id)
        #expect(locked.notice == SearchModel.memoryNeedsValues)
        locked.reset()
        #expect(locked.notice == nil && locked.groups.isEmpty && locked.hits.isEmpty && locked.query.isEmpty)
    }
}
