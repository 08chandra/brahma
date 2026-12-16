import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan R SVC-2: the explicit `package init`s that replaced BrahmaModel's synthesized memberwise inits keep their defaults.
/// Review fix: `Company`'s init had dropped `packId`'s "software" (a string-literal default), so every company built
/// without a pack id (the doctor, the canaries, the control probe, the fixtures) got an empty one.
@Suite(.scratch) struct ModelInitTests {
    @Test func companyPackIdDefaultsToSoftware() {
        let c = Company(id: "c1", name: "Acme", slug: "acme", goal: "", workspacePath: "acme", status: .running,
                        usageMode: .balanced, priorityWeight: 1, createdAt: Date(timeIntervalSince1970: 0))
        #expect(c.packId == "software")
        #expect(c.packVersion == 1)
    }
}
