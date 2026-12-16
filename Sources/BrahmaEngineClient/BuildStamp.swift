import Foundation

/// Which build a process is (Plan R Task 14). No `current`: each executable builds its own from its generated `BuildInfo`
/// and passes it in (`EngineClient(paths:role:build:)`, the service's init). A plain `swift build` says `"dev"`, and two
/// `"dev"` builds never report a mismatch; `make-app.sh` stamps `git describe --always --dirty` (ruling 22).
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
}
