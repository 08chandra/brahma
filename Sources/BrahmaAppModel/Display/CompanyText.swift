import Foundation
import BrahmaCore

/// Plan G12b (ruling G-R11): company text a view can hold, compose with engine literals and test for emptiness, but draw only
/// through a gate (`DisplayGate.line(_:max:)`, `show(_:)`). Its text stays internal to the model (`raw`); it has no
/// `description` that returns it, no `String` conversion and no literal initializer, so it cannot reach a `Text` or be
/// confused with engine wording. Composition (`"DENY " + card.gatedRef`) happens before the gate, so the whole is gated, never
/// a join of separately gated parts.
public struct CompanyText: Hashable, Sendable {
    let raw: String
    init(_ raw: String) { self.raw = raw }

    public var isEmpty: Bool { raw.isEmpty }

    /// Upper-cased before the gate (a case change after the gate is a change the gate did not see).
    public func uppercased() -> CompanyText { CompanyText(raw.uppercased()) }

    public static func + (a: CompanyText, b: CompanyText) -> CompanyText { CompanyText(a.raw + b.raw) }
    public static func + (a: StaticString, b: CompanyText) -> CompanyText { CompanyText(a.description + b.raw) }
    public static func + (a: CompanyText, b: StaticString) -> CompanyText { CompanyText(a.raw + b.description) }
}

extension Array where Element == CompanyText {
    /// The texts joined by an engine separator (gated whole when drawn).
    public func joined(separator: StaticString) -> CompanyText { CompanyText(map(\.raw).joined(separator: separator.description)) }
}

extension CompanyText: CustomStringConvertible {
    /// Never the raw text.
    public var description: String { "CompanyText" }
}

extension CompanyText: CustomReflectable {
    /// No children, so `Mirror` and `dump` never reach the raw text either.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension DisplayGate {
    /// `line(_:max:)` of a held company text.
    public func line(_ text: CompanyText, max: Int = SafeTitle.max) -> Shown { line(text.raw, max: max) }
    /// `show(_:multiline:)` of a held company text.
    public func show(_ text: CompanyText, multiline: Bool = true) -> Shown { show(text.raw, multiline: multiline) }
    /// `exact(_:max:)` of a held company text (the pasteboard).
    public func exact(_ text: CompanyText, max: Int) -> Shown { exact(text.raw, max: max) }
    /// Whether a held company text holds a stored value (a read-only decision, spec §6.5).
    public func holds(_ text: CompanyText) -> Bool { holds(text.raw) }
}

extension DefaultStringInterpolation {
    /// A `CompanyText` is never interpolated into a `String` (it would draw its placeholder description, or tempt a raw read):
    /// compose it with `+` and draw it through a gate.
    @available(*, unavailable, message: "compose CompanyText with + and draw it through a DisplayGate")
    public mutating func appendInterpolation(_ text: CompanyText) {}
}
