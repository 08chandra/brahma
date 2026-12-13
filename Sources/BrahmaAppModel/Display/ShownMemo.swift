import Foundation
import BrahmaCore

/// Plan G (spec §9): one memo slot for one projected list, keyed by the gate's token and a hash of the raw rows. It never
/// stores a raw string: the key is `StableHash.fnv1a64` of the raw rows' description, and the value is the already-gated
/// projection. A poll that changes neither the values nor the rows re-gates nothing.
public final class ShownMemo<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var key: (fingerprint: String, raw: String)?
    private var stored: Value?

    public init() {}

    /// The value for `(fingerprint, raw)`, made by `make` when the slot holds another key.
    public func value(fingerprint: String, raw: String, make: () -> Value) -> Value {
        let hash = StableHash.fnv1a64(raw)
        if let hit: Value = lock.withLock({ key?.fingerprint == fingerprint && key?.raw == hash ? stored : nil }) { return hit }
        let made = make()
        lock.withLock {
            key = (fingerprint, hash)
            stored = made
        }
        return made
    }
}

/// G6–G9 fix round 1 (MUST 2): a per-row memo under the gate's token. Each row's projection is kept under the hash of its own
/// drawn fields (FNV-1a 64, never the raw text), so a poll that changes one row re-projects that row only; a new
/// token (the values changed) drops every slot, and slots of rows no longer listed are dropped at each call.
public final class ShownRowMemo<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var fingerprint: String?
    private var slots: [UInt64: Value] = [:]
    private var made = 0

    /// FNV-1a 64 over the UTF-8 bytes (as `StableHash.fnv1a64`, without the hex string).
    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    public init() {}

    /// Rows projected (not taken from the memo) by the last call (tests and the bench).
    public var lastMade: Int { lock.withLock { made } }

    /// The projection of each row, in order: `keys[i]` is row `i`'s drawn fields (hashed here); `make` gets the indices that
    /// missed and returns their projections in that order.
    public func values(fingerprint: String, keys: [String], make: ([Int]) -> [Value]) -> [Value] {
        let hashes = keys.map(Self.hash)
        let (known, missing): ([Value?], [Int]) = lock.withLock {
            if self.fingerprint != fingerprint { self.fingerprint = fingerprint; slots = [:] }
            var known: [Value?] = []
            known.reserveCapacity(hashes.count)
            var missing: [Int] = []
            for (i, h) in hashes.enumerated() {
                let hit = slots[h]
                known.append(hit)
                if hit == nil { missing.append(i) }
            }
            return (known, missing)
        }
        let fresh = missing.isEmpty ? [] : make(missing)
        var out = known
        for (k, i) in missing.enumerated() where k < fresh.count { out[i] = fresh[k] }
        let result = out.compactMap { $0 }
        lock.withLock {
            made = missing.count
            guard self.fingerprint == fingerprint, result.count == hashes.count else { return }
            var next: [UInt64: Value] = [:]
            next.reserveCapacity(hashes.count)
            for (i, h) in hashes.enumerated() { next[h] = result[i] }
            slots = next
        }
        return result
    }
}
