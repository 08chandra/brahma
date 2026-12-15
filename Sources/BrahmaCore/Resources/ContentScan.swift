import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The secret scan of a dropped file, streamed from its descriptor so a large file never sits in memory whole.
///
/// The file is read in `chunk`-byte pieces with `pread` (the descriptor's offset is untouched), each scanned together with
/// the tail of the bytes before it (the overlap: at least `minOverlap` bytes, and never less than the longest form of a known
/// value, so a value split across a chunk edge is still found whole).
/// - Text files get `SecretScan.textFindings` (the secret patterns and the known values' Redactor forms) per window, with
///   line numbers carried across windows.
/// - Binaries get only the raw bytes of the known values' forms; their findings have line 0 (a binary has no lines).
///
/// Findings are deduped by (label, line), ordered by line, and never carry the matched text.
public enum ContentScan {
    public static let chunkBytes = 1 << 20
    public static let minOverlap = 4096

    public static func scan(fd: Int32, isText: Bool, knownValues: [(name: String, value: String)],
                            chunk: Int = chunkBytes) throws -> [ScanFinding] {
        try scan(isText: isText, knownValues: knownValues, chunk: chunk) { offset, count in try read(fd, at: offset, count: count) }
    }

    /// The same scan over bytes already in memory (the vault scans exactly the bytes it copies): the same windows, so the same
    /// findings as `scan(fd:…)` over a file holding them.
    public static func scan(data: Data, isText: Bool, knownValues: [(name: String, value: String)],
                            chunk: Int = chunkBytes) throws -> [ScanFinding] {
        try scan(isText: isText, knownValues: knownValues, chunk: chunk) { offset, count in
            let start = Int(min(offset, off_t(data.count))), end = min(start + count, data.count)
            return [UInt8](data[(data.startIndex + start)..<(data.startIndex + end)])
        }
    }

    // MARK: A dropped file

    /// Plan O gate fix round 2: the scan of a file the owner adds (`ResourceIntake` inspects it, `ContentVault` repeats it on
    /// the bytes it copies, and the two must agree): `scan`, and every stored value the file holds in another form, so a file
    /// holding one is never mirrored for agents as it is. A text (at most `ArtifactPolicy.maxFileBytes`) is read whole, for
    /// every form it decodes to (`EncodedValueFinder`); a binary of any size is streamed, for the encoded copies of each value
    /// (`EncodedForms`: base64, hex, percent).
    static func scanDropped(fd: Int32, bytes: Int64, isText: Bool, knownValues: [(name: String, value: String)]) throws -> [ScanFinding] {
        guard isText else { return try scan(fd: fd, isText: false, knownValues: GlobalSearch.TextGate.expandedForms(knownValues)) }
        return try scanDropped(text: Data(try read(fd, at: 0, count: Int(bytes))), knownValues: knownValues)
    }

    static func scanDropped(data: Data, isText: Bool, knownValues: [(name: String, value: String)]) throws -> [ScanFinding] {
        guard isText else { return try scan(data: data, isText: false, knownValues: GlobalSearch.TextGate.expandedForms(knownValues)) }
        return try scanDropped(text: data, knownValues: knownValues)
    }

    private static func scanDropped(text data: Data, knownValues: [(name: String, value: String)]) throws -> [ScanFinding] {
        SecretScan.adding(SecretScan.valueFindings(String(decoding: data, as: UTF8.self), finder: EncodedValueFinder(knownValues: knownValues)),
                          to: try scan(data: data, isText: true, knownValues: knownValues))
    }

    /// The window loop: `source(offset, count)` gives up to `count` bytes at `offset`, fewer only at the end.
    private static func scan(isText: Bool, knownValues: [(name: String, value: String)], chunk: Int,
                             source: (off_t, Int) throws -> [UInt8]) throws -> [ScanFinding] {
        // FW-7b (1): a protected short value is scanned too, as a whole token (`whole`).
        let known = knownValues.filter { Redactor.gates($0.value) }
        let needles: [(name: String, forms: [[UInt8]], whole: Bool)] = try known.map { kv in
            (kv.name, try Redactor.forms(of: kv.value).map { Array($0.utf8) }.filter { !$0.isEmpty }, kv.value.count < Redactor.minLength)
        }
        if !isText && needles.isEmpty { return [] }
        // A binary is searched for every needle in one pass; the exact search runs only on a window that holds one.
        let any = isText ? nil : NeedleSet(bytes: needles.flatMap(\.forms))
        let longest = needles.flatMap(\.forms).map(\.count).max() ?? 0
        // The overlap covers a whole token and the scalar on either side of it (at most 4 bytes each).
        let overlap = max(minOverlap, longest + 8)
        let step = max(chunk, 1)

        var found: [(order: Int, finding: ScanFinding)] = []
        var seen = Set<String>()
        func add(_ f: ScanFinding) {
            if seen.insert("\(f.label)\n\(f.line)").inserted { found.append((found.count, f)) }
        }

        var offset: off_t = 0
        var window: [UInt8] = []
        var linesBefore = 0                  // newlines before the window's first byte
        let newline = UInt8(ascii: "\n")
        while true {
            let fresh = try source(offset, step)
            if fresh.isEmpty { break }       // the carried tail was scanned with the window before
            offset += off_t(fresh.count)
            window.append(contentsOf: fresh)

            if isText {
                let text = String(decoding: window, as: UTF8.self)
                for f in SecretScan.textFindings(text, knownValues: known) {
                    add(ScanFinding(label: f.label, line: linesBefore + f.line, isKnownValue: f.isKnownValue))
                }
            } else if any.map({ $0.matches(bytes: window) }) != false {
                for (name, forms, whole) in needles where forms.contains(where: { whole ? Redactor.holdsWholeToken($0, in: window[...]) : contains(window, $0) }) {
                    add(ScanFinding(label: "stored secret \(name)", line: 0, isKnownValue: true))
                }
            }

            if fresh.count < step { break }  // end of file
            let keep = min(overlap, window.count)
            let consumed = window.count - keep
            if isText { linesBefore += window[0..<consumed].reduce(0) { $1 == newline ? $0 + 1 : $0 } }
            window.removeFirst(consumed)
        }
        return found.sorted { $0.finding.line != $1.finding.line ? $0.finding.line < $1.finding.line : $0.order < $1.order }
            .map(\.finding)
    }

