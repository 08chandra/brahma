import Foundation

/// A directory for this test case under the process root (`TestScratch.swift`), removed when the case ends. Like
/// BrahmaSafetyTests, this target links no Keychain code (`BrahmaEngineClient` holds none: `NoKeychainTests` scans it), so
/// there is nothing to trap.
func tempDir() throws -> URL {
    try Scratch.dir()
}
