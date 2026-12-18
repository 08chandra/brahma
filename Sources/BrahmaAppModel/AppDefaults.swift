import Foundation
import BrahmaCore

/// Final-wave item 20 (FW-B2): the smoke, UI-snapshot and map demo/bench runs never write the owner's real `dev.brahma.app`
/// defaults. Everything the app keeps in `UserDefaults` (preview navigation, the CHANGES layout, drop choices, the map's
/// settings) and everything AppKit keeps there for it (window frames, split-view sizes) goes to the process's standard
/// domain, which is its bundle identifier. So a harness run runs a copy of the app under a throwaway identifier
/// (`dev.brahma.harness.<random>`, `scripts/harness-app.sh`), whose domain the script removes afterwards; a harness launch
/// of the owner's own bundle is refused before any window opens (`AppDelegate`).
public enum AppDefaults {
    /// The owner's app: its bundle identifier, and so its defaults domain.
    public static let ownerDomain = "dev.brahma.app"
    /// The bundle identifiers (and defaults domains) of harness copies.
    public static let harnessPrefix = "dev.brahma.harness."

    /// A launch for the scripts, not for the owner: `--smoke-test`, `--ui-snapshot`, `--map-demo`, `--map-bench`.
    public static func isHarness(_ options: LaunchOptions) -> Bool {
        options.smokeTest || options.snapshotPath != nil || options.mapDemo || options.mapBench != nil
    }

    /// What the app's own keys are kept in: `UserDefaults.standard` for the owner's app; a harness launch sets a
    /// `MemoryDefaults` (fix-check after the SVC-9 review) before any window, store or model exists, so its keys are never
    /// written anywhere. Set once, at launch, on the main thread (`AppDelegate.init`); read by every default argument below.
    nonisolated(unsafe) public static var store: any DefaultsStore = UserDefaults.standard

    public enum Decision: Equatable, Sendable {
        /// Use the standard defaults (the owner's app, or a harness copy whose domain is its own).
        case standard
        /// A harness launch of a bundle whose defaults are not a harness copy's: nothing runs.
        case refuse(String)
    }

    /// The owner's launch uses the standard defaults; a harness launch only under a harness copy's bundle identifier.
    public static func decide(options: LaunchOptions, bundleIdentifier: String?) -> Decision {
        guard isHarness(options) else { return .standard }
        guard let id = bundleIdentifier, PathBytes.hasPrefix(id, harnessPrefix), id.utf8.count > harnessPrefix.utf8.count else {
            return .refuse("a smoke, snapshot or map-demo run would write the defaults of \(bundleIdentifier ?? "an unidentified app") "
                           + "(the owner's are \(ownerDomain)); run it through the scripts (scripts/harness-app.sh), which launch a copy "
                           + "under a throwaway \(harnessPrefix)<id> identifier")
        }
        return .standard
    }
}

/// What the app keeps in defaults goes through this (review C): `UserDefaults` in the app, `MemoryDefaults` in tests and the
/// map bench, so no test or bench run makes a defaults domain (no cfprefsd, no plist in `~/Library/Preferences`).
public protocol DefaultsStore: AnyObject, Sendable {
    func data(forKey key: String) -> Data?
    func string(forKey key: String) -> String?
    func bool(forKey key: String) -> Bool
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: DefaultsStore {}

/// Defaults held in memory only, for one use (tests, the map bench): nothing is written anywhere.
public final class MemoryDefaults: DefaultsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    public init() {}

    public func data(forKey key: String) -> Data? { lock.withLock { values[key] as? Data } }
    /// A string, or a number's text (as `UserDefaults` answers).
    public func string(forKey key: String) -> String? {
        lock.withLock {
            switch values[key] {
            case let s as String: s
            case let n as NSNumber: n.stringValue
            default: nil
            }
        }
    }
    /// Coerced as `UserDefaults.bool(forKey:)` does: a number is true when non-zero; a string is true for "YES" or "true"
    /// (any case) or a non-zero number; anything else (or nothing) is false.
    public func bool(forKey key: String) -> Bool { lock.withLock { Self.coerceBool(values[key]) } }
    public func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }

    static func coerceBool(_ value: Any?) -> Bool {
        switch value {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespaces).lowercased()
            if t == "yes" || t == "true" { return true }
            return (Double(t) ?? 0) != 0
        default: return false
        }
    }
}
