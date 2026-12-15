import Foundation
import BrahmaCore

/// Plan G9 (spec §6.8, owner decision 6): what the hand-off check found before company bytes or text leave Brahma (Open in…,
/// the handbook export): clean (go), it holds stored values (the view asks, Cancel the default), or it can't be checked or
/// handed off at all (the reason, gated).
public enum HandoffVerdict: Equatable, Sendable {
    case clean
    /// The stored secrets' names whose values it holds (empty when they can't be told apart, e.g. the values are unread).
    case holds(names: [String])
    case refused(Shown)

    /// The confirmation sheet's text for `.holds`: engine words and the secrets' names (names are the owner's, never values).
    public var holdsMessage: Shown {
        guard case .holds(let names) = self else { return .empty }
        if names.isEmpty { return .engine("This may contain a stored secret's value. Hand it off anyway?") }
        return .engine("This contains the value of \(names.count) stored secret(s). Hand it off anyway?")
    }
}

/// G6–G9 fix round 1: a hand-off check's verdict and, when the file may go (`.clean`, or `.holds` once the owner confirms),
/// the engine-made copy written from the very bytes the check scanned (never re-read by path). Hand the copy to the opener,
/// or `OpenInHandoff.discard` it when the owner cancels.
public struct HandoffCheck: Equatable, Sendable {
    public let verdict: HandoffVerdict
    public let copy: URL?

    public init(verdict: HandoffVerdict, copy: URL? = nil) {
        self.verdict = verdict
        self.copy = copy
    }
}

/// Controller ruling (final review half B): what the pasteboard may receive (`AppModel.pasteboardCheck`).
public enum PasteboardCheck: Equatable, Sendable {
    /// Copy exactly this text.
    case copy(String)
    /// Nothing is copied; the reason in engine words.
    case refused(Shown)
}

extension AppModel {
    /// Controller ruling (final review half B): everything that leaves Brahma is gated with every company's stored values,
    /// each secret read (`DisplayGateReader.allCompaniesStrictNow`); nil when any can't be read (the hand-off is refused).
    func leavingGate() async -> DisplayGate? {
        await DisplayGateReader.allCompaniesStrictNow(store: store, vault: secretVault)
    }

    public nonisolated static let handoffHeld: Shown =
        .engine("This wasn't handed off: a stored secret can't be read, so it can't be checked. Load secrets, then try again.")
    public nonisolated static let copyHeld: Shown =
        .engine("Nothing was copied: a stored secret can't be read, so the text can't be checked. Load secrets, then try again.")
    public nonisolated static let copyHolds: Shown = .engine("Nothing was copied: it holds the value of a stored secret.")

    /// Controller ruling (final review half B): the pasteboard's check. `shown` is what the view drew (its company's gate,
    /// `exact`); it is checked again, exactly, against every company's values read now. A withheld text, a value of any
    /// company, or a secret that can't be read copies nothing.
    public func pasteboardCheck(_ shown: Shown) async -> PasteboardCheck {
        guard !shown.isWithheld else { return .refused(Self.copyHolds) }
        guard let gate = await leavingGate() else { return .refused(Self.copyHeld) }
        let exact = gate.exact(shown.text, max: 4000)
        guard !exact.isWithheld, exact.text == shown.text else { return .refused(Self.copyHolds) }
        return .copy(exact.text)
    }

