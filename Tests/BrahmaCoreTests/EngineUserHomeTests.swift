import Testing
import Foundation
import BrahmaTestSupport
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Whose home the engine protects and plants its canary in (`EngineUserHome`). The account home here is always a stand-in
/// folder; no engine is started on the owner's data home. The runs under a real sandbox are `EngineUserHomeProcessTests`.
@Suite(.scratch) struct EngineUserHomeTests {
    /// A stand-in account home with its default data home, and another home as the variable would name it.
    struct Homes {
        let root: URL, account: URL, named: URL
        var dataHome: URL { BrahmaPaths.defaultHome(of: account) }
        var decided: EngineUserHome { EngineUserHome(account: account, named: named) }
        func paths(_ home: URL) -> BrahmaPaths { BrahmaPaths(home: home, workspaces: root.appending(path: "ws")) }

        init(dataHomeExists: Bool = true) throws {
            root = try tempDir()
            account = root.appending(path: "account"); named = root.appending(path: "named")
            for dir in [account, named] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
            if dataHomeExists { try FileManager.default.createDirectory(at: dataHome, withIntermediateDirectories: true) }
        }
    }

    /// With the default data home the variable is ignored, however that data home is spelled and whether or not it exists.
    @Test(arguments: [true, false]) func defaultDataHomeIgnoresTheVariable(exists: Bool) throws {
        let h = try Homes(dataHomeExists: exists)
        let link = h.root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: h.account)
        let spellings = [h.dataHome, BrahmaPaths.defaultHome(of: link), URL(fileURLWithPath: h.dataHome.path.uppercased()),
                         URL(fileURLWithPath: h.account.path + "/../account/Library/Application Support/Brahma/")]
        for home in spellings {
            #expect(try h.decided.home(dataHome: home) == h.account, "\(home.path)")
            #expect(SandboxEnvironment.engine(paths: h.paths(home), home: h.decided).userHome == h.account, "\(home.path)")
            #expect(Orchestrator.checkBaseline(store: try Store.inMemory(), paths: h.paths(home), home: h.decided).userHome
                == h.account.resolvedForSandbox, "\(home.path)")
        }
    }

    @Test func anotherDataHomeFollowsTheVariable() throws {
        let h = try Homes()
        for home in [h.root.appending(path: "data"), h.dataHome.appending(path: "inner"), BrahmaPaths.defaultHome(of: h.named)] {
            #expect(try h.decided.home(dataHome: home) == h.named, "\(home.path)")
            #expect(SandboxEnvironment.engine(paths: h.paths(home), home: h.decided).userHome == h.named, "\(home.path)")
        }
    }

    /// The baseline protects the places of both homes, whichever the data home; with one home it is the kernel's, unchanged.
    @Test func baselineProtectsBothHomes() throws {
        let h = try Homes()
        for home in [h.dataHome, h.root.appending(path: "data")] {
            let b = Orchestrator.checkBaseline(store: try Store.inMemory(), paths: h.paths(home), home: h.decided)
            #expect(b.problem == nil)
            let protected = Set(b.protected.map(\.path))
            for place in [h.account, h.named].flatMap({ ProtectedPaths.defaults(userHome: $0) }) {
                #expect(protected.contains(place.path) && protected.contains(place.resolvedForSandbox.path), "\(place.path)")
            }
            // Never fewer than before: every path of the kernel's own baseline, and its home as a whole.
            let before = SandboxBaseline.current(paths: h.paths(home), otherWorkspaces: [], backupTargets: [])
            #expect(Set(before.protected.map(\.path)).isSubset(of: protected))
        }
        let b = h.decided.baseline(paths: h.paths(h.dataHome))
        let before = SandboxBaseline.current(paths: h.paths(h.dataHome), otherWorkspaces: [], backupTargets: [])
        #expect(b.engineHomes.contains(before.userHome), "the home Foundation names stays unreadable")
        let one = FileManager.default.homeDirectoryForCurrentUser   // raw-temp-api: a path to compare, nothing is read
        #expect(EngineUserHome(account: one, named: one).baseline(paths: h.paths(h.dataHome)) == before)
    }

    /// A canary pass recorded by an engine with a home of its own lies in its own data home's database: the default data home
    /// has none, and an engine there looks at the account's home.
    @Test func aPassUnderAnotherHomeDoesNotCountForTheDefaultDataHome() throws {
        let h = try Homes()
        let other = h.paths(h.root.appending(path: "data")), standard = h.paths(h.dataHome)
        let key = SandboxCanaryKey(fingerprint: "f", shape: "s", osVersion: "o", macOSBuild: "b")
        try FileManager.default.createDirectory(at: other.home, withIntermediateDirectories: true)
        let there = try Store(path: other.database.path, migrations: .apply), here = try Store(path: standard.database.path, migrations: .apply)
        #expect(SandboxEnvironment.engine(paths: other, home: h.decided).userHome == h.named)
        try there.recordCanary(key, cliKey: "c", detail: "passed")
        #expect(try there.sandboxVerified(key))
        #expect(try !here.sandboxVerified(key))
        #expect(SandboxEnvironment.engine(paths: standard, home: h.decided).userHome == h.account)
    }

    /// An account home that cannot be read: the engine does not start, nothing is planted, and the variable's home is not used.
    @Test func unreadableAccountRefusesToStart() async throws {
        let h = try Homes()
        let unknown = EngineUserHome(account: nil, named: h.named)
        for home in [h.dataHome, h.root.appending(path: "data")] {
            let paths = h.paths(home)
            #expect(throws: DataHomeError.self) { try unknown.home(dataHome: home) }
            let env = SandboxEnvironment.engine(paths: paths, home: unknown)
            #expect(env.problem?.contains("could not be read") == true && env.userHome != h.named)
            let store = try Store.inMemory()
            #expect(Orchestrator.checkBaseline(store: store, paths: paths, home: unknown).problem?.contains("could not be read") == true)
            let engine = Orchestrator(store: store, runner: FakeTurnRunner(), paths: paths, mcpExecutable: "/x/brahma", sandboxEnvironment: env)
            await #expect(throws: DataHomeError.self) { try await engine.start() }
            #expect(throws: DataHomeError.self) {
                try SandboxCanary.prepare(paths: paths, environment: env, hookExecutable: "/usr/local/bin/brahma")
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: h.named.path).isEmpty)
    }
}

