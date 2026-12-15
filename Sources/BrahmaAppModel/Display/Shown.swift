import Foundation
import BrahmaCore

/// Plan G (spec §6.2): the only value a view draws as company text. Exactly two things create one: a `DisplayGate` (company
/// text, gated against the company's stored values now) and `Shown.engine` (engine literals and `EngineText`). `init` is
/// `fileprivate` to this file, so no other file of `BrahmaAppModel`, and nothing in `BrahmaApp`, can mint one from a `String`.
public struct Shown: Sendable, Hashable {
    /// What is drawn: gated, every hidden or bidi character its `⟦U+XXXX⟧` marker.
    public let text: String
    /// The text was withheld (it held a stored value, or the values can't be read). Views draw it `text2` italic. Read-only
    /// decisions never read this: they read `DisplayGate.holds` on the raw field (spec §6.5).
    public let isWithheld: Bool

    fileprivate init(text: String, isWithheld: Bool) {
        self.text = text
        self.isWithheld = isWithheld
    }

    /// An engine literal (a label, a title the engine wrote).
    public static func engine(_ s: StaticString) -> Shown { Shown(text: s.description, isWithheld: false) }

    /// Engine wording with numbers, dates and engine tokens (`EngineText`: no `String` interpolation).
    /// (Disfavored, so a plain literal is a `StaticString`.)
    @_disfavoredOverload
    public static func engine(_ s: EngineText) -> Shown { Shown(text: s.string, isWithheld: false) }

    /// `RefBodies.withheldText`: a multi-line text or a whole body withheld.
    public static let withheld = Shown(text: RefBodies.withheldText, isWithheld: true)
    /// `RefBodies.withheldLine`: one line or field withheld.
    public static let withheldLine = Shown(text: RefBodies.withheldLine, isWithheld: true)
    public static let empty = Shown(text: "", isWithheld: false)

    /// G6–G9 fix round 1: pack text: an installed industry pack's wording drawn before the company it shapes exists (the
    /// new-company org preview), so no company gate applies; every hidden or bidi character is marked. Internal: only a model
    /// that draws pack text makes one (`OrgPreview.shownLines`).
    static func packText(_ s: String) -> Shown { Shown(text: InvisibleMarkers.marked(s), isWithheld: false) }

    /// Plan G12a: the drawn text cut into pieces for styling (a line break, a `⟦U+XXXX⟧` marker the gate drew, plain text
    /// between): each piece a stretch of text the gate passed (as `clipped`), so no piece shows what the whole did not. A
    /// withheld text is one piece.
    public var pieces: [ShownPiece] {
        guard !isWithheld else { return [ShownPiece(shown: self, kind: .plain)] }
        var out: [ShownPiece] = []
        var plain = ""
        func flush() { if !plain.isEmpty { out.append(ShownPiece(shown: Shown(text: plain, isWithheld: false), kind: .plain)); plain = "" } }
        var rest = Substring(text)
        while let c = rest.first {
            if c == "\n" {
                flush()
                out.append(ShownPiece(shown: Shown(text: "\n", isWithheld: false), kind: .lineBreak))
                rest = rest.dropFirst()
            } else if c == "\u{27E6}", let end = rest.firstIndex(of: "\u{27E7}"),
                      rest[rest.index(after: rest.startIndex)..<end].hasPrefix("U+") {
                flush()
                out.append(ShownPiece(shown: Shown(text: String(rest[...end]), isWithheld: false), kind: .marker))
                rest = rest[rest.index(after: end)...]
            } else {
                plain.append(c)
                rest = rest.dropFirst()
            }
        }
        flush()
        return out
    }

    /// G7b: the first `max` grapheme clusters of the drawn text, the last one `…` when cut: a pure prefix of text the gate
    /// passed (every stretch of it is a stretch of the whole), so the cut shows nothing the whole did not. The map fits labels
    /// with it.
    public func clipped(_ max: Int) -> Shown {
        let max = Swift.max(1, max)
        guard text.count > max else { return self }
        return Shown(text: String(text.prefix(max - 1)) + "\u{2026}", isWithheld: isWithheld)
    }
}

