import Foundation
import BrahmaCore

/// Plan G10 and the final fix wave (D6, Ruling G-R15): a form whose free-text fields are prefilled from stored company data,
/// whoever typed it first (stored config can hold a value: a token pasted into a command). Each field opens through the
/// company's gate: clean as stored; holding a stored value as `[redacted NAME]`; one the redactor can't clean withheld
/// (`RefBodies.withheldText`) and locked (read-only, never written back). A gate change while the form is open re-gates only
/// the fields that hold a value now (`gateFields`): the owner's edits in every other field stay.
protocol PrefilledForm {
    associatedtype Field: Hashable & CaseIterable
    subscript(field: Field) -> String { get set }
    var lockedFields: Set<Field> { get set }
    var redactedFields: Set<Field> { get set }
}

extension PrefilledForm {
    /// Redacts or locks every unlocked field that holds a stored value through `gate`; returns those fields. The caller has
    /// checked `gate.isRead` (an unread gate holds everything).
    @discardableResult
    mutating func gateFields(_ gate: DisplayGate) -> [Field] {
        var changed: [Field] = []
        for field in Field.allCases where !lockedFields.contains(field) {
            let text = self[field]
            guard !text.isEmpty, gate.holds(text) else { continue }
            if let draft = gate.redacted(text) {
                self[field] = draft.text
                redactedFields.insert(field)
            } else {
                self[field] = RefBodies.withheldText
                lockedFields.insert(field)
            }
            changed.append(field)
        }
        return changed
    }

    /// The `[redacted …]` placeholders left in the fields a save writes, in field order: a field that opened (or was re-gated)
    /// redacted, or one changed from `opened`; an untouched clean field (an engine-written placeholder in it) is left as stored.
    func placeholdersLeft(opened: Self?) -> [String] {
        Field.allCases.filter { !lockedFields.contains($0) && (redactedFields.contains($0) || self[$0] != opened?[$0]) }
            .flatMap { RedactedDraft.remaining(in: self[$0]) }
    }

    /// Why a save is refused (a placeholder is left in a field it writes), gated; nil when none is left.
    func prefillRefusal(opened: Self?, gate: DisplayGate) -> Shown? {
        let left = placeholdersLeft(opened: opened)
        return left.isEmpty ? nil : gate.line(RedactedDraft.refusal(left), max: 400)
    }

    /// Ruling G-R15: the form a save writes, checked in the model (the view's check is not the only one): a locked field as
    /// `stored` (never written back); a placeholder left in a field that differs from `stored` (a redacted field always does)
    /// refuses the save with `RedactedDraft.refusal`.
    func writable(stored: Self) throws -> Self {
        var form = self
        for field in lockedFields { form[field] = stored[field] }
        let left = Field.allCases.filter { form[$0] != stored[$0] }.flatMap { RedactedDraft.remaining(in: form[$0]) }
        if !left.isEmpty { throw WorkError.invalid(RedactedDraft.refusal(left)) }
        return form
    }

    /// Final fix wave (MUST 2): the open form after the company's gate changed. Nothing changes unless a field holds a value
    /// now; then only those fields are redacted or locked, and the notice says so. An unread gate changes nothing here: the
    /// view hides the form behind `EngineLabels.editingPaused` until the values read again.
    func regatedForm(by gate: DisplayGate) -> (form: Self, notice: Shown?) {
        guard gate.isRead else { return (self, nil) }
        var form = self
        return form.gateFields(gate).isEmpty ? (self, nil) : (form, EngineLabels.redactedMidEdit)
    }
}

extension PrefilledForm where Self: Equatable {
    /// Final fix wave 2: the open form after the company's gate token changed. Untouched since it opened: opened again from
    /// the stored data through the new gate (`reopened`), so a form opened while the values were unread (every non-empty
    /// field locked) unlocks once they read. Edited: re-gated (`regatedForm`), the edits kept, the notice given when a field
    /// was redacted or locked.
    func gateChangedForm(opened: Self, reopened: () -> Self, gate: DisplayGate) -> (form: Self, opened: Self, notice: Shown?) {
        guard self != opened else {
            let form = reopened()
            return (form, form, nil)
        }
        let (form, notice) = regatedForm(by: gate)
        return (form, opened, notice)
    }
}

extension MergeSettingsForm {
    public func gateChanged(opened: Self, reopened: @autoclosure () -> Self, gate: DisplayGate) -> (form: Self, opened: Self, notice: Shown?) {
        gateChangedForm(opened: opened, reopened: reopened, gate: gate)
    }
}

extension PushNtfyForm {
    public func gateChanged(opened: Self, reopened: @autoclosure () -> Self, gate: DisplayGate) -> (form: Self, opened: Self, notice: Shown?) {
        gateChangedForm(opened: opened, reopened: reopened, gate: gate)
    }
}

extension HostingForm {
    public func gateChanged(opened: Self, reopened: @autoclosure () -> Self, gate: DisplayGate) -> (form: Self, opened: Self, notice: Shown?) {
        gateChangedForm(opened: opened, reopened: reopened, gate: gate)
    }
}
