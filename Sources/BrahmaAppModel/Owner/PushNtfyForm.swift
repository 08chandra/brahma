import Foundation
import BrahmaCore

/// Ruling G-R15: the ntfy topic and server fields of Settings › Notifications, prefilled from the stored owner prefs through
/// the company's gate (`PrefilledForm`): a field holding a stored value opens redacted, or withheld and locked; the save keeps
/// a locked field as stored and refuses a placeholder left in one it writes. The token is never prefilled (it is in the vault).
public struct PushNtfyForm: Equatable, Sendable, PrefilledForm {
    public var topic = ""
    public var server = ""
    public enum Field: Sendable, Hashable, CaseIterable { case topic, server }
    public internal(set) var lockedFields: Set<Field> = []
    public internal(set) var redactedFields: Set<Field> = []

    public subscript(field: Field) -> String {
        get { switch field { case .topic: topic; case .server: server } }
        set { switch field { case .topic: topic = newValue; case .server: server = newValue } }
    }

    public init() {}

    /// The raw form (the save's `stored`).
    init(_ prefs: OwnerPrefs) {
        topic = prefs.pushTopic ?? ""
        server = prefs.pushServer
    }

    public init(_ prefs: OwnerPrefs, gate: DisplayGate) {
        self.init(prefs)
        gateFields(gate)
    }

    public func regated(by gate: DisplayGate) -> (form: PushNtfyForm, notice: Shown?) { regatedForm(by: gate) }
    public func saveRefusal(opened: PushNtfyForm?, gate: DisplayGate) -> Shown? { prefillRefusal(opened: opened, gate: gate) }
}

extension SettingsModel {
    /// Ruling G-R15: `setPushNtfy(topic:server:token:)` from the gated form: a locked field as stored, a placeholder refused.
    @discardableResult
    public func setPushNtfy(_ form: PushNtfyForm, token: String?) async -> Bool {
        let write: PushNtfyForm
        do { write = try form.writable(stored: PushNtfyForm(prefs)) } catch {
            self.error = (error as? WorkError)?.message ?? "\(error)"
            return false
        }
        return await setPushNtfy(topic: write.topic, server: write.server, token: token)
    }
}
