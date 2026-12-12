import Foundation
import BrahmaCore

/// Plan G (spec §6.5): the `Shown` projections of the presentation rows a view draws. Each is top-level (`Shown<Row>`), so it
/// can't shadow `Shown`; its company-derived fields are `Shown`, built by the company's `DisplayGate`; engine fields (a count,
/// a status code, a flag) stay typed. G3 adds the preview's rows; G5–G8 add the rest.
public enum ShownRows {
    /// A backlog row's review flags as drawn (H5): each flag a gated line (an engine sentence that can carry an agent's path, as
    /// `gatedItemCard` already gates it), and the hover text the joined flags through one multi-line `show` (never a join of
    /// gated parts, spec §6.2).
    public static func item(_ row: ItemRow, gate: DisplayGate) -> ShownItemRow {
        ShownItemRow(reviewFlags: row.reviewFlags.map { gate.line($0, max: 400) },
                     reviewFlagsHelp: gate.show(row.reviewFlags.joined(separator: "\n")))
    }

    /// A grant ledger row as drawn (H6): the value (a domain or a path an agent asked for) and every other text cell gated as lines.
    static func grant(_ r: GrantRow, gate: DisplayGate) -> ShownGrantRow {
        ShownGrantRow(id: r.id, number: r.number, ref: gate.line(r.ref), kind: gate.line(r.kind), value: gate.line(r.value, max: 400),
                      scopeText: gate.line(r.scopeText), expiresText: gate.line(r.expiresText), approvedBy: gate.line(r.approvedBy),
                      uses: gate.line(r.uses), lastUsed: gate.line(r.lastUsed), isActive: r.isActive)
    }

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

/// `ItemRow`'s review flags as drawn (Plan G5).
public struct ShownItemRow: Equatable, Sendable {
    public var reviewFlags: [Shown]
    public var reviewFlagsHelp: Shown
}

/// `GrantRow` as drawn (Plan G5): its cells gated; the number and the active flag are the engine's.
public struct ShownGrantRow: Equatable, Identifiable, Sendable {
    public var id: String
    public var number: Int
    public var ref: Shown
    public var kind: Shown
    public var value: Shown
    public var scopeText: Shown
    public var expiresText: Shown
    public var approvedBy: Shown
    public var uses: Shown
    public var lastUsed: Shown
    public var isActive: Bool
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
