import Foundation
import BrahmaCore

/// Plan G (spec §6.6.2): text gated in chunks. Each window is the previous chunk's last `overlap` characters plus the next
/// chunk, so a value cut by a chunk boundary is always seen whole in one window; every window goes through the gate's own
/// `holdsSecret` (`DisplayGate.holds`). No app reader streams today; `LineGate` uses this past `LineGate.wholeLimit`.
public enum StreamGate {
    /// Room for a secret pattern's whole match across a boundary: the longest minimum match of `SecretScan.patterns`
    /// (`github_pat_` and 60 characters) with margin; the PEM header pattern is unbounded and is matched by its first line.
    public static let patternAllowance = 128

    /// The overlap, in characters, kept between chunks. The pinned rule is "longest expanded form (UTF-8 bytes) + longest
    /// pattern trigger − 1"; it is widened to four times the longest form (a value spelled with a hidden character between
    /// each of its characters, which the gate's skeleton check sees through) plus `patternAllowance`. A character is at
    /// least one UTF-8 byte, so counting bytes as characters only widens it. Nil when the gate's forms are not known: scan
    /// whole.
    public static func overlap(for gate: DisplayGate) -> Int? {
        gate.maxFormBytes.map { 4 * $0 + patternAllowance }
    }

    /// Whether the text, read as `chunks` in order, holds a stored value or a pattern. An unread gate holds everything.
    public static func scan(chunks: [String], gate: DisplayGate) -> Bool {
        scan(chunks: chunks, gate: gate, holds: gate.holds)
    }

    /// `holds`: what decides one window (`holds` below reads the whole text's decoded forms on their own, not each window's).
    private static func scan(chunks: [String], gate: DisplayGate, holds: (String) -> Bool) -> Bool {
        guard gate.isRead else { return true }
        guard let overlap = overlap(for: gate) else { return gate.holds(chunks.joined()) }
        var carry = ""
        for chunk in chunks {
            let window = carry + chunk
            if holds(window) { return true }
            carry = String(window.suffix(overlap))
        }
        return false
    }

    /// `text` split into chunks of `size` characters and scanned; then, when it has any, its skeleton (white space, controls
    /// and format characters removed, as `TextGate`'s skeleton check drops them) scanned the same way. G fix round 1: a value
    /// spelled with more hidden characters between its characters than the overlap allows for (more than 3 per character)
    /// is contiguous in the skeleton, so it is seen there across any boundary.
    public static func holds(_ text: String, gate: DisplayGate, chunk size: Int = LineGateLimits.chunk) -> Bool {
        if scan(chunks: chunks(text, size: size), gate: gate, holds: gate.holdsAsWritten) { return true }
        guard overlap(for: gate) != nil else { return false }   // scanned whole: the gate's own skeleton check saw it
        // Plan O gate fix: an encoded value can be longer than the overlap (`&#0000000115;` per character), so each decoded
        // form of the whole text (`TextGate.decodedForms`, where the value is back to its own length) is scanned too. The text
        // is decoded once, here: no window of it or of a form is decoded again. A form's own skeleton is scanned as the text's is.
        if gate.holdsBrokenValue(text) { return true }
        for form in [text] + GlobalSearch.TextGate.decodedForms(text) {
            if form != text, scan(chunks: chunks(form, size: size), gate: gate, holds: gate.holdsDecodedForm) { return true }
            let skeleton = ValuePieces.compact(form)
            if skeleton.unicodeScalars.count != form.unicodeScalars.count,
               scan(chunks: chunks(skeleton, size: size), gate: gate, holds: gate.holdsAsWritten) { return true }
        }
        return false
    }

    static func chunks(_ text: String, size: Int) -> [String] {
        var chunks: [String] = []
        var i = text.startIndex
        while i < text.endIndex {
            let j = text.index(i, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
            chunks.append(String(text[i..<j]))
            i = j
        }
        return chunks
    }
}

public enum LineGateLimits {
    /// Characters per chunk when a tail is scanned through `StreamGate`.
    public static let chunk = 16_384
}
