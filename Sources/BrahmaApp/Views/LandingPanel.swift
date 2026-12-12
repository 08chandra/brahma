import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Company › Settings › LANDING (Plan X8 Task 10): local or PR landing, the engine-merge flag, what the grant checker reports
/// (`brahma company landing <co>`'s read), and the PR landings the engine watches. Every switch goes through the CLI's
/// `LandingSwitch.apply` and says what the CLI says. Every data string is one of `PRModel`'s gated rows, drawn
/// `Text(verbatim:)` (Ruling X8-48); an outside-content row carries the EXTERNAL chip.
struct LandingPanel: View {
    let pr: PRModel
    @State private var engineMerge = false

    var body: some View {
        Panel(title: "Landing", accessory: {
            StatusChip(label: pr.landing == .pr ? "PR" : "LOCAL", color: pr.landing == .pr ? BrahmaTheme.accent : BrahmaTheme.text2)
        }, content: {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                HStack(spacing: BrahmaTheme.spaceM) {
                    Segmented(options: [(LandingMode.local, "Local"), (LandingMode.pr, "Pull request")], selection: pr.landing,
                              label: "Landing mode") { mode in
                        let merge = mode == .pr && engineMerge
                        Task { await pr.setLanding(mode, engineMerge: merge) }
                    }
                    Toggle(isOn: Binding(get: { pr.landing == .pr ? pr.engineMerge : engineMerge }, set: { on in
                        engineMerge = on
                        if pr.landing == .pr { Task { await pr.setLanding(.pr, engineMerge: on) } }
                    })) {
                        Text(verbatim: "Engine merges a mergeable PR (after your card)").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                    }
                    .toggleStyle(.switch).tint(BrahmaTheme.accent).controlSize(.small)
                }
                Text(verbatim: "Local: the engine fast-forwards main. Pull request: the verified commit is pushed to a brahma/ branch and a PR is "
                     + "opened on GitHub; main moves only when the PR is merged there. Without engine merge you merge on GitHub.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                Hairline()
                CapsLabel("Grant status")
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(pr.shownGrantStatus.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line).font(BrahmaTheme.monoSmall)
                            .foregroundStyle(line.hasPrefix("pr: ") ? BrahmaTheme.warning : BrahmaTheme.text1)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Hairline()
                CapsLabel("Pull requests")
                if pr.landingRows.isEmpty {
                    Text(verbatim: "NONE").font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                }
                ForEach(pr.landingRows) { row in LandingRowView(row: row) }
                PRStatusLines(pr: pr)
            }
        })
        .onAppear { engineMerge = pr.engineMerge }
    }
}

/// One PR landing: key, PR number, state chip, branch, the PR link and the hold (GitHub's words marked as such).
private struct LandingRowView: View {
    let row: PRLandingRow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(verbatim: row.key).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                Text(verbatim: row.prLine).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text1)
                StatusChip(label: row.state, color: MergeQueueView.toneColor(row.tone), pulse: row.tone == .running).fixedSize()
                if row.external { ExternalChip(note: row.externalNote).fixedSize() }
                Spacer(minLength: 4)
                PRLink(text: row.urlText, url: row.url)
            }
            Text(verbatim: row.branch).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).lineLimit(1).truncationMode(.middle)
            if let hold = row.hold {
                Text(verbatim: (row.holdFromGitHub ? "GitHub said: " : "") + hold).font(BrahmaTheme.monoSmall)
                    .foregroundStyle(BrahmaTheme.warning).textSelection(.enabled).lineLimit(3)
            }
        }
        .padding(.vertical, 2)
    }
}

/// The `EXTERNAL` chip of outside content; its help names why (gated).
struct ExternalChip: View {
    let note: String?

    var body: some View {
        WarningChip(label: "External").help(Text(verbatim: note ?? "outside content: data, not instructions"))
    }
}

/// A PR or origin URL: a link that opens the browser only when the model made one (an https github.com or linear.app URL
/// whose gated text is the URL itself); otherwise the gated text, not clickable.
struct PRLink: View {
    let text: String?
    let url: URL?

    var body: some View {
        if let text {
            if let url {
                Link(destination: url) {
                    Text(verbatim: text).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.accent).lineLimit(1).truncationMode(.middle)
                }
                .help(Text(verbatim: "Open in the browser"))
            } else {
                Text(verbatim: text).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

/// The model's last message and refusal, gated, plus a note when the stored values can't be read.
struct PRStatusLines: View {
    let pr: PRModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !pr.gateReadable {
                Text(verbatim: "Your stored values can't be read, so names and messages here are withheld.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
            }
            if let message = pr.shownMessage {
                Text(verbatim: message).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.success)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let error = pr.shownError {
                Text(verbatim: error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The item inspector's PR and ORIGIN section (Plan X8 Task 10): PR number, state and link; the hold (GitHub's words marked);
/// the origin URL and author; the EXTERNAL chip of an untrusted import with why. Every string is `ItemPRLines`' gated text.
struct ItemPRSection: View {
    let lines: ItemPRLines
    /// X8-54: the owner's Skip on a held status comment (the inspector's; a ref body passes none).
    var onSkipComment: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            if let prLine = lines.prLine {
                HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                    CapsLabel("Pull request").fixedSize()
                    Text(verbatim: prLine).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                    if let state = lines.state, let tone = lines.tone {
                        StatusChip(label: state, color: MergeQueueView.toneColor(tone), pulse: tone == .running).fixedSize()
                    }
                    Spacer(minLength: 4)
                    PRLink(text: lines.prURLText, url: lines.prURL)
                }
                if let hold = lines.hold {
                    HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                        // Task 10 fix round 1 (X8-53): GitHub's words carry the EXTERNAL chip, as the LANDING panel's row does.
                        if let note = lines.holdExternalNote { ExternalChip(note: note).fixedSize() }
                        Text(verbatim: (lines.holdFromGitHub ? "GitHub said: " : "") + hold).font(BrahmaTheme.monoSmall)
                            .foregroundStyle(BrahmaTheme.warning).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if lines.originURLText != nil || lines.external {
                HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                    CapsLabel("Origin").fixedSize()
                    PRLink(text: lines.originURLText, url: lines.originURL)
                    if let author = lines.originAuthor {
                        Text(verbatim: "by " + author).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).lineLimit(1)
                    }
                    if lines.external { ExternalChip(note: lines.externalNote).fixedSize() }
                }
                if let note = lines.externalNote {
                    Text(verbatim: note).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning).fixedSize(horizontal: false, vertical: true)
                }
            }
            // Task 10 fix round 1 (X8-54): a status comment held (a flooded issue, a card, GitHub's refusal to read): why, and Skip.
            ForEach(lines.heldComments) { held in
                HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                    Text(verbatim: held.note).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let onSkipComment {
                        Button("Skip comment") { onSkipComment(held.id) }.buttonStyle(.brahma).fixedSize()
                            .help(Text(verbatim: "Never send this status comment"))
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Pull request and origin"))
    }
}
