import Foundation

/// Ruling G-R8 (owner-approved via the controller, 2026-12-12): `TextGate.mayHold` in one pass. An Aho–Corasick automaton
/// over the needles' UTF-16 code units, built once per gate, answers "does `s` contain any needle?" exactly as a literal
/// `NSString.range(of:options: .literal)` per needle does (code-unit equality; an empty needle never matches), in one pass
/// over `s` however many needles there are. `TextGateMayHoldTests` pins the equivalence on fuzzed inputs.
struct NeedleSet: Sendable {
    /// Root transitions, one per code unit (the common case: most text never leaves the root for long).
    private let root: [Int32]
    /// Transitions below the root: `node << 16 | unit` → child.
    private let next: [UInt64: Int32]
    /// Failure links.
    private let fail: [Int32]
    /// Whether a needle ends at the node or at any node on its failure chain.
    private let terminal: [Bool]
    let isEmpty: Bool

    init(_ needles: [String]) { self.init(units: needles.map { Array($0.utf16) }) }

    /// Needles matched on bytes (`matches(bytes:)`).
    init(bytes needles: [[UInt8]]) { self.init(units: needles.map { $0.map(UInt16.init) }) }

    private init(units needles: [[UInt16]]) {
        var root = [Int32](repeating: 0, count: 1 << 16)
        var next: [UInt64: Int32] = [:]
        var terminal: [Bool] = [false]
        var children: [[(UInt16, Int32)]] = [[]]
        var any = false
        for units in needles {
            guard !units.isEmpty else { continue }
            any = true
            var node: Int32 = 0
            for u in units {
                let child: Int32?
                if node == 0 { child = root[Int(u)] == 0 ? nil : root[Int(u)] }
                else { child = next[UInt64(node) << 16 | UInt64(u)] }
                if let child { node = child; continue }
                let made = Int32(terminal.count)
                terminal.append(false)
                children.append([])
                children[Int(node)].append((u, made))
                if node == 0 { root[Int(u)] = made } else { next[UInt64(node) << 16 | UInt64(u)] = made }
                node = made
            }
            terminal[Int(node)] = true
        }
        // Breadth first: each node's failure link is the longest proper suffix of its path that is a path from the root.
        var fail = [Int32](repeating: 0, count: terminal.count)
        var queue: [Int32] = children[0].map(\.1)
        var head = 0
        while head < queue.count {
            let node = queue[head]
            head += 1
            for (u, child) in children[Int(node)] {
                var f = fail[Int(node)]
                var target: Int32 = 0
                while true {
                    let step: Int32? = f == 0 ? (root[Int(u)] == 0 ? nil : root[Int(u)]) : next[UInt64(f) << 16 | UInt64(u)]
                    if let step, step != child { target = step; break }
                    if f == 0 { break }
                    f = fail[Int(f)]
                }
                fail[Int(child)] = target
                if terminal[Int(target)] { terminal[Int(child)] = true }
                queue.append(child)
            }
        }
        self.root = root
        self.next = next
        self.fail = fail
        self.terminal = terminal
        self.isEmpty = !any
    }

    /// Whether `s` contains any needle (UTF-16 code units, literally).
    func matches(_ s: String) -> Bool { matches(units: s.utf16) }

    /// Whether `bytes` contain any needle of a set made with `init(bytes:)`.
    func matches(bytes: [UInt8]) -> Bool { matches(units: bytes.lazy.map(UInt16.init)) }

    private func matches(units: some Sequence<UInt16>) -> Bool {
        guard !isEmpty else { return false }
        var node: Int32 = 0
        for u in units {
            while true {
                if node == 0 { node = root[Int(u)]; break }
                if let step = next[UInt64(node) << 16 | UInt64(u)] { node = step; break }
                node = fail[Int(node)]
            }
            if terminal[Int(node)] { return true }
        }
        return false
    }
}
