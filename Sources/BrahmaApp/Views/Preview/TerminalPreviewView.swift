import SwiftUI
import BrahmaAppModel

/// A ran CLI demo (Plan 4a Task 9a): its sealed output on `bg0` in mono, styled only by the basic SGR colors `AnsiText`
/// keeps, under a `monoTiny` footer (`exit <n> · <sha7>`, engine-written). The output is agent-controlled: every span is
/// `Text(verbatim:)`, and the parse runs under `RendererCaps.parse` like every other renderer's. New output keeps the tail
/// in view.
struct TerminalPreviewView: View {
    let lines: [Shown]
    let footer: String
    /// Final wave B6 (item 18): lines the model already parsed and gated (a run ref's log): drawn as they are, never re-parsed.
    var spans: [[AnsiSpan]]?
    /// Plan G12a: the company's gate (from the window's root).
    @Environment(\.displayGate) private var gate

    var body: some View {
        VStack(spacing: 0) {
            AnsiLinesView(lines: lines, emptyTitle: "NO OUTPUT", followsTail: true, spans: spans)
            Hairline()
            HStack(spacing: BrahmaTheme.spaceS) {
                Text(shown: gate.line(footer, max: 400))
                    .font(BrahmaTheme.monoTiny)
                    .foregroundStyle(BrahmaTheme.text2)
                    .lineLimit(1)
                Spacer(minLength: 0)
                MonoChip(text: Shown.engine("\(spans?.count ?? lines.count)"), color: BrahmaTheme.text2, fill: BrahmaTheme.bg3)
                    .help("Lines of output kept")
            }
            .padding(.horizontal, BrahmaTheme.spaceS)
            .frame(height: BrahmaTheme.denseRowHeight)
            .background(BrahmaTheme.bg2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - ANSI lines

/// Terminal-style lines (a demo's output, a backend's log tail) rendered through `AnsiText`: only SGR bold and the 16
/// basic colors apply, mapped to theme tokens (Global Constraints "Color tokens"); everything else in the text is dropped
/// by the parser. The parse runs off-main under `RendererCaps.parse`; past its timeout the body says so instead.
struct AnsiLinesView: View {
    /// Plan G3 (H2, H3): gated lines (`LineGate`, `ansi`); a withheld line is drawn as it is and never parsed, and a tail
    /// withheld whole says so.
    let lines: [Shown]
    var emptyTitle: StaticString = "NO OUTPUT"
    /// Scroll to the last line on appear and whenever the tail changes.
    var followsTail = false
    /// Final wave B6 (item 18): already-parsed (and gated) lines, drawn as given.
    var spans: [[AnsiSpan]]?
    @State private var parsed: Parsed?
    /// Plan G12a: the company's gate (from the window's root); each parsed line is gated whole as it is drawn.
    @Environment(\.displayGate) private var gate

    private struct Input: Equatable { let lines: [Shown]; let spans: [[AnsiSpan]]? }

    private enum Parsed: Equatable {
        case lines([[AnsiSpan]])
        case timedOut
    }

    var body: some View {
        Group {
            switch parsed {
            case nil:
                Color.clear
            case .timedOut?:
                MonoEmptyState(PreviewBodies.shownCantShowTitle, detail: PreviewBodies.shownTookTooLong)
            case .lines(let rows)? where rows.isEmpty:
                MonoEmptyState(themeTitle: ThemeText(emptyTitle))
            case .lines? where LineGate.isWithheldWhole(lines):
                MonoEmptyState("LOG WITHHELD", detail: "it held a stored secret")
            case .lines(let rows)?:
                ScrollViewReader { proxy in
                    // Vertical only: a long line wraps (it is already cut at 4 KB), so the output stays at the left edge.
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, spans in
                                Self.line(spans, gate: gate)
                                    .font(BrahmaTheme.monoSmall)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Color.clear.frame(height: 1).id("ansi-end")
                        }
                        .padding(BrahmaTheme.spaceS)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onAppear { if followsTail { proxy.scrollTo("ansi-end", anchor: .bottom) } }
                    .onChange(of: rows.count) { _, _ in if followsTail { proxy.scrollTo("ansi-end", anchor: .bottom) } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BrahmaTheme.bg0)
        .task(id: Input(lines: lines, spans: spans)) {
            if let spans {
                parsed = .lines(spans)
                return
            }
            let lines = self.lines
            do {
                // Each kept line is parsed on its own (its gated text); a withheld line is one span of its withheld text.
                let rows = try await RendererCaps.parse {
                    lines.map { line in
                        line.isWithheld ? [AnsiSpan(text: line.text, color: .brightBlack)] : (AnsiText.parse(line.text).first ?? [])
                    }
                }
                parsed = .lines(rows)
            } catch is CancellationError {
                return
            } catch {
                parsed = .timedOut
            }
        }
    }

    /// One line as a single `Text`: the spans concatenated, each in its token color, bold where the SGR said so. An empty
    /// line keeps its height.
    /// Plan G12a: the line's text gated whole (`DisplayGate.runs`); a line holding a value is drawn withheld.
    static func line(_ spans: [AnsiSpan], gate: DisplayGate) -> Text {
        guard !spans.isEmpty else { return Text(shown: .engine(" ")) }
        guard let runs = gate.runs(spans.map(\.text)) else { return Text(shown: .withheldLine).foregroundColor(BrahmaTheme.text2) }
        return zip(spans, runs).reduce(Text(shown: .empty)) { acc, pair in
            var t = Text(shown: pair.1).foregroundColor(color(pair.0.color))
            if pair.0.bold { t = t.bold() }
            return acc + t
        }
    }

    /// The token map: red `danger`, green `success`, yellow `warning`, blue `ready`, magenta `series[3]`, cyan `series[4]`,
    /// white and no color `text0`, black and bright black `text2`. Bright variants share their base color's token.
    static func color(_ c: AnsiColor?) -> Color {
        switch c {
        case nil, .white?, .brightWhite?: BrahmaTheme.text0
        case .black?, .brightBlack?: BrahmaTheme.text2
        case .red?, .brightRed?: BrahmaTheme.danger
        case .green?, .brightGreen?: BrahmaTheme.success
        case .yellow?, .brightYellow?: BrahmaTheme.warning
        case .blue?, .brightBlue?: BrahmaTheme.ready
        case .magenta?, .brightMagenta?: BrahmaTheme.series[3]
        case .cyan?, .brightCyan?: BrahmaTheme.series[4]
        }
    }
}
