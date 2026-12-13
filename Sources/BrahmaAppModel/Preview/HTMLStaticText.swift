import Foundation

/// Final fix wave 2 (MUST): the static text of an HTML body, as `WebPreviewFetcher` scans it a second time, read by a
/// hand-written scanner over its UTF-8 bytes in time linear in the body. It replaces the regexes `<!--[\s\S]*?-->` and
/// `<[^>]*>`, which backtracked to quadratic time on an agent-written page of `<` or `<!--` repeated (80 KB took 12–25 s; the
/// body may be 64 MiB), and reads every input as they did, in the same three stages:
/// 1. comments removed: `<!--` up to the first `-->` after it (an unclosed one is left in place);
/// 2. tags removed: `<` up to the first `>` after it, in what stage 1 left (a `<` with no `>` after it is kept);
/// 3. character references decoded: `&#` and 1–7 decimal digits, `&#x` and 1–6 hex digits, or `&` and a 2–32 character
///    name in `WebPreviewFetcher.namedReferences` (case ignored), each with an optional `;`; one that names no character is
///    kept as written.
/// Each stage is one pass forward, and each search for a closing `-->` or `>` resumes where the last one ended (none found:
/// none is looked for again), so no byte is read more than a fixed number of times. Every `checkEvery` bytes the scan checks
/// for cancellation (`CancellationError`): a cancelled load frees its thread.
enum HTMLStaticText {
    static let checkEvery = 64 << 10

    private static let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">"), bang = UInt8(ascii: "!"), dash = UInt8(ascii: "-")
    private static let amp = UInt8(ascii: "&"), hash = UInt8(ascii: "#"), semi = UInt8(ascii: ";")

    /// Comments and tags removed, then references decoded.
    static func text(_ html: [UInt8]) throws -> [UInt8] {
        try decoded(tagsRemoved(commentsRemoved(html)))
    }

    /// Stage 1: every `<!--` with a `-->` after it removed through that `-->`.
    static func commentsRemoved(_ b: [UInt8]) throws -> [UInt8] {
        let n = b.count
        var out: [UInt8] = []
        out.reserveCapacity(n)
        var i = 0, checked = 0
        // The start of the first `-->` at or after the last search's start; `n` when there is none (never searched again).
        var close = -1
        while i < n {
            if i - checked >= checkEvery { try Task.checkCancellation(); checked = i }
            if b[i] == lt, i + 3 < n, b[i + 1] == bang, b[i + 2] == dash, b[i + 3] == dash {
                if close != n, close < i + 4 {
                    close = i + 4
                    while close + 2 < n, !(b[close] == dash && b[close + 1] == dash && b[close + 2] == gt) { close += 1 }
                    if close + 2 >= n { close = n }
                }
                if close < n { i = close + 3; continue }
            }
            out.append(b[i])
            i += 1
        }
        return out
    }

    /// Stage 2: every `<` with a `>` after it removed through that `>`.
    static func tagsRemoved(_ b: [UInt8]) throws -> [UInt8] {
        let n = b.count
        var out: [UInt8] = []
        out.reserveCapacity(n)
        var i = 0, checked = 0
        var close = -1     // the first `>` at or after the last search's start; `n` when there is none
        while i < n {
            if i - checked >= checkEvery { try Task.checkCancellation(); checked = i }
            if b[i] == lt {
                if close != n, close < i + 1 {
                    close = i + 1
                    while close < n, b[close] != gt { close += 1 }
                }
                if close < n { i = close + 1; continue }
            }
            out.append(b[i])
            i += 1
        }
        return out
    }

    /// Stage 3: character references decoded; the rest as written.
    static func decoded(_ b: [UInt8]) throws -> [UInt8] {
        let n = b.count
        guard b.contains(amp) else { return b }
        var out: [UInt8] = []
        out.reserveCapacity(n)
        var i = 0, checked = 0
        while i < n {
            if i - checked >= checkEvery { try Task.checkCancellation(); checked = i }
            guard b[i] == amp, let (end, text) = reference(b, at: i) else {
                out.append(b[i])
                i += 1
                continue
            }
            if let text { out.append(contentsOf: text.utf8) } else { out.append(contentsOf: b[i..<end]) }
            i = end
        }
        return out
    }

    /// The reference starting at the `&` at `i`: where it ends (after its `;`, if any) and the character it names (nil: kept
    /// as written). Nil when no reference starts here (the `&` is plain text).
    private static func reference(_ b: [UInt8], at i: Int) -> (end: Int, text: String?)? {
        let n = b.count
        func run(from start: Int, max: Int, _ ok: (UInt8) -> Bool) -> Int {
            var j = start
            while j < n, j - start < max, ok(b[j]) { j += 1 }
            return j
        }
        func withSemi(_ j: Int) -> Int { j < n && b[j] == semi ? j + 1 : j }
        let isDigit: (UInt8) -> Bool = { $0 >= 0x30 && $0 <= 0x39 }
        let isHex: (UInt8) -> Bool = { isDigit($0) || ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x66) }
        let isLetter: (UInt8) -> Bool = { $0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x7A }
        guard i + 1 < n else { return nil }
        if b[i + 1] == hash {
            // Browsers read any number of leading zeros (`&#0000000065;` is "A"), so they are skipped before the bounded run:
            // the skip moves forward only, so the scan stays linear.
            let z = run(from: i + 2, max: Int.max) { $0 == 0x30 }
            let d = run(from: z, max: 7, isDigit)
            if d > i + 2 {
                let value = b[z..<d].reduce(UInt32(0)) { $0 * 10 + UInt32($1 - 0x30) }
                return (withSemi(d), Unicode.Scalar(value).map { String(Character($0)) })
            }
            guard i + 2 < n, b[i + 2] | 0x20 == UInt8(ascii: "x") else { return nil }
            let zx = run(from: i + 3, max: Int.max) { $0 == 0x30 }
            let h = run(from: zx, max: 6, isHex)
            guard h > i + 3 else { return nil }
            let value = h > zx ? UInt32(String(decoding: b[zx..<h], as: UTF8.self), radix: 16) ?? UInt32.max : 0
            return (withSemi(h), Unicode.Scalar(value).map { String(Character($0)) })
        }
        guard isLetter(b[i + 1]) else { return nil }
        let e = run(from: i + 1, max: 32) { isLetter($0) || isDigit($0) }
        guard e - (i + 1) >= 2 else { return nil }
        let name = String(decoding: b[(i + 1)..<e], as: UTF8.self).lowercased()
        return (withSemi(e), WebPreviewFetcher.namedReferences[name])
    }
}
