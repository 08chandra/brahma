import Foundation

/// Keeps what was built from the stored secrets until their version changes, and a held result (a secret could not be read) for a
/// few seconds only: a brief vault failure ends by itself, and a long run still reads the vault at most once per `interval`.
public struct HeldRetry<Built> {
    public static var interval: TimeInterval { 5 }
    private var kept: (version: String, built: Built)?
    private var held: (version: String, at: TimeInterval, built: Built)?

    public init() {}

    /// `now`: seconds on a clock that never goes back. `build` reads the vault and says whether its result is held.
    public mutating func get(version: String, now: TimeInterval, build: () -> (built: Built, held: Bool)) -> Built {
        if let kept, kept.version == version { return kept.built }
        if let held, held.version == version, now - held.at < Self.interval { return held.built }
        let (built, isHeld) = build()
        if isHeld { held = (version, now, built); kept = nil } else { kept = (version, built); held = nil }
        return built
    }
}
