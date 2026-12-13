import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Company › Settings › ISSUES (Plan X8 Task 10): the linked trackers and the owner's trust list (decision 18). Add and remove
/// go through the CLI's validation (`TrustList.trustRefusal`, `untrustRefusal`) and `Store.addTrustedLogin`/`removeTrustedLogin`,
/// and say what `brahma issues` says. Linking stays in the CLI (it needs the github channel's read scope). Every data string is
/// one of `PRModel`'s rows, drawn as `Shown` through the company's observed gate (Ruling X8-48, Plan G).
struct IssuesPanel: View {
    let pr: PRModel
    let gate: DisplayGate
    @State private var logins = ""

    var body: some View {
        let linkRows = pr.linkRows(gate)
        let trustedRows = pr.trustedRows(gate)
        Panel(title: "Issues", content: {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                CapsLabel("Linked trackers")
                if linkRows.isEmpty {
                    Text(verbatim: "NONE: link one with brahma issues <company> link github <owner/repo>")
                        .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                }
                ForEach(linkRows) { link in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        StatusChip(label: link.provider, color: BrahmaTheme.text2)
                        GatedText(link.target).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).lineLimit(1).truncationMode(.middle)
                        if let label = link.label {
                            GatedText(label).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).lineLimit(1)
                        }
                    }
                }
                Text(verbatim: "Imported issues are outside content (EXTERNAL) unless their author is trusted below.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                Hairline()
                CapsLabel("Trusted logins")
                if trustedRows.isEmpty {
                    Text(verbatim: "NONE").font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                }
                ForEach(trustedRows) { row in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        GatedText(row.login).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).lineLimit(1).truncationMode(.middle)
                        GatedText(row.addedBy).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                        Spacer()
                        Button("Remove") { Task { await pr.untrust(rowId: row.id) } }.buttonStyle(.brahma)
                    }
                }
                HStack(spacing: BrahmaTheme.spaceS) {
                    TextField("Logins", text: $logins, prompt: Text(verbatim: "GitHub logins or Linear emails, space-separated")).brahmaField()
                    Button("Trust") {
                        let typed = logins
                        Task {
                            await pr.trust(typed)
                            if !pr.lastWriteFailed { logins = "" }
                        }
                    }
                    .buttonStyle(.brahma).disabled(logins.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text(verbatim: "A trusted login's issues import as trusted, and its verified commits and approvals on the merged head count for remote main. No agent can read or change this list.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                PRStatusLines(pr: pr, gate: gate)
            }
        })
    }
}
