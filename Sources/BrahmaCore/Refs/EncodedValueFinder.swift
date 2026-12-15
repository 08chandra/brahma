import Foundation

/// A text (UTF-8) with, for each byte, the bytes of the original text it was made from. Decoding a text round by round keeps
/// the trace, so a stored value found in a decoded form is taken out of the original as exactly the characters that spell it.
struct TracedText {
    private(set) var bytes: [UInt8] = []
    /// The original bytes byte `i` was made from: `from[i]..<to[i]`.
    private(set) var from: [Int32] = []
    private(set) var to: [Int32] = []
    /// Whether byte `i` comes from an escape that characters had been taken out of (`%7 3` read as `%73`).
    private(set) var joined: [Bool] = []
    /// Whether white space was taken out just before byte `i`.
    private(set) var spaced: [Bool] = []
    /// Whether what was taken out just before byte `i` broke an encoded run: white space between two escapes (`%5A\n%71`).
    private(set) var bridged: [Bool] = []
    /// Whether the white space taken out just before byte `i` was itself written in a broken run (`%2 0`, or `%74 %20`): the value
    /// is broken there only if it has white space there, else these are two words.
    private(set) var brokenSpace: [Bool] = []

    init(capacity: Int) {
        bytes.reserveCapacity(capacity); from.reserveCapacity(capacity); to.reserveCapacity(capacity); joined.reserveCapacity(capacity)
        spaced.reserveCapacity(capacity); bridged.reserveCapacity(capacity); brokenSpace.reserveCapacity(capacity)
    }

    /// `s` itself.
    init(_ s: String) {
        bytes = Array(s.utf8)
        from = (0..<Int32(bytes.count)).map { $0 }
        to = from.map { $0 + 1 }
        joined = [Bool](repeating: false, count: bytes.count)
        spaced = joined
        bridged = joined
        brokenSpace = joined
    }

    /// Appends `byte`, made from all of `t`'s bytes in `range` (not empty). `first`: the first byte made from them, which stands
    /// where they stood; `afterEscape`: it and the byte before it were both just read from escapes.
    mutating func append(_ byte: UInt8, of t: TracedText, _ range: Range<Int>, first: Bool = true, afterEscape: Bool = false) {
        bytes.append(byte)
        from.append(t.from[range.lowerBound])
        to.append(t.to[range.upperBound - 1])
        var gap = t.joined[range.lowerBound]
        if range.count > 1 {
            for k in (range.lowerBound + 1)..<range.upperBound where t.joined[k] || t.from[k] > t.to[k - 1] { gap = true; break }
        }
        joined.append(gap)
        let space = first && t.spaced[range.lowerBound]
        spaced.append(space)
        bridged.append(first && t.bridged[range.lowerBound] || space && afterEscape)
        brokenSpace.append(first && t.brokenSpace[range.lowerBound])
    }

    /// The text with every byte that is not valid UTF-8 as U+FFFD, as `String(decoding:)` reads it.
    func repaired() -> TracedText {
        if String(decoding: bytes, as: UTF8.self).utf8.elementsEqual(bytes) { return self }
        var out = TracedText(capacity: bytes.count)
        var parser = Unicode.UTF8.ForwardParser(), source = bytes.makeIterator(), at = 0
        while true {
            switch parser.parseScalar(from: &source) {
            case .emptyInput: return out
            case .valid(let units):
                for k in 0..<units.count { out.append(bytes[at + k], of: self, (at + k)..<(at + k + 1)) }
                at += units.count
            case .error(let length):
                for (k, b) in "\u{FFFD}".utf8.enumerated() { out.append(b, of: self, at..<(at + length), first: k == 0) }
                at += length
            }
        }
    }

    /// The bytes as text.
    var string: String { String(decoding: bytes, as: UTF8.self) }

