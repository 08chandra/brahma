import Foundation

/// Characters a reader can't see made visible (collab design §4.6): bidi controls, zero-width characters, U+00AD and every other
/// `Cf` code point become a `⟦U+XXXX⟧` span flagged `hidden`, in `CodeView` and `DiffView`. Tabs, spaces and ordinary text stay.
public enum InvisibleMarkers {
    /// Whether `v` is drawn as a marker: a bidi control, a zero-width character, a soft hyphen, a Mongolian vowel separator, any
    /// other format (`Cf`) character, any other Unicode default-ignorable code point (ruling G-R13: U+034F, the variation
    /// selectors, the Hangul fillers, …), or a C0/C1 control other than the tab (a NUL, a CR inside a line, …).
    public static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v == 0x09 { return false }
        if v < 0x20 || (0x7F...0x9F).contains(v) { return true }
        if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) || (0x200B...0x200F).contains(v) { return true }
        if v == 0x2060 || v == 0xFEFF || v == 0x00AD || v == 0x061C || v == 0x180E || v == 0x2028 || v == 0x2029 { return true }
        return scalar.properties.generalCategory == .format || scalar.properties.isDefaultIgnorableCodePoint
    }

    /// The marker text of a hidden scalar: `⟦U+202E⟧`.
    public static func marker(_ scalar: Unicode.Scalar) -> String {
        "\u{27E6}U+" + String(format: "%04X", scalar.value) + "\u{27E7}"
    }

    /// G12a review: `text` with every marker undone: `restored` puts each marked character back, `stripped` drops it.
    static func unmarked(_ text: String) -> (restored: String, stripped: String) {
        let re = /\u{27E6}U\+([0-9A-F]{4,6})\u{27E7}/
        let restored = text.replacing(re) { m in
            UInt32(m.1, radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(m.0)
        }
        return (restored, text.replacing(re, with: ""))
    }

    /// `line` as plain text, every hidden character its marker (Ruling FW-B6-8 (1): a Handbook section heading).
    public static func marked(_ line: String) -> String { split(line, kind: .plain).map(\.text).joined() }

    /// `line` as spans: runs of visible text (`hidden = false`, kind `.plain`) and one marker span per hidden character.
    public static func mark(_ line: String) -> (spans: [CodeSpan], hasHidden: Bool) {
        var spans: [CodeSpan] = []
        var hasHidden = false
        for span in split(line, kind: .plain) {
            if span.hidden { hasHidden = true }
            spans.append(span)
        }
        return (spans, hasHidden)
    }

    /// `text` split into visible runs and marker spans, every span of `kind`.
    static func split(_ text: String, kind: TokenKind) -> [CodeSpan] {
        var out: [CodeSpan] = []
        var run = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if isHidden(scalar) {
                if !run.isEmpty { out.append(CodeSpan(text: String(run), kind: kind, hidden: false)); run = String.UnicodeScalarView() }
                out.append(CodeSpan(text: marker(scalar), kind: kind, hidden: true))
            } else {
                run.append(scalar)
            }
        }
        if !run.isEmpty { out.append(CodeSpan(text: String(run), kind: kind, hidden: false)) }
        return out
    }

    /// Whether `text` holds any character a marker would stand for. Final wave B4, item 19 (C7a M2): `text` may span lines
    /// (a KB page, a run log, a thread), so a line break (`\n`, or the `\r` of a `\r\n`) is structure, not a hidden character;
    /// a lone CR inside a line still is, as `mark` draws it.
    public static func holdsHidden(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        for (i, scalar) in scalars.enumerated() {
            if scalar == "\n" { continue }
            if scalar == "\r", i + 1 < scalars.count, scalars[i + 1] == "\n" { continue }
            if isHidden(scalar) { return true }
        }
        return false
    }
}
