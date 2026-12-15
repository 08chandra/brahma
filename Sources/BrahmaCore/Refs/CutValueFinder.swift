import Foundation

/// Finds what is left of a stored value in a text that was cut before a gate saw it (a digest's reason, a search snippet): at an
/// ellipsis, or at the ends of a text that is itself a piece. The gates look for whole values, so a value's start before a cut, its
/// end after one, or its middle between two is nothing to them.
///
/// The rule: a fragment counts when it spells the value up to the cut and is worth at least `Redactor.minLength` (8). Worth is what
/// only this value would hold:
/// - nothing for a generic start: a URL's `scheme://` and, without a `user@`, its host; a known key prefix (`sk_live_`, `ghp_`,
///   `-----BEGIN …-----`);
/// - at most 4 for a word (letters in one case or capitalized), or its length less 12 when longer than 16, so one ordinary word
///   never counts and two joined as the value joins them do;
/// - its length for any other run of letters and digits, 1 for a symbol, and 0 for a space or any of `-_./:,`.
///
/// So a fragment can still show: a generic start, one word, and up to 7 characters' worth after them. Anything longer is replaced.
///
/// Cost: one pass over the characters next to each cut, at most twice the value's length (Knuth–Morris–Pratt).
public struct CutValueFinder: Sendable {
    private struct Pattern: Sendable {
        let scalars: [Unicode.Scalar]
        /// For each length of a match, the next shorter one that can still go on.
        let borders: [Int]

        init(_ scalars: [Unicode.Scalar]) {
            self.scalars = scalars
            var borders = [Int](repeating: 0, count: scalars.count + 1)
            var k = 0
            for i in scalars.indices.dropFirst() {
                while k > 0, scalars[i] != scalars[k] { k = borders[k] }
                if scalars[i] == scalars[k] { k += 1 }
                borders[i + 1] = k
            }
            self.borders = borders
        }

        /// How much of the pattern's start `text` ends with; stops at the first whole match when `whole`.
        func matched(_ text: some Sequence<Unicode.Scalar>, whole: Bool = false) -> (length: Int, read: Int) {
            var k = 0, read = 0
            for c in text {
                read += 1
                if k == scalars.count { k = borders[k] }
                while k > 0, scalars[k] != c { k = borders[k] }
                if scalars[k] == c { k += 1 }
                if whole, k == scalars.count { break }
            }
            return (k, read)
        }
    }

    private struct Value: Sendable {
        let name: String
        let start: Pattern      // the value
        let end: Pattern        // the value backwards
        let generic: Int        // the length of its generic start
        let held: Set<Unicode.Scalar>
    }
    private let values: [Value]

    public init(knownValues: [(name: String, value: String)]) {
        values = knownValues.compactMap { name, value in
            // A cut text has its lines joined.
            let scalars = value.unicodeScalars.map { $0.properties.isWhitespace ? " " : $0 }
            guard scalars.count > Redactor.minLength else { return nil }
            return Value(name: name, start: Pattern(scalars), end: Pattern(scalars.reversed()), generic: Self.genericStart(value), held: Set(scalars))
        }
    }

    /// `text` with each such fragment replaced by `marker(name)`. `isPiece`: the text's own two ends are cuts too.
    public func replacing(_ text: String, isPiece: Bool = false, marker: (String) -> String) -> String {
        guard !values.isEmpty, !text.isEmpty, isPiece || text.contains("…") else { return text }
        var pieces = text.unicodeScalars.split(separator: "…", omittingEmptySubsequences: false).map(Array.init)
        var changed = false
        let last = pieces.count - 1
        for value in values {
            for i in pieces.indices {
                let before = i > 0 || isPiece, after = i < last || isPiece
                if before, after, Self.isInside(pieces[i], value) {
                    pieces[i] = Array(marker(value.name).unicodeScalars)
                    changed = true
                    continue
                }
                if after, let length = Self.fragment(pieces[i].reversed(), value, startsValue: true) {
                    pieces[i].replaceSubrange((pieces[i].count - length)..., with: marker(value.name).unicodeScalars)
                    changed = true
                }
                if before, let length = Self.fragment(pieces[i], value, startsValue: false) {
                    pieces[i].replaceSubrange(..<length, with: marker(value.name).unicodeScalars)
                    changed = true
                }
            }
        }
        guard changed else { return text }
        var out = String.UnicodeScalarView()
        for (i, piece) in pieces.enumerated() {
            if i > 0 { out.append("…") }
            out.append(contentsOf: piece)
        }
        return String(out)
    }

