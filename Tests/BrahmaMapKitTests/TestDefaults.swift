import Foundation
import BrahmaAppModel

/// C6 M13 / item 20 (FW-B2), review C: defaults for one use, in memory (`MemoryDefaults`): never the standard defaults, never a
/// `UserDefaults` suite (cfprefsd saved emptied suites as plists in `~/Library/Preferences`, and a killed run left them all).
enum TestDefaults {
    static func make(_ prefix: String) -> MemoryDefaults { MemoryDefaults() }
}
