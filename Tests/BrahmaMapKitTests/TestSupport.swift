import Foundation
import BrahmaKeychain
@testable import BrahmaSafety

/// Any Keychain call in this process crashes instead of prompting the owner (see the BrahmaCoreTests twin).
let keychainTrapArmed: Bool = {
    if ProcessInfo.processInfo.environment["BRAHMA_LIVE_KEYCHAIN"] == "1" { return false }
    KeychainAccessLog.forbid()
    return true
}()

/// Ruling S-c1 (the BrahmaAppModelTests twin): the engine's tools refuse until the process installed them; the map tests that
/// make a live company (its workspace runs engine git) get one install, from the process's PATH with no forbidden roots.
let toolPathsInstalled: Bool = {
    ToolPaths.installProcessWide(forbiddenRoots: [])
    return true
}()

/// A directory for this test case under the process root (`TestScratch.swift`), removed when the case ends.
func tempDir() throws -> URL {
    _ = keychainTrapArmed
    _ = toolPathsInstalled
    return try Scratch.dir()
}
