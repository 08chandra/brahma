import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X6a Global Constraints: `Sources/BrahmaCore/Measure` never fails open: no `try?`, no `?? true` / `?? false`, no empty
/// `catch`. (Plan S's `SafetyLintTests.failOpen` scope is not on this tree; Ruling X6a-R1.)
@Suite(.scratch) struct MeasureLintTests {
    @Test func measureNeverFailsOpen() throws {
        let files = try EngineGitGuardTests.sources(under: "Sources/BrahmaCore/Measure")
        #expect(!files.isEmpty)
        let patterns = [#"try\?"#, #"\?\?\s*true\b"#, #"\?\?\s*false\b"#, #"catch\s*\{\s*\}"#]
        for file in files {
            for pattern in patterns {
                #expect(file.text.range(of: pattern, options: .regularExpression) == nil, "\(file.path): \(pattern)")
            }
        }
    }
}
