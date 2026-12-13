import Foundation

/// A company's workspace as the engine's records name it (Plan S, Ruling S8-R4): the company's id and its workspace, a verified
/// directory `Place` (resolved). Only the package makes one (`package init`): BrahmaCore's `Store.companyWorkspace(id:)`
/// mints it from the company row (`WHERE id = ?`), so a helper reach can be built only in a workspace the store says is that
/// company's. `HelperReach.of` refuses one whose `companyId` is not the subject set's, and `SandboxPolicyFactory.decide`
/// refuses a reach whose workspace is not one of the baseline's `companyWorkspaces`.
public struct CompanyWorkspace: Hashable, Sendable {
    public let companyId: String
    public let place: Place

    package init(companyId: String, place: Place) { self.companyId = companyId; self.place = place }
}
