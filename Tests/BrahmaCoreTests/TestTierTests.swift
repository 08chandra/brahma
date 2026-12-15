import Testing
import Foundation

/// Plan P review fix (controller ruling): a plain `swift test` (BRAHMA_TEST_TIER unset) runs every tier but live, so every
/// security test in the process tier runs by default; the fast unit-only run is opt-in (`scripts/test.sh unit`).
@Suite(.scratch) struct TestTierTests {
    @Test func unsetMeansAllTiers() {
        #expect(TestTier.runsProcess(nil))
        #expect(TestTier.runsProcess(""))
        #expect(TestTier.runsProcess("all"))
        #expect(TestTier.runsProcess("process"))
        #expect(!TestTier.runsProcess("unit"))
    }

    @Test func thisProcessFollowsTheEnvironment() {
        let value = ProcessInfo.processInfo.environment["BRAHMA_TEST_TIER"]
        #expect(TestTier.process == TestTier.runsProcess(value))
    }
}
