import Foundation

/// Plan O gate fix round: the one helper for a text that was redacted without the shared gate (`Redactor.apply`,
/// `ContentScan.redact`) and then reaches a reader: an agent, a client, a screen, a file or an export. The redactors replace
/// a value's known spellings; a value written in an encoding they do not spell out (`&#0000000115;…`, every byte `%XX`,
/// `\u0073…`, chained) is left in the text. Fix round 2 (owner's ruling): the smallest span of the text that spells the value is
/// replaced, as the redactors do, never its line or the text around it, since what is stored is stored for good. A text holding
/// no value is returned as it is, byte for byte.
extension GlobalSearch.TextGate {
    /// What stands for a line no span of which could be told to hold the value (`withholdingEncoded`). Shaped as a redaction
    /// (`[redacted …]`), so what reads placeholders (the redacted editors, which refuse a save while one is left; the search's
    /// blanking) reads this one too.
    public static let withheldLine = "[redacted line: it holds a stored secret in an encoded form]"

    /// Times the spans are looked for: taking one out can leave another that overlapped it.
    private static let spanPasses = 4

    /// `redacted`, a text a redactor has been over, with every span that still spells a stored value replaced by
    /// `[redacted NAME]`. Only stored values count, not secret patterns or slug spellings, which the redactors either handle or
    /// leave by design. Fail closed: a value that can be read in the result all the same (none is known) withholds its line,
    /// or the text when it spans lines. Cost: one byte scan and one needle pass for a text without an escape, at most
    /// `3 × EncodedText.maxRounds` linear decodes with one; spans are looked for only when something was found.
    public func withholdingEncoded(_ redacted: String) -> String {
        guard finder.mayHold(redacted) else { return redacted }
        var out = redacted
        for _ in 0..<Self.spanPasses {
            let spans = finder.spans(in: out)
            if spans.isEmpty { break }
            out = out.replacing(spans.map { ($0.range, "[redacted \($0.name)]") })
        }
        guard finder.holds(out) else { return out }
        let lines = out.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { String(Substring($0)) }
        guard lines.count > 1 else { return Self.withheldLine }
        let kept = lines.map { finder.holds($0) ? Self.withheldLine : $0 }.joined(separator: "\n")
        return finder.holds(kept) ? Self.withheldLine : kept
    }

    /// `withholdingEncoded` for a file's bytes: the same bytes when nothing is found (invalid UTF-8 included).
    func withholdingEncoded(_ data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self)
        let kept = withholdingEncoded(text)
        return kept.hasSameScalars(as: text) ? data : Data(kept.utf8)
    }

    /// `redacted`, a text that was cut at its end before any gate saw it, with the start of a value the cut went through replaced.
    func withholdingCutValue(_ redacted: String) -> String {
        guard let cut = finder.cutValue(atEndOf: redacted) else { return redacted }
        return redacted.replacing([(cut.range, "[redacted \(cut.name)]")])
    }

    /// `withholdingCutValue` for a text whose beginning was cut away: the end of a value that stands at its start is replaced.
    func withholdingValueCutAtStart(_ redacted: String) -> String {
        guard let cut = finder.cutValue(atStartOf: redacted) else { return redacted }
        return redacted.replacing([(cut.range, "[redacted \(cut.name)]")])
    }

    /// Whether `s` holds a stored value as written or as drawn (a form of `EncodedForms`, or split by hidden characters), or in
    /// any decoded form.
    func stillHoldsValue(_ s: String) -> Bool {
        finder.holds(s) || !finder.spans(in: s).isEmpty
    }
}

extension Redactor {
    /// `apply`, then every span that still spells a stored value in an encoded form replaced too (`TextGate.withholdingEncoded`):
    /// for text an agent, a client, the owner or a file will show. `apply` alone is for text the engine itself reads (a tool's
    /// output it takes a URL from, a JSON document) or compares.
    public func applyForReader(_ s: String) -> String {
        let out = apply(s)
        return holdsNoValue ? out : readerGate().withholdingEncoded(out)
    }

    /// `applyForReader` for a text that may have been cut at its end before it came here (`cut`: a read limit was reached).
    /// What can be gated whole is gated first and cut after; this is for a text whose end was never read.
    /// `cutAtStart`: what came before it was never read (the end of a long output).
    public func applyForReader(_ s: String, cutAtStart: Bool = false, cutAtEnd: Bool) -> String {
        var out = applyForReader(s)
        guard cutAtStart || cutAtEnd, !holdsNoValue else { return out }
        if cutAtEnd { out = readerGate().withholdingCutValue(out) }
        if cutAtStart { out = readerGate().withholdingValueCutAtStart(out) }
        return out
    }
}
