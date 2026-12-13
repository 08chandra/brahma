import Foundation
import BrahmaCore

extension DisplayGate {
    /// Plan G11: one gate over several companies' values, for app-wide text (an error, the startup notice, the engine's banners,
    /// backups and storage): it withholds a value of any company. Unread when any of them is unread or built without its
    /// values; a gate over no values when there are no companies (no company, no stored value).
    static func union(_ gates: [DisplayGate]) -> DisplayGate {
        guard gates.count != 1 else { return gates[0] }
        var all: [(name: String, value: String)] = []
        for g in gates {
            guard g.isRead, let values = g.values else { return .unread }
            all += values
        }
        return DisplayGate(knownValues: all)
    }
}

extension AppModel {
    /// Plan G11: the gate app-wide text is drawn through: every company's values at once (`DisplayGate.union`), rebuilt only
    /// when a company's gate token changes.
    public var appWideGate: DisplayGate {
        let gates = displayGateCompanyIds.map { displayGate(for: $0) }
        let key = gates.map(\.fingerprint).joined(separator: ",")
        if let cache = appWideGateCache, cache.key == key { return cache.gate }
        let gate = DisplayGate.union(gates)
        appWideGateCache = (key, gate)
        return gate
    }

    /// Plan G11 (D1): the last error as drawn: withheld when it holds any company's stored value, or the values can't be read.
    public var shownError: Shown? { errorMessage.map { appWideGate.show($0) } }

    /// Reports an error to the owner (drawn through `shownError`). For text from outside the model (a view's failure).
    public func report(_ message: String) { errorMessage = message }

    /// The owner dismissed the error.
    public func dismissError() { errorMessage = nil }

    /// Plan G11: the startup notice, the secrets banner and the plan-mismatch alert as drawn (app-wide gate).
    public var shownStartupNotice: Shown? { startupNotice.map { appWideGate.show($0) } }
    public var shownSecretsBanner: Shown? { secretsBanner.map { appWideGate.show($0) } }
}

/// Plan G11: the startup error screen's text. It is drawn before any store opens, so no stored value can be read (the vault
/// lists names from the database that failed to open): the text is marked and line-capped, with no values to withhold.
public enum BootText {
    public static func line(_ s: String, max: Int = 600) -> Shown { DisplayGate.noStoredValues().line(s, max: max) }
}