    /// Plan G9: the file at `url` through `Store.gatedBytes` with every company's values (read strictly now), under the
    /// ref's own `canonical` (the name a vouch is recorded under): clean, `.holds` when it holds a stored value, or `.refused`
    /// with the gate's own reason (an archive or PDF that can't be scanned, a file that can't be read or isn't handed over).
    /// G6–G9 fix round 1: the file is vetted, read and scanned from one descriptor (`OpenInHandoff.readVetted`) and the copy
    /// is written from those bytes; `.holds` is told from the refusal by type (the same bytes pass the gate with no stored
    /// values), never from the message's wording.
    public func handoffCheck(url: URL, canonical: String, kinds: Set<ArtifactKind>? = OpenInHandoff.allowedKinds) async -> HandoffCheck {
        guard let companyId = selectedCompanyId else { return HandoffCheck(verdict: .refused(.engine("No company is selected"))) }
        // Controller ruling (final review half B): every company's values; one that can't be read refuses the hand-off.
        guard let gate = await leavingGate() else { return HandoffCheck(verdict: .refused(Self.handoffHeld)) }
        let store = self.store, paths = self.paths, archives = refArchives(store, paths, companyId)
        let folder = OpenInHandoff.folder(paths: paths)
        enum Outcome: Sendable { case clean, holds([String]), refusedBy(OpenInHandoff.Refusal), refused(String) }
        let values = gate.values
        let (outcome, data, ext): (Outcome, Data?, String) = await Task.detached(priority: .userInitiated) {
            let read: (data: Data, ext: String)
            switch OpenInHandoff.readVetted(url, kinds: kinds) {
            case .success(let r): read = r
            case .failure(let why): return (.refusedBy(why), nil, "")
            }
            // Ruling G-R10: the bytes handed over are the bytes the gate checked and returned (`GatedBytes.data`): for a PDF
            // the owner vouched for, the flattened copy, never the original; for any other file, the bytes read.
            func gated(_ known: [(name: String, value: String)]) throws -> GatedBytes {
                try store.gatedBytes(read.data, ext: read.ext, canonical: canonical, companyId: companyId, archives: archives,
                                     knownValues: known, paths: paths)
            }
            guard let values else {
                // Values unread: nothing can be told about stored values, so the owner is asked; the gate's other checks
                // (structure, patterns, the vouched copy) still run.
                do {
                    let checked = try gated([])
                    return (.holds([]), checked.data, checked.ext)
                } catch {
                    return (.refused((error as? WorkError)?.message ?? "This file can't be read"), nil, read.ext)
                }
            }
            do {
                let checked = try gated(values)
                switch checked.verdict {
                case .knownValue: return (.holds(Self.heldNames(data: checked.data, values: values)), checked.data, checked.ext)
                case .clean, .pattern: return (.clean, checked.data, checked.ext)
                }
            } catch {
                // The gate refused. With no stored values the same bytes pass: the refusal was a stored value (typed by the
                // outcome, not the message); what is handed over is what that pass checked. Anything else stays refused with
                // the gate's reason.
                if values.isEmpty == false, let checked = try? gated([]) {
                    return (.holds(Self.heldNames(data: checked.data, values: values)), checked.data, checked.ext)
                }
                return (.refused((error as? WorkError)?.message ?? "This file can't be read"), nil, read.ext)
            }
        }.value
        switch outcome {
        case .refusedBy(let why): return HandoffCheck(verdict: .refused(gate.line(OpenInHandoff.message(why), max: 400)))
        case .refused(let message): return HandoffCheck(verdict: .refused(gate.line(message, max: 400)))
        case .clean, .holds:
            guard let data else { return HandoffCheck(verdict: .refused(.engine("This file can't be read"))) }
            let written = await Task.detached(priority: .userInitiated) {
                OpenInHandoff.writeCopy(data, originalName: url.lastPathComponent, ext: ext, into: folder)
            }.value
            switch written {
            case .failure(let why): return HandoffCheck(verdict: .refused(gate.line(OpenInHandoff.message(why), max: 400)))
            case .success(let copy):
                if case .holds(let names) = outcome { return HandoffCheck(verdict: .holds(names: names), copy: copy) }
                return HandoffCheck(verdict: .clean, copy: copy)
            }
        }
    }

    /// Re-review minor: the copy a hand-off check wrote, removed when it is not handed over, whatever took the question away
    /// (Cancel, Escape, the view going away). Only a file in this home's copies folder is removed (`OpenInHandoff.discard`).
    public func discardHandoffCopy(_ check: HandoffCheck?) {
        guard let copy = check?.copy else { return }
        OpenInHandoff.discard(copy, folder: OpenInHandoff.folder(paths: paths))
    }

    /// The names of the stored values the checked bytes carry as text (best effort: none for bytes that aren't UTF-8).
    nonisolated static func heldNames(data: Data, values: [(name: String, value: String)]) -> [String] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var names: [String] = []
        for v in values where text.contains(v.value) && !names.contains(v.name) { names.append(v.name) }
        return names
    }
}

