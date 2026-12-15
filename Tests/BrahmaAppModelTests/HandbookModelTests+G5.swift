import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

extension HandbookModelTests {
    /// Plan G5 (H7): the Handbook's search matches the visible text only, through the app's gate (FW-B6-10 (N2)).
    @Test func kbSearchIsVisibleOnly() async throws {
        let w = try world()
        let value = "abcdef" + "123456"
        try w.write("Ops/Keys", "# Keys\n\nThe deploy key is \(value) today.")
        _ = try MemoryIngest.run(store: w.store, companyId: w.acme.id, paths: w.paths, now: Store.now())
        try w.store.setSecret(companyId: w.acme.id, name: "DEPLOY_KEY", value: value, isTest: false, vault: w.app.secretVault)
        let hb = try await w.handbook()
        for q in [value, "abcdef12"] {
            hb.query = q
            await hb.runSearch()
            #expect(hb.searchHits.isEmpty, Comment(rawValue: q))
            #expect(!hb.hitRows.map { "\($0)" }.joined().contains(value))
        }
    }
}
