import Foundation
import Observation
import BrahmaCore

/// Inbox › Digest: the latest stored daily digest of the selected company, rendered through `SafeMarkdown` (agent text in it
/// is already escaped by the builder; nothing in it can link or load anything), and "Build now".
@MainActor @Observable
public final class DigestModel {
    public private(set) var digest: OwnerDigest?
    public private(set) var rendered: AttributedString?
    /// "2026-10-28 08:00 – 2026-10-29 08:00 (owner time)".
    public private(set) var periodLine: String?
    public private(set) var error: String?
    public private(set) var isBuilding = false
    public var companyId: String?
    @ObservationIgnored private let store: Store
    /// Ruling FW-B6-6: the vault whose stored values the digest is rendered against.
    @ObservationIgnored private let secretVault: (any SecretVault)?
    public nonisolated static let withheld = "(withheld: the digest holds one of your stored values, or they can't be read)"

    /// Ruling FW-B6-6: the digest as shown: rendered only when neither its text nor its rendered text holds a stored value.
    nonisolated static func shown(_ markdown: String, gate: GlobalSearch.TextGate?) -> AttributedString {
        gate.flatMap { SafeMarkdown.renderGated(markdown, gate: $0) } ?? AttributedString(withheld)
    }

    public init(store: Store, secretVault: (any SecretVault)? = nil) {
        self.store = store
        self.secretVault = secretVault
    }

    public func reload() async {
        guard let companyId else { digest = nil; rendered = nil; periodLine = nil; return }
        let store = self.store
        let vault = self.secretVault
        struct Read: Sendable { var digest: OwnerDigest?; var zone: TimeZone; var known: [(name: String, value: String)]? }
        do {
            let read: Read = try await Task.detached {
                Read(digest: try store.latestDigest(companyId: companyId), zone: store.ownerTimeZone(),
                     known: vault.flatMap { try? store.knownSecretValues(companyId: companyId, vault: $0) })
            }.value
            digest = read.digest
            let gate = read.known.map { GlobalSearch.TextGate(knownValues: $0) }
            rendered = read.digest.map { Self.shown($0.markdown, gate: gate) }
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
