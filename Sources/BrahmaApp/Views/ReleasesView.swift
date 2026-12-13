import SwiftUI
import AppKit
import BrahmaCore
import BrahmaAppModel

/// Work › RELEASES: the PATH TO LIVE header (main's health with "Run Smoke"; Task 13 adds the milestone chips), the
/// HOSTING grid and the zebra table of releases with a mono inspector. Rollback asks the owner first and then goes through
/// `AppModel.rollback` (the engine runs the recorded commands; `main` is not changed).
struct ReleasesView: View {
    let model: AppModel
    @State private var selectedId: String?

    var body: some View {
        let rows = model.releaseRows
        let selectedId = self.selectedId ?? rows.first { $0.releaseRef == model.selectedReleaseRef }?.id
        VStack(spacing: BrahmaTheme.spaceS) {
            pathToLive
            HostingSummaryPanel(model: model)
            Panel(title: "Releases", padded: false, accessory: {
                MonoChip(text: Shown.engine("\(model.openReleaseCount) OPEN"), color: model.openReleaseCount > 0 ? BrahmaTheme.text0 : BrahmaTheme.text1,
                         fill: BrahmaTheme.bg4)
            }, content: {
                if rows.isEmpty {
                    MonoEmptyState("NO RELEASES YET",
                                   detail: "DevOps proposes a deploy; you approve it in the Inbox; the engine deploys it and checks the live URL.")
                } else {
                    HStack(spacing: 0) {
                        table(rows, selectedId: selectedId)
                        if let row = rows.first(where: { $0.id == selectedId }) {
                            Hairline().frame(width: 1)
                            ReleaseInspector(model: model, row: row).frame(width: 300)
                        }
                    }
                }
            })
            .frame(maxHeight: .infinity)
        }
        .padding(BrahmaTheme.spaceS)
        .background(BrahmaTheme.bg0)
    }

    // MARK: Path to live

    private var pathToLive: some View {
        let health = model.mainHealth
        let chips = model.milestoneChips
        return Panel(title: "Path to live") {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    CapsLabel("Main")
                    StatusChip(label: model.companyGate.line(health.title.uppercased()), color: PreviewPane<EmptyView>.toneColor(health.tone), pulse: health.tone == .busy)
                    Button("Run Smoke") { Task { await model.runMainSmoke() } }
                        .buttonStyle(.brahma)
                        .disabled(model.snapshot.releases.smokeCheck == nil || health.tone == .busy)
                        .help(shown: model.snapshot.releases.smokeCheck == nil ? .engine("No smoke check is set for this company") : .engine("Run the smoke check on main now"))
                    Spacer(minLength: 0)
                }
                // Task 13: the milestone chips — `GOAL 0:00 · PRD +0:52 · … · LIVE +3:10` and the totals (engine-written text).
                if !chips.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: BrahmaTheme.spaceS) {
                            CapsLabel("Milestones")
                            ForEach(Array(chips.enumerated()), id: \.offset) { index, chip in
                                if index > 0 { Text(verbatim: "·").font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2) }
                                MonoChip(text: chip.title, color: Self.toneColor(chip.tone), fill: BrahmaTheme.bg4)
                                    .accessibilityLabel(shown: chip.title)
                            }
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Table

    private func table(_ rows: [ShownReleaseRow], selectedId: String?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: BrahmaTheme.spaceS) {
                ColumnHeader("Ref").frame(width: 44, alignment: .leading)
                ColumnHeader("Version").frame(minWidth: 110, alignment: .leading)
                ColumnHeader("Status").frame(width: 150, alignment: .leading)
                ColumnHeader("Commit").frame(width: 64, alignment: .leading)
                ColumnHeader("URL").frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                ColumnHeader("Smoke").frame(width: 64, alignment: .leading)
                // With the inspector open (it shows both) the table drops By and When, so the two fit the pane.
                if selectedId == nil {
                    ColumnHeader("By").frame(width: 90, alignment: .leading)
                    ColumnHeader("When").frame(width: 112, alignment: .leading)
                }
            }
            .padding(.horizontal, BrahmaTheme.spaceS)
            .frame(height: BrahmaTheme.denseRowHeight)
            .background(BrahmaTheme.bg3)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        HStack(spacing: BrahmaTheme.spaceS) {
                            GatedText(row.ref).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).frame(width: 44, alignment: .leading)
                            GatedText(row.version).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).lineLimit(1)
                                .frame(minWidth: 110, alignment: .leading)
                            HStack(spacing: 4) {
                                StatusChip(label: row.statusTitle, color: Self.toneColor(ReleaseTone(row.status)),
                                           pulse: ReleaseTone(row.status) == .running)
                                if let rb = row.rollbackTitle { StatusChip(label: rb, color: BrahmaTheme.warning) }
                            }
                            .frame(width: 150, alignment: .leading)
                            GatedText(row.commit).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text1).frame(width: 64, alignment: .leading)
                            GatedText(row.urlHost).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).lineLimit(1).truncationMode(.middle)
                                .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                            GatedText(row.smoke).font(BrahmaTheme.monoSmall).foregroundStyle(checkColor(row.smokeTone))
                                .frame(width: 64, alignment: .leading)
                            if selectedId == nil {
                                GatedText(row.proposer).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text1).lineLimit(1)
                                    .frame(width: 90, alignment: .leading)
                                GatedText(row.when).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).frame(width: 112, alignment: .leading)
                            }
                        }
                        .tableRow(index: index, selected: row.id == selectedId)
                        .onTapGesture { self.selectedId = row.id }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(row.id == selectedId ? .isSelected : [])
                    }
                }
            }
        }
    }

    static func toneColor(_ tone: ReleaseTone) -> Color {
        switch tone {
        case .ready: BrahmaTheme.ready
        case .running: BrahmaTheme.running
        case .success: BrahmaTheme.success
        case .danger: BrahmaTheme.danger
        case .muted: BrahmaTheme.text2
        }
    }
}

