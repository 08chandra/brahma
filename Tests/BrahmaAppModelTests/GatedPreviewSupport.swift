import Foundation
@testable import BrahmaAppModel

/// Plan G3: the preview bodies a clean gate (values read, none stored) draws, for the tests that pin a body's shape.
enum Clean {
    static let gate = DisplayGate(knownValues: [])
    /// A status pane's tail (marked lines).
    static func plain(_ lines: [String]) -> [Shown] { LineGate.lines(lines, gate: gate) }
    /// A terminal or backend log (`AnsiText` lines).
    static func ansi(_ lines: [String]) -> [Shown] { LineGate.lines(lines, gate: gate, ansi: true) }
    static func smoke(_ rows: [SmokeRow]) -> [ShownSmokeRow] { rows.map { ShownRows.smoke($0, gate: gate) } }
    static func ops(_ ops: [OpenAPIOperation]) -> [ShownOpenAPIOperation] { ops.map { ShownRows.operation($0, gate: gate) } }
}