/// Plan G (spec §6.2, §6.4): a company's stored-value gate as the app draws through it. It wraps `GlobalSearch.TextGate` and
/// adds no matching of its own. `unread` (the values could not be read) withholds everything: there is no fail-open path.
public struct DisplayGate: Sendable, Equatable {
    /// An opaque token naming this gate's value set within this process: `g<n>` from a process-wide counter, or `unread`.
    /// Never derived from a value (Ruling FW-B6-11 (2)). `AppModel` keeps the old gate, and so its token, while the values
    /// are the same (`sameValues(as:)`), so the token changes exactly when the values do. Projections memoize on it.
    public let fingerprint: String
    /// Nil: the values were not read, and every text is withheld.
    let gate: GlobalSearch.TextGate?
    /// The longest UTF-8 form a value can take in the gate (`StreamGate.overlap`); nil when it is not known (built from a bare
    /// `TextGate`): a stream is then scanned whole.
    let maxFormBytes: Int?
    /// G fix round 1 (M1), re-review minors 5–6: every multi-line value with its white space and hidden characters removed,
    /// each of its value-like 16-character stretches kept (`ValuePieces`), so a text carrying 16 consecutive characters of one
    /// however it is wrapped or prefixed (a PEM body re-wrapped at 76, its BEGIN line scrolled out) is known (`holdsValuePart`).
    /// Each line of such a value (value-like, `minPartLength` or longer) and its stride-16 pieces are also in `gate` itself
    /// (re-review minor 1), so every path that gates through `textGate` or `values` (renders, cards, titles, search) sees them.
    let pieces: ValuePieces
    /// Ruling G-R (a): the stored values this gate was read from, carried opaquely (internal; never handed to a view): a model
    /// that renders through the engine's gated reads (`Store.renderRef`, `fileRequestCard`) passes them on from here instead of
    /// reading the vault itself. Nil when unread, or built from a bare `TextGate`.
    let values: [(name: String, value: String)]?

    public static let unread = DisplayGate(fingerprint: "unread", gate: nil, maxFormBytes: nil)

    private init(fingerprint: String, gate: GlobalSearch.TextGate?, maxFormBytes: Int?,
                 pieces: ValuePieces = ValuePieces([]), values: [(name: String, value: String)]? = nil) {
        self.values = values
        self.fingerprint = fingerprint
        self.gate = gate
        self.maxFormBytes = maxFormBytes
        self.pieces = pieces
    }

    /// A gate over `textGate` (nil: `unread`). G fix round 1 (S1): internal, as is `init(knownValues:)`: the app never makes a
    /// gate (it reads `AppModel.displayGate(for:)`); tests reach these through `@testable`.
    init(textGate: GlobalSearch.TextGate?) {
        guard let textGate else { self = .unread; return }
        self.init(fingerprint: Self.nextToken(), gate: textGate, maxFormBytes: nil)
    }

    /// A one-off wrapper over a Plan C gate for a single gating call (no token is drawn from the counter; never stored or
    /// memoized on).
    static func transient(_ textGate: GlobalSearch.TextGate?) -> DisplayGate {
        textGate.map { DisplayGate(fingerprint: "transient", gate: $0, maxFormBytes: nil) } ?? .unread
    }

