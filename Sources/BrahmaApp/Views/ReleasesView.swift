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
        let selectedId = self.selectedId ?? rows.first { $0.ref == model.selectedReleaseRef }?.id
        VStack(spacing: BrahmaTheme.spaceS) {
            pathToLive
            HostingSummaryPanel(model: model)
            Panel(title: "Releases", padded: false, accessory: {
                MonoChip(text: "\(model.openReleaseCount) OPEN", color: model.openReleaseCount > 0 ? BrahmaTheme.text0 : BrahmaTheme.text1,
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
        let chips = MilestoneChips.make(model.snapshot.releases.milestones)
        return Panel(title: "Path to live") {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    CapsLabel("Main")
                    StatusChip(label: health.title, color: PreviewPane<EmptyView>.toneColor(health.tone), pulse: health.tone == .busy)
                    Button("Run Smoke") { Task { await model.runMainSmoke() } }
                        .buttonStyle(.brahma)
                        .disabled(model.snapshot.releases.smokeCheck == nil || health.tone == .busy)
                        .help(model.snapshot.releases.smokeCheck == nil ? "No smoke check is set for this company" : "Run the smoke check on main now")
                    Spacer(minLength: 0)
                }
                // Task 13: the milestone chips — `GOAL 0:00 · PRD +0:52 · … · LIVE +3:10` and the totals (engine-written text).
                if !chips.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: BrahmaTheme.spaceS) {
                            CapsLabel("Milestones")
                            ForEach(Array(chips.enumerated()), id: \.element.id) { index, chip in
                                if index > 0 { Text(verbatim: "·").font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2) }
                                MonoChip(text: chip.title, color: Self.toneColor(chip.tone), fill: BrahmaTheme.bg4)
                                    .accessibilityLabel(Text(verbatim: chip.title))
                            }
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Table

    private func table(_ rows: [ReleaseRow], selectedId: String?) -> some View {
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
                            Text(verbatim: row.ref).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).frame(width: 44, alignment: .leading)
                            Text(verbatim: row.version).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).lineLimit(1)
                                .frame(minWidth: 110, alignment: .leading)
                            HStack(spacing: 4) {
                                StatusChip(label: row.statusTitle, color: Self.toneColor(ReleaseTone(row.status)),
                                           pulse: ReleaseTone(row.status) == .running)
                                if let rb = row.rollbackTitle { StatusChip(label: rb, color: BrahmaTheme.warning) }
                            }
                            .frame(width: 150, alignment: .leading)
                            Text(verbatim: row.commit).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text1).frame(width: 64, alignment: .leading)
                            Text(verbatim: row.urlHost).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).lineLimit(1).truncationMode(.middle)
                                .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                            Text(verbatim: row.smoke).font(BrahmaTheme.monoSmall).foregroundStyle(checkColor(row.smoke.lowercased()))
                                .frame(width: 64, alignment: .leading)
                            if selectedId == nil {
                                Text(verbatim: row.proposer).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text1).lineLimit(1)
                                    .frame(width: 90, alignment: .leading)
                                Text(verbatim: row.when).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).frame(width: 112, alignment: .leading)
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
        let h = r.hosting
        Panel(title: "Hosting", accessory: {
            HStack(spacing: BrahmaTheme.spaceXS) {
                if r.readiness.tokenPresent { StatusChip(label: "TOKEN PRESENT", color: BrahmaTheme.success) }
                else { StatusChip(label: "TOKEN MISSING", color: BrahmaTheme.danger) }
                Button("Edit…") { model.select(.companySettings) }.buttonStyle(.brahma)
            }
        }, content: {
            HStack(alignment: .top, spacing: BrahmaTheme.spaceM) {
                KeyValueGrid(rows: [
                    KeyValueRow(label: "Provider", value: h?.provider.title ?? "—"),
                    KeyValueRow(label: "Project", value: h?.project ?? "—", mono: true),
                    KeyValueRow(label: "URL", value: h?.productionURL ?? "—", mono: true),
                    KeyValueRow(label: "Domain", value: h?.customDomain ?? "—", mono: true),
                    KeyValueRow(label: "Token", value: r.readiness.tokenPresent ? "PRESENT" : "MISSING", mono: true,
                                valueColor: r.readiness.tokenPresent ? BrahmaTheme.success : BrahmaTheme.danger),
                    KeyValueRow(label: "Build", value: h?.build ?? "—", mono: true),
                    KeyValueRow(label: "Output", value: h?.outputDir ?? "—", mono: true),
                    KeyValueRow(label: "Smoke", value: Self.smokeLine(h), mono: true),
                ])
            }
        })
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "GET / 200 · GET /pricing 200", or "—".
    static func smokeLine(_ h: HostingSettings?) -> String {
        guard let h, !h.smoke.isEmpty else { return "—" }
        return h.smoke.map { "\($0.method) \($0.path)" + ($0.expectStatus.map { " \($0)" } ?? "") }.joined(separator: " · ")
    }
}

// MARK: - Release inspector (L), shared with release ref bodies

/// L's release inspector: version, status, commit, URL host, smoke, proposer and when, the rollback state, Open (https only, and
/// only where the row offers it: a ref body's gated row never does), Roll Back… (asks first, then `AppModel.rollback`: the engine
/// runs the recorded commands; `main` is not changed) and the rollback plan. Every field is `Text(verbatim:)`.
struct ReleaseInspector: View {
    let model: AppModel
    let row: ReleaseRow
    @State private var rollbackTarget: ReleaseRow?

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
                            Button("Open") { NSWorkspace.shared.open(url) }.buttonStyle(.brahma).help(Text(verbatim: full))
                            Text(verbatim: full).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        if row.canRollBack {
                            Button("Roll Back…") { rollbackTarget = row }.buttonStyle(.brahma)
                        }
                    }
                    Hairline()
                    CapsLabel("Rollback plan")
                    MonoBlock(text: row.rollbackDisplay.isEmpty ? "—" : row.rollbackDisplay, maxHeight: 160)
                }
                .padding(BrahmaTheme.spaceM)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // `version` is "release <version>", so the title reads "Roll back release <version>?".
        .alert(Text(verbatim: "Roll back \(rollbackTarget?.version ?? "release")?"),
               isPresented: Binding(get: { rollbackTarget != nil }, set: { if !$0 { rollbackTarget = nil } }), presenting: rollbackTarget) { row in
            Button("Roll Back", role: .destructive) { Task { await model.rollback(releaseRef: row.ref) } }
            Button("Cancel", role: .cancel) { rollbackTarget = nil }
        } message: { row in
            Text(verbatim: "The engine runs the rollback recorded before this deploy: \(row.rollbackDisplay). main is not changed.")
        }
    }
}