    /// The scalars `keep` holds for. What was taken out leaves its trace on the byte after it (`spaced`, `bridged`, `brokenSpace`).
    func filtered(_ keep: (Unicode.Scalar) -> Bool) -> TracedText {
        var out = TracedText(capacity: bytes.count), at = 0
        var space = false, bridge = false, broken = false
        for scalar in string.unicodeScalars {
            let next = at + UTF8.width(scalar)
            if keep(scalar) {
                for k in at..<next { out.append(bytes[k], of: self, k..<(k + 1)) }
                if space || bridge || broken {
                    let first = out.bytes.count - (next - at)
                    // The escape before this one was the white space just taken out.
                    if space, out.bridged[first] { out.bridged[first] = false; broken = true }
                    out.spaced[first] = out.spaced[first] || space
                    out.bridged[first] = out.bridged[first] || bridge
                    out.brokenSpace[first] = out.brokenSpace[first] || broken
                    space = false; bridge = false; broken = false
                }
            } else {
                // Every byte of the scalar counts: white space of several bytes (U+00A0, U+3000) can itself be broken between
                // two escapes (`%C2\n%A0`), which marks its second byte.
                let isSpace = scalar.properties.isWhitespace
                let wasBroken = bridged[at..<next].contains(true) || joined[at..<next].contains(true)
                space = space || spaced[at..<next].contains(true) || isSpace
                bridge = bridge || wasBroken && !isSpace
                broken = broken || brokenSpace[at..<next].contains(true) || wasBroken && isSpace
            }
            at = next
        }
        return out
    }

    /// Whether `range`, read without white space, is a value that white space broke: a broken run is part of it (not one that
    /// ends just before it), and white space was taken out wherever the value has its own (`gaps`, offsets in it).
    func isBroken(_ range: Range<Int>, gaps: [Int]) -> Bool {
        guard gaps.allSatisfy({ spaced[range.lowerBound + $0] }) else { return false }
        return joined[range].contains(true) || bridged[range].dropFirst().contains(true) || gaps.contains { brokenSpace[range.lowerBound + $0] }
    }

    /// Whether `range` is a whole token (`Redactor.isWordScalar`), white space taken out beside it counted.
    func isWhole(_ range: Range<Int>) -> Bool {
        func isWord(_ scalar: Unicode.Scalar?) -> Bool { scalar.map(Redactor.isWordScalar) == true }
        let before = !spaced[range.lowerBound] && isWord(Redactor.scalarBefore(bytes[...], range.lowerBound))
        let after = range.upperBound < bytes.count && !spaced[range.upperBound] && isWord(Redactor.scalarAt(bytes[...], range.upperBound))
        return !before && !after
    }

    /// As `TextGate.display(_, inert: false)` draws it: NFKC (character by character), hidden characters dropped, every run of
    /// white space one space, none at the ends.
    func drawn() -> TracedText {
        var out = TracedText(capacity: bytes.count), at = 0
        var space: Range<Int>?
        for character in string {
            let range = at..<(at + character.utf8.count)
            at = range.upperBound
            var first = true
            for scalar in GlobalSearch.TextGate.nfkc(String(character)).unicodeScalars {
                let v = scalar.value
                if scalar.properties.isWhitespace || (0x09...0x0D).contains(v) { space = (space?.lowerBound ?? range.lowerBound)..<range.upperBound; continue }
                if RefText.isHidden(v) || scalar.properties.generalCategory == .format || v == 0x00AD || v == 0x180E { continue }
                if let space, !out.bytes.isEmpty { out.append(0x20, of: self, space) }
                space = nil
                for byte in UTF8.encode(scalar)! { out.append(byte, of: self, range, first: first); first = false }
            }
        }
        return out
    }
}

/// Plan O gate fix round 2: where a text holds stored values, as written, as drawn or in any form it decodes to
/// (`EncodedText`), as the smallest span of the text that spells each. One finder is built per set of values; a text is
/// searched only for values, never for the secret patterns.
public struct EncodedValueFinder: Sendable {
    /// One value found: its secret's name, and its bytes (UTF-8 offsets in the searched text).
    struct Span: Equatable {
        var name: String
        var range: Range<Int>
    }

    private struct Entry: Sendable {
        var name: String
        var form: String
        /// A short form, matched as a whole token only.
        var whole: Bool
    }

    /// A form without its white space, and where that stood (offsets in what is left, its ends left out).
    private struct Spaceless: Sendable {
        var name: String
        var form: [UInt8]
        var gaps: [Int]
        var whole: Bool
    }

    private let entries: [Entry]
    /// Every form as one automaton: one pass says whether a text can hold any value.
    private let needles: NeedleSet
    /// The forms without their own white space, for a text read with its white space taken out, where white space broke an
    /// encoded run (`brokenSpans`). Looked for nowhere else: there a value's words would match ordinary words run together.
    private let spaceless: [Spaceless]
    private let spacelessNeedles: NeedleSet
    /// The engine's own redaction markers that happen to spell a value (a value `redacted`, or one shaped like a secret's name):
    /// a match inside one of them is the marker, not the value. Empty for nearly every set of values.
    private let markers: [String]

