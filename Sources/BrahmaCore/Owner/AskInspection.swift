import Foundation

/// Controller Ruling FW-B6-5: what `brahma inbox show <co> <ask>` prints, so the owner can read every field of an ask the
/// app shows read-only (a field there was withheld because it holds a stored value). Every decision field is printed in
/// full: the title, summary, question, details, options, recommendation, stakes and proposal; a deploy's release and the
/// exact commands the engine runs; a human task's steps, links, post text and fields; an access request's kind, value,
/// duration, proposed scope and the requester's role. Two things change the text, and nothing else is withheld:
/// - every secret pattern and every form of every stored value is redacted (`[redacted stored secret NAME]`); a field where a
///   value survives redaction (split by characters the redactor can't see through) is replaced by `unredactable`;
/// - every hidden character (controls other than a line break, bidi and zero-width marks, other format characters) prints as
///   a visible marker `⟦U+XXXX⟧`, and so do the marker brackets themselves, so agent text can't fake a marker.
/// The output is owner-only: the CLI command runs behind `requireOwnerShell`.
public enum AskInspection {
    public static let unredactable = "(withheld: it holds a stored secret in a form that can't be redacted)"

    /// The lines to print (no line holds a control character).
    public static func lines(_ ask: Ask, release: Release?, requester: String, role: String?, documentChanged: Bool,
                             knownValues: [(name: String, value: String)]) -> [String] {
        let gate = GlobalSearch.TextGate(knownValues: knownValues)
        var out: [String] = []
        func line(_ label: String, _ text: String?) {
            guard let text, !text.isEmpty else { return }
            let shown = reveal(text, gate: gate)
            let parts = shown.components(separatedBy: "\n")
            if parts.count == 1 {
                out.append("\(label): \(shown)")
            } else {
                out.append("\(label):")
                out.append(contentsOf: parts.map { "    | " + $0 })
            }
        }
        out.append("\(ask.ref)  \(ask.kind.rawValue)  \(ask.risk.rawValue) risk  from \(reveal(requester, gate: gate))  status \(ask.status.rawValue)")
        line("title", ask.title)
        line("summary", ask.summary)
        let p = ask.payload
        line("question", p?.question)
        if let doc = p?.documentPath { line("document", doc + (documentChanged ? "  (CHANGED SINCE PROPOSED)" : "")) }
        if ask.kind != .humanTask, ask.kind != .grant { line("details", p?.details) }
        for (i, o) in (p?.options ?? []).enumerated() {
            line("option \(i + 1)", [o.label, "pros: \(o.pros)", "cons: \(o.cons)", "effort: \(o.effort)  risk: \(o.risk)"].joined(separator: "\n"))
        }
        line("recommendation", p?.recommendation)
        line("stakes", p?.stakes)
        if ask.kind != .deploy { line("proposal", p?.proposal) }
        switch ask.kind {
        case .deploy:
            if let release {
                line("release", "\(release.ref)  release \(release.version)  commit \(release.sha7)  \(release.provider.title)")
            } else {
                out.append("release: (no release record)")
            }
            // The exact commands the owner approves (`DeployCard.commands`).
            line("commands", p?.proposal ?? release?.plan.display)
        case .humanTask:
            if let task = HumanTask.from(ask) {
                for (i, step) in task.steps.enumerated() { line("step \(i + 1)", step) }
                for link in task.links { line("link", "\(link.title)  \(link.url)") }
                line("post text", task.postText)
                for f in task.fields {
                    let head = "\(f.name) (\(f.kind.rawValue)\(f.required ? ", required" : ""))  \(f.label)"
                    line("field", head + (f.prefix.map { "  starts with \($0)" } ?? "") + (f.pattern.map { "  matches \($0)" } ?? ""))
                }
            } else {
                line("details", p?.details)
            }
        case .grant:
            if let requested = Grants.requested(ask) {
                line("kind", requested.kind.rawValue)
                line("value", requested.value)
                line("duration", requested.duration.rawValue)
                line("proposed scope", ask.proposedGrant?.scope)
                line("role", role)
            } else {
                line("details", p?.details)
            }
        default:
            break
        }
        return out
    }

    /// The commands that read and decide ask `ask` in Terminal (the app's read-only notice names them too).
    public static func showCommand(companySlug: String, ref: String) -> String { "brahma inbox show \(companySlug) \(ref)" }

    /// Ruling FW-B6-7 (2): a file request (`FileRequests.isFileRequest`) is answered, not provided: a reply with `brahma
    /// answer` (the file itself is sent from the app's Inbox); a question is answered; an engine alert is acknowledged. Ruling
    /// FW-B6-8 (3): an extension install is approved only in the app (`ExtensionLibrary.cliApproveRefusal`); the CLI rejects.
    public static func decideCommand(kind: AskKind, isFileRequest: Bool = false, companySlug: String, ref: String) -> String {
        switch kind {
        case .grant: "brahma access approve \(companySlug) \(ref) --scope … --duration …  (or brahma approve \(companySlug) \(ref) --reject)"
        case .humanTask: "brahma task done \(companySlug) \(ref) …  (or brahma task decline \(companySlug) \(ref) --note …)"
        case .request where isFileRequest:
            "brahma answer \(companySlug) \(ref) <reply>  (the file itself is sent from the app's Inbox)"
        case .request: "brahma secret provide \(companySlug) \(ref)  (or brahma approve \(companySlug) \(ref) --reject)"
        case .info: "brahma answer \(companySlug) \(ref) <answer>"
        case .engineAlert: "brahma approve \(companySlug) \(ref)  (to acknowledge it)"
        case .next: "brahma inbox choose \(companySlug) \(ref) <1-3>  (or --none to reject them all)"
        case .extension: "brahma approve \(companySlug) \(ref) --reject  (to reject it; an extension install is approved only in the app)"
        default: "brahma approve \(companySlug) \(ref)  (--reject to reject)"
        }
    }

    /// One field as the owner reads it: stored secrets redacted, then every hidden character a visible marker.
    public static func reveal(_ text: String, gate: GlobalSearch.TextGate) -> String {
        let redacted = gate.redacted(text)
        if gate.holdsSecret(redacted) { return unredactable }
        var out = ""
        for s in redacted.unicodeScalars {
            if s.value == 0x0A { out.append("\n"); continue }
            if isHidden(s) { out += String(format: "⟦U+%04X⟧", s.value) } else { out.unicodeScalars.append(s) }
        }
        return out
    }

    static func isHidden(_ s: Unicode.Scalar) -> Bool {
        s.value < 0x20 || (0x7F...0x9F).contains(s.value) || ExtensionLimits.isHiddenOrBidi(s)
            || s.properties.generalCategory == .format || s.value == 0x27E6 || s.value == 0x27E7
    }
}
