import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Plan O Task O14 (spec §6.6, E4): a pending `next` ask in the Inbox. Each option is a gated title, reason and sources with
/// its own Choose; the recommended one is marked; "None of these" rejects them all. Choosing makes a Backlog item authored by
/// the concierge (`Store.ownerChoose`).
struct NextOptionsCard: View {
    let model: AppModel
    let row: InboxRow
    /// A field of the gated row is withheld: no actions, only the notice.
    var readOnly = false
    @State private var next: NextModel?
    @State private var busy = false
    private var gate: DisplayGate { model.companyGate }

    var body: some View {
        let card = model.nextCard(row)
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(shown: gate.line(row.gatedRef)).font(BrahmaTheme.mono.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
                StatusChip(label: Shown.engine("NEXT TASK"), color: BrahmaTheme.ready)
                WarningChip(label: "reserved")
                if let tainted = card.tainted { WarningChip(label: tainted) }
                Spacer(minLength: 0)
            }
            Text(shown: NextModel.question).font(BrahmaTheme.bodyLarge.weight(.semibold)).foregroundStyle(BrahmaTheme.text0)
            ForEach(card.options) { option in
                optionView(option)
            }
            if readOnly {
                HiddenDetailsNotice(model: model, open: row.openTarget, ref: row.gatedRef, kind: row.kind)
            } else {
                HStack {
                    Button("None of these") { choose(nil) }.buttonStyle(.brahma).disabled(busy)
                        .accessibilityLabel("None of these options")
                    Spacer()
                }
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrahmaTheme.bg2)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
        .overlay(alignment: .leading) { Rectangle().fill(BrahmaTheme.warning).frame(width: 2) }
    }

    private func optionView(_ option: NextModel.Card.Option) -> some View {
        HStack(alignment: .top, spacing: BrahmaTheme.spaceS) {
            Text(shown: Shown.engine("\(option.number)")).font(BrahmaTheme.mono.weight(.semibold)).foregroundStyle(BrahmaTheme.text2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    Text(shown: option.title).font(BrahmaTheme.bodyStrong).foregroundStyle(BrahmaTheme.text0)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if option.recommended { StatusChip(label: Shown.engine("RECOMMENDED"), color: BrahmaTheme.accent) }
                }
                Text(shown: option.why).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text(shown: option.sources).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2).textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if !readOnly {
                Button("Choose") { choose(option.number) }
                    .buttonStyle(option.recommended ? .brahmaPrimary : .brahma).disabled(busy)
                    // Final review half B: every option has a Choose button; the label says which (the gated title).
                    .accessibilityLabel("Choose ", shown: option.title)
            }
        }
        .padding(BrahmaTheme.spaceS)
        .background(option.recommended ? BrahmaTheme.bg4 : BrahmaTheme.bg1)
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
    }

    private func choose(_ option: Int?) {
        busy = true
        let m = next ?? NextModel(app: model)
        next = m
        Task { _ = await m.choose(row: row, option: option); busy = false }
    }
}

/// Plan O Task O14: the What next button, in the Results strip's header (O18). Disabled,
/// with the engine's reason as its help and caption, while one is open or past today's cap.
struct WhatNextButton: View {
    let model: AppModel
    @State private var next: NextModel?
    @State private var busy = false

    var body: some View {
        let state = next?.button()
        HStack(spacing: BrahmaTheme.spaceXS) {
            Button(shown: NextModel.label) {
                busy = true
                Task { _ = await next?.ask(); busy = false }
            }
            .buttonStyle(.brahma)
            .disabled(busy || state?.enabled != true)
            .help(Text(shown: state?.reason ?? .engine("Ask the concierge for 2-3 next tasks; they arrive in your Inbox")))
            if let reason = state?.reason {
                // One line where the header has room; in a narrow window it wraps, never truncates.
                Text(shown: reason).font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Reread on a company or Inbox change, and every 15 s while shown (a concierge run ends on its own).
        .task(id: NextModel.refreshKey(model)) {
            let m = next ?? NextModel(app: model)
            if next == nil { next = m }
            while !Task.isCancelled {
                await m.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}
