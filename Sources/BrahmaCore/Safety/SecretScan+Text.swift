import Foundation

/// One secret-like match in plain text (`SecretScan.textFindings`): the rule's label (or `stored secret <NAME>`) and the 1-based
/// line it starts on. A finding never carries the matched text.
public struct ScanFinding: Equatable, Sendable {
    public var label: String
    public var line: Int
    public var isKnownValue: Bool

    public init(label: String, line: Int, isKnownValue: Bool) {
        self.label = label; self.line = line; self.isKnownValue = isKnownValue
    }
}

extension SecretScan {
    static let textCompiled: [(label: String, regex: NSRegularExpression)] = patterns.map { p in
        (p.label, try! NSRegularExpression(pattern: p.ere))
    }

    /// What plain text (a fact to `remember`, a chunk of a dropped file in 6a's `ContentScan`) holds that looks like a secret:
    /// every match of `patterns` over the whole text, and every `Redactor.forms(of:)` form of each known value of at least
    /// `Redactor.minLength` characters (label `stored secret <NAME>`). Findings are 1-based lines of where the match starts,
    /// reported once per (label, line), in line order; none carries the value.
    public static func textFindings(_ text: String, knownValues: [(name: String, value: String)]) -> [ScanFinding] {
        let ns = text as NSString
        // UTF-16 offsets of each line start, for the line of a match.
        var lineStarts: [Int] = [0]
        let newline = UInt16(UInt8(ascii: "\n"))
        for i in 0..<ns.length where ns.character(at: i) == newline { lineStarts.append(i + 1) }
        func line(of offset: Int) -> Int {
            var lo = 0, hi = lineStarts.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if lineStarts[mid] <= offset { lo = mid } else { hi = mid - 1 }
            }
            return lo + 1
        }

        var found: [(order: Int, finding: ScanFinding)] = []
        var seen = Set<String>()
        func add(_ label: String, _ offset: Int, known: Bool) {
            let f = ScanFinding(label: label, line: line(of: offset), isKnownValue: known)
            if seen.insert("\(f.label)\n\(f.line)").inserted { found.append((found.count, f)) }
        }

        let whole = NSRange(location: 0, length: ns.length)
        for p in textCompiled {
            for m in p.regex.matches(in: text, range: whole) { add(p.label, m.range.location, known: false) }
        }
        for (name, value) in knownValues where Redactor.gates(value) {
            for form in Redactor.scanForms(of: value) where !form.isEmpty {
                // FW-7b (1): a protected short value matches as a whole token only.
                if value.count < Redactor.minLength {
                    for r in Redactor.wholeTokenRanges(of: form, in: ns) { add("stored secret \(name)", r.location, known: true) }
                    continue
                }
                for r in ContentScan.literalRanges(of: form, in: ns) { add("stored secret \(name)", r.location, known: true) }
            }
        }
        return found.sorted { $0.finding.line != $1.finding.line ? $0.finding.line < $1.finding.line : $0.order < $1.order }
            .map(\.finding)
    }

    /// `textFindings`, and (Plan O gate fix round 2) each stored value the text holds in any form it can be read in
    /// (`EncodedValueFinder`), at the line its span starts on: what a text an agent or the owner hands over to be kept (a
    /// handbook edit, a fact, a dropped file) is refused or asked about for, never silently changed.
    static func readableFindings(_ text: String, knownValues: [(name: String, value: String)], finder: EncodedValueFinder) -> [ScanFinding] {
        adding(valueFindings(text, finder: finder), to: textFindings(text, knownValues: knownValues))
    }

    /// The stored values `finder` finds in `text`, by line.
    static func valueFindings(_ text: String, finder: EncodedValueFinder) -> [ScanFinding] {
        let spans = finder.found(in: text)
        guard !spans.isEmpty else { return [] }
        var found: [ScanFinding] = [], line = 1, at = 0
        let newline = UInt8(ascii: "\n"), bytes = Array(text.utf8)
        for span in spans {   // in order
            line += bytes[at..<span.range.lowerBound].reduce(0) { $1 == newline ? $0 + 1 : $0 }
            at = span.range.lowerBound
            found.append(ScanFinding(label: "stored secret \(span.name)", line: line, isKnownValue: true))
        }
        return found
    }

    /// `more` merged into `findings`: each (label, line) once, in line order.
    static func adding(_ more: [ScanFinding], to findings: [ScanFinding]) -> [ScanFinding] {
        guard !more.isEmpty else { return findings }
        var seen = Set<String>()
        return (findings + more).filter { seen.insert("\($0.label)\n\($0.line)").inserted }.enumerated()
            .sorted { $0.element.line != $1.element.line ? $0.element.line < $1.element.line : $0.offset < $1.offset }.map(\.element)
    }
}
