import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaTestSupport

/// Plan R Task 1 (SVC-1): S's safety lint keeps covering code that Plan R moves or adds. `SafetyLint.scanned` is computed
/// from the manifest (every core source target), every scope and exemption follows `MovedPaths`, and the baseline's totals
/// do not change because a file was renamed.
@Suite(.scratch) struct SafetyLintRootsTests {
    static let root = PackageManifest.packageRoot

    /// Every core target (Global Constraints: every non-test target but the app-side modules and the PDF helper) is a scan
    /// root, less the two scanned per rule or holding no Swift (`notScannedWhole`, each with its reason); the app's model and
    /// the Keychain module stay in the path rules (`pathCodeAlso`).
    @Test func coversEveryCoreTarget() throws {
        let targets = try PackageManifest.targets()
        let core = targets.filter { $0.kind != .test && $0.sourceDirectory.hasPrefix("Sources/") && !SafetyLint.notCore.contains($0.name) }
        for t in core where SafetyLint.notScannedWhole[t.name] == nil {
            #expect(SafetyLint.scanned.contains(t.sourceDirectory), "\(t.name) is a core target the safety lint does not scan")
        }
        for (name, reason) in SafetyLint.notScannedWhole {
            #expect(core.contains { $0.name == name }, "\(name): not a core target, so no exemption is needed")
            #expect(!reason.isEmpty)
        }
        #expect(SafetyLint.notCore == ["BrahmaApp", "BrahmaAppModel", "BrahmaMapKit", "BrahmaKeychain", "brahma-pdf"])
        #expect(SafetyLint.Rule.pathCodeAlso == ["Sources/BrahmaAppModel", "Sources/BrahmaKeychain"])
        // The roots before Plan R are still roots (each, or the targets a move split it into).
        for old in ["Sources/BrahmaCore", "Sources/brahma", "Sources/BrahmaSafety"] {
            #expect(MovedPaths.targetRoots(of: old).allSatisfy(SafetyLint.scanned.contains), "\(old)")
        }
        // A test-support library under Tests/ is not a source root.
        #expect(!SafetyLint.scanned.contains { $0.hasPrefix("Tests/") })
    }

    /// The rule on a synthetic manifest: a new core target is scanned the moment it is declared.
    @Test func newCoreTargetIsScanned() {
        let t: [PackageManifest.Target] = [
            .init(name: "BrahmaSafety", kind: .regular, path: nil, dependencies: []),
            .init(name: "BrahmaFoundation", kind: .regular, path: nil, dependencies: ["BrahmaSafety"]),
            .init(name: "BrahmaService", kind: .regular, path: nil, dependencies: []),
            .init(name: "BrahmaAppModel", kind: .regular, path: nil, dependencies: []),
            .init(name: "brahma-helper", kind: .executable, path: nil, dependencies: ["BrahmaSafety"]),
            .init(name: "brahma", kind: .executable, path: nil, dependencies: []),
            .init(name: "BrahmaTestSupport", kind: .regular, path: "Tests/BrahmaTestSupport", dependencies: []),
            .init(name: "BrahmaServiceTests", kind: .test, path: nil, dependencies: []),
        ]
        #expect(SafetyLint.coreRoots(t) == ["Sources/BrahmaSafety", "Sources/BrahmaFoundation", "Sources/BrahmaService", "Sources/brahma"])
    }

    /// The per-rule totals equal Task 0b's (19 rules, 2,401 hits), plus SVC-4's `unixSocket` (50), less two `failOpen` (SVC-6, final review A) and three more (secrets saved in the app) and less four (git's pipes), three `fileAPI` (`EngineUserHome`) less one (git's pipes), and HookCalls.swift's eleven (seven `descriptor`, two `fileAPI`, one `dirWalk`, one `pathRemove`): a key a move renamed keeps
    /// its count. Less nine `failOpen`, four `fileAPI` and nine `pathRemove` (one function removes a staged database).
    /// Less two `fileAPI` (the sweep tells of a git dir that it cannot look at) and six `failOpen` (worktree records go by name, and an item's index that stays behind is told).
    /// Less one `failOpen` and three `promptEscape` (the sandbox check's prompt holds no command any more).
    @Test func baselineKeysRenamedNotDropped() throws {
        let baseline = try #require(try SafetyLint.baseline(root: Self.root))
        let totals = baseline.reduce(into: [String: Int]()) { $0[$1.key.rawValue] = $1.value.values.reduce(0, +) }
        #expect(totals == [
            "alertScope": 0, "companyWorkspace": 2, "descriptor": 359, "dirWalk": 49, "failOpen": 1_021, "fileAPI": 322, "idSubject": 0,
            "loopbackHTTP": 40, "pathPrefix": 0, "pathRemove": 113, "pathSplit": 0, "prompt": 0, "promptEscape": 427, "publicBool": 0,
            "sandboxPolicy": 12, "slashLiteral": 0, "spawn": 3, "trustedToken": 11, "turnScope": 5, "unixSocket": 49,
        ])
        // Every key names a file that exists now (a stale key would hold a count no scan can reach).
        for (rule, files) in baseline {
            for path in files.keys {
                #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: path).path), "\(rule.rawValue): \(path)")
            }
        }
    }

    /// Every scope, exemption and allowlist path in `SafetyLint` resolves to an existing file or directory after `MovedPaths`.
    @Test func scopesFollowMoves() {
        var paths: [String] = SafetyLint.scanned
        for rule in SafetyLint.Rule.allCases {
            paths += rule.zero + (rule.only ?? []) + Array(rule.zeroExempt.keys) + Array(rule.siteExempt.keys) + rule.alsoScanned
        }
        // Spec §6.7's `BrahmaSafety/Principal/` is a scope for a directory not created yet (S6 may put the principal model
        // there): the one scope allowed to be absent.
        let notYet: Set<String> = ["Sources/BrahmaSafety/Principal/"]
        for path in Set(paths).subtracting(notYet).sorted() {
            #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: path).path), "\(path) does not exist")
        }
    }
}
