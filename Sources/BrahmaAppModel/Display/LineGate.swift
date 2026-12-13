import Foundation
import BrahmaCore

/// Plan G3 (spec §6.6.1): a log or terminal tail gated line by line.
/// 1. The tail as read is joined with `\n` and gated whole; clean, every line is shown (marked).
/// 2. Otherwise each line holding a value on its own is `Shown.withheldLine`.
/// 3. The kept lines are joined again and gated; still holding one (a value split across lines, a PEM block), the whole tail
///    is withheld.
/// G fix round 1 (M1): before step 1, a tail any line of which carries a piece of a multi-line value (`holdsValuePart`: one of
/// its lines, prefixed or not, or a stretch of its compact text however re-wrapped) is withheld whole, as step 3 withholds a
/// PEM block: a tail holding only the middle of a key (its BEGIN line scrolled out) never takes the clean path. "Holds" in
/// the steps is `DisplayGate.holds`, which sees such pieces too (a value re-wrapped into lines too short to hold a piece).
/// ANSI parsing (`AnsiText.parse`) runs after this, on the kept lines' text only: a withheld line is never parsed. The gate
/// sees the raw bytes, escape sequences included, and `holdsSecret` also checks the skeleton. A tail is re-gated on every
/// poll (it is small, and the gate may be newer than the text). Owner decision 1 (provisional: plan recommendation adopted
/// by controller 2026-12-12): a log is withheld line by line, not whole.
public enum LineGate {
    /// The whole tail is gated in one `holdsSecret` call up to this many bytes (`PreviewLog.tailWindow`); a longer one is
    /// scanned through `StreamGate`.
    public static let wholeLimit = 65_536

    public struct Result: Sendable, Equatable {
        public var lines: [Shown]
        public var withheldWhole: Bool

        public init(lines: [Shown], withheldWhole: Bool) {
            self.lines = lines
            self.withheldWhole = withheldWhole
        }
    }

    /// `ansi`: the lines are drawn through `AnsiText` (a demo's output, a backend's log). The parser drops escape sequences
    /// and erases text before a `\r`, so the text it draws is gated too, not only the bytes: a value spelled across an SGR
    /// sequence (`ab\u{1B}[31mcd`) is withheld. A kept line's control characters are left for the parser (only the other
    /// hidden and bidi characters are marked).
    public static func gate(_ raw: [String], gate: DisplayGate, ansi: Bool = false) -> Result {
        guard !raw.isEmpty else { return Result(lines: [], withheldWhole: false) }   // nothing to draw, nothing to withhold
        guard gate.isRead else { return Result(lines: [], withheldWhole: true) }
        func holdsLine(_ line: String) -> Bool { gate.holds(line) || (ansi && gate.holds(rendered(line))) }
        func show(_ line: String) -> Shown { ansi ? gate.terminalLine(line) : gate.show(line, multiline: false) }
        if raw.contains(where: { gate.holdsValuePart($0) || (ansi && gate.holdsValuePart(rendered($0))) }) {
            return Result(lines: [], withheldWhole: true)
        }
        if !holds(raw, gate, ansi: ansi) {
            let shown = raw.map(show)
            if !shown.contains(where: \.isWithheld) { return Result(lines: shown, withheldWhole: false) }
        }
        var shown: [Shown] = []
        var kept: [String] = []
        for line in raw {
            if holdsLine(line) {
                shown.append(.withheldLine)
            } else {
                shown.append(show(line))
                kept.append(line)
            }
        }
        // The joined check runs on the kept lines (what is drawn), not on the original ones; and a kept line that carries a line
        // of a multi-line value (a PEM block whose BEGIN line was withheld on its own) withholds the tail too.
        if holds(kept, gate, ansi: ansi) || kept.contains(where: gate.holdsValuePart) { return Result(lines: [], withheldWhole: true) }
        return Result(lines: shown, withheldWhole: false)
    }

    /// The lines as one text (and, for `ansi`, as the parser draws them) hold a value.
    /// Joined with `\n` and also with nothing between the lines, so a value cut by a line break (a wrapped log line) is seen
    /// whole whether or not the gate reads through the break.
    static func holds(_ lines: [String], _ gate: DisplayGate, ansi: Bool) -> Bool {
        if holds(lines.joined(separator: "\n"), gate) || holds(lines.joined(), gate) { return true }
        return ansi && holds(lines.map(rendered).joined(separator: "\n"), gate)
    }

    static func holds(_ text: String, _ gate: DisplayGate) -> Bool {
        text.utf8.count > wholeLimit ? StreamGate.holds(text, gate: gate) : gate.holds(text)
    }

    /// A line as `AnsiText` draws it: its spans' text joined (escape sequences dropped, a `\r` overwrite applied).
    static func rendered(_ line: String) -> String {
        AnsiText.parse(line).map { $0.map(\.text).joined() }.joined(separator: "\n")
    }

    /// A tail as a pane draws it: its lines, or `[.withheld]` when it is withheld whole (the pane then says
    /// `LOG WITHHELD — it held a stored secret`).
    public static func lines(_ raw: [String], gate: DisplayGate, ansi: Bool = false) -> [Shown] {
        let r = Self.gate(raw, gate: gate, ansi: ansi)
        return r.withheldWhole ? [.withheld] : r.lines
    }

    /// Whether `lines` is a tail withheld whole.
    public static func isWithheldWhole(_ lines: [Shown]) -> Bool { lines == [.withheld] }
}