    /// A gate over `knownValues` (`Store.knownSecretValues`), with the stream overlap known.
    init(knownValues: [(name: String, value: String)]) {
        let forms = knownValues.flatMap { v -> [(name: String, value: String)] in
            [v.value, v.value.precomposedStringWithCompatibilityMapping,
             GlobalSearch.TextGate.display(v.value, inert: false), GlobalSearch.TextGate.display(v.value, inert: true)]
                .map { (v.name, $0) }
        }
        let longest = EncodedForms.expand(forms).map { $0.value.utf8.count }.max() ?? 0
        let multiLine = knownValues.filter { v in v.value.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }).count >= 2 }
        // Re-review minors 1 and 6: each value-like line of a multi-line value (not boilerplate such as `[default]` or
        // `"type": "service_account",`) and its value-like stride-16 pieces join the stored values, named as the value.
        var extra: [(name: String, value: String)] = []
        var seen = Set(knownValues.map(\.value))
        for v in multiLine {
            let lines = v.value.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.count >= Self.minPartLength && ValuePieces.valueLike(Substring($0)) }
            for part in lines + ValuePieces.stridePieces(v.value) where seen.insert(part).inserted { extra.append((v.name, part)) }
        }
        let all = knownValues + extra
        self.init(fingerprint: Self.nextToken(), gate: GlobalSearch.TextGate(knownValues: all), maxFormBytes: longest,
                  pieces: ValuePieces(multiLine.map(\.value)), values: all)
    }

    /// The same value set (`TextGate.sameValues(as:)`); two `unread` gates are equal.
    public static func == (a: DisplayGate, b: DisplayGate) -> Bool {
        switch (a.gate, b.gate) {
        case (nil, nil): true
        case let (x?, y?): x.sameValues(as: y)
        default: false
        }
    }

    /// Whether the values were read (false: everything is withheld).
    public var isRead: Bool { gate != nil }

    /// The underlying gate, for model code that searches or renders through Plan C's APIs (never handed to a view).
    var textGate: GlobalSearch.TextGate? { gate }

    // MARK: Showing

    /// A text as drawn (the shape of `HandbookPresentation.shown`): withheld when it holds a value (or the values are not
    /// read), else every hidden or bidi character marked. With `multiline` (the default) line breaks are kept and each line is
    /// marked; without it a line break is drawn as its marker too, as a single-line field must be.
    public func show(_ raw: String, multiline: Bool = true) -> Shown {
        guard gate != nil, !holds(raw) else { return .withheld }
        guard multiline, raw.contains(where: { $0 == "\n" || $0 == "\r\n" }) else {
            return Shown(text: InvisibleMarkers.marked(raw), isWithheld: false)
        }
        // A `\r\n` is one line break (as `InvisibleMarkers.holdsHidden` reads it); a lone `\r` is a hidden character.
        let lines = raw.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
            .map { InvisibleMarkers.marked(String($0)) }
        return Shown(text: lines.joined(separator: "\n"), isWithheld: false)
    }

    /// One line as drawn (the shape of `TextGate.final`): the display pipeline, the whole text gated, cut to `max` characters
    /// and the cut gated again, then marked. A value anywhere, or no values read: `Shown.withheldLine`.
    public func line(_ raw: String, max: Int = SafeTitle.max) -> Shown {
        guard let gate else { return .withheldLine }
        let decoded = GlobalSearch.TextGate.decodedForms(raw)   // once: for the value's pieces here and the gate below
        guard !holdsValuePart(raw), !decoded.contains(where: holdsValuePart) else { return .withheldLine }
        // `TextGate.final`'s steps (display pipeline, gate the whole, cut, gate the cut), with the second gate skipped when
        // nothing was cut (the same string, so the same answer): G6's backlog budget. `ShownTests.lineMatchesFinal` pins it.
        let full = GlobalSearch.TextGate.display(raw, inert: false)
        guard !(full == raw ? gate.holdsSecret(full, decoded: decoded) : gate.holdsSecret(full)) else { return .withheldLine }
        guard full.count > max else { return Shown(text: InvisibleMarkers.marked(full), isWithheld: false) }
        let cut = String(full.prefix(max - 1)) + "\u{2026}"
        guard !gate.holdsSecret(cut) else { return .withheldLine }
        return Shown(text: InvisibleMarkers.marked(cut), isWithheld: false)
    }

    /// G6–G9 fix round 1: text for the pasteboard, copied exactly as written or not at all: `withheldLine` when it holds a
    /// value (or the values are not read), when it is longer than `max` (a cut copy would be a different text), or when
    /// drawing it would alter it (a hidden or bidi character, odd white space, a compatibility form): `Pasteboard.copy` then
    /// copies nothing and beeps.
    public func exact(_ raw: String, max: Int) -> Shown {
        guard gate != nil, !holds(raw), raw.count <= max, !InvisibleMarkers.holdsHidden(raw),
              GlobalSearch.TextGate.display(raw, inert: false) == raw else { return .withheldLine }
        return Shown(text: raw, isWithheld: false)
    }

    /// A log or terminal tail, line by line (spec §6.6.1; `LineGate`): each line holding a value is `withheldLine`; a value split
    /// across lines (a PEM block) withholds the whole tail as `[.withheld]`.
    public func lines(_ raw: [String]) -> [Shown] { LineGate.lines(raw, gate: self) }

    /// Plan G3: one line `AnsiText` will parse (a demo's output, a backend's log). Withheld when its bytes or the text the parser
    /// draws from them (escape sequences dropped, a `\r` overwrite applied) hold a value. A kept line's C0 controls (ESC, CR)
    /// are left for the parser; every other hidden or bidi character is marked.
    public func terminalLine(_ raw: String) -> Shown {
        guard gate != nil, !holds(raw), !holds(LineGate.rendered(raw)) else { return .withheldLine }
        var out = String.UnicodeScalarView()
        for s in raw.unicodeScalars {
            if s.value < 0x20 || s.value == 0x7F || !InvisibleMarkers.isHidden(s) {
                out.append(s)
            } else {
                out.append(contentsOf: InvisibleMarkers.marker(s).unicodeScalars)
            }
        }
        return Shown(text: String(out), isWithheld: false)
    }

    /// A line of a multi-line value shorter than this is not looked for on its own (re-review minor 6: a blank, a one-word or
    /// a section line such as `[default]`).
    static let minPartLength = 16

    /// Plan G3, G fix round 1 (M1): whether `text` carries a piece of a multi-line stored value: a value-like stretch of 16
    /// characters of its compact text, however it is wrapped (`pieces`). Its lines and stride pieces are in `gate` too. True
    /// when the values are not read. Every showing call (`show`, `line`, `terminalLine`) and `holds` check it, so a tail or
    /// body holding only the middle of a PEM key is withheld on the clean path too.
    func holdsValuePart(_ text: String) -> Bool {
        guard gate != nil else { return true }
        return pieces.holds(text)
    }

    /// Whether `raw` holds a stored value, or a piece of a multi-line one (`holdsValuePart`); true when the values are not
    /// read (fail closed). For read-only decisions (FW-B6-2/3b), on the raw field.
    public func holds(_ raw: String) -> Bool {
        guard let gate else { return true }
        // Plan O gate fix: `holdsSecret` reads the text's decoded forms too; a piece of a multi-line value is looked for in
        // them as well (a PEM key in a JSON string, its lines joined by `\n` escapes). Decoded once for both.
        let decoded = GlobalSearch.TextGate.decodedForms(raw)
        return gate.holdsSecret(raw, decoded: decoded) || holdsValuePart(raw) || decoded.contains(where: holdsValuePart)
    }

    /// `holds` of a text that is not decoded here: the caller checks its decoded forms itself (`StreamGate.holds`, which
    /// decodes the whole text once and not each window of it).
    func holdsAsWritten(_ raw: String) -> Bool {
        guard let gate else { return true }
        return gate.holdsSecret(raw, decoded: []) || holdsValuePart(raw)
    }

    /// Whether the whole of a text read in windows spells a value in escapes that white space breaks.
    func holdsBrokenValue(_ raw: String) -> Bool {
        guard let gate else { return true }
        return gate.holdsBrokenValue(raw)
    }

    /// `holdsAsWritten` for a window of a decoded form (`TextGate.holdsSecretDecoded`: as it would be drawn too).
    func holdsDecodedForm(_ form: String) -> Bool {
        guard let gate else { return true }
        return gate.holdsSecretDecoded(form) || holdsValuePart(form)
    }

    /// Plan G10 (spec §6.7): the text for the redacted editor. Clean text is itself (placeholders: none). Text holding a value
    /// is `TextGate.redacted` (every pattern and every form of every value as `[redacted NAME]`), then checked: when the result
    /// still holds a value (split by characters the redactor can't see through), nil, and the editor stays locked. Nil too
    /// when the values are not read.
    public func redacted(_ raw: String) -> RedactedDraft? {
        guard let gate else { return nil }
        guard holds(raw) else { return RedactedDraft(text: raw, placeholders: RedactedDraft.remaining(in: raw)) }
        // Fix round 1 (minor): redacted by this gate (it held a value now), not merely holding the engine's placeholders.
        let text = gate.redacted(raw)
        guard !holds(text) else { return nil }
        return RedactedDraft(text: text, placeholders: RedactedDraft.remaining(in: text), heldValue: true)
    }

    // MARK: Styled text (Plan G12a)

    /// Rendered Markdown (`SafeMarkdown`'s output) as drawn: its characters gated whole (`holds`); one holding a value, or the
    /// values not read, is `RefBodies.withheldText`, italic.
    /// G12a review: the characters are gated as written AND with any `⟦U+XXXX⟧` marker drawn before the gate undone
    /// (`holdsDrawn`: `renderPrechecked` marks before this check). A link's or an image's URL is gated too, and never drawn:
    /// the Markdown is inert.
    public func markdown(_ rendered: AttributedString) -> ShownMarkdown {
        let urls = rendered.runs.flatMap { [$0.link, $0.imageURL].compactMap { $0?.absoluteString } }
        guard !holdsDrawn(String(rendered.characters)), !urls.contains(where: { holds($0) || holds($0.removingPercentEncoding ?? $0) }) else {
            var out = AttributedString(RefBodies.withheldText)
            out.inlinePresentationIntent = .emphasized
            return ShownMarkdown(attributed: out, isWithheld: true)
        }
        return ShownMarkdown(attributed: ShownMarkdown.inert(rendered), isWithheld: false)
    }

    /// G12a review: whether text that may carry `⟦U+XXXX⟧` markers (drawn before the gate) holds a value: as written, with
    /// each marker turned back into its character, and with each marker removed (a value split by a hidden character).
    func holdsDrawn(_ text: String) -> Bool {
        guard text.contains("\u{27E6}") else { return holds(text) }
        let (restored, stripped) = InvisibleMarkers.unmarked(text)
        return holds(text) || holds(restored) || holds(stripped)
    }

    /// One drawn line made of styled runs (highlighter tokens, ANSI runs): the runs' joined text is gated whole, as one line
    /// (`holds`), and each run is drawn as written (a hidden or bidi character its marker); nil when the line holds a value
    /// or the values are not read (the caller draws `Shown.withheldLine`).
    public func runs(_ texts: [String]) -> [Shown]? {
        guard !holdsDrawn(texts.joined()) else { return nil }
        return texts.map { Shown(text: InvisibleMarkers.marked($0), isWithheld: false) }
    }

    /// Plan G12b: a highlighted line's spans (`runs` of their texts).
    public func runs(_ spans: [CodeSpan]) -> [Shown]? { runs(spans.map(\.text)) }
    /// Plan G12b: a parsed terminal line's spans.
    public func runs(_ spans: [AnsiSpan]) -> [Shown]? { runs(spans.map(\.text)) }

    // MARK: Tokens

    private static let tokenLock = NSLock()
    nonisolated(unsafe) private static var tokenCounter = 0
    private static func nextToken() -> String {
        tokenLock.withLock {
            tokenCounter += 1
            return "g\(tokenCounter)"
        }
    }
}

