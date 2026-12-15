import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 1: the port seam. The engine's default range is unchanged; a test's range allocator stays in its slice.
@Suite(.scratch) struct PortAllocatingTests {
    @Test func rangeAllocatorStaysInRange() throws {
        let ports = RangePortAllocator()
        #expect(ports.width == 10)
        #expect(SystemPortAllocator().range.contains(ports.range.lowerBound) && SystemPortAllocator().range.contains(ports.range.upperBound))
        let first = try ports.allocate(excluding: [])
        #expect(ports.range.contains(first))
        // Excluding every port but the last leaves the last (or nothing, when something else holds it right now).
        let all = Set(ports.range)
        let last = ports.range.upperBound
        if let got = try? ports.allocate(excluding: all.subtracting([last])) { #expect(got == last) }
        #expect(throws: WorkError.self) { try ports.allocate(excluding: all) }
    }

    @Test func systemAllocatorDefaultRangeUnchanged() {
        #expect(SystemPortAllocator().range == 47100...47999)
        #expect(PortAllocator.range == 47100...47999)
    }
}
