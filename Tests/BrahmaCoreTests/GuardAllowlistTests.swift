import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaTestSupport

/// Plan R Task 1 (SVC-1): the static guards' allowlists and the lint baselines are pinned at their size before any move
/// (Task 0b's numbers, on `main` 7ba8e199). A move re-keys an entry through `MovedPaths` and never adds one, so these counts
/// stay put while Plan R runs; a count that falls is lowered here in the same commit, with its reason, and one that would
/// rise needs a ruling first.
@Suite(.scratch) struct GuardAllowlistTests {
    static let root = PackageManifest.packageRoot

    @Test func countsArePinned() throws {
        #expect(EngineGitGuardTests.gitCommandFiles.count == 8, "\(EngineGitGuardTests.gitCommandFiles.sorted())")
        #expect(MainGuardTests.mainWriters.count == 4, "\(MainGuardTests.mainWriters.sorted())")
        #expect(MainGuardTests.toolPrefixes.first?.hasSuffix("/MCP/") == true, "the main guard's tool prefix is the MCP directory")
        #expect(EmergencyStopTests.declaredToolDirs.count == 1)
        #expect(NoKeychainTests.declaredRoots.count == 4)
        // Plan R Task 17: launchd is mentioned outside `Sources/BrahmaService/Install/` only by these, each with its reason.
        #expect(ServiceGuardTests.launchdMentions.count == 7, "\(ServiceGuardTests.launchdMentions.keys.sorted())")
        #expect(SecretTests.cliSources.count == 2)
        #expect(AwakeTimeTests.roots == ["Sources", "Tests"], "whole trees")
        // One importer source, read by two tests (Task 0's "2 reads").
        #expect(ExtensionImporterTests.sourceReads.count == 1)
        #expect(SafetyLint.Rule.pathCodeAlso.count == 2)
        #expect(SafetyLint.Rule.pathRemoveAllowed.count == 45)
        #expect(SafetyLint.Rule.unixSocketAllowed.count == 10)
    }

    /// The safety lint's baseline: 19 rules, 2,401 hits (Task 0b), plus SVC-4's `unixSocket` (49 hits: `LocalSocket` and the
    /// reviewed AF_INET sites, read with string contents blanked since the SVC-4 lint fix-check), less one `failOpen` in Doctor.swift (SVC-6) and one in
    /// ReleaseExecutor.swift (final review A), two in Store+HumanTasks.swift (secrets saved in the app) and one in OwnerKey.swift, and three
    /// `fileAPI` (two in Store+Sandbox.swift, one in ExtensionImporter.swift: the homes come from `EngineUserHome`), less four `failOpen` and one `fileAPI` in GitWorkspace.swift
    /// (git's pipes), plus eleven in HookCalls.swift (what the hooks leave behind), split by the root
    /// each file sat in before Plan R moved anything (a moved file counts under the
    /// root it came from, through `MovedPaths`). Less 22 in Restore.swift and WALShipping.swift: one function removes a staged database.
    /// Less one `failOpen` in Store+MainGuard.swift (the adopt and the take-out are one path).
    /// Less two `fileAPI` in Orchestrator+Leases.swift (the sweep tells of a git dir that it cannot look at).
    /// Less six `failOpen` in GitWorkspace.swift (the engine takes its own worktree records away by name, and says when an item's index stays behind).
    /// Less one `failOpen` and three `promptEscape` in SandboxCanary.swift (its turn's prompt holds no command any more).
    @Test func safetyLintBaselineIsPinned() throws {
        let baseline = try #require(try SafetyLint.baseline(root: Self.root))
        #expect(baseline.count == 20, "\(baseline.keys.map(\.rawValue).sorted())")
        #expect(baseline.values.reduce(0) { $0 + $1.values.reduce(0, +) } == 2_413)
        var byRoot: [String: Int] = [:]
        for files in baseline.values {
            for (path, n) in files { byRoot[Self.originRoot(path), default: 0] += n }
        }
        #expect(byRoot == ["Sources/BrahmaCore": 2_122, "Sources/BrahmaSafety": 219, "Sources/brahma": 69, "Sources/BrahmaAppModel": 3],
                "\(byRoot)")
    }

    /// Plan G's display lint baseline (shrink-only): 6 hits, all `escape`, in 3 files (Plan R Task 15 moved `EngineHost`'s two
    /// `// not drawn` tool paths into BrahmaService with `EngineTools`).
    @Test func displayLintBaselineIsPinned() throws {
        let url = Self.root.appending(path: "Tests/BrahmaAppModelTests/Fixtures/display-lint-baseline.json")
        let byRule = try JSONDecoder().decode([String: [String: Int]].self, from: Data(contentsOf: url))
        #expect(byRule.values.reduce(0) { $0 + $1.values.reduce(0, +) } == 6, "\(byRule.filter { !$0.value.isEmpty })")
        #expect(byRule["escape"]?.count == 3)
    }

    /// `Sources/<Target>` of the path before any Plan R move: `MovedPaths.table` read backwards.
    static func originRoot(_ path: String) -> String {
        let parts = MovedPaths.original(path).split(separator: "/")
        return parts.count >= 2 ? "\(parts[0])/\(parts[1])" : path
    }
}
