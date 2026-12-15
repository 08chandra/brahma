import Testing
import Foundation
import BrahmaCore
@testable import BrahmaAppModel

/// Plan P extra flake: the highlighter's 1 s budget per fuzz input, a wall-clock bound (process tier). The unit sibling is
/// `CodeHighlighterTests.highlighterFuzz` (the same inputs and outputs, no clock).
@Suite(.scratch, .processTier) struct CodeHighlighterTimingTests {
    @Test func highlighterFuzzWithinBudget() { CodeHighlighterTests.fuzz(budget: .seconds(1)) }
}
