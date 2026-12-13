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

    /// The company's gate; `.unread` for nil or a company not read yet. Plan G12b (G-R11): a view names the company by its
    /// `EntityID`; the raw id stays in the model.
    public func displayGate(for companyId: EntityID?) -> DisplayGate {
        displayGate(for: companyId?.raw)
    }

    /// The gate of the company an artifact or a work item belongs to (a view never handles the raw company id).
    public func displayGate(for artifact: Artifact) -> DisplayGate { displayGate(for: artifact.companyId) }
    public func displayGate(for item: WorkItem) -> DisplayGate { displayGate(for: item.companyId) }

    /// The model's own lookup by the raw company id.
    func displayGate(for companyId: String?) -> DisplayGate {
        companyId.flatMap { displayGates[$0] } ?? .unread
    }

    /// Plan G12a: the selected company's observed gate, the one a view draws the company's text through.
    public var companyGate: DisplayGate { displayGate(for: selectedCompanyId) }

    /// The company's gate after a freshness check (`refreshDisplayGates`): what a model uses when it gates something now
    /// (an error, a search) rather than draws through the observed gate.
    func freshDisplayGate(for companyId: String?) async -> DisplayGate {
        await refreshDisplayGates()
        return displayGate(for: companyId)
    }

    /// The companies a gate is kept for: every company in the snapshot, and the selected one.
    var displayGateCompanyIds: [String] {
        var ids = snapshot.companies.map(\.id.raw)
        if let id = selectedCompanyId, !ids.contains(id) { ids.append(id) }
        return ids
    }

    /// G fix round 1: while a company's values can't be read, the vault is read again after this long, doubling per failed
    /// read up to `displayGateRetryMax` (a locked keychain is not asked on every poll). A forced read (Load secrets), a value
    /// change or a company set change reads at once.
    public nonisolated static let displayGateRetryMin: TimeInterval = 2
    public nonisolated static let displayGateRetryMax: TimeInterval = 60
    /// Re-review minor 3: reads of the values per refresh while the store's version moves under them.
    nonisolated static let displayGateReadAttempts = 3

    /// Rebuilds the gates when needed (see the type comment); `force` always reads.
    public func refreshDisplayGates(force: Bool = false) async {
        displayGateGeneration += 1
        let gen = displayGateGeneration
        let ids = displayGateCompanyIds
        var version = await DisplayGateReader.version(store: store)
        let unread = ids.contains { displayGates[$0]?.isRead != true }
        let changed = version == nil || version != displayGateVersion || Set(ids) != Set(displayGates.keys)
        let retryDue = unread && displayGateRetryAt.map { clock() >= $0 } ?? true
        guard force || changed || retryDue else { return }
        var read = await DisplayGateReader.read(store: store, companyIds: ids, vault: secretVault)
        // Re-review minor 3: the generation orders calls, not vault reads. A read is published as of a version only when the
        // store's version is the same after it as before it; a value stored during the read is read again (at most
        // `displayGateReadAttempts` times; still moving, the version is left unknown, so the next poll reads again).
        var attempts = 1
        while true {
            let after = await DisplayGateReader.version(store: store)
            if after == version { break }
            version = after
            guard attempts < Self.displayGateReadAttempts else { version = nil; break }
            attempts += 1
            read = await DisplayGateReader.read(store: store, companyIds: ids, vault: secretVault)
        }
        // Final fix wave 2 (G-R16): several companies' union is built here, off the main actor, as the per-company gates are
        // (`DisplayGateReader.read`). A read whose values are the published ones keeps the cached union (and its token): it is
        // re-keyed below to the tokens published, so a refresh that published while this one waited changes nothing.
        let readGates = ids.map { read[$0] ?? .unread }
        var union: DisplayGate?
        if readGates.count > 1, readGates.allSatisfy(\.isRead) {
            let current = ids.map { displayGates[$0] }
            if let cache = appWideGateCache, cache.key == Self.appWideGateKey(current.map { $0 ?? .unread }),
               zip(readGates, current).allSatisfy({ $0 == $1 }) {
                union = cache.gate
            } else {
                union = await Task.detached { DisplayGate.union(readGates) }.value
            }
        }
        // A read older than one already published is dropped. G fix round 1 (G-R (a)): an older read that lands before the
        // newer one publishes is published (the newer one replaces it), so a caller asking for a fresh gate (a render, a
        // title) never finds nothing published because its read was overtaken.
        guard gen > displayGatePublishedGeneration else { return }
        displayGatePublishedGeneration = gen
        if ids.contains(where: { read[$0]?.isRead != true }) {
            displayGateRetryDelay = min(Self.displayGateRetryMax, max(Self.displayGateRetryMin, displayGateRetryDelay * 2))
            displayGateRetryAt = clock().addingTimeInterval(displayGateRetryDelay)
        } else {
            displayGateRetryDelay = 0
            displayGateRetryAt = nil
        }
        var next: [String: DisplayGate] = [:]
        for id in ids {
            let new = read[id] ?? .unread
            // The same values keep the old gate, and so its token: a quiet rebuild redraws nothing.
            if let old = displayGates[id], old == new { next[id] = old } else { next[id] = new }
        }
        if let union { appWideGateCache = (Self.appWideGateKey(ids.map { next[$0] ?? .unread }), union) }
        if next != displayGates || next.mapValues(\.fingerprint) != displayGates.mapValues(\.fingerprint) { displayGates = next }
        displayGateBox.set(displayGates)
        displayGateVersion = version
        refreshSecrets()
    }

    /// Whether any kept company's values can't be read (owner decision 2's banner).
    var displayGatesUnread: Bool {
        displayGates.values.contains { !$0.isRead }
    }
}
