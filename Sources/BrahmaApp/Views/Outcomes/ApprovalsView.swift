import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Plan O Task O12 (spec §6.5, E3): Settings › What needs your approval. Generated from the autonomy policy and the grant
/// ledger (`ApprovalPolicyText`); every text is a `Shown` from `ApprovalsModel.rows(gate:)`.
struct ApprovalsView: View {
    let model: AppModel
    @State private var approvals: ApprovalsModel?
    @State private var confirmRevoke: ApprovalRows.GrantLine?

    /// The page is reread when the company, its preset, Ultra share or reserve, the grants or the access presets change.
    private struct Reload: Equatable {
        let company: EntityID?
        let inputs: ApprovalsModel.ReloadKey?
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                if let approvals, let rows = approvals.rows(gate: model.companyGate) {
                    setting(rows).id(ApprovalsSection.setting)
                    alwaysYours(rows).id(ApprovalsSection.always)
                    matrix(rows).id(ApprovalsSection.matrix)
                    standing(rows, approvals: approvals).id(ApprovalsSection.standing)
                    limits(rows).id(ApprovalsSection.limits)
                } else if let error = approvals?.shownError(gate: model.companyGate) {
                    GatedText(error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger).padding(BrahmaTheme.panelPadding)
                } else {
                    MonoEmptyState("Reading the policy…")
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(BrahmaTheme.spaceS)
        }
        .onChange(of: model.approvalsScroll) { _, section in scroll(proxy, to: section) }
        .onChange(of: approvals?.rows(gate: model.companyGate) != nil) { _, _ in scroll(proxy, to: model.approvalsScroll) }
        }
        .background(BrahmaTheme.bg0)
        // The Grants ledger's read is what the page's grant token watches: read it when the page opens.
        .task(id: model.selectedCompany?.id) { await model.access.reload() }
        .task(id: Reload(company: model.selectedCompany?.id,
                         inputs: model.selectedCompany.map { ApprovalsModel.reloadKey(company: $0.company, access: model.access) })) {
            let m = approvals ?? ApprovalsModel(store: model.store)
            if approvals == nil { approvals = m }
            await m.load(company: model.selectedCompany?.id)
        }
        .alert("Revoke this grant?", isPresented: Binding(get: { confirmRevoke != nil }, set: { if !$0 { confirmRevoke = nil } }),
               presenting: confirmRevoke) { row in
            Button("Revoke", role: .destructive) {
                Task { await approvals?.revoke(number: row.number, access: model.access) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text(shown: model.access.revokeConfirmation(number: row.number))
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to section: ApprovalsSection?) {
        guard let section, approvals?.rows(gate: model.companyGate) != nil else { return }
        proxy.scrollTo(section, anchor: .top)
        model.approvalsScroll = nil
    }

    private func setting(_ rows: ApprovalRows) -> some View {
        Panel(title: ApprovalsModel.title) {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    CapsLabel("Your setting")
                    GatedText(rows.settingTitle).font(BrahmaTheme.bodyStrong).foregroundStyle(BrahmaTheme.text0)
                }
                GatedText(rows.settingMeaning).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                    .fixedSize(horizontal: false, vertical: true)
                // The setting lives in the top bar: this points at it (no second control).
                Button { model.autonomyAttention += 1 } label: {
                    HStack(spacing: 4) {
                        GatedText(ApprovalsModel.changeHint).font(BrahmaTheme.monoSmall)
                        Image(systemName: "arrow.up.forward").font(.system(size: 9))
                    }
                    .foregroundStyle(BrahmaTheme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(shown: ApprovalsModel.changeHint)
            }
        }
    }

    private func alwaysYours(_ rows: ApprovalRows) -> some View {
        Panel(title: "Always yours") {
            VStack(alignment: .leading, spacing: 2) {
                GatedText(.engine("These wait for you whatever the setting."))
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    .padding(.bottom, BrahmaTheme.spaceS)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(rows.alwaysYours) { line in
                        HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                            Image(systemName: "person.fill.checkmark").font(.system(size: 9)).foregroundStyle(BrahmaTheme.accent)
                                .accessibilityHidden(true)
                            GatedText(line.text).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func matrix(_ rows: ApprovalRows) -> some View {
        Panel(title: "Depends on your setting", padded: false) {
            VStack(spacing: 0) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    ColumnHeader("Decision").frame(maxWidth: .infinity, alignment: .leading)
                    ColumnHeader("Risk").frame(width: 110, alignment: .leading)
                    ForEach(rows.columns) { c in
                        ColumnHeader(c.title).frame(width: 150, alignment: .leading)
                            .padding(.vertical, 2)
                            .background(c.isCurrent ? BrahmaTheme.accent.opacity(0.15) : .clear)
                    }
                }
                .padding(.horizontal, BrahmaTheme.spaceS)
                .frame(height: BrahmaTheme.denseRowHeight)
                .background(BrahmaTheme.bg3)
                Hairline()
                ForEach(Array(rows.matrix.enumerated()), id: \.element.id) { index, row in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        GatedText(row.kind).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        GatedText(row.risk).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                            .frame(width: 110, alignment: .leading)
                        ForEach(row.cells) { cell in
                            GatedText(cell.text)
                                .font(cell.isCurrent ? BrahmaTheme.bodyStrong : BrahmaTheme.body)
                                .foregroundStyle(cell.ownerDecides ? BrahmaTheme.text0 : BrahmaTheme.text2)
                                .frame(width: 150, alignment: .leading)
                                .frame(maxHeight: .infinity)
                                .background(cell.isCurrent ? BrahmaTheme.accent.opacity(0.08) : .clear)
                        }
                    }
                    .tableRow(index: index, height: BrahmaTheme.denseRowHeight)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func standing(_ rows: ApprovalRows, approvals: ApprovalsModel) -> some View {
        Panel(title: "Standing permissions") {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                ForEach(rows.presets) { p in
                    HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
                        StatusChip(label: p.on ? "On" : "Off", color: p.on ? BrahmaTheme.accent : BrahmaTheme.sleeping)
                        GatedText(p.code).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                        GatedText(p.meaning).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Hairline()
                if rows.grants.isEmpty {
                    GatedText(.engine("No active grants.")).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                }
                ForEach(rows.grants) { g in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        GatedText(g.ref).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text0).frame(width: 48, alignment: .leading)
                        GatedText(g.kind).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).frame(width: 110, alignment: .leading)
                        GatedText(g.value).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text0)
                            .lineLimit(1).truncationMode(.middle).frame(width: 220, alignment: .leading)
                        GatedText(g.phrase).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        Button("Revoke") { confirmRevoke = g }.buttonStyle(.brahma)
                            // Final review half B: one Revoke per grant; the label names the grant (engine word, gated ref).
                            .accessibilityLabel("Revoke ", shown: g.ref)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let error = approvals.shownRevokeError(gate: model.companyGate) {
                    GatedText(error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }

    private func limits(_ rows: ApprovalRows) -> some View {
        Panel(title: "Spending limits the engine enforces") {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(rows.limits) { line in
                    GatedText(line.text).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                }
            }
        }
    }
}