/// G fix round 1 (M1), re-review minors 2, 5, 6 and 7: the compact 16-scalar stretches of a gate's multi-line values. Compact:
/// white space, controls, format characters and every default-ignorable code point (U+034F, variation selectors, …)
/// removed, by unicode scalar (a combining mark never hides a stretch inside a grapheme). Every value-like stretch is kept
/// (minor 5: not only the stride ones), as a 64-bit rolling hash: a text is matched in one pass over its scalars, and a hash
/// collision only withholds more (fail closed). Value-like (minor 6): no `-----` armor, at least 8 distinct characters, and
/// upper, lower and digits, or at least 4 digits and 4 letters (a hex or `svc-7781-…` id), so config boilerplate in a
/// multi-line value (`[default]`, `"type": "service_account",`, `auth_provider_x509_cert_url`) withholds nothing.
struct ValuePieces: Sendable {
    static let pieceLength = 16
    let hashes: Set<UInt64>

    init(_ values: [String]) {
        var out = Set<UInt64>()
        for value in values {
            let scalars = Self.compactScalars(value)
            guard scalars.count >= Self.pieceLength else { continue }
            Self.windows(scalars) { start, hash in
                if Self.valueLike(scalars[start..<(start + Self.pieceLength)]) { out.insert(hash) }
                return false
            }
        }
        hashes = out
    }