/// Every engine, CLI, app and doctor path that runs a sandboxed command takes its baseline from `Orchestrator.checkBaseline`:
/// `SandboxBaseline.current` and `.owner` take the home Foundation names. A new direct caller in `Sources` fails here; what is
/// left is listed by its exact text.
@Suite(.scratch) struct SandboxBaselineSourceTests {
    static let direct = #"SandboxBaseline\s*\.\s*(current|owner)\b|\.\s*owner\s*\(\s*\)|\bcurrent\s*\(\s*(engineHomes?|paths)\s*:|\b(live|home)\s*\.\s*baseline\s*\("#

    static let allowed: [String: [String]] = [
        // The kernel's own definitions, and the baseline a runner with none of its own shows (it runs nothing).
        "Sources/BrahmaSafety/Sandbox/SandboxedRunner.swift": [
            "public static func current(engineHome: URL, otherWorkspaces: [URL], backupTargets: [URL]) -> SandboxBaseline {",
            "private static func current(engineHomes: [URL], otherWorkspaces: [URL], backupTargets: [URL]) -> SandboxBaseline {",
            "current(engineHomes: [engineHome], otherWorkspaces: otherWorkspaces, backupTargets: backupTargets)",
            "current(engineHomes: [], otherWorkspaces: [], backupTargets: [])",
            "public func policyBaseline() -> SandboxBaseline { SandboxBaseline.owner() }",
        ],
        // The bridge the next one calls.
        "Sources/BrahmaCore/Sandbox/SandboxScope.swift": [
            "public static func current(paths: BrahmaPaths, otherWorkspaces: [URL], backupTargets: [URL]) -> SandboxBaseline {",
            "current(engineHome: paths.home, otherWorkspaces: otherWorkspaces, backupTargets: backupTargets)",
        ],
        // Where the home is decided.
        "Sources/BrahmaCore/Sandbox/EngineUserHome.swift": [
            "var b = SandboxBaseline.current(paths: paths, otherWorkspaces: [], backupTargets: backupTargets)",
        ],
        // `checkBaseline` itself, and a default only tests use (`defaultCheckRunner` passes the check baseline).
        "Sources/BrahmaCore/Sandbox/SandboxedCheckRunner.swift": [
            "baseline: @escaping @Sendable () -> SandboxBaseline = { SandboxBaseline.owner() })",
            "var b = home.baseline(paths: paths, backupTargets: backups)",
        ],
        // The canary with no baseline given: the shape in its key, which runs nothing, and the local layer's own default. Same homes.
        "Sources/BrahmaCore/Safety/SandboxCanary.swift": [
            "let baseline = baseline ?? EngineUserHome.live.baseline(paths: paths)",
            "var b = base ?? EngineUserHome.live.baseline(paths: places.paths)",
        ],
    ]

