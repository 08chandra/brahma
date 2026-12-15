import Foundation
import GRDB
import BrahmaSafety
import BrahmaFoundation

/// How much the owner wants to be asked.
public enum AutonomyPreset: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case everything, important, auto

    public var title: String {
        switch self {
        case .everything: "Ask me everything"
        case .important: "Ask me what matters"
        case .auto: "Auto"
        }
    }
}
