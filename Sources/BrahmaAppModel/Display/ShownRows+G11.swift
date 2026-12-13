import Foundation
import BrahmaCore

/// Plan G11 (D1): the file card (a file the app does not render) as drawn: the file's name and its publisher are agent- or
/// company-written, gated one line each; the kind and the size are engine text; the accessibility label is composed raw and
/// gated whole (never a join of separately gated parts).
public struct ShownFileCard: Equatable, Sendable {
    public let name: Shown
    public let kind: Shown
    public let size: Shown
    public let publishedBy: Shown
    public let accessibilityLabel: Shown

    public static func make(name: String, kind: ArtifactKind, bytes: Int64, publishedBy: String, gate: DisplayGate) -> ShownFileCard {
        let by = publishedBy.isEmpty ? "—" : publishedBy
        let label = "File \(name), \(kind.rawValue.uppercased()), \(EngineText.byteCount(bytes)), published by \(by)"
        return ShownFileCard(name: gate.line(name, max: 400), kind: .engine("\(EngineToken.artifactKind(kind))"),
                             size: .engine("\(EngineToken.byteCount(bytes))"), publishedBy: gate.line(by),
                             accessibilityLabel: gate.line(label, max: 600))
    }
}
