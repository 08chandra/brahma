import Foundation

/// Plan G12b (ruling G-R11): an identifier a view can hold for identity and actions but never draw. Its text stays internal
/// to the model (`raw`); it has no `description` that returns it, so it cannot reach a `Text`.
public struct EntityID: Hashable, Sendable, Comparable {
    let raw: String
    init(_ raw: String) { self.raw = raw }
    public static func < (a: EntityID, b: EntityID) -> Bool { a.raw < b.raw }
}

extension EntityID: CustomStringConvertible {
    /// Never the raw text.
    public var description: String { "EntityID" }
}

extension EntityID: CustomReflectable {
    /// G12b review: no children, so `Mirror` and `dump` never reach the raw text either.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Plan G12b: a choice a view draws and acts on: its id (identity, the action's value) and its text as drawn.
public struct ShownChoice: Hashable, Sendable, Identifiable {
    public let id: EntityID
    public let shown: Shown
}
