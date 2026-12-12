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
