import Foundation

/// Plan O gate fix: what a line shows once its common text encodings are read, so the shared secret gate
/// (`GlobalSearch.TextGate.holdsSecret`, and through it `DisplayGate`, the clipboard, notices, search and the replay export)
/// finds a stored value written in one of them. `EncodedForms` covers the canonical forward encodings of each value; this
/// covers the forms a reader decodes however they were written:
/// - percent escapes: every valid `%XX` (any case, any byte, reserved or not); a stray `%` stays as written;
/// - HTML character references: `&#` and decimal digits, `&#x` and hex digits, with any number of leading zeros (as browsers
///   read them: `&#0000000115;` is "s"), and the named ones in `namedReferences` (case ignored); `;` optional;
/// - backslash escapes: `\uXXXX` (a surrogate pair as one character; a lone surrogate U+FFFD), `\u{X…}` (1–6 hex digits),
///   `\UXXXXXXXX`, `\xXX` (a byte), octal `\N`, `\NN`, `\NNN` (a byte), and `\n`, `\t`, `\r`, `\b`, `\f`, `\"`, `\'`, `\\`, `\/`.
/// One round decodes every escape it finds in one forward pass, in time linear in the text; each escape is replaced by no
/// more bytes than it took, so a round's output is never longer than its input. Chained encodings are read by running
/// rounds on the previous round's output, at most `maxRounds`.
public enum EncodedText {
    /// Rounds of decoding (a value percent-encoded inside an HTML reference inside a JSON string is three).
    public static let maxRounds = 3