    /// `values`: every form to look for (`GlobalSearch.TextGate.expanded`, `EncodedForms.decodedTargets`).
    init(_ values: [(name: String, value: String)]) {
        var entries: [Entry] = []
        var seen = Set<[UInt8]>()
        for (name, value) in values where Redactor.gates(value) {
            let whole = value.count < Redactor.minLength
            for form in Redactor.scanForms(of: value) where !form.isEmpty && seen.insert(Array(form.utf8)).inserted {
                entries.append(Entry(name: name, form: form, whole: whole))
            }
        }
        self.entries = entries
        let needles = NeedleSet(entries.map(\.form))
        self.needles = needles
        var spaceless: [Spaceless] = []
        var seenSpaceless = Set<[UInt8]>()   // bytes: two spellings of one character are two forms
        for e in entries {
            var form = String.UnicodeScalarView(), gaps: [Int] = [], length = 0, gap = false
            for scalar in e.form.unicodeScalars {
                if SecretGate.isInvisible(scalar) { gap = gap || scalar.properties.isWhitespace; continue }
                if gap, length > 0 { gaps.append(length) }
                gap = false
                form.append(scalar)
                length += UTF8.width(scalar)
            }
            // What is left of a long value can be a word or less (`a      b`): as short as a derived form may be, whole only.
            let count = String(form).count
            guard count > 0, e.whole || count >= Redactor.derivedMinLength,
                  seenSpaceless.insert(Array(("\(gaps)\u{0}" + String(form)).utf8)).inserted else { continue }
            spaceless.append(Spaceless(name: e.name, form: Array(String(form).utf8), gaps: gaps, whole: e.whole || count < Redactor.minLength))
        }
        self.spaceless = spaceless
        spacelessNeedles = NeedleSet(bytes: spaceless.map(\.form))
        markers = RedactionMarkers.all(names: Set(values.map(\.name))).filter(needles.matches)
    }

    /// Stored values as they are: every spelling of each the gate knows.
    init(knownValues: [(name: String, value: String)]) {
        self.init(GlobalSearch.TextGate.expandedForms(knownValues))
    }

    var isEmpty: Bool { entries.isEmpty }

    /// The secrets whose values `s` holds, each once. Fail closed as `found` is.
    func names(in s: String) -> [String] {
        var seen = Set<String>()
        return found(in: s).map(\.name).filter { seen.insert($0).inserted }
    }

    /// `spans`, or the whole text as one span when a value is there but its span can't be told (fail closed, for a scan).
    func found(in s: String) -> [Span] {
        guard mayHold(s) else { return [] }
        let spans = spans(in: s)
        guard spans.isEmpty, let name = unlocated(in: s) else { return spans }
        return [Span(name: name, range: 0..<s.utf8.count)]
    }

    /// The spans of `s` that spell a value, in order, none overlapping another. A value's white space may differ, and white
    /// space may stand inside an escape or between two; but white space between ordinary words never joins them into a value.
    func spans(in s: String) -> [Span] {
        guard mayHold(s) else { return [] }
        let text = TracedText(s)
        var found = matches(in: text)
        var levels = [text], current = text
        for _ in 0..<EncodedText.maxRounds {
            guard let next = EncodedText.decodedOnce(current) else { break }
            found += matches(in: next)
            levels.append(next)
            current = next
        }
        if let start = levels.prefix(EncodedText.maxRounds).firstIndex(where: { EncodedText.holdsHidden($0.string) }) {
            var current = levels[start].filtered { !EncodedText.isHidden($0) }
            found += matches(in: current)
            for _ in start..<EncodedText.maxRounds {
                guard let next = EncodedText.decodedOnce(current) else { break }
                current = next.filtered { !EncodedText.isHidden($0) }
                found += matches(in: current)
            }
        }
        found += brokenSpans(levels)
        guard !found.isEmpty else { return [] }
        if !markers.isEmpty {
            found = RedactionMarkers.outside(RedactionMarkers.ranges(of: markers, in: s), found, \.range)
        }
        return Self.merged(found)
    }

