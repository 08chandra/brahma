import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// The replay timeline (agent inspector › REPLAY, item inspector › HISTORY): log-style lines (time, kind glyph, @actor,
/// text) like the activity feed, kind filter chips, the day stepper for an agent's day, and a mono pane for a turn's
/// captured transcript. Every agent-written string is `Text(verbatim:)`.
struct ReplayView: View {
    let replay: ReplayModel
    /// Plan O Task O10: Export replay… (an item's history only).
    var onExport: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
            Hairline()
            chips
            Hairline()
            lines
            if let title = replay.shownTranscriptTitle {
                Hairline()
                TranscriptPane(text: replay.shownTranscript, error: replay.shownTranscriptError, notice: replay.shownTranscriptNotice, title: title,
                               truncated: replay.transcriptTruncated) { replay.closeTranscript() }
                    .frame(minHeight: 140, idealHeight: 240, maxHeight: 320)
            }
        }
    }

    @ViewBuilder private var toolbar: some View {
        HStack(spacing: BrahmaTheme.spaceS) {
            if let day = replay.shownDay {
                Button { Task { await replay.stepDay(by: -1) } } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.brahma)
                    .help("Previous day")
                    .accessibilityLabel("Previous day")
                GatedText(day).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                Button { Task { await replay.stepDay(by: 1) } } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.brahma)
                    .disabled(!replay.canStepForward)
                    .help("Next day")
                    .accessibilityLabel("Next day")
            } else {
                CapsLabel("Whole history", color: BrahmaTheme.text1)
            }
            Spacer(minLength: BrahmaTheme.spaceS)
            if replay.isLoading { CapsLabel("Loading…") }
            MonoChip(text: Shown.engine("\(replay.entries.count)"), color: BrahmaTheme.text1, fill: BrahmaTheme.bg4)
            if let onExport {
                Button { onExport() } label: { Image(systemName: "square.and.arrow.up") }
                    .buttonStyle(.brahma)
                    .help("Export replay…")
                    .accessibilityLabel("Export replay")
            }
            Button { Task { await replay.load() } } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.brahma)
                .help("Reload")
                .accessibilityLabel("Reload")
        }
        .padding(.horizontal, BrahmaTheme.spaceS)
        .frame(height: BrahmaTheme.panelHeaderHeight + 4)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: BrahmaTheme.spaceXS) {
                chip(nil, .engine("ALL"))
                ForEach(ReplayKind.allCases, id: \.self) { kind in chip(kind, kind.shownLabel) }
            }
            .padding(.horizontal, BrahmaTheme.spaceS)
            .padding(.vertical, BrahmaTheme.spaceXS)
        }
    }

    private func chip(_ kind: ReplayKind?, _ title: Shown) -> some View {
        let selected = replay.kindFilter == kind
        return Button { replay.kindFilter = kind } label: {
            Text(shown: title)
                .font(BrahmaTheme.label)
                .tracking(BrahmaTheme.labelTracking)
                .foregroundStyle(selected ? Color.white : BrahmaTheme.text1)
                .padding(.horizontal, 6)
                .frame(height: BrahmaTheme.chipHeight)
                .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(selected ? BrahmaTheme.accent : BrahmaTheme.bg3))
                .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(selected ? BrahmaTheme.accent : BrahmaTheme.lineStrong, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var lines: some View {
        let entries = replay.shownEntries
        if let error = replay.shownError, entries.isEmpty {
            GatedText(error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                .padding(BrahmaTheme.spaceS)
            Spacer(minLength: 0)
        } else if entries.isEmpty {
            MonoEmptyState(replay.loaded ? (!replay.hasDay ? "No history yet" : "Nothing on this day") : "Loading")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if replay.isCapped {
                            CapsLabel(Shown.engine("Showing the newest \(Replay.maxEntries) lines")).padding(.horizontal, BrahmaTheme.panelPadding)
                        }
                        ForEach(entries) { entry in
                            ReplayRow(entry: entry,
                                      open: entry.opensTranscript ? { Task { await replay.openTranscript(entry) } } : nil)
                                .id(entry.index)
                        }
                    }
                    .padding(.vertical, BrahmaTheme.spaceXS)
                }
                .onAppear { proxy.scrollTo(entries.count - 1, anchor: .bottom) }
            }
        }
    }
}