    static func hits(_ text: String, _ pattern: String = direct) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("//") && $0.range(of: pattern, options: .regularExpression) != nil }
    }

    /// The lines of `Sources` that match, by file.
    static func scan(_ pattern: String) throws -> [String: [String]] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var found: [String: [String]] = [:], scanned = 0
        for case let file as URL in try #require(FileManager.default.enumerator(at: root.appending(path: "Sources"), includingPropertiesForKeys: nil)) {
            guard file.pathExtension == "swift" else { continue }
            scanned += 1
            let hits = Self.hits(try String(contentsOf: file, encoding: .utf8), pattern)
            if !hits.isEmpty { found[String(file.path.dropFirst(root.path.count + 1))] = hits }
        }
        #expect(scanned > 100)
        return found
    }

    @Test func onlyTheListedCallersTakeTheKernelsHome() throws {
        let found = try Self.scan(Self.direct)
        for (path, hits) in found {
            #expect(hits.sorted() == (Self.allowed[path] ?? []).sorted(), "\(path): use Orchestrator.checkBaseline (or ownerSandboxBaseline)")
        }
        #expect(Set(found.keys) == Set(Self.allowed.keys), "a listed caller is gone: take it off the list")
    }

    /// `SandboxEnvironment.owner` is the account's home whatever the data home: whatever plants, sweeps or prepares a turn takes
    /// `SandboxEnvironment.engine(paths:)`. What is left only checks a grant (a turn of the engine checks it again), or names
    /// where the gateway's prefixes lie.
    static let ownerEnvironment = #"environment\s*:\s*\.\s*owner\b|SandboxEnvironment\s*=\s*\.\s*owner\b|SandboxEnvironment\s*\.\s*owner\b"#

    static let allowedOwner: [String: [String]] = [
        "Sources/BrahmaAppModel/Owner/AccessModel.swift": ["@ObservationIgnored public var environment: SandboxEnvironment = .owner"],
        "Sources/BrahmaCore/Access/Grants.swift": ["environment: SandboxEnvironment = .owner, otherWorkspaces: [URL] = [],"],
        "Sources/BrahmaCore/Runtime/Claude/ClaudeRuntime.swift": ["userHome: URL? = SandboxEnvironment.owner.userHome) {"],
        // A default only tests use: the engine, `canary run` and the doctor pass their own.
        "Sources/BrahmaCore/Safety/SandboxCanary.swift": [
            "public init(environment: SandboxEnvironment = .owner, sandbox: (any SandboxedRunner)? = nil, hookExecutable: String = \"brahma\",",
        ],
        "Sources/BrahmaCore/Store/Store+Grants.swift": [
            "environment: SandboxEnvironment = .owner, now: Date = Store.now()) throws -> AccessRequest {",
            "environment: SandboxEnvironment = .owner, now: Date = Store.now(), owner: OwnerPrincipal) throws -> Grant {",
        ],
    ]

    @Test func nothingPlantsInTheAccountsHomeUnasked() throws {
        let found = try Self.scan(Self.ownerEnvironment)
        for (path, hits) in found {
            #expect(hits.sorted() == (Self.allowedOwner[path] ?? []).sorted(), "\(path): use SandboxEnvironment.engine(paths:)")
        }
        #expect(Set(found.keys) == Set(Self.allowedOwner.keys), "a listed caller is gone: take it off the list")
        for line in ["SandboxCanary(environment: .owner, sandbox: s)", "let e = SandboxEnvironment.owner", "var e: SandboxEnvironment = .owner"] {
            #expect(Self.hits(line, Self.ownerEnvironment).count == 1, "\(line)")
        }
    }

    @Test func theScanSeesEverySpelling() {
        for line in ["let b = SandboxBaseline.owner()", "baseline: SandboxBaseline . current(paths: p, otherWorkspaces: [], backupTargets: [])",
                     "let f = SandboxBaseline.owner", "let b: SandboxBaseline = .owner()", "let b: SandboxBaseline = .current(engineHome: h,",
                     "let b = EngineUserHome.live.baseline(paths: p)"] {
            #expect(Self.hits(line).count == 1, "\(line)")
        }
        #expect(Self.hits("// SandboxBaseline.owner()\nlet e = SandboxEnvironment.owner").isEmpty)
    }
}