    var isEmpty: Bool { hashes.isEmpty }

    /// Re-review minor 2: dropped as `SecretGate.isInvisible` drops (white space, controls, format, U+2028/2029; that function
    /// is internal to BrahmaCore, mirrored here and pinned by a test), plus every default-ignorable code point.
    static func isDropped(_ s: Unicode.Scalar) -> Bool {
        // Final fix wave (should-fix 8): the ASCII fast path, the same answer (ASCII white space and controls are
        // U+0000–U+0020 and U+007F; ASCII has no format or default-ignorable code point), without the set and property
        // lookups on every scalar of every tail line.
        if s.isASCII { return s.value <= 0x20 || s.value == 0x7F }
        return CharacterSet.whitespacesAndNewlines.contains(s) || CharacterSet.controlCharacters.contains(s)
            || s.properties.generalCategory == .format || s.value == 0x2028 || s.value == 0x2029
            || s.properties.isDefaultIgnorableCodePoint || s.value == 0x034F
    }

    static func compactScalars(_ text: String) -> [Unicode.Scalar] { text.unicodeScalars.filter { !isDropped($0) } }

    static func compact(_ text: String) -> String { String(String.UnicodeScalarView(compactScalars(text))) }

    /// The value-like stride-16 pieces of `value`'s compact text (and its last 16), for the stored-value gate (minor 1).
    static func stridePieces(_ value: String) -> [String] {
        let s = compactScalars(value)
        let p = pieceLength
        guard s.count >= p else { return [] }
        var starts = Array(stride(from: 0, through: s.count - p, by: p))
        if (s.count - p) % p != 0 { starts.append(s.count - p) }
        return starts.map { s[$0..<($0 + p)] }.filter(valueLike).map { String(String.UnicodeScalarView($0)) }
    }

