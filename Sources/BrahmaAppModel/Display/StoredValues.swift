import Foundation
import BrahmaCore

/// Plan G12b (privateGate, spec §6.4): model code outside `Display/` never reads a company's stored values or builds a gate
/// from them itself; the reads that must stay raw come through here, each for one of two reasons, and none of them draws:
///
/// - **a write or a share** checks against the values read in its own transaction (owner share, purge, Save As…, View
///   original, a show request's candidates, a resource drop's scan and store): `read`;
/// - **a sub-model that gates what it draws** with the values it reads on each subscription or call, so a value stored later
///   is seen at once (the CHANGES model's diff and chips, the show bar's search): `reader` and `textGate`.
///
/// What a view draws goes through the company's `DisplayGate` (`AppModel.displayGate(for:)`), never through these.
enum StoredValues {
    /// The company's stored values now (throws when the vault can't be read: the caller fails closed).
    static func read(_ store: Store, companyId: String, vault: any SecretVault) throws -> [(name: String, value: String)] {
        try store.knownSecretValues(companyId: companyId, vault: vault)
    }

    /// `read` as a closure a sub-model calls on each subscription or call.
    static func reader(_ store: Store, companyId: String, vault: any SecretVault) -> @Sendable () throws -> [(name: String, value: String)] {
        { try store.knownSecretValues(companyId: companyId, vault: vault) }
    }

    /// The text gate of values a sub-model read (`reader`) for its own parse or chips.
    static func textGate(_ known: [(name: String, value: String)]) -> GlobalSearch.TextGate { GlobalSearch.TextGate(knownValues: known) }
}