    /// How many characters of `text`, read away from the cut, are the value's start (`startsValue`) or its end; nil when they are
    /// worth too little. Read as written, and with the `\` markdown puts before a character left out.
    private static func fragment(_ text: some Collection<Unicode.Scalar>, _ value: Value, startsValue: Bool) -> Int? {
        guard let first = text.first, value.held.contains(first) else { return nil }
        let count = value.start.scalars.count
        let near = Array(text.prefix(2 * count + 2))
        var plain: [Unicode.Scalar] = [], at: [Int] = []
        for i in near.indices {
            // Read backwards, the character a `\` stands before came just before it.
            let next = startsValue ? (i > 0 ? near[i - 1] : nil) : (i + 1 < near.count ? near[i + 1] : nil)
            if near[i] == "\\", let next, next.isASCII, next.properties.generalCategory.isSymbolOrPunctuation { continue }
            plain.append(near[i]); at.append(i)
        }
        var best: Int?
        for (scalars, position) in [(near, nil), (plain, at)] as [([Unicode.Scalar], [Int]?)] where position == nil || scalars.count < near.count {
            let length = (startsValue ? value.start : value.end).matched(scalars.prefix(count).reversed()).length
            guard length > 0, length < count else { continue }   // the whole value is the gate's to find
            let range = startsValue ? 0..<length : (count - length)..<count
            guard worth(value.start.scalars, range, generic: value.generic) >= Redactor.minLength else { continue }
            let end = (position.map { $0[length - 1] } ?? length - 1) + 1
            best = max(best ?? 0, end)
        }
        return best
    }

    /// The whole piece, cut at both ends, stands inside the value.
    private static func isInside(_ piece: [Unicode.Scalar], _ value: Value) -> Bool {
        let count = value.start.scalars.count
        guard piece.count >= Redactor.minLength, piece.count < count, value.held.contains(piece[0]) else { return false }
        let found = Pattern(piece).matched(value.start.scalars, whole: true)
        guard found.length == piece.count else { return false }
        return worth(value.start.scalars, (found.read - piece.count)..<found.read, generic: value.generic) >= Redactor.minLength
    }

    /// What `range` of the value is worth (the type's rule).
    static func worth(_ value: [Unicode.Scalar], _ range: Range<Int>, generic: Int) -> Int {
        var total = 0, run: [Unicode.Scalar] = []
        func close() {
            let letters = run.allSatisfy(\.properties.isAlphabetic)
            let word = letters && (run.allSatisfy { !$0.properties.isUppercase } || run.allSatisfy(\.properties.isUppercase)
                || run.dropFirst().allSatisfy { !$0.properties.isUppercase })
            total += !word ? run.count : run.count > 16 ? run.count - 12 : min(run.count, 4)
            run = []
        }
        for c in value[min(max(range.lowerBound, generic), range.upperBound)..<range.upperBound] {
            if c.properties.isAlphabetic || c.properties.numericType != nil { run.append(c); continue }
            close()
            if !" -_./:,".unicodeScalars.contains(c) { total += 1 }
        }
        close()
        return total
    }

    private static let keyPrefixes = ["sk-ant-api03-", "sk-ant-", "sk-proj-", "sk-svcacct-", "sk_live_", "sk_test_", "pk_live_", "pk_test_", "rk_live_",
                                      "rk_test_", "whsec_", "github_pat_", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "glpat-", "npm_", "xoxa-", "xoxb-",
                                      "xoxp-", "xoxr-", "xoxs-", "AKIA", "ASIA", "AIza", "sk-", "Bearer ", "Basic "]

    /// The length, in scalars, of the start many values share.
    static func genericStart(_ value: String) -> Int {
        func length(_ end: String.Index) -> Int { value.unicodeScalars.distance(from: value.startIndex, to: end) }
        if let begin = value.range(of: #"^-----BEGIN [A-Z0-9 ]+-----\s*"#, options: .regularExpression) { return length(begin.upperBound) }
        if let prefix = keyPrefixes.first(where: value.hasPrefix) { return prefix.unicodeScalars.count }
        guard let scheme = value.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) else { return 0 }
        let rest = value[scheme.upperBound...]
        let hostEnd = rest.firstIndex { "/?#".contains($0) } ?? rest.endIndex
        // `user:password@` is the secret part, and a value that is only a host is secret as a whole.
        guard !rest[..<hostEnd].contains("@"), hostEnd < rest.endIndex else { return length(scheme.upperBound) }
        return length(rest.index(after: hostEnd))
    }
}

private extension Unicode.GeneralCategory {
    var isSymbolOrPunctuation: Bool {
        switch self {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: true
        default: false
        }
    }
}