    /// Plan O gate fix round 3: the values `levels` (a text and what it decodes to) spell in escapes that white space breaks,
    /// inside one (`%6 8`) or between two (`%5A\n%71`, `\xc3 \xa9`). The text is read again without any white space, and a match
    /// counts only when such a break is part of it: ordinary words run together spell nothing.
    private func brokenSpans(_ levels: [TracedText]) -> [Span] {
        guard !spaceless.isEmpty, let start = levels.prefix(EncodedText.maxRounds).firstIndex(where: { EncodedText.whiteSpaceBreaksEscapes($0.string) })
        else { return [] }
        var found: [Span] = []
        var current = levels[start].filtered { !SecretGate.isInvisible($0) }
        for _ in start..<EncodedText.maxRounds {
            guard let next = EncodedText.decodedOnce(current) else { break }
            current = next.filtered { !SecretGate.isInvisible($0) }
            for t in [current, current.drawn()] where spacelessNeedles.matches(bytes: t.bytes) {
                for e in spaceless {
                    for at in RedactionMarkers.places(of: e.form, in: t.bytes, where: { t.isBroken($0, gaps: e.gaps) && (!e.whole || t.isWhole($0)) }) {
                        found.append(Span(name: e.name, range: Int(t.from[at.lowerBound])..<Int(t.to[at.upperBound - 1])))
                    }
                }
            }
        }
        return found
    }

    /// Whether `s` spells a value in escapes that white space breaks (`brokenSpans`): what the display gate asks beside its own
    /// reading of the decoded forms, where a value keeps its spaces and a broken character is two.
    func holdsBroken(_ s: String) -> Bool {
        guard mayHoldBroken(s) else { return false }
        var levels = [TracedText(s)]
        for _ in 0..<EncodedText.maxRounds {
            guard let next = EncodedText.decodedOnce(levels[levels.count - 1]) else { break }
            levels.append(next)
        }
        return !brokenSpans(levels).isEmpty
    }

    private func mayHoldBroken(_ s: String) -> Bool {
        guard !spacelessNeedles.isEmpty else { return false }
        return GlobalSearch.TextGate.formsJoiningBrokenEscapes(s).contains {
            spacelessNeedles.matches(bytes: Array($0.utf8)) || spacelessNeedles.matches(bytes: Array(GlobalSearch.TextGate.display($0, inert: false).utf8))
        }
    }

    /// Whether `s`, as written, drawn or decoded, holds a value (outside the engine's own markers), read as whole strings:
    /// `spans` finds where, this is the check that nothing was missed. White space taken out of an escape is left to `spans`.
    func holds(_ s: String) -> Bool { unlocated(in: s) != nil }

    /// `holds`, naming the first such value's secret.
    private func unlocated(in s: String) -> String? {
        let s = markers.isEmpty ? s : RedactionMarkers.blanked(markers, in: s)
        var name: String?
        _ = GlobalSearch.TextGate.formsKeepingSpace(s).contains { Self.read($0) { name = first(in: $0); return name != nil } }
        return name
    }

    /// Fewest characters of a value's start that `cutValue` takes for a value cut there.
    static let cutMinLength = 4

