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
    /// The token cache's key: each kept company's gate token, in `displayGateCompanyIds` order.
    var appWideGateKey: String { Self.appWideGateKey(displayGateCompanyIds.map { displayGate(for: $0) }) }

    nonisolated static func appWideGateKey(_ gates: [DisplayGate]) -> String { gates.map(\.fingerprint).joined(separator: ",") }

    /// Plan G11: the gate app-wide text is drawn through: every company's values at once (`DisplayGate.union`), rebuilt only
    /// when a company's gate token changes.
    /// G10–G12a fix round 1 (minor): before the first snapshot no company is known, so the union of no gates would be a gate
    /// over no values: it is `.unread` until then (company text withheld; engine text draws as `Shown.engine`).
    /// Final fix wave 2 (G-R16): for several companies the union is built off the main actor, by `refreshDisplayGates`, and
    /// published with the gates it is built from, so this is a cache hit. Only a union that costs nothing (no company or one,
    /// or one unread: `.unread`) is made here; a miss over several read gates (the company set changed and the refresh that
    /// builds its union has not published yet) is `.unread` until it does: withheld, never built on the main actor.
    public var appWideGate: DisplayGate {
        guard loaded else { return .unread }
        let gates = displayGateCompanyIds.map { displayGate(for: $0) }
        let key = Self.appWideGateKey(gates)
        if let cache = appWideGateCache, cache.key == key { return cache.gate }
        guard gates.count <= 1 || gates.contains(where: { !$0.isRead }) else { return .unread }
        let gate = DisplayGate.union(gates)
        appWideGateCache = (key, gate)
        return gate
    }

    /// Plan G11 (D1): the last error as drawn: withheld when it holds any company's stored value, or the values can't be read.
    /// G12a review: under an unread gate the engine's sentence; a read gate withholds a message holding a value (D1).
    public var shownError: Shown? {
        errorMessage.map { raw in
            // Controller ruling (final review half B): the hand-off refusals are engine words, drawn as they are.
            if let known = Self.engineRefusals.first(where: { $0.text == raw }) { return known }
            let gate = appWideGate
            return gate.isRead ? gate.show(raw) : EngineLabels.errorHidden
        }
    }

    /// Reports an error to the owner (drawn through `shownError`). For text from outside the model (a view's failure).
    public func report(_ message: String) { errorMessage = message }

    /// The refusals a view reports in engine words (`reportEngine`), drawn as they are whatever the gate.
    nonisolated static var engineRefusals: [Shown] { [copyHeld, copyHolds, handoffHeld, NoticeRefusal.heldLine] }

    /// Reports one of `engineRefusals` (anything else is reported as company text, through `report`).
    public func reportEngine(_ shown: Shown) { errorMessage = shown.text }

    /// The owner dismissed the error.
    public func dismissError() { errorMessage = nil }

    /// Plan G11: the startup notice, the secrets banner and the plan-mismatch alert as drawn (app-wide gate).
    public var shownStartupNotice: Shown? {
        startupNotice.map { raw in
            let gate = appWideGate
            return gate.isRead ? gate.show(raw) : EngineLabels.startupNoticeHidden
        }
    }
    /// G10–G12a fix round 1 (MUST 1): the banner is drawn when it is needed most, while some company's values can't be read
    /// (the app-wide gate is then `.unread`): the engine's own sentences are `Shown.engine`; a banner naming secrets is gated,
    /// and when the gate can't pass it the engine's sentence without the names is drawn instead.
    public var shownSecretsBanner: Shown? {
        guard let raw = secretsBanner else { return nil }
        if raw == Self.displayGateUnreadBanner { return EngineLabels.valuesUnreadBanner }
        if raw == Self.noSecretStoreBanner { return EngineLabels.noSecretStoreBanner }
        if raw == Self.alertsUnreadBanner { return EngineLabels.alertsUnreadBanner }
        let gate = appWideGate
        guard gate.isRead, !gate.holds(raw) else { return EngineLabels.secretsHeldBanner }
        return gate.show(raw)
    }
}
