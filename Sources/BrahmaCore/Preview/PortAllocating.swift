import Foundation

/// Where a `{port}` preview's port comes from (Plan P Task 1): the engine's `SystemPortAllocator` over
/// `PortAllocator.range`; a test gives its own narrow range, so two test processes (two worktrees) never race for one port.
public protocol PortAllocating: Sendable {
    /// A port not in `excluding` that `bind(127.0.0.1)` (and `[::1]` where there is IPv6) accepts right now.
    func allocate(excluding: Set<Int>) throws -> Int
}

/// The engine's allocator: the first free port of `range` (`47100...47999` by default), as `PortAllocator.allocate` always did.
public struct SystemPortAllocator: PortAllocating {
    public var range: ClosedRange<Int>

    public init(range: ClosedRange<Int> = PortAllocator.range) { self.range = range }

    public func allocate(excluding: Set<Int>) throws -> Int {
        for port in range where !excluding.contains(port) && PortAllocator.isFree(port) { return port }
        throw WorkError.conflict("no free preview port in \(range.lowerBound)…\(range.upperBound)")
    }
}