    static func valueLike<C: Collection>(_ piece: C) -> Bool where C.Element == Unicode.Scalar {
        var upper = false, lower = false, digits = 0, letters = 0
        var distinct = Set<UInt32>()
        for s in piece {
            distinct.insert(s.value)
            if s.properties.isUppercase { upper = true; letters += 1 } else if s.properties.isLowercase { lower = true; letters += 1 }
            else if s.properties.numericType == .decimal { digits += 1 }
        }
        guard distinct.count >= 8, !String(String.UnicodeScalarView(piece)).contains("-----") else { return false }
        return (upper && lower && digits > 0) || (digits >= 4 && letters >= 4)
    }

    static func valueLike(_ piece: Substring) -> Bool { valueLike(piece.unicodeScalars) }

    static let base: UInt64 = 0x100000001B3

    /// Every 16-scalar window of `scalars` with its rolling hash, until `body` returns true (then true).
    @discardableResult
    static func windows(_ scalars: [Unicode.Scalar], _ body: (Int, UInt64) -> Bool) -> Bool {
        let p = pieceLength
        guard scalars.count >= p else { return false }
        var top: UInt64 = 1
        for _ in 1..<p { top = top &* base }
        var h: UInt64 = 0
        for i in 0..<p { h = h &* base &+ UInt64(scalars[i].value) }
        if body(0, h) { return true }
        var start = 1
        while start + p <= scalars.count {
            h = (h &- UInt64(scalars[start - 1].value) &* top) &* base &+ UInt64(scalars[start + p - 1].value)
            if body(start, h) { return true }
            start += 1
        }
        return false
    }

