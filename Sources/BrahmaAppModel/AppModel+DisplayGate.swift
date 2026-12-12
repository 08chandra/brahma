import Foundation
import BrahmaCore

/// Plan G2 (spec §6.4): one observed display gate per company. Rebuilt off the main actor only when `Store.secretsVersion()`
/// changed, the company set changed, or a company's last read failed; published together; a failed read is `.unread` (every
/// company string withheld, and the banner says why), never the old gate. Every model and projection that draws company text
/// reads `displayGate(for:)`, so storing, replacing or removing a value redraws every screen within one poll.
extension AppModel {
    /// Owner decision 2 (provisional: plan recommendation adopted by controller 2026-12-12): the banner while a company's
    /// stored values can't be read, beside the existing Load secrets action.
    public nonisolated static let displayGateUnreadBanner = "Stored values can't be read — company text is hidden until they can."

    /// The company's gate; `.unread` for nil or a company not read yet.
    public func displayGate(for companyId: String?) -> DisplayGate {
        companyId.flatMap { displayGates[$0] } ?? .unread
    }

    /// The company's gate after a freshness check (`refreshDisplayGates`): what a model uses when it gates something now
    /// (an error, a search) rather than draws through the observed gate.
    public func freshDisplayGate(for companyId: String?) async -> DisplayGate {
        await refreshDisplayGates()
        return displayGate(for: companyId)
    }

    /// The companies a gate is kept for: every company in the snapshot, and the selected one.
    var displayGateCompanyIds: [String] {
        var ids = snapshot.companies.map(\.id)
        if let id = selectedCompanyId, !ids.contains(id) { ids.append(id) }
        return ids
    }

    /// Rebuilds the gates when needed (see the type comment); `force` always reads.
    public func refreshDisplayGates(force: Bool = false) async {
        displayGateGeneration += 1
        let gen = displayGateGeneration
        let ids = displayGateCompanyIds
        let version = await DisplayGateReader.version(store: store)
        let unread = ids.contains { displayGates[$0]?.isRead != true }
        guard force || version == nil || version != displayGateVersion || Set(ids) != Set(displayGates.keys) || unread else { return }
        let read = await DisplayGateReader.read(store: store, companyIds: ids, vault: secretVault)
        guard gen == displayGateGeneration else { return }   // a newer rebuild started: it publishes
        var next: [String: DisplayGate] = [:]
        for id in ids {
            let new = read[id] ?? .unread
            // The same values keep the old gate, and so its token: a quiet rebuild redraws nothing.
            if let old = displayGates[id], old == new { next[id] = old } else { next[id] = new }
        }
        if next != displayGates || next.mapValues(\.fingerprint) != displayGates.mapValues(\.fingerprint) { displayGates = next }
        displayGateVersion = version
        refreshSecrets()
    }

    /// Whether any kept company's values can't be read (owner decision 2's banner).
    var displayGatesUnread: Bool {
        displayGates.values.contains { !$0.isRead }
    }
}
