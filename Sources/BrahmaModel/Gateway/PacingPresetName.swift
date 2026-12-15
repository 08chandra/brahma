import Foundation
import BrahmaSafety
import BrahmaFoundation

/// The owner-wide pacing preset (`ownerSettings.pacingPreset`, `"vX1-gateway"`); `PacingPreset` (Task 15) holds the numbers.
/// `conservative` is the default for a new data home; one upgraded from before X1 is set to `standard` (Ruling 92).
public enum PacingPresetName: String, Codable, Sendable, CaseIterable {
    case conservative, standard, full
}