    /// The start of a value at the very end of `s`, a text cut there: the cut came before any gate could see the whole value.
    /// As written or decoded; an escape the cut went through is left out. Short values (whole tokens) are not looked for.
    func cutValue(atEndOf s: String) -> Span? {
        let end = s.utf8.count
        let torn = s.suffix(16).range(of: #"(%[0-9A-Fa-f]?|&#?[0-9A-Za-z]{0,12}|\\+[ux]?\{?[0-9A-Fa-f]{0,6})$"#, options: .regularExpression)
        let whole = torn.map { String(s[..<$0.lowerBound]) }
        var best: Span?
        for text in [s] + (whole.map { [$0] } ?? []) {
            var level: TracedText? = TracedText(text)
            for _ in 0...EncodedText.maxRounds {
                guard let t = level else { break }
                // A character the cut went through (`%C3` of `%C3%A9`) is read as U+FFFD.
                let torn = Self.replacement.count * (t.bytes.reversed().starts(with: Self.replacement.reversed()) ? 1 : 0)
                for e in entries where !e.whole {
                    let k = Self.overlap(endOf: t.bytes.dropLast(torn), startOf: Array(e.form.utf8))
                    guard k >= Self.cutMinLength else { continue }
                    let from = Int(t.from[t.bytes.count - torn - k])
                    if let best, best.range.lowerBound <= from { continue }
                    best = Span(name: e.name, range: from..<end)
                }
                level = EncodedText.decodedOnce(t)
            }
        }
        return best
    }

    /// The end of a value at the very start of `s`, a text whose beginning was let go before any gate saw it. As written or
    /// decoded; the rest of an escape or a character the cut went through (`4B%39…`, `B%39…` of `%4B%39…`) goes with it.
    func cutValue(atStartOf s: String) -> Span? {
        let all = Array(s.utf8)
        // Where the value may be read from: the first byte, or just past what can be the rest of one escape.
        let starts = [0] + (1...12).filter { k in
            k < all.count && String(decoding: all[..<k], as: UTF8.self)
                .range(of: #"^(#?[xX]?[0-9A-Fa-f]{1,8};?|[uUx]?\{?[0-9A-Fa-f]{1,8}\}?|[A-Za-z]{0,12};)$"#, options: .regularExpression) != nil
        }
        var best: Span?
        for start in starts {
            var level: TracedText? = TracedText(String(decoding: all[start...], as: UTF8.self))
            for _ in 0...EncodedText.maxRounds {
                guard let t = level else { break }
                var torn = 0
                while torn < 9, t.bytes.dropFirst(torn).starts(with: Self.replacement) { torn += Self.replacement.count }
                let head = t.bytes.dropFirst(torn)
                for e in entries where !e.whole {
                    let form = Array(e.form.utf8)
                    let k = Self.overlap(endOf: Array(head.prefix(form.count - 1).reversed())[...], startOf: form.reversed())
                    guard k >= Self.cutMinLength else { continue }
                    let end = start + Int(t.to[torn + k - 1])
                    if let best, best.range.upperBound >= end { continue }
                    best = Span(name: e.name, range: 0..<end)
                }
                level = EncodedText.decodedOnce(t)
            }
        }
        return best
    }

    private static let replacement = Array("\u{FFFD}".utf8)

    /// The length of the longest proper prefix of `form` that `text` ends with (Knuth–Morris–Pratt over the last bytes).
    private static func overlap(endOf text: ArraySlice<UInt8>, startOf form: [UInt8]) -> Int {
        guard form.count > 1 else { return 0 }
        var fail = [Int](repeating: 0, count: form.count), k = 0
        for i in 1..<form.count {
            while k > 0, form[i] != form[k] { k = fail[k - 1] }
            if form[i] == form[k] { k += 1 }
            fail[i] = k
        }
        k = 0
        for c in text.suffix(form.count - 1) {
            while k > 0, c != form[k] { k = fail[k - 1] }
            if c == form[k] { k += 1 }
        }
        return k
    }

    /// One pass over `s` and each of its forms: false when nothing in it can be a value.
    func mayHold(_ s: String) -> Bool {
        guard !needles.isEmpty, !s.isEmpty else { return false }
        return GlobalSearch.TextGate.formsKeepingSpace(s).contains { Self.read($0, needles.matches) } || mayHoldBroken(s)
    }

    /// Whether `test` holds for `form` as it is, as it is drawn, or without its hidden characters (a display drops fewer of them
    /// than a renderer draws nothing for).
    private static func read(_ form: String, _ test: (String) -> Bool) -> Bool {
        if test(form) { return true }
        let drawn = GlobalSearch.TextGate.display(form, inert: false)
        if !drawn.hasSameScalars(as: form), test(drawn) { return true }
        return EncodedText.holdsHidden(form) && test(String(String.UnicodeScalarView(form.unicodeScalars.filter { !EncodedText.isHidden($0) })))
    }

    private func first(in s: String) -> String? {
        guard needles.matches(s) else { return nil }
        let ns = s as NSString
        return entries.first { e in
            e.whole ? !Redactor.wholeTokenRanges(of: e.form, in: ns).isEmpty : ns.range(of: e.form, options: .literal).location != NSNotFound
        }?.name
    }

    private func matches(in t: TracedText) -> [Span] {
        matchesAsWritten(in: t) + matchesAsWritten(in: t.drawn())
            + (EncodedText.holdsHidden(t.string) ? matchesAsWritten(in: t.filtered { !EncodedText.isHidden($0) }) : [])
    }

    private func matchesAsWritten(in t: TracedText) -> [Span] {
        let s = t.string
        guard needles.matches(s) else { return [] }
        let ns = s as NSString
        var out: [Span] = []
        for e in entries {
            for r in e.whole ? Redactor.wholeTokenRanges(of: e.form, in: ns) : ContentScan.literalRanges(of: e.form, in: ns) {
                guard let at = RedactionMarkers.offsets(r, in: s), !at.isEmpty else { continue }
                out.append(Span(name: e.name, range: Int(t.from[at.lowerBound])..<Int(t.to[at.upperBound - 1])))
            }
        }
        return out
    }

    /// Overlapping spans as one, named after the first.
    private static func merged(_ spans: [Span]) -> [Span] {
        var out: [Span] = []
        for s in spans.sorted(by: { $0.range.lowerBound != $1.range.lowerBound ? $0.range.lowerBound < $1.range.lowerBound : $0.range.upperBound > $1.range.upperBound }) {
            if let last = out.last, s.range.lowerBound < last.range.upperBound {
                out[out.count - 1].range = last.range.lowerBound..<max(last.range.upperBound, s.range.upperBound)
            } else {
                out.append(s)
            }
        }
        return out
    }
}

/// The text the engine writes in place of a value (`Redactor`, `ContentScan.redact`, `TextGate.withholdingEncoded`).
enum RedactionMarkers {
    /// Every marker that can stand for a value of one of `names`, or for a secret pattern.
    static func all(names: Set<String>) -> [String] {
        names.sorted().flatMap { ["[redacted \($0)]", "[redacted stored secret \($0)]"] } + SecretScan.patterns.map { "[redacted \($0.label)]" }
            + [GlobalSearch.TextGate.withheldLine]
    }

    /// Where the markers stand in `s` (UTF-8 offsets).
    static func ranges(of markers: [String], in s: String) -> [Range<Int>] {
        let ns = s as NSString
        return markers.flatMap { marker in ContentScan.literalRanges(of: marker, in: ns).compactMap { offsets($0, in: s) } }
    }

    /// Where `form` stands in `bytes`, left to right, none overlapping; only where `accepted` (the search goes on one byte past a
    /// place that is not).
    static func places(of form: [UInt8], in bytes: [UInt8], where accepted: (Range<Int>) -> Bool = { _ in true }) -> [Range<Int>] {
        guard !form.isEmpty, bytes.count >= form.count else { return [] }
        return bytes.withUnsafeBytes { hay in
            form.withUnsafeBytes { needle in
                var out: [Range<Int>] = [], from = 0
                while from + needle.count <= hay.count, let hit = memmem(hay.baseAddress! + from, hay.count - from, needle.baseAddress!, needle.count) {
                    let at = hay.baseAddress!.distance(to: UnsafeRawPointer(hit)), range = at..<(at + needle.count)
                    guard accepted(range) else { from = at + 1; continue }
                    out.append(range)
                    from = range.upperBound
                }
                return out
            }
        }
    }

    /// Those of `found` that no one of `own` holds whole, each looked up once (`own` can be as long as the text).
    static func outside<T>(_ own: [Range<Int>], _ found: [T], _ range: (T) -> Range<Int>) -> [T] {
        guard !own.isEmpty else { return found }
        let own = own.sorted { $0.lowerBound < $1.lowerBound }
        var reach: [Int] = []   // the furthest end of any marker up to this one
        for r in own { reach.append(max(reach.last ?? 0, r.upperBound)) }
        return found.filter { f in
            let r = range(f)
            var low = 0, high = own.count   // markers that start at or before it
            while low < high {
                let mid = (low + high) / 2
                if own[mid].lowerBound <= r.lowerBound { low = mid + 1 } else { high = mid }
            }
            return low == 0 || reach[low - 1] < r.upperBound
        }
    }

    /// A range of `s`'s UTF-16 units as UTF-8 offsets; nil when it starts or ends inside a character's units.
    static func offsets(_ r: NSRange, in s: String) -> Range<Int>? {
        Range(r, in: s).map { s.utf8.distance(from: s.startIndex, to: $0.lowerBound)..<s.utf8.distance(from: s.startIndex, to: $0.upperBound) }
    }

    /// `s` with each marker as `[]`, which keeps what stands on either side of it apart.
    static func blanked(_ markers: [String], in s: String) -> String {
        markers.reduce(s) { $0.replacingOccurrences(of: $1, with: "[]", options: .literal) }
    }
}

extension String {
    /// The same Unicode scalars: `==` also calls two spellings of one character (`é` as one scalar or two) equal, and a search
    /// for a stored value must not.
    func hasSameScalars(as other: String) -> Bool { utf8.elementsEqual(other.utf8) }

    /// The string with each of `ranges` (UTF-8 offsets, in order, none overlapping) replaced.
    func replacing(_ ranges: [(range: Range<Int>, with: String)]) -> String {
        let source = Array(utf8)
        var out: [UInt8] = [], at = 0
        out.reserveCapacity(source.count)
        for r in ranges {
            out += source[at..<r.range.lowerBound]
            out += Array(r.with.utf8)
            at = r.range.upperBound
        }
        out += source[at...]
        return String(decoding: out, as: UTF8.self)
    }
}
