import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Runs the built `brahma` binary against a throwaway data home.
private func brahma(_ args: [String], home: URL, env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
    let url = brahmaExecutableURL()
    try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
    let p = Process()
    p.executableURL = url
    p.arguments = args
    var e = cliEnvironment(home: home)
    e.merge(env) { _, new in new }
    p.environment = e
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile(), r = err.fileHandleForReading.readDataToEndOfFile()
    TestReap.wait(p, limit: TestReap.runLimit)
    return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: r, as: UTF8.self))
}

/// Plan X6a Task 1: `brahma measure <co> [--since <date|all>] [--format md|json]`, read-only, refused inside an agent turn.
@Suite(.scratch) struct MeasureCommandTests {
    @Test func markdownAndJSON() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url).status == 0)
        let md = try brahma(["measure", "Acme"], home: owner.url)
        #expect(md.status == 0, "\(md.stderr)")
        #expect(md.stdout.contains("# Measure: Acme"))
        #expect(md.stdout.contains("| Metric | Value | Basis |"))
        #expect(md.stdout.contains("| green-main rate |"))
        #expect(md.stdout.contains(MeasureReport.definitionsPath))
        let json = try brahma(["measure", "Acme", "--format", "json"], home: owner.url)
        #expect(json.status == 0, "\(json.stderr)")
        let report = try MeasureReport.decode(json: Data(json.stdout.utf8))
        #expect(report.company == "Acme")
        #expect(Array(report.metrics.map(\.id).prefix(MetricId.spec.count)) == MetricId.spec)
        #expect(try MeasureReport.decode(json: report.json()) == report)
        // Nothing landed: every rate is insufficient or not applicable, never a percentage.
        #expect(!md.stdout.contains("%"))
    }

    @Test func sinceParses() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url).status == 0)
        for since in ["all", "2026-01-01"] {
            let r = try brahma(["measure", "Acme", "--since", since, "--format", "json"], home: owner.url)
            #expect(r.status == 0, "\(since): \(r.stderr)")
        }
        let bad = try brahma(["measure", "Acme", "--since", "last-week"], home: owner.url)
        #expect(bad.status != 0)
        #expect(bad.stderr.contains("brahma: --since takes a date as YYYY-MM-DD, or all"))
        let future = try brahma(["measure", "Acme", "--since", "2999-01-01"], home: owner.url)
        #expect(future.status != 0); #expect(future.stderr.contains("in the future"))
        #expect(try brahma(["measure", "Acme", "--format", "csv"], home: owner.url).status != 0)
    }

    @Test func refusedInsideAgentTurn() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url).status == 0)
        let r = try brahma(["measure", "Acme"], home: owner.url, env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(r.status != 0)
        #expect(r.stderr.contains("owner commands can't run inside an agent turn"))
        #expect(r.stdout.isEmpty)
    }

    @Test func unknownCompanyIsActionable() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        let r = try brahma(["measure", "Nope"], home: owner.url)
        #expect(r.status != 0)
        #expect(r.stderr.contains("brahma: no company named 'Nope'"))
    }

    /// Plan X6a Task 6: `--verify-landings` audits first-parent main. A new company's main holds only its first commit, which
    /// counts as the import: nothing unverified, exit 0.
    @Test func verifyLandings() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url).status == 0)
        let r = try brahma(["measure", "Acme", "--verify-landings"], home: owner.url)
        #expect(r.status == 0, "\(r.stdout)\(r.stderr)")
        #expect(r.stdout.hasPrefix("landings verified: none to verify (0/0); owner-accepted 0; imported 1"), "\(r.stdout)")
    }

    /// Plan X6a Task 7: `--mission` prints the mission subset (spec §10 row 5 (2)) and nothing else.
    @Test func missionPrintsSubset() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url).status == 0)
        let r = try brahma(["measure", "Acme", "--mission", "--format", "json"], home: owner.url)
        #expect(r.status == 0, "\(r.stderr)")
        let report = try MeasureReport.decode(json: Data(r.stdout.utf8))
        #expect(report.metrics.map(\.label) == ["items landed", "owner touches per landed item", "usage per landed item", "green-main rate",
                                                "wasted rate-limit turns", "reserve breaches", "idle-while-actionable"])
        let md = try brahma(["measure", "Acme", "--mission"], home: owner.url)
        #expect(md.status == 0); #expect(md.stdout.contains("| items landed | 0 |"))
        #expect(!md.stdout.contains("review catch"))
    }

    /// Fix round 1: a commit made on main outside Brahma makes `--verify-landings` exit 1 through the CLI, naming it.
    @Test func verifyLandingsExitsOneOnAnOutsideCommit() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url).status == 0)
        let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
        let workspace = try #require(try store.companies().first).workspacePath
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", workspace, "-c", "user.name=Someone", "-c", "user.email=someone@example.com", "-c", "commit.gpgsign=false",
                         "commit", "--allow-empty", "-qm", "made outside Brahma"]
        git.environment = ["PATH": "/usr/bin:/bin", "HOME": owner.url.path, "GIT_CONFIG_NOSYSTEM": "1"]
        try git.run(); TestReap.wait(git, limit: TestReap.runLimit)
        try #require(git.terminationStatus == 0)
        let r = try brahma(["measure", "Acme", "--verify-landings"], home: owner.url)
        #expect(r.status == 1, "\(r.stdout)\(r.stderr)")
        #expect(r.stdout.contains("made outside Brahma"))
        #expect(r.stdout.contains("unverified: "))
    }

    /// Fix round 1: the modes are used one at a time, and `--since` / `--format json` only where they apply.
    @Test func flagCombinationsValidated() throws {
        let owner = try OwnerTestHome(); defer { withExtendedLifetime(owner) {} }
        #expect(try brahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url).status == 0)
        let cases: [([String], String)] = [
            (["--verify-landings", "--mission"], "--verify-landings and --mission can't be used together"),
            (["--soak-checkpoint", "/tmp/x", "--soak-verify", "/tmp/y"], "can't be used together"),
            (["--verify-landings", "--since", "all"], "--since does not apply to --verify-landings"),
            (["--soak-verify", "/tmp/y", "--since", "all"], "--since does not apply to --soak-verify"),
            (["--soak-verify", "/tmp/y", "--format", "json"], "--format json does not apply to --soak-verify"),
        ]
        for (flags, message) in cases {
            let r = try brahma(["measure", "Acme"] + flags, home: owner.url)
            #expect(r.status != 0, "\(flags)")
            #expect(r.stderr.contains(message), "\(flags): \(r.stderr)")
        }
        #expect(try brahma(["measure", "Acme", "--mission", "--since", "all"], home: owner.url).status == 0)
    }
}
