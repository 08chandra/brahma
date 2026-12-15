import Foundation

/// Plan S Task S13 (spec §6.6.1): engine text. Only literals and validated tokens can be interpolated; a `String` cannot
/// (there is no `appendInterpolation(String)` and no `TrustedToken` conformance on `String` or `Substring`), so agent-, owner-
/// or outside-written text never becomes engine text by accident. Both the literal and the interpolation's literal parts are
/// `StaticString`: `Trusted(stringLiteral:)` cannot be called with a runtime string either.
public struct Trusted: ExpressibleByStringLiteral, ExpressibleByStringInterpolation, Sendable, Equatable {
    /// The engine text. Internal: only the renderer reads it.
    let text: String

    init(engine text: String) { self.text = text }

    public init(stringLiteral value: StaticString) { text = value.description }

    public init(stringInterpolation: StringInterpolation) { text = stringInterpolation.text }

    public struct StringInterpolation: StringInterpolationProtocol {
        var text = ""

        public init(literalCapacity: Int, interpolationCount: Int) { text.reserveCapacity(literalCapacity) }

        public mutating func appendLiteral(_ s: StaticString) { text += s.description }
        public mutating func appendInterpolation(_ n: Int) { text += String(n) }
        public mutating func appendInterpolation(_ t: some TrustedToken) { text += t.trustedText }
        public mutating func appendInterpolation(_ t: Trusted) { text += t.text }
    }

    /// `parts` joined by `separator`, all engine text.
    public static func joined(_ parts: [Trusted], separator: Trusted) -> Trusted {
        Trusted(engine: parts.map(\.text).joined(separator: separator.text))
    }

    public static func + (a: Trusted, b: Trusted) -> Trusted { Trusted(engine: a.text + b.text) }

    public var isEmpty: Bool { text.isEmpty }
}

/// Values whose every possible spelling is engine-validated: item keys (3a grammar), agent handles, ref canonicals (C1b
/// grammar), enum raw values of engine enums, formatted clocks and durations. A token never holds a
/// newline, a control, a bidirectional or a zero-width character.
public protocol TrustedToken { var trustedText: String { get } }

/// An engine enum's raw value is a token: its every spelling is a case the engine declares.
extension TrustedToken where Self: RawRepresentable, Self.RawValue == String {
    public var trustedText: String { rawValue }
}

/// The spelling of one value of an engine enum by an engine function (`status.title`, `tier.label`): every spelling is
/// one the engine wrote. A spelling that would hold a hidden or line-breaking character is shown with markers.
/// S14 fix round 2: only an enum of finitely many string-backed cases (`CaseIterable`, raw `String`) has a spelling, so a
/// struct wrapping a runtime string (`AskKind`) cannot pass as one; the uses are counted by the `promptEscape` lint. The
/// compiler cannot stop a type from conforming to `CaseIterable` by hand (a struct listing `allCases` itself): the lint's
/// count, reviewed per use, is the check on that.
public struct EnumSpelling: TrustedToken, Sendable {
    public let trustedText: String
    public init<E: RawRepresentable & CaseIterable>(_ value: E, as spell: (E) -> String) where E.RawValue == String {
        trustedText = PromptText.flat(spell(value), max: 200)
    }
}

/// A token from a grammar: the value is shown only when every character matches; otherwise the token is `nil`. The patterns end in
/// `\z`, not `$`: `$` may also match before a trailing newline.
public struct GrammarToken: TrustedToken, Sendable, Equatable {
    public let trustedText: String

    /// Item keys (3a): `ACME-12`.
    public static func itemKey(_ s: String) -> GrammarToken? { matching(s, #"^[A-Z0-9]{1,8}-[0-9]{1,9}\z"#) }
    /// Agent handles (and the engine's `owner`, `system`): lowercase letters, digits, `-` and `_`, at most 64.
    public static func handle(_ s: String) -> GrammarToken? { matching(s, #"^[a-z0-9][a-z0-9_-]{0,63}\z"#) }
    /// Ref canonicals and engine refs (`A-3`, `AR-4`, `M-2`, `msg:<id>`, `F-14`, `ENG-142:src/a.swift`): no spaces, no
    /// quotes, no hidden characters, at most 512.
    public static func ref(_ s: String) -> GrammarToken? { matching(s, #"^[A-Za-z0-9][A-Za-z0-9._:/@#+=,~-]{0,511}\z"#) }
    /// Commit ids, short or full.
    public static func commit(_ s: String) -> GrammarToken? { matching(s, #"^[0-9a-f]{4,64}\z"#) }
    /// Company tool names.
    public static func toolName(_ s: String) -> GrammarToken? { matching(s, #"^[a-z][a-z0-9_]{0,63}\z"#) }
    /// One engine word: an engine enum's raw value, a number, an ISO 8601 instant. No spaces, no quotes, at most 64.
    public static func word(_ s: String) -> GrammarToken? { matching(s, #"^[A-Za-z0-9][A-Za-z0-9._:+-]{0,63}\z"#) }
    static func matching(_ s: String, _ pattern: String) -> GrammarToken? {
        s.range(of: pattern, options: .regularExpression) != nil ? GrammarToken(trustedText: s) : nil
    }
}

/// `HH:mm` of a moment in a time zone (`en_US_POSIX`).
public struct ClockText: TrustedToken, Sendable {
    public let trustedText: String
    public init(_ date: Date, _ zone: TimeZone) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "HH:mm"
        trustedText = f.string(from: date)
    }
}

/// A dollar amount, `$%.2f`.
public struct MoneyText: TrustedToken, Sendable {
    public let trustedText: String
    public init(_ usd: Double) { trustedText = String(format: "$%.2f", usd) }
}