// MARK: - Hosting summary

/// The HOSTING grid on Releases: what is set and whether the token is present. "Edit…" opens Company › Settings › HOSTING.
private struct HostingSummaryPanel: View {
    let model: AppModel

    var body: some View {
        let r = model.snapshot.releases
        Panel(title: "Hosting", accessory: {
            HStack(spacing: BrahmaTheme.spaceXS) {
                if r.readiness.tokenPresent { StatusChip(label: "TOKEN PRESENT", color: BrahmaTheme.success) }
                else { StatusChip(label: "TOKEN MISSING", color: BrahmaTheme.danger) }
                Button("Edit…") { model.select(.companySettings) }.buttonStyle(.brahma)
            }
        }, content: {
            HStack(alignment: .top, spacing: BrahmaTheme.spaceM) {
                let v = Dictionary(model.hostingSummary.map { ($0.label.description, $0.value) }, uniquingKeysWith: { a, _ in a })
                KeyValueGrid(rows: [
                    KeyValueRow(label: "Provider", value: v["Provider"] ?? .engine("—")),
                    KeyValueRow(label: "Project", value: v["Project"] ?? .engine("—"), mono: true),
                    KeyValueRow(label: "URL", value: v["URL"] ?? .engine("—"), mono: true),
                    KeyValueRow(label: "Domain", value: v["Domain"] ?? .engine("—"), mono: true),
                    KeyValueRow(label: "Token", value: r.readiness.tokenPresent ? "PRESENT" : "MISSING", mono: true,
                                valueColor: r.readiness.tokenPresent ? BrahmaTheme.success : BrahmaTheme.danger),
                    KeyValueRow(label: "Build", value: v["Build"] ?? .engine("—"), mono: true),
                    KeyValueRow(label: "Output", value: v["Output"] ?? .engine("—"), mono: true),
                    KeyValueRow(label: "Smoke", value: v["Smoke"] ?? .engine("—"), mono: true),
                ])
            }
        })
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Release inspector (L), shared with release ref bodies

/// L's release inspector: version, status, commit, URL host, smoke, proposer and when, the rollback state, Open (https only, and
/// only where the row offers it: a ref body's gated row never does), Roll Back… (asks first, then `AppModel.rollback`: the engine
/// runs the recorded commands; `main` is not changed) and the rollback plan. Every field is `Text(verbatim:)`.
struct ReleaseInspector: View {
    let model: AppModel
    let row: ShownReleaseRow
    @State private var rollbackTarget: ShownReleaseRow?
    @State private var openRefusal: Shown?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: row.ref)
            ScrollView {
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                    KeyValueGrid(rows: [
                        KeyValueRow(label: "Version", value: row.version, mono: true),
                        KeyValueRow(label: "Status", value: row.statusTitle, mono: true, valueColor: ReleasesView.toneColor(ReleaseTone(row.status))),
                        KeyValueRow(label: "Commit", value: row.commit, mono: true),
                        KeyValueRow(label: "URL", value: row.urlHost, mono: true),
                        KeyValueRow(label: "Smoke", value: row.smoke, mono: true),
                        KeyValueRow(label: "By", value: row.proposer, mono: true),
                        KeyValueRow(label: "When", value: row.when, mono: true),
                    ] + (row.rollbackTitle.map { [KeyValueRow(label: "Rollback", value: $0, mono: true, valueColor: BrahmaTheme.warning)] } ?? []))
                    // The actions sit above the (long) rollback plan, so they stay in view in a short pane.
                    HStack(spacing: BrahmaTheme.spaceS) {
                        // Ruling FW-B6-4: Open only for the deploy URL the engine parsed (https), its full text beside it.
                        if let url = row.openURL, let full = row.openText {
                            // G6–G9 fix round 1: the URL is checked again at the click against the values read now.
                            Button("Open") {
                                Task { @MainActor in
                                    // Re-review minor: a refusal tells the owner why.
                                    if let why = await model.linkHandoffRefusal(url, companyId: model.selectedCompanyId) {
                                        openRefusal = why
                                    } else {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                            }.buttonStyle(.brahma).help(shown: full)
                            GatedText(full).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        if row.canRollBack {
                            Button("Roll Back…") { rollbackTarget = row }.buttonStyle(.brahma)
                        }
                    }
                    Hairline()
                    CapsLabel("Rollback plan")
                    MonoBlock(text: row.rollbackDisplay, maxHeight: 160)
                }
                .padding(BrahmaTheme.spaceM)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // `version` is "release <version>", so the title reads "Roll back release <version>?".
        .alert(Text(shown: rollbackTarget.map { $0.rollbackAlertTitle } ?? .engine("Roll back release?")),
               isPresented: Binding(get: { rollbackTarget != nil }, set: { if !$0 { rollbackTarget = nil } }), presenting: rollbackTarget) { row in
            Button("Roll Back", role: .destructive) { Task { await model.rollback(releaseRef: row.releaseRef) } }
            Button("Cancel", role: .cancel) { rollbackTarget = nil }
        } message: { row in
            Text(shown: row.rollbackAlertMessage)
        }
        .alert("Link not opened", isPresented: Binding(get: { openRefusal != nil }, set: { if !$0 { openRefusal = nil } }),
               presenting: openRefusal) { _ in
            Button("OK", role: .cancel) { openRefusal = nil }
        } message: { why in
            Text(shown: why)
        }
    }
}
