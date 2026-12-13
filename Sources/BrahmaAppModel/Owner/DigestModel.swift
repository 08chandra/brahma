import Foundation
import Observation
import BrahmaCore

/// Inbox › Digest: the latest stored daily digest of the selected company, rendered through `SafeMarkdown` (agent text in it
/// is already escaped by the builder; nothing in it can link or load anything), and "Build now".
@MainActor @Observable
public final class DigestModel {
    public private(set) var digest: OwnerDigest?
    /// Ruling FW-B6-6: the digest as shown, against the company's observed display gate (Plan G2): storing a value redraws it.
    public var rendered: AttributedString? {
        guard let digest else { return nil }
        let gate = gateNow()
        return renderMemo.value(fingerprint: gate.fingerprint, raw: digest.markdown) { Self.shown(digest.markdown, gate: gate.textGate) }
    }
    /// "2026-10-28 08:00 – 2026-10-29 08:00 (owner time)".
    private(set) var periodLine: String?
    private(set) var error: String?
    /// Plan G12b: the period and the refusal as drawn.
    public func shownPeriod(_ gate: DisplayGate) -> Shown? { periodLine.map { gate.line($0.uppercased()) } }
    public func shownError(_ gate: DisplayGate) -> Shown? { error.map { gate.line($0, max: 400) } }
    public private(set) var isBuilding = false
    var companyId: String?
    /// Plan G12b: the company, for identity (the view reloads when it changes).
    public var companyKey: EntityID? { companyId.map(EntityID.init) }
    @ObservationIgnored private let store: Store
    /// Plan G2 (spec §6.4): the company's display gate (the app's, observed), and its freshness check. Set by the app; on its
    /// own the model reads its vault through a `DisplayGateSource`.
    @ObservationIgnored var gateNow: @MainActor () -> DisplayGate = { .unread }
    @ObservationIgnored var refreshGate: @MainActor () async -> Void = {}
    @ObservationIgnored private let renderMemo = ShownMemo<AttributedString>()
    public nonisolated static let withheld = "(withheld: the digest holds one of your stored values, or they can't be read)"

    /// Ruling FW-B6-6: the digest as shown: rendered only when neither its text nor its rendered text holds a stored value.
    nonisolated static func shown(_ markdown: String, gate: GlobalSearch.TextGate?) -> AttributedString {
        gate.flatMap { SafeMarkdown.renderGated(markdown, gate: $0) } ?? AttributedString(withheld)
    }

    public init(store: Store, secretVault: (any SecretVault)? = nil) {
        self.store = store
        self.secretVault = secretVault
    }

    /// The vault a model on its own reads (`useOwnGate`).
    @ObservationIgnored private let secretVault: (any SecretVault)?
    @ObservationIgnored private var ownSource: DisplayGateSource?

    /// Wires the app's gate (`AppModel.displayGate(for:)`) for the selected company.
    func useGate(_ now: @escaping @MainActor () -> DisplayGate, refresh: @escaping @MainActor () async -> Void) {
        gateNow = now
        refreshGate = refresh
        ownSource = nil
        wiredToApp = true
    }

    /// On its own (no app wired): a `DisplayGateSource` over the vault for `companyId`.
    private func useOwnGate(companyId: String) {
        let source = DisplayGateSource(store: store, companyId: companyId, vault: secretVault)
        ownSource = source
        ownCompanyId = companyId
        gateNow = { source.gate }
        refreshGate = { await source.refresh() }
    }
    @ObservationIgnored private var wiredToApp = false
    @ObservationIgnored private var ownCompanyId: String?

    public func reload() async {
        guard let companyId else { digest = nil; periodLine = nil; return }
        let store = self.store
        struct Read: Sendable { var digest: OwnerDigest?; var zone: TimeZone }
        if !wiredToApp, ownCompanyId != companyId { useOwnGate(companyId: companyId) }
        do {
            let read: Read = try await Task.detached {
                Read(digest: try store.latestDigest(companyId: companyId), zone: store.ownerTimeZone())
            }.value
            await refreshGate()
            digest = read.digest
            periodLine = read.digest.map { Self.period($0, timeZone: read.zone) }
            error = nil
        } catch {
            self.error = "\(error)"
        }
    }

    /// Builds a digest now, since the last one (else the last 24 hours), and stores it: what `brahma dev digest` does.
    public func buildNow() async {
        guard let companyId, !isBuilding else { return }
        isBuilding = true
        defer { isBuilding = false }
        let store = self.store
        do {
            try await Task.detached {
                let now = Date()
                let since = try store.lastDigestEnd(companyId: companyId) ?? now.addingTimeInterval(-86_400)
                let digest = try DigestBuilder.build(store: store, companyId: companyId, since: since, now: now, tz: store.ownerTimeZone())
                _ = try store.saveDigest(companyId: companyId, digest: digest, now: now)
            }.value
            error = nil
        } catch {
            self.error = "Couldn't build the digest: \(error)"
        }
        await reload()
    }

    static func period(_ d: OwnerDigest, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(f.string(from: d.periodStart)) – \(f.string(from: d.periodEnd))"
    }
}
