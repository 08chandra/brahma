import Foundation
import BrahmaCore

/// Plan G (spec §6.5): the `Shown` projections of the presentation rows a view draws. Each is top-level (`Shown<Row>`), so it
/// can't shadow `Shown`; its company-derived fields are `Shown`, built by the company's `DisplayGate`; engine fields (a count,
/// a status code, a flag) stay typed. G3 adds the preview's rows; G5–G8 add the rest.
public enum ShownRows {
    /// A backend smoke request as the pane draws it (H2): method, path and error gated as lines.
    static func smoke(_ r: SmokeRow, gate: DisplayGate) -> ShownSmokeRow {
        ShownSmokeRow(method: gate.line(r.method, max: 16), path: gate.line(r.path, max: 400), statusTitle: r.statusTitle,
                      millis: r.millis, ok: r.ok, error: r.error.flatMap { $0.isEmpty ? nil : gate.line($0, max: 400) })
    }

    /// An operation of the backend's OpenAPI copy (agent-authored, H2): method, path and summary gated as lines.
    static func operation(_ o: OpenAPIOperation, gate: DisplayGate) -> ShownOpenAPIOperation {
        ShownOpenAPIOperation(method: gate.line(o.method, max: 16), path: gate.line(o.path, max: 400),
                              summary: o.summary.flatMap { $0.isEmpty ? nil : gate.line($0, max: 400) })
    }
}

/// `SmokeRow` as drawn (Plan G3).
public struct ShownSmokeRow: Equatable, Sendable {
    public var method: Shown
    public var path: Shown
    /// The HTTP status, or "—" (engine-written).
    public var statusTitle: String
    public var millis: Int
    public var ok: Bool
    public var error: Shown?
}

/// `OpenAPIOperation` as drawn (Plan G3).
public struct ShownOpenAPIOperation: Equatable, Sendable {
    public var method: Shown
    public var path: Shown
    public var summary: Shown?
}
