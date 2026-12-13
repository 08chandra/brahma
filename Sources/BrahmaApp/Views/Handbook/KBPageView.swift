import SwiftUI
import AppKit
import BrahmaCore
import BrahmaAppModel

/// The Handbook's center: the page as the owner reads it. A mono header line (`kb:<path> · REV <n> · @<owner> · UPDATED …`),
/// its chips, the owner's actions (revision menu, Edit, I vouch for this page, Roll back to this revision, status, Export…)
/// and the body, one section at a time: headings verbatim, a `RESTRICTED · <roles>` chip on restricted sections, the text
/// through `SafeMarkdown` (links inert, images never fetched).
struct KBPageView: View {
    let handbook: HandbookModel
    @State private var editing: EditDraft?
    @State private var exportNote: Shown?
    /// Plan G9: the export check found a stored value (or couldn't read the values): the owner is asked, Cancel the default.
    @State private var askingExport: HandoffVerdict?

    struct EditDraft: Identifiable {
        var id: String { "\(path)#\(baseRevision)" }
        let path: String
        let baseRevision: Int
        /// Plan G10: the editor's text (`HandbookModel.editDraft`: the page, or the page redacted); never the stored value.
        let draft: RedactedDraft
    }

    var body: some View {
        panel
            .confirmationDialog("Export a handbook that holds a stored secret?",
                                isPresented: Binding(get: { askingExport != nil }, set: { if !$0 { askingExport = nil } })) {
                Button("Export anyway", role: .destructive) {
                    askingExport = nil
                    chooseFolderAndExport()
                }
                Button("Cancel", role: .cancel) { askingExport = nil }
                    .keyboardShortcut(.defaultAction)
            } message: {
                Text(shown: askingExport?.holdsMessage ?? .empty)
            }
    }

