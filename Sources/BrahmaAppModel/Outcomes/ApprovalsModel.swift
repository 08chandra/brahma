import Foundation
import Observation
import BrahmaCore

/// Plan O Task O12 (spec §6.5, E3): Settings › What needs your approval. The page is `ApprovalPolicyText.page` (the same the
/// CLI prints), read off the main actor; a view draws only `rows(gate:)` and `shownError(gate:)`. Revoking a grant goes
/// through the existing path (`AccessModel.revoke`, `Store.revokeGrant`); the autonomy setting is changed where it already
/// lives (the top bar), so the page adds no control of its own.
@MainActor @Observable
public final class ApprovalsModel {
    public nonisolated static let title: Shown = .engine("What needs your approval")
    public nonisolated static let changeHint: Shown = .engine("Change it with Autonomy in the top bar.")

    private(set) var companyId: String?
    private(set) var page: ApprovalPage?
    /// The store's refusal, raw; drawn only through `shownError(gate:)`.
    private(set) var errorMessage: String?
    /// The last revoke's refusal (the Grants ledger's words), raw; drawn only through `shownRevokeError(gate:)`.
    private(set) var revokeMessage: String?
    @ObservationIgnored private let store: Store
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pageVersion = 0
    @ObservationIgnored private var memo: (key: String, rows: ApprovalRows)?

    public init(store: Store) { self.store = store }

    /// Reads the page for the company a view holds (nil clears it).
    public func load(company: EntityID?) async { await load(companyId: company?.raw) }

    /// Reads the page for `companyId` (nil clears it).
    func load(companyId: String?) async {
        if self.companyId != companyId { page = nil; pageVersion += 1; errorMessage = nil }
        self.companyId = companyId
        guard let companyId else { return }
        generation += 1
        let mine = generation
        let store = self.store
        let result: Result<ApprovalPage, Error> = await Task.detached {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = store.ownerTimeZone()
            return Result { try ApprovalPolicyText.page(store: store, companyId: companyId, calendar: calendar) }
        }.value
        guard mine == generation, self.companyId == companyId else { return }
        switch result {
        case .success(let p): page = p; pageVersion += 1; errorMessage = nil
        case .failure(let e): errorMessage = "\(e)"
        }
    }

    public func reload() async { await load(companyId: companyId) }

    /// The page as drawn through `gate`; memoized on the gate's token and the page, so a changed value set re-gates it.
    public func rows(gate: DisplayGate) -> ApprovalRows? {
        guard let page else { return nil }
        let key = "\(gate.fingerprint)#\(pageVersion)"
        if let memo, memo.key == key { return memo.rows }
        let rows = ShownRows.approvals(page, gate: gate)
        memo = (key, rows)
        return rows
    }

    public func shownError(gate: DisplayGate) -> Shown? { errorMessage.map { gate.show($0) } }
    public func shownRevokeError(gate: DisplayGate) -> Shown? { revokeMessage.map { gate.show($0) } }

    /// What the page is read from, as a view can watch it: the grant ledger as the Grants page last read it, the enabled
    /// access presets, and the company's preset, Ultra share and reserve. A change rereads the page.
    public struct ReloadKey: Equatable, Sendable {
        let company: String
        let preset: AutonomyPreset
        let ultraShare: Double
        let ownerReserve: Double?
        let grants: [String]
        let presets: [String]
    }

    public static func reloadKey(company: Company, access: AccessModel) -> ReloadKey {
        ReloadKey(company: company.id, preset: company.autonomy, ultraShare: company.ultraShare, ownerReserve: company.ownerReserve,
                  grants: access.grants.map { "\($0.id)|\($0.isActive)|\($0.uses)|\($0.expiresText)" },
                  presets: access.presets.map(\.rawValue).sorted())
    }

    /// Revokes grant `number` through the Grants ledger's own path, then rereads the page.
    @discardableResult
    public func revoke(number: Int, access: AccessModel) async -> Bool {
        let ok = await access.revoke(number: number)
        revokeMessage = ok ? nil : (access.error ?? "Couldn't revoke that grant.")
        await reload()
        return ok
    }
}