private struct ReplayRow: View {
    let entry: ShownReplayEntry
    let open: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrahmaTheme.spaceS) {
            GatedText(entry.time).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
            Image(systemName: Self.symbol(entry.kind))
                .font(.system(size: 10))
                .foregroundStyle(Self.color(entry.kind))
                .frame(width: 14)
                .help(shown: entry.label)
            GatedText(entry.actor).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).lineLimit(1)
            GatedText(entry.text)
                .font(BrahmaTheme.body)
                .foregroundStyle(BrahmaTheme.text0)
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let open {
                Button("Open", action: open).buttonStyle(.brahma).controlSize(.small)
            }
        }
        .padding(.horizontal, BrahmaTheme.panelPadding)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    static func symbol(_ k: ReplayKind) -> String {
        switch k {
        case .turn: "play.circle"
        case .toolUse: "wrench.and.screwdriver"
        case .message: "bubble.left"
        case .itemEvent: "checklist"
        case .ask: "questionmark.bubble"
        case .handbook: "book.closed"
        case .memory: "brain"
        case .resource: "paperclip"
        case .transcript: "doc.plaintext"
        }
    }

    static func color(_ k: ReplayKind) -> Color {
        switch k {
        case .turn: BrahmaTheme.running
        case .toolUse: BrahmaTheme.text2
        case .message: BrahmaTheme.ready
        case .itemEvent: BrahmaTheme.accent
        case .ask: BrahmaTheme.warning
        case .handbook: BrahmaTheme.series[3]
        case .memory: BrahmaTheme.series[4]
        case .resource: BrahmaTheme.accent
        case .transcript: BrahmaTheme.text1
        }
    }
}

/// A turn's captured transcript: mono, sanitized line by line, at most `ReplayModel.transcriptLineCap` lines. When it could
/// not be read the pane shows why (a missing or corrupt file, a hash mismatch); when a purge report lists it, a warning
/// line says it may still hold the purged content.
private struct TranscriptPane: View {
    let text: Shown?
    let error: Shown?
    let notice: Shown?
    let title: Shown
    let truncated: Bool
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: title) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    if truncated { CapsLabel(Shown.engine("First \(ReplayModel.transcriptLineCap) lines"), color: BrahmaTheme.warning) }
                    Button { close() } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(BrahmaTheme.text1)
                            .frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close transcript")
                }
            }
            if let notice {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                    GatedText(notice).font(BrahmaTheme.monoSmall).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(BrahmaTheme.warning)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, BrahmaTheme.spaceS)
                .padding(.vertical, BrahmaTheme.spaceXS)
                .background(BrahmaTheme.warning.opacity(0.12))
                .overlay(alignment: .leading) { Rectangle().fill(BrahmaTheme.warning).frame(width: 2) }
                .accessibilityElement(children: .combine)
            }
            if let error {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.octagon.fill").font(.system(size: 10))
                    GatedText(error).font(BrahmaTheme.monoSmall).textSelection(.enabled)
                }
                .foregroundStyle(BrahmaTheme.danger)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(BrahmaTheme.spaceS)
                .background(BrahmaTheme.bg1)
                .accessibilityElement(children: .combine)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    GatedText(text.flatMap { $0.text.isEmpty ? nil : $0 } ?? .engine("(no conversation records)"))
                        .font(BrahmaTheme.monoSmall)
                        .foregroundStyle(BrahmaTheme.text1)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(BrahmaTheme.spaceS)
                }
                .background(BrahmaTheme.bg1)
            }
        }
    }
}