    private var panel: some View {
        Panel(title: handbook.shownPageTitle ?? .engine("Page"), padded: false, accessory: { exportButton }) {
            if let view = handbook.view {
                VStack(alignment: .leading, spacing: 0) {
                    pageHeader(view)
                    Hairline()
                    ScrollView {
                        VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                            ForEach(handbook.shownBlocks) { block in section(block) }
                        }
                        .padding(BrahmaTheme.spaceM)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                MonoEmptyState("Select a page", detail: exportNote)
            }
        }
        .sheet(item: $editing) { draft in
            KBEditSheet(handbook: handbook, path: draft.path, baseRevision: draft.baseRevision, initial: draft.draft) { editing = nil }
        }
    }

    // MARK: Header

    private func pageHeader(_ view: KBView) -> some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            GatedText(handbook.shownHeaderLine)
                .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            chips(view)
            actions(view)
            if let note = exportNote {
                GatedText(note).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(BrahmaTheme.spaceM)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func chips(_ view: KBView) -> some View {
        let restricted = handbook.shownPageRestrictedChip
        if view.page.autoKind != nil || view.tainted || view.page.status != .active || restricted != nil || handbook.revision != nil {
            HStack(spacing: BrahmaTheme.spaceXS) {
                if handbook.revision != nil {
                    StatusChip(label: Shown.engine("Old revision · current \(view.page.revision)"), color: BrahmaTheme.text1).fixedSize()
                }
                if view.page.autoKind != nil { HandbookChip(label: "AUTO") }
                if view.page.status == .draft { HandbookChip(label: "DRAFT") }
                if view.page.status == .deprecated { HandbookChip(label: "DEPRECATED") }
                if let restricted { HandbookChip(label: restricted) }
                if view.tainted {
                    HandbookChip(label: "TAINTED")
                        .help(shown: handbook.shownTaintReason ?? .engine("written by a session that read outside content"))
                    GatedText(handbook.shownTaintReason ?? .engine("outside content"))
                        .font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.warning).lineLimit(1)
                }
            }
        }
    }

    private func actions(_ view: KBView) -> some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            revisionMenu(view)
            if handbook.canEdit {
                Button {
                    if let draft = handbook.editDraft { editing = EditDraft(path: view.page.path, baseRevision: view.page.revision, draft: draft) }
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .buttonStyle(.brahma)
            }
            if handbook.canVouch {
                Button("I vouch for this page") { Task { _ = await handbook.vouch() } }.buttonStyle(.brahmaPrimary)
            }
            if handbook.canRollback, let number = handbook.revision {
                Button("Roll back to this revision") { Task { _ = await handbook.rollback(to: number) } }.buttonStyle(.brahma)
            }
            if view.page.autoKind == nil {
                Menu {
                    ForEach(KBStatus.allCases, id: \.self) { status in
                        Button { Task { _ = await handbook.setStatus(status) } } label: {
                            Text(shown: Self.statusTitle(status, current: status == view.page.status))
                        }
                        .disabled(status == view.page.status)
                    }
                } label: {
                    Text(shown: Self.statusCaps(view.page.status)).font(BrahmaTheme.monoSmall)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(handbook.isWorking)
            }
            Spacer(minLength: 0)
        }
    }

    private func revisionMenu(_ view: KBView) -> some View {
        Menu {
            ForEach(handbook.revisions.reversed(), id: \.number) { r in
                Button { Task { await handbook.show(revision: r.number) } } label: {
                    HStack(spacing: 0) {
                        Text(shown: handbook.shownRevisionLabel(r))
                        if r.number == view.revision { Text(shown: .engine("  ✓")) }
                    }
                }
            }
        } label: {
            Text(shown: Shown.engine("REV \(view.revision) of \(view.page.revision)")).font(BrahmaTheme.monoSmall)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Revisions, newest first, with what each changed")
    }

    private var exportButton: some View {
        Button { export() } label: { Label("Export…", systemImage: "square.and.arrow.up") }
            .buttonStyle(.brahma)
            .disabled(handbook.isWorking)
            .help("Export every page as Markdown into an empty folder")
    }

    // MARK: Body

    /// Plan G8: a status's menu title and its caps label (engine words).
    static func statusTitle(_ s: KBStatus, current: Bool) -> Shown {
        switch (s, current) {
        case (.active, false): .engine("Active")
        case (.active, true): .engine("Active ✓")
        case (.draft, false): .engine("Draft")
        case (.draft, true): .engine("Draft ✓")
        case (.deprecated, false): .engine("Deprecated")
        case (.deprecated, true): .engine("Deprecated ✓")
        }
    }

    static func statusCaps(_ s: KBStatus) -> Shown {
        switch s {
        case .active: .engine("STATUS ACTIVE")
        case .draft: .engine("STATUS DRAFT")
        case .deprecated: .engine("STATUS DEPRECATED")
        }
    }

    @ViewBuilder private func section(_ block: ShownKBBlock) -> some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            if let heading = block.heading {
                HStack(spacing: BrahmaTheme.spaceS) {
                    GatedText(heading)
                        .font(block.level <= 1 ? BrahmaTheme.companyTitle : block.level == 2 ? BrahmaTheme.bodyLarge.weight(.semibold)
                              : BrahmaTheme.bodyStrong)
                        .foregroundStyle(BrahmaTheme.text0)
                    if let chip = block.restrictedChip { HandbookChip(label: chip) }
                }
            } else if let chip = block.restrictedChip {
                HandbookChip(label: chip)
            }
            if !block.isEmpty {
                Text(shown: block.rendered)
                    .font(BrahmaTheme.body)
                    .foregroundStyle(BrahmaTheme.text0)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, block.restrictedChip == nil ? 0 : BrahmaTheme.spaceS)
        .overlay(alignment: .leading) {
            if block.restrictedChip != nil { Rectangle().fill(BrahmaTheme.warning).frame(width: 2) }
        }
    }

    // MARK: Export

    /// Plan G9 (owner decision 6): the pages are checked first (`HandbookModel.exportCheck`).
    private func export() {
        Task {
            let verdict = await handbook.exportCheck()
            switch verdict {
            case .clean: chooseFolderAndExport()
            case .holds: askingExport = verdict
            case .refused(let why): exportNote = why
            }
        }
    }

    private func chooseFolderAndExport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "Choose an empty folder for the handbook export."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            switch await handbook.export(to: url) {
            case .success(let n): exportNote = handbook.shownText("Exported \(n) files to \(url.path)")
            case .failure(.invalid(let message)): await handbook.report(message)
            }
        }
    }
}
