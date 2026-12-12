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
    /// Plan G3 (spec §6.6.1): the lines of every multi-line value (a PEM block), each a value of its own, so a log line that
    /// carries one piece of it is known (`holdsValuePart`); nil when built from a bare `TextGate` or no value spans lines.
    let partsGate: GlobalSearch.TextGate?

    public static let unread = DisplayGate(fingerprint: "unread", gate: nil, maxFormBytes: nil)

    private init(fingerprint: String, gate: GlobalSearch.TextGate?, maxFormBytes: Int?, partsGate: GlobalSearch.TextGate? = nil) {
        self.fingerprint = fingerprint
        self.gate = gate
        self.maxFormBytes = maxFormBytes
        self.partsGate = partsGate
    }

    /// A gate over `textGate` (nil: `unread`).
    public init(textGate: GlobalSearch.TextGate?) {
        guard let textGate else { self = .unread; return }
        self.init(fingerprint: Self.nextToken(), gate: textGate, maxFormBytes: nil)
    }

    /// A one-off wrapper over a Plan C gate for a single gating call (no token is drawn from the counter; never stored or
    /// memoized on).
    static func transient(_ textGate: GlobalSearch.TextGate?) -> DisplayGate {
        textGate.map { DisplayGate(fingerprint: "transient", gate: $0, maxFormBytes: nil) } ?? .unread
    }

    /// A gate over `knownValues` (`Store.knownSecretValues`), with the stream overlap known.
    public init(knownValues: [(name: String, value: String)]) {
        let forms = knownValues.flatMap { v -> [(name: String, value: String)] in
            [v.value, v.value.precomposedStringWithCompatibilityMapping,
             GlobalSearch.TextGate.display(v.value, inert: false), GlobalSearch.TextGate.display(v.value, inert: true)]
                .map { (v.name, $0) }
        }
        let longest = EncodedForms.expand(forms).map { $0.value.utf8.count }.max() ?? 0
        let parts = knownValues.flatMap { v in
            v.value.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }).count < 2 ? [] :
                v.value.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" })
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= Self.minPartLength }.map { (name: v.name, value: $0) }
        }
        self.init(fingerprint: Self.nextToken(), gate: GlobalSearch.TextGate(knownValues: knownValues), maxFormBytes: longest,
                  partsGate: parts.isEmpty ? nil : GlobalSearch.TextGate(knownValues: parts))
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
        guard let gate, !gate.holdsSecret(raw) else { return .withheld }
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
        guard let gate, let cut = gate.final(raw, max: max) else { return .withheldLine }
        return Shown(text: InvisibleMarkers.marked(cut), isWithheld: false)
    }

    /// A log or terminal tail, line by line (spec §6.6.1; `LineGate`): each line holding a value is `withheldLine`; a value split
    /// across lines (a PEM block) withholds the whole tail as `[.withheld]`.
    public func lines(_ raw: [String]) -> [Shown] { LineGate.lines(raw, gate: self) }

    /// Plan G3: one line `AnsiText` will parse (a demo's output, a backend's log). Withheld when its bytes or the text the parser
    /// draws from them (escape sequences dropped, a `\r` overwrite applied) hold a value. A kept line's C0 controls (ESC, CR)
    /// are left for the parser; every other hidden or bidi character is marked.
    public func terminalLine(_ raw: String) -> Shown {
        guard let gate, !gate.holdsSecret(raw), !gate.holdsSecret(LineGate.rendered(raw)) else { return .withheldLine }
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

    /// A line of a multi-line value shorter than this is not looked for on its own (a blank or a one-word line).
    static let minPartLength = 4

    /// Plan G3: whether `line` carries one line of a multi-line stored value (true when the values are not read). A tail whose
    /// whole text holds a value and whose kept lines carry such a piece is withheld whole (`LineGate`).
    func holdsValuePart(_ line: String) -> Bool {
        guard gate != nil else { return true }
        return partsGate?.holdsSecret(line) ?? false
    }

    /// Whether `raw` holds a stored value; true when the values are not read (fail closed). For read-only decisions
    /// (FW-B6-2/3b), on the raw field.
    public func holds(_ raw: String) -> Bool {
        guard let gate else { return true }
        return gate.holdsSecret(raw)
    }

    /// The text for the redacted editor (spec §6.7). G10 implements it; until then it is nil (fail closed: no editor opens).
    public func redacted(_ raw: String) -> RedactedDraft? { nil }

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

/// Plan G (spec §6.7): a text opened in a redacted editor. G10 fills this in.
public struct RedactedDraft: Sendable, Equatable {
    /// `gate.redacted(raw)`, checked to hold no value.
    public let text: String
    /// The `[redacted NAME]` spans, in order.
    public let placeholders: [String]

    /// The `[redacted …]` placeholders still in `edited` (`\[redacted [^\]]+\]`, `ContentScan.swift:137`).
    public static func remaining(in edited: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\[redacted [^\]]+\]"#) else { return [] }
        let ns = edited as NSString
        return regex.matches(in: edited, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
}