    /// Whether the compact form of `text` holds a stretch (one pass; minor 7: no re-compacting per piece length).
    func holds(_ text: String) -> Bool {
        guard !hashes.isEmpty else { return false }
        return Self.windows(Self.compactScalars(text)) { _, h in hashes.contains(h) }
    }
}

/// Plan G10 (spec §6.7): a text opened in a redacted editor. The stored value is never in it, and never put back: a save
/// is refused while any placeholder remains (`remaining(in:)`, `refusal`), including one the owner typed.
public struct RedactedDraft: Sendable, Equatable {
    /// `gate.redacted(raw)`, checked to hold no value.
    public let text: String
    /// The `[redacted NAME]` spans, in order.
    public let placeholders: [String]
    /// G10–G12a fix round 1 (minor): the text held a stored value now and the gate redacted it. False for clean text, even
    /// with placeholders the engine wrote at write time in it (those are not a value now).
    public var heldValue = false

    /// The `[redacted …]` placeholders still in `edited` (`\[redacted [^\]]+\]`, `ContentScan.swift:137`).
    public static func remaining(in edited: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\[redacted [^\]]+\]"#) else { return [] }
        let ns = edited as NSString
        return regex.matches(in: edited, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    /// The refusal while `placeholders` remain (engine words and the placeholders, which carry names, never values).
    public static func refusal(_ placeholders: [String]) -> String {
        "Remove or replace \(placeholders.joined(separator: ", ")) before saving: the stored value is never put back."
    }
}

/// Plan G12a: a piece of a `Shown` (`Shown.pieces`), for a view that styles markers or line breaks on their own.
public struct ShownPiece: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case plain, marker, lineBreak }
    public let shown: Shown
    public let kind: Kind
}

/// Plan G12a: rendered Markdown a view may draw (`DisplayGate.markdown`): made only by a gate, from the rendered characters.
public struct ShownMarkdown: Sendable, Hashable {
    public let attributed: AttributedString
    public let isWithheld: Bool

    fileprivate init(attributed: AttributedString, isWithheld: Bool) {
        self.attributed = attributed
        self.isWithheld = isWithheld
    }

    /// The same text with `transform` applied to its runs' attributes (a view's colors); the characters are never changed.
    public func styled(_ transform: (inout AttributedString, Range<AttributedString.Index>, AttributeContainer) -> Void) -> ShownMarkdown {
        var out = attributed
        for run in attributed.runs { transform(&out, run.range, run.attributes) }
        guard String(out.characters) == String(attributed.characters) else { return self }
        // G12a review: a view's styling adds no link or image URL either.
        return ShownMarkdown(attributed: Self.inert(out), isWithheld: isWithheld)
    }

    /// No run links or loads anything, or carries an image's alternate description (G12b review).
    static func inert(_ text: AttributedString) -> AttributedString {
        var out = text
        for run in text.runs where run.link != nil || run.imageURL != nil || run.alternateDescription != nil {
            out[run.range].link = nil
            out[run.range].imageURL = nil
            out[run.range].alternateDescription = nil
        }
        return out
    }
}