extension AppModel {
    /// G6–G9 fix round 1: a link about to be handed to the browser (a release's deploy URL) is checked again at the click,
    /// against the values read now (controller ruling, final review half B: every company's, `leavingGate`): as written and
    /// percent-decoded. A value stored after the row was drawn, or a secret that can't be read, keep the link closed.
    /// Re-review minor: a refusal says why (`Shown`, engine words); nil when the link may go.
    public func linkHandoffRefusal(_ url: URL, companyId: String?) async -> Shown? {
        guard let gate = await leavingGate(), gate.values != nil else {
            return .engine("This link wasn't opened: the stored secrets couldn't be read to check it. Try again.")
        }
        let text = url.absoluteString
        guard !gate.holds(text) && !gate.holds(text.removingPercentEncoding ?? "") else {
            return .engine("This link wasn't opened: it holds the value of a stored secret.")
        }
        return nil
    }

    public func linkHandoffAllowed(_ url: URL, companyId: String?) async -> Bool {
        await linkHandoffRefusal(url, companyId: companyId) == nil
    }
}

/// G re-review minors: one view's hand-off question (the file card's "Open in…", the artifact header's "Reveal in Finder"),
/// kept out of SwiftUI so it is tested here.
/// - A check that completes after the view has gone hands nothing over: its copy is discarded at once (`completed`).
/// - "Open anyway" carries the check the dialog presented (`openAnyway(_:)`), never read back from `asking`, and records
///   its copy as handed over; a dismissal (the binding set false, in whatever order SwiftUI runs it against the button)
///   only takes the question away (`dismissed`), and the view discards that copy a turn later unless it was handed over
///   (`shouldDiscard`). So neither order of the button action and the binding setter loses the copy or opens a removed one.
public struct HandoffQuestion: Sendable {
    /// What the view does with a completed check.
    public enum Step: Equatable, Sendable {
        /// Hand this copy to the opener (clean).
        case open(URL)
        /// Ask the owner (`asking` is set).
        case ask
        /// Show why it was refused.
        case refused(Shown)
        /// The view has gone: discard this check's copy now.
        case discard(HandoffCheck)
        /// Nothing to do.
        case nothing
    }

    /// The question on screen, or nil.
    public private(set) var asking: HandoffCheck?
    /// The view is on screen (`appeared`/`disappeared`).
    public private(set) var present = false
    private var handedOver: Set<URL> = []

    public init() {}

    public mutating func appeared() { present = true }

    /// The view went away: the pending question's check, whose copy is to be discarded now.
    public mutating func disappeared() -> HandoffCheck? {
        present = false
        defer { asking = nil }
        return asking
    }

    /// A check came back. After the view has gone, its copy (if any) is discarded at once and nothing is shown or opened.
    public mutating func completed(_ check: HandoffCheck) -> Step {
        guard present else { return check.copy == nil ? .nothing : .discard(check) }
        switch check.verdict {
        case .clean:
            guard let copy = check.copy else { return .nothing }
            handedOver.insert(copy)
            return .open(copy)
        case .holds:
            asking = check
            return .ask
        case .refused(let why):
            return .refused(why)
        }
    }

    /// "Open anyway" (or "Reveal anyway") on the check the dialog presented: its copy, recorded as handed over.
    public mutating func openAnyway(_ check: HandoffCheck) -> URL? {
        if asking == check { asking = nil }
        guard let copy = check.copy else { return nil }
        handedOver.insert(copy)
        return copy
    }

    /// Cancel on the check the dialog presented: true when its copy is to be discarded now (it was not handed over).
    public mutating func cancel(_ check: HandoffCheck) -> Bool {
        if asking == check { asking = nil }
        return !shouldKeep(check)
    }

    /// The question went away without an answer seen yet (the binding set false): the pending check, for the view to
    /// discard a turn later if it was not handed over by then (`shouldDiscard`).
    public mutating func dismissed() -> HandoffCheck? {
        defer { asking = nil }
        return asking
    }

    /// True when the dismissed check's copy is to be discarded (no "Open anyway" handed it over).
    public func shouldDiscard(_ check: HandoffCheck) -> Bool { !shouldKeep(check) }

    private func shouldKeep(_ check: HandoffCheck) -> Bool { check.copy.map(handedOver.contains) ?? false }
}
