import Foundation
import BrahmaCore

/// Plan G (spec §6.2): engine wording a view may draw without a gate. Its interpolations accept only numbers, formatted dates
/// and `EngineToken`s; there is **no** `String` and **no** `Shown` interpolation. Text mixing engine words and company text is
/// composed as a `String` and gated whole (`DisplayGate.show`/`line`), never assembled from separately gated parts.
public struct EngineText: Sendable, Hashable, ExpressibleByStringInterpolation {
    public let string: String

    /// A byte count as drawn (`ByteCountFormatter`, `.file`, numeric only).
    static func byteCount(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: bytes)
    }

    public init(stringLiteral value: StaticString) { string = value.description }

    public init(stringInterpolation: StringInterpolation) { string = stringInterpolation.out }

    public struct StringInterpolation: StringInterpolationProtocol {
        /// G fix round 1 (S2): written only by the interpolation's own appends (no caller can put a `String` in it).
        fileprivate(set) var out = ""
        public init(literalCapacity: Int, interpolationCount: Int) { out.reserveCapacity(literalCapacity) }
        public mutating func appendLiteral(_ literal: StaticString) { out += literal.description }
        public mutating func appendInterpolation(_ n: Int) { out += String(n) }
        public mutating func appendInterpolation(_ d: Double) { out += String(d) }
        public mutating func appendInterpolation(_ d: Double, format: FloatingPointFormatStyle<Double>) { out += d.formatted(format) }
        public mutating func appendInterpolation(_ date: Date, format: Date.FormatStyle) { out += date.formatted(format) }
        public mutating func appendInterpolation(_ token: EngineToken) { out += token.text }
        /// Plan G6: a date in a fixed engine pattern (a literal, `en_US_POSIX`) in the owner's time zone (`TimeText`'s shape).
        public mutating func appendInterpolation(_ date: Date, pattern: StaticString, timeZone: TimeZone) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = pattern.description
            out += f.string(from: date)
        }
    }
}

/// The engine's own words an `EngineText` may carry (a closed set: adding a case needs a reviewer's sign-off, spec §10 R3).
/// No case carries a `String`.
public enum EngineToken: Sendable, Hashable {
    case state(AgentState)
    case itemStatus(WorkItemStatus)
    case askKind(AskKind)
    case activityKind(ActivityKind)
    /// A ref made of an engine prefix and an engine-assigned number: `R-12`, `AR-3`, `mem:5`.
    case ref(prefix: EngineRefPrefix, number: Int)
    /// Plan G11: an artifact kind, upper case (`CAD`, `IMAGE`): the engine's closed `ArtifactKind`, no company text.
    case artifactKind(ArtifactKind)
    /// Plan G11: a byte count as the file system formats it (`ByteCountFormatter`, `.file`, always numeric).
    case byteCount(Int64)
    /// G12a review: a plan tier's name (`Pro`, `Max 5x`, `Max 20x`).
    case planTier(PlanTier)

    public var text: String {
        switch self {
        case .state(let s): s.rawValue
        case .itemStatus(let s): s.rawValue
        // `AskKind.title` falls back to the raw value for a kind the engine does not know: only the engine's own kinds draw
        // their title here.
        // Plan O Task O13: `next` ("Next task") is reserved, so it is in the list.
        case .askKind(let k): (AskKind.reserved + AskKind.gates + [.other, .info, .engineAlert, .boost, .next]).contains(k) ? k.title : "ask"
        case .activityKind(let k): k.rawValue
        case .ref(let prefix, let number): prefix == .mem ? "mem:\(number)" : "\(prefix.rawValue)-\(number)"
        case .artifactKind(let kind): kind.rawValue.uppercased()
        case .byteCount(let bytes): EngineText.byteCount(bytes)
        case .planTier(let tier): PlanTierText.name(tier)
        }
    }
}

public enum EngineRefPrefix: String, Sendable, Hashable, CaseIterable {
    case R, AR, G, F, A, mem
}