    /// `scan(fd:…)` over a file opened without following a link (for tests and tools).
    public static func scan(url: URL, isText: Bool, knownValues: [(name: String, value: String)],
                            chunk: Int = chunkBytes) throws -> [ScanFinding] {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ResourceError.invalid("\(url.lastPathComponent) can't be read") }
        defer { close(fd) }
        return try scan(fd: fd, isText: isText, knownValues: knownValues, chunk: chunk)
    }

    /// `text` with every secret span replaced by `[redacted <label>]`: every match of the secret patterns and every Redactor
    /// form of every known value (at least `Redactor.minLength` long), overlapping spans merged into one (labelled by the
    /// first). `findings` is the scan the owner chose to redact; redaction is never narrowed to it, so a span the streamed
    /// scan could not see whole is still replaced.
    public static func redact(text: String, findings: [ScanFinding], knownValues: [(name: String, value: String)]) -> String {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var spans: [(range: NSRange, label: String)] = []
        for p in SecretScan.textCompiled {
            for m in p.regex.matches(in: text, range: whole) where m.range.length > 0 { spans.append((m.range, p.label)) }
        }
        spans += valueSpans(in: ns, knownValues: knownValues)
        guard !spans.isEmpty else { return text }
        spans.sort { $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length > $1.range.length }
        var merged: [(range: NSRange, label: String)] = []
        for s in spans {
            if let last = merged.last, s.range.location < NSMaxRange(last.range) {
                let end = max(NSMaxRange(last.range), NSMaxRange(s.range))
                merged[merged.count - 1].range.length = end - last.range.location
            } else {
                merged.append(s)
            }
        }
        // Built in one pass: replacing in place moves the rest of the text once per span.
        let out = NSMutableString(capacity: ns.length)
        var at = 0
        for s in merged {
            out.append(ns.substring(with: NSRange(location: at, length: s.range.location - at)))
            out.append("[redacted \(s.label)]")
            at = NSMaxRange(s.range)
        }
        out.append(ns.substring(from: at))
        return out as String
    }

    /// Every span of `ns` that is a Redactor form of a known value (`redact`'s value spans; no pattern).
    static func valueSpans(in ns: NSString, knownValues: [(name: String, value: String)]) -> [(range: NSRange, label: String)] {
        var spans: [(range: NSRange, label: String)] = []
        for (name, value) in knownValues where Redactor.gates(value) {
            for form in Redactor.scanForms(of: value) where !form.isEmpty {
                // Final wave B4 item 7: a protected short value matches as a whole token only.
                if value.count < Redactor.minLength {
                    for r in Redactor.wholeTokenRanges(of: form, in: ns) { spans.append((r, "stored secret \(name)")) }
                    continue
                }
                for r in literalRanges(of: form, in: ns) { spans.append((r, "stored secret \(name)")) }
            }
        }
        return spans
    }

    /// Every range of `needle` in `ns`, code unit by code unit, left to right, none overlapping the one before.
    static func literalRanges(of needle: String, in ns: NSString) -> [NSRange] {
        guard !needle.isEmpty else { return [] }
        var out: [NSRange] = []
        var search = NSRange(location: 0, length: ns.length)
        while search.length > 0 {
            let r = ns.range(of: needle, options: .literal, range: search)
            guard r.location != NSNotFound else { break }
            out.append(r)
            let next = r.location + max(r.length, 1)
            search = NSRange(location: next, length: ns.length - next)
        }
        return out
    }

    // MARK: Bytes

    /// Up to `count` bytes at `offset`; fewer only at the end of the file.
    static func read(_ fd: Int32, at offset: off_t, count: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + got, count - got, offset + off_t(got)) }
            if n < 0 {
                if errno == EINTR { continue }
                throw ResourceError.invalid("the file can't be read (\(String(cString: strerror(errno))))")
            }
            if n == 0 { break }
            got += n
        }
        if got < count { buffer.removeLast(count - got) }
        return buffer
    }

    /// Whether `needle` occurs in `haystack` (memchr for the first byte, then a compare).
    static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return needle.isEmpty }
        return haystack.withUnsafeBytes { h in
            needle.withUnsafeBytes { n in
                let base = h.baseAddress!, first = Int32(needle[0])
                let last = haystack.count - needle.count
                var i = 0
                while i <= last {
                    guard let hit = memchr(base + i, first, last - i + 1) else { return false }
                    let at = base.distance(to: UnsafeRawPointer(hit))
                    if memcmp(base + at, n.baseAddress!, needle.count) == 0 { return true }
                    i = at + 1
                }
                return false
            }
        }
    }
}