    /// The named references read besides the numeric ones: HTML's names for ASCII punctuation (`~` has none), tab and new line,
    /// and the common invisible ones (the full table is a residual, spec §10.1). Looked up in lowercase.
    /// Each name is at least as long in UTF-8 as its character, so a decoded round never grows.
    public static let namedReferences: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "shy": "\u{00AD}",
        "zwj": "\u{200D}", "zwnj": "\u{200C}", "lrm": "\u{200E}", "rlm": "\u{200F}", "colon": ":", "sol": "/", "period": ".",
        "lowbar": "_", "hyphen": "-", "dash": "-", "equals": "=", "plus": "+", "comma": ",",
        "excl": "!", "num": "#", "dollar": "$", "percnt": "%", "lpar": "(", "rpar": ")", "ast": "*", "midast": "*", "semi": ";",
        "quest": "?", "commat": "@", "lsqb": "[", "lbrack": "[", "bsol": "\\", "rsqb": "]", "rbrack": "]", "hat": "^",
        "underbar": "_", "grave": "`", "diacriticalgrave": "`", "lcub": "{", "lbrace": "{", "verbar": "|", "vert": "|",
        "verticalline": "|", "rcub": "}", "rbrace": "}", "tab": "\t", "newline": "\n", "nonbreakingspace": "\u{00A0}",
    ]

    private static let percent = UInt8(ascii: "%"), amp = UInt8(ascii: "&"), backslash = UInt8(ascii: "\\")
    private static let hash = UInt8(ascii: "#"), semi = UInt8(ascii: ";")

    /// Whether `s` holds a byte an escape starts with (`%`, `&`, `\`): without one, nothing decodes.
    public static func mayDecode(_ s: String) -> Bool {
        s.utf8.contains { $0 == percent || $0 == amp || $0 == backslash }
    }

    /// What `s` decodes to, round by round: each element one more round than the last, stopping when a round changes
    /// nothing; empty when nothing decodes. `s` itself is not included.
    public static func decodedForms(_ s: String) -> [String] {
        guard mayDecode(s) else { return [] }
        var out: [String] = []
        var current = s
        for _ in 0..<maxRounds {
            guard mayDecode(current), let next = decodedOnce(current) else { break }
            out.append(next)
            current = next
        }
        return out
    }

    /// One round: every escape in `s` decoded; nil when there is none. Invalid UTF-8 the bytes decode to is U+FFFD.
    public static func decodedOnce(_ s: String) -> String? {
        var work = 0
        return decodedOnce(s, work: &work)
    }

    /// `decodedOnce`, adding to `work` the bytes it looked at (one per byte passed over, and the length of every escape or
    /// failed escape it read): the deterministic measure of its linear time.
    static func decodedOnce(_ s: String, work: inout Int) -> String? {
        let b = Array(s.utf8)
        let n = b.count
        var out: [UInt8] = []
        out.reserveCapacity(n)
        var changed = false
        var i = 0
        while i < n {
            let c = b[i]
            work += 1
            if c == percent, i + 2 < n, let hi = hexValue(b[i + 1]), let lo = hexValue(b[i + 2]) {
                out.append(hi << 4 | lo)
                i += 3; changed = true
                continue
            }
            if c == amp, let (end, text) = reference(b, at: i, work: &work) {
                out.append(contentsOf: text.utf8)
                i = end; changed = true
                continue
            }
            if c == backslash, let (end, bytes) = escape(b, at: i) {
                out.append(contentsOf: bytes)
                work += end - i
                i = end; changed = true
                continue
            }
            out.append(c)
            i += 1
        }
        return changed ? String(decoding: out, as: UTF8.self) : nil
    }

    /// `decodedOnce`, with where each byte came from: the same bytes (`EncodedValueFinderTests.tracedDecodingIsTheSame`),
    /// invalid UTF-8 repaired the same way. Nil when there is no escape.
    static func decodedOnce(_ t: TracedText) -> TracedText? {
        let b = t.bytes
        let n = b.count
        var out = TracedText(capacity: n)
        var changed = false, i = 0, work = 0
        var escapeEnd = -1   // where the last escape ended
        while i < n {
            let c = b[i]
            var found: (end: Int, bytes: [UInt8])?
            if c == percent, i + 2 < n, let hi = hexValue(b[i + 1]), let lo = hexValue(b[i + 2]) {
                out.append(hi << 4 | lo, of: t, i..<(i + 3), afterEscape: escapeEnd == i)
                i += 3; escapeEnd = i; changed = true
                continue
            }
            if c == amp { found = reference(b, at: i, work: &work).map { ($0.end, Array($0.text.utf8)) } }
            if c == backslash { found = escape(b, at: i) }
            if let found {
                for (k, byte) in found.bytes.enumerated() { out.append(byte, of: t, i..<found.end, first: k == 0, afterEscape: escapeEnd == i) }
                i = found.end; escapeEnd = i; changed = true
                continue
            }
            out.append(c, of: t, i..<(i + 1))
            i += 1
        }
        return changed ? out.repaired() : nil
    }

    static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x41...0x46: return c - 0x37
        case 0x61...0x66: return c - 0x57
        default: return nil
        }
    }

    private static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    private static func isLetter(_ c: UInt8) -> Bool { c | 0x20 >= 0x61 && c | 0x20 <= 0x7A }

    /// The character reference at the `&` at `i`: where it ends (after its `;`, if any) and its character. Nil when none
    /// starts here or it names no character (the `&` is then plain text). As `HTMLStaticText` reads one: leading zeros are
    /// skipped before a bounded run of digits (7 decimal, 6 hex), forward only, so the scan stays linear.
    static func reference(_ b: [UInt8], at i: Int, work: inout Int) -> (end: Int, text: String)? {
        let n = b.count
        var read = 0
        defer { work += read }
        func run(from start: Int, max: Int, _ ok: (UInt8) -> Bool) -> Int {
            var j = start
            while j < n, j - start < max, ok(b[j]) { j += 1 }
            read += j - start + 1
            return j
        }
        func withSemi(_ j: Int) -> Int { j < n && b[j] == semi ? j + 1 : j }
        func scalar(_ v: UInt32) -> String? { Unicode.Scalar(v).map { String(Character($0)) } }
        guard i + 1 < n else { return nil }
        if b[i + 1] == hash {
            let z = run(from: i + 2, max: Int.max) { $0 == 0x30 }
            let d = run(from: z, max: 7, isDigit)
            if d > i + 2 {
                let value = b[z..<d].reduce(UInt32(0)) { $0 * 10 + UInt32($1 - 0x30) }
                return scalar(value).map { (withSemi(d), $0) }
            }
            guard i + 2 < n, b[i + 2] | 0x20 == UInt8(ascii: "x") else { return nil }
            let zx = run(from: i + 3, max: Int.max) { $0 == 0x30 }
            let h = run(from: zx, max: 6) { hexValue($0) != nil }
            guard h > i + 3 else { return nil }
            let value = b[zx..<h].reduce(UInt32(0)) { $0 << 4 | UInt32(hexValue($1)!) }
            return scalar(value).map { (withSemi(h), $0) }
        }
        guard isLetter(b[i + 1]) else { return nil }
        let e = run(from: i + 1, max: 32) { isLetter($0) || isDigit($0) }
        guard e - (i + 1) >= 2 else { return nil }
        let name = String(decoding: b[(i + 1)..<e], as: UTF8.self).lowercased()
        return namedReferences[name].map { (withSemi(e), $0) }
    }

    /// The backslash escape at the `\` at `i`: where it ends and the bytes it stands for. Nil when none starts here.
    static func escape(_ b: [UInt8], at i: Int) -> (end: Int, bytes: [UInt8])? {
        let n = b.count
        guard i + 1 < n else { return nil }
        func unit(at j: Int) -> UInt32? {
            guard j + 3 < n else { return nil }
            var v: UInt32 = 0
            for k in j..<(j + 4) {
                guard let h = hexValue(b[k]) else { return nil }
                v = v << 4 | UInt32(h)
            }
            return v
        }
        func utf8(_ v: UInt32) -> [UInt8] { Array(String(Character(Unicode.Scalar(v) ?? "\u{FFFD}")).utf8) }
        switch b[i + 1] {
        case UInt8(ascii: "u"):
            if i + 2 < n, b[i + 2] == UInt8(ascii: "{") {   // `\u{73}`: 1 to 6 hex digits
                var v: UInt32 = 0, j = i + 3
                while j < n, j < i + 9, let h = hexValue(b[j]) { v = v << 4 | UInt32(h); j += 1 }
                guard j > i + 3, j < n, b[j] == UInt8(ascii: "}"), Unicode.Scalar(v) != nil else { return nil }
                return (j + 1, utf8(v))
            }
            guard let v = unit(at: i + 2) else { return nil }
            if (0xD800...0xDBFF).contains(v), i + 7 < n, b[i + 6] == backslash, b[i + 7] == UInt8(ascii: "u"),
               let low = unit(at: i + 8), (0xDC00...0xDFFF).contains(low) {
                return (i + 12, utf8(0x10000 + ((v - 0xD800) << 10) + (low - 0xDC00)))
            }
            return (i + 6, utf8(v))   // a lone surrogate is U+FFFD
        case UInt8(ascii: "x"):
            guard i + 3 < n, let hi = hexValue(b[i + 2]), let lo = hexValue(b[i + 3]) else { return nil }
            return (i + 4, [hi << 4 | lo])
        case UInt8(ascii: "U"):
            guard let high = unit(at: i + 2), let low = unit(at: i + 6), Unicode.Scalar(high << 16 | low) != nil else { return nil }
            return (i + 10, utf8(high << 16 | low))
        case 0x30...0x37:   // octal, as C and the shell read it: up to three digits, one byte
            var v = 0, j = i + 1
            while j < n, j < i + 4, (0x30...0x37).contains(b[j]), v << 3 | Int(b[j] - 0x30) <= 0xFF { v = v << 3 | Int(b[j] - 0x30); j += 1 }
            return (j, [UInt8(v)])
        case UInt8(ascii: "n"): return (i + 2, [0x0A])
        case UInt8(ascii: "t"): return (i + 2, [0x09])
        case UInt8(ascii: "r"): return (i + 2, [0x0D])
        case UInt8(ascii: "b"): return (i + 2, [0x08])
        case UInt8(ascii: "f"): return (i + 2, [0x0C])
        case UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "/"), backslash: return (i + 2, [b[i + 1]])
        default: return nil
        }
    }

    // MARK: Split escapes

    /// Whether `s` holds a character of no width that a reader does not see (`SecretGate.isInvisible`, white space left out).
    static func holdsHidden(_ s: String) -> Bool { s.unicodeScalars.contains(where: isHidden) }

    static func isHidden(_ c: Unicode.Scalar) -> Bool {
        if c.value < 0x80 { return c.value == 0x7F || c.value < 0x09 || (0x0E...0x1F).contains(c.value) }
        return SecretGate.isInvisible(c) && !c.properties.isWhitespace
    }

    /// Whether white space breaks a run of escapes of `s`: inside one (`whiteSpaceSplitsEscape`, or before its `;` or `}`), or
    /// between the end of one and the start of the next (`%5A\n%71`). Read loosely, by the characters around the white space alone:
    /// it only asks for another decode.
    static func whiteSpaceBreaksEscapes(_ s: String) -> Bool {
        guard mayDecode(s) else { return false }
        if whiteSpaceSplitsEscape(s) { return true }
        var seen = false, spaced = false   // an escape's first character before here; white space since the last character
        for c in s.unicodeScalars {
            let v = c.value
            if v < 0x80 ? (v == 0x20 || (0x09...0x0D).contains(v)) : c.properties.isWhitespace { spaced = true; continue }
            if v < 0x80 ? (v < 0x20 || v == 0x7F) : SecretGate.isInvisible(c) { continue }
            let starts = v == 0x25 || v == 0x26 || v == 0x5C   // % & \
            if seen, spaced, starts || v == 0x3B || v == 0x7B || v == 0x7D { return true }   // ; { }
            seen = seen || starts
            spaced = false
        }
        return false
    }

    /// Whether white space splits an escape of `s` (`%7 3`, a reference or a `\u0073` broken by a line wrap), so that the text
    /// without it decodes to more. Ordinary text (`50% done`, `AT&T and`) does not, and costs one pass, not another decode.
    static func whiteSpaceSplitsEscape(_ s: String) -> Bool {
        enum Open { case none, percent(Int), amp, number, name(Int), slash, hex(left: Int), octal }
        var open = Open.none
        var spaced = false
        for c in s.unicodeScalars {
            let v = c.value
            if v < 0x80 ? (v <= 0x20 || v == 0x7F) : SecretGate.isInvisible(c) {
                if case .none = open { continue }
                if v < 0x80 ? (v == 0x20 || (0x09...0x0D).contains(v)) : c.properties.isWhitespace { spaced = true }
                continue
            }
            let b = v < 0x80 ? UInt8(v) : 0
            switch b {
            case percent: open = .percent(2); spaced = false; continue
            case amp: open = .amp; spaced = false; continue
            case backslash: open = .slash; spaced = false; continue
            default: break
            }
            let isHex = hexValue(b) != nil
            switch open {
            case .none: continue
            case .percent(let left):
                guard isHex else { open = .none; continue }
                if left == 1 { if spaced { return true }; open = .none } else { open = .percent(left - 1) }
            case .amp: open = b == hash ? .number : isLetter(b) ? .name(1) : .none
            case .number:
                if isHex { if spaced { return true } } else if b | 0x20 != UInt8(ascii: "x") { open = .none }
            case .name(let count):
                if b == semi, count >= 2, spaced { return true }
                open = (isLetter(b) || isDigit(b)) && count < 32 ? .name(count + 1) : .none
            case .slash:
                switch b {
                case UInt8(ascii: "u"): open = .hex(left: 4)
                case UInt8(ascii: "x"): open = .hex(left: 2)
                case UInt8(ascii: "U"): open = .hex(left: 8)
                case 0x30...0x37: open = .octal
                default: open = .none
                }
            case .hex(let left):
                if b == UInt8(ascii: "{"), left == 4 { open = .number; continue }
                guard isHex else { open = .none; continue }
                if left == 1 { if spaced { return true }; open = .none } else { open = .hex(left: left - 1) }
            case .octal:
                if (0x30...0x37).contains(b) { if spaced { return true } } else { open = .none }
            }
        }
        return false
    }
}
