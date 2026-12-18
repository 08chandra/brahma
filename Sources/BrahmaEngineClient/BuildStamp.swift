import Foundation

/// Which build a process is (Plan R Task 14). No `current`: each executable builds its own from its generated `BuildInfo`
/// and passes it in (`EngineClient(paths:role:build:)`, the service's init). A plain `swift build` says `"dev"`, and two
/// `"dev"` builds never report a mismatch; `make-app.sh` stamps `<build number>.<git describe --always --dirty>`, the build
/// number being the commit count (`git rev-list --count HEAD`), so two stamped builds can be ordered (ruling 22; review B4).
public struct BuildStamp: Codable, Equatable, Hashable, Sendable {
    public let version: String
    public let build: String

    public init(version: String, build: String) {
        self.version = version
        self.build = build
    }

    /// The build of an unstamped (plain `swift build`) executable.
    public static let devBuild = "dev"

    /// Whether `self` (the engine's) and `other` (the client's) differ enough to answer `buildMismatch`: never between two
    /// unstamped builds, which only the protocol version separates.
    public func mismatches(_ other: BuildStamp) -> Bool {
        if build == Self.devBuild && other.build == Self.devBuild { return false }
        return self != other
    }

    /// The build number of a stamped build (`<n>.<describe>`), or nil (`dev`, an older stamp without one).
    public var number: Int? {
        guard let dot = build.firstIndex(of: "."), dot != build.startIndex else { return nil }
        let digits = build[..<dot]
        guard digits.allSatisfy(\.isASCIIDigit) else { return nil }
        return Int(digits)
    }

    /// `version`'s numeric parts (`0.2.0` → [0, 2, 0]; a pre-release suffix after `-` is dropped), or nil when it is not one.
    var versionParts: [Int]? {
        let core = version.split(separator: "-", maxSplits: 1).first.map(String.init) ?? version
        let parts = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }
    }

    /// How `self` orders against `other` (review B4): the same build is `.orderedSame`; otherwise by version (numerically),
    /// then by build number. Nil when it cannot be told (a `dev` build against a stamped one, a stamp without a number, the
    /// same number with another describe): never guessed.
    public func order(against other: BuildStamp) -> ComparisonResult? {
        if !mismatches(other) { return .orderedSame }
        guard let mine = versionParts, let theirs = other.versionParts else { return nil }
        let width = max(mine.count, theirs.count)
        for i in 0..<width {
            let a = i < mine.count ? mine[i] : 0, b = i < theirs.count ? theirs[i] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        if build == other.build { return .orderedSame }   // the same build under two spellings of one version
        guard let a = number, let b = other.number, a != b else { return nil }
        return a < b ? .orderedAscending : .orderedDescending
    }

    /// Whether `self` (the engine's) is an older build than `other` (the app's): only then is it asked to restart on the app's.
    public func isOlder(than other: BuildStamp) -> Bool { order(against: other) == .orderedAscending }

    /// Whether `self` is a newer build than `other`.
    public func isNewer(than other: BuildStamp) -> Bool { order(against: other) == .orderedDescending }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
