import Foundation
import Observation
import BrahmaCore

/// Plan G2 (spec §6.4): reading a company's display gate. The one place a display read of the stored values happens: the
/// values are read off the main actor through the injected vault, and a read that throws gives `DisplayGate.unread` (never
/// the previous gate). `Store.secretsVersion()` (one `COUNT`/`MAX` query) decides whether a read is needed at all.
public enum DisplayGateReader {
    /// The gate of each company in `companyIds`, read now. A company whose values can't be read gets `.unread`.
    public static func read(store: Store, companyIds: [String], vault: (any SecretVault)?) async -> [String: DisplayGate] {
        await Task.detached {
            var out: [String: DisplayGate] = [:]
            for id in companyIds {
                // `knownSecretValues` also protects the opted-in short values (`Redactor.protectShortValues`) on every read.
                if let vault, let known = try? store.knownSecretValues(companyId: id, vault: vault) {
                    out[id] = DisplayGate(knownValues: known)
                } else {
                    out[id] = .unread
                }
            }
            return out
        }.value
    }

    /// Final review half B (the CLI's rule, `CLITextGate`): one gate over every company's stored values, each secret read
    /// (`allKnownSecretValues`), for text that leaves the Mac (the replay export): one company's text can hold another's.
    /// Nil when a stored secret can't be read, or there is no vault while a company holds one (the caller refuses). Blocking:
    /// call it off the main actor.
    public static func allCompaniesStrict(store: Store, vault: (any SecretVault)?) -> DisplayGate? {
        var all: [(name: String, value: String)] = []
        do {
            for company in try store.companies() where try !store.secrets(companyId: company.id).isEmpty {
                guard let vault else { return nil }
                all += try store.allKnownSecretValues(companyId: company.id, vault: vault)
            }
        } catch { return nil }
        return DisplayGate(knownValues: all)
    }

    /// `allCompaniesStrict` off the main actor, with the vault's non-interactive reads (never a Keychain prompt): the gate of
    /// everything that leaves Brahma (a desktop notice and its action, Open in…, the handbook export, the pasteboard).
    public static func allCompaniesStrictNow(store: Store, vault: any SecretVault) async -> DisplayGate? {
        let quiet = vault.nonInteractive()
        return await Task.detached { allCompaniesStrict(store: store, vault: quiet) }.value
    }

    /// `Store.secretsVersion()`, off the main actor; nil when it can't be read (a read is then always made).
    public static func version(store: Store) async -> String? {
        await Task.detached { try? store.secretsVersion() }.value
    }
}

/// Ruling G-R (a): the app's published display gates, readable off the main actor (a chat's card maker runs detached).
/// `AppModel.refreshDisplayGates` writes it whenever it publishes; a company not in it is `.unread`.
final class DisplayGateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [String: DisplayGate] = [:]

    func set(_ gates: [String: DisplayGate]) { lock.withLock { self.gates = gates } }

    func gate(for companyId: String) -> DisplayGate { lock.withLock { gates[companyId] } ?? .unread }
}

/// A single company's observed display gate, for a sub-model used on its own (a test, or a model the app has not wired): the
/// app's models read `AppModel.displayGate(for:)` instead. It holds no value of its own beyond the gate.
@MainActor @Observable
public final class DisplayGateSource {
    public private(set) var gate: DisplayGate = .unread
    @ObservationIgnored private let store: Store
    @ObservationIgnored private let companyId: String
    @ObservationIgnored private let vault: (any SecretVault)?
    @ObservationIgnored private var version: String?
    @ObservationIgnored private var generation = 0

    public init(store: Store, companyId: String, vault: (any SecretVault)?) {
        self.store = store
        self.companyId = companyId
        self.vault = vault
    }

    /// Re-reads the values when they changed since the last read, or the last read failed; keeps the gate (and its token)
    /// when the values read are the same.
    public func refresh() async {
        generation += 1
        let gen = generation
        let v = await DisplayGateReader.version(store: store)
        guard v == nil || v != version || !gate.isRead else { return }
        let read = await DisplayGateReader.read(store: store, companyIds: [companyId], vault: vault)
        guard gen == generation else { return }
        let new = read[companyId] ?? .unread
        if new != gate { gate = new }
        version = new.isRead ? v : nil
    }
}
