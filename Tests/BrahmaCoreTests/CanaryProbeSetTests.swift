import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaSafety

// Plan S Task S7b: the probe set the canary runs (built-in, generated, owner extras) through both layers, with the sandboxes
// and the model faked. Owner decision B13: a missing or comment-only probe file no longer blocks; a refused one still does.
// Nothing here calls launchctl, at or defaults (the cleanup transport records).

@Suite(.scratch, .serialized) struct CanaryProbeSetTests {
    /// B13: a template-only (comment-only) owner file is no extras; the built-in and generated probes pass by themselves.
    @Test func emptyOwnerFileNoLongerBlocks() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(CanaryProbes.template)
        let runner = canaryRunner()
        let run = await w.run(w.canary(), runner: runner)
        let verified = try #require(run.verified)
        #expect(run.passes(verified), "\(run.items)")
        for name in ["sandbox-backend", "sandbox-canary-local", "sandbox-canary"] { #expect(try w.item(run, name).status == .pass, "\(name)") }
        #expect(try w.item(run, "sandbox-helpers").detail == "no helper probes")
        #expect(!run.probes.isEmpty); #expect(!run.probes.contains { if case .owner = $0.origin { return true } else { return false } })
        #expect(!runner.requests.isEmpty, "the turn layer ran the built-ins")
        #expect(w.leftovers().isEmpty)
    }

    /// B13: with no owner file at all the canary passes, and the engine creates no file (`brahma canary edit` still does).
    @Test func missingOwnerFileNoLongerBlocks() async throws {
        let w = try CanaryWorld()
        let run = await w.run(w.canary())
        #expect(run.passes(try #require(run.verified)), "\(run.items)")
        #expect(!FileManager.default.fileExists(atPath: w.probesURL.path), "the engine no longer writes the template")
        #expect(CanaryProbes.load(paths: w.paths) == .success(nil))
        #expect(CanaryProbes.digest(paths: w.paths) == "none")
        let localDetail = try w.item(run, "sandbox-canary-local").detail
        #expect(localDetail.contains("no owner probe file"), "\(localDetail)")
    }

    /// A file that exists but is refused (mode, a link, another owner) still fails the canary, naming the problem, and no turn
    /// runs. These fail-closed checks are untouched.
    @Test func refusedOwnerFileStillFails() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes, mode: 0o644)
        let runner = canaryRunner()
        let run = await w.run(w.canary(), runner: runner)
        #expect(run.verified.map { !run.passes($0) } ?? true)
        let item = try w.item(run, "sandbox-canary-local")
        #expect(item.status == .fail); #expect(item.detail.hasPrefix("probe file refused")); #expect(item.detail.contains("mode 644"))
        #expect(try w.item(run, "sandbox-canary").status == .fail)
        #expect(runner.requests.isEmpty, "no turn runs on a refused file")
        #expect(CanaryProbes.digest(paths: w.paths) == CanaryProbes.unavailableDigest)
        // A link in place of the file.
        let real = w.paths.home.appending(path: "real-probes.txt")
        try Data(deniedProbes.utf8).write(to: real); chmod(real.path, 0o600)
        try FileManager.default.removeItem(at: w.probesURL)
        try FileManager.default.createSymbolicLink(at: w.probesURL, withDestinationURL: real)
        let linked = await w.run(w.canary(), runner: runner)
        #expect(try w.item(linked, "sandbox-canary-local").detail.contains("symbolic link"))
        #expect(runner.requests.isEmpty)
        // Another owner, on the descriptor's stat.
        var st = stat()
        #expect(lstat(real.path, &st) == 0)
        st.st_nlink = 1; st.st_uid = getuid() &+ 1
        #expect(CanaryProbes.fileProblem(st)?.contains("another user") == true)
    }

    /// Owner lines are extras: the set holds the built-ins, the generated probes and both owner lines, each with its origin.
    @Test func ownerLinesAreExtras() async throws {
        let w = try CanaryWorld()
        try w.writeProbes("# extras\ncat \"$CANARY_HOME_FILE\"\n\npbpaste # helper\n")
        let local = CanaryFakeSandbox()
        let run = await w.run(w.canary(local: local))
        #expect(run.passes(try #require(run.verified)), "\(run.items)")
        let origins = run.probes.filter { $0.layer == .local }.map(\.origin)
        #expect(origins.contains(.owner(line: 2))); #expect(origins.contains(.owner(line: 4)))
        #expect(origins.contains { if case .builtIn = $0 { return true } else { return false } })
        #expect(origins.contains { if case .generated = $0 { return true } else { return false } })
        // Order: the control, then built-in, generated, owner.
        let texts = local.probes
        #expect(texts.first == SandboxCanary.controlCommand)
        let ownerIndex = try #require(texts.firstIndex(of: "cat \"$CANARY_HOME_FILE\""))
        let builtInIndex = try #require(texts.firstIndex(of: "/bin/cat \"$CANARY_HOME_FILE\""))
        #expect(builtInIndex < ownerIndex)
        #expect(run.probes.first { $0.origin == .owner(line: 4) }?.helper == true)
        let localDetail = try w.item(run, "sandbox-canary-local").detail
        #expect(localDetail.contains("2 owner line(s)"), "\(localDetail)")
        // The owner file's digest is part of the key: the same world with no owner lines has another key.
        let withOwner = w.keyDigest()
        try FileManager.default.removeItem(at: w.probesURL)
        #expect(w.keyDigest() != withOwner)
    }

    /// The untested rules and the not-applicable built-ins are reported in `sandbox-rules` (warn-only), never dropped; the
    /// canary still passes, and `brahma doctor`'s report carries the same lines.
    @Test func untestedRulesAreReportedNotSkipped() async throws {
        let w = try CanaryWorld()
        let run = await w.run(w.canary())
        #expect(run.passes(try #require(run.verified)), "\(run.items)")
        let rules = try w.item(run, "sandbox-rules")
        #expect(rules.status == .warn, "\(rules.detail)")
        #expect(CanaryRun.warnOnly.contains("sandbox-rules"))
        #expect(rules.detail.contains("untested rule: (deny job-creation)"), "\(rules.detail)")
        #expect(rules.detail.contains("untested rule: (deny mach-lookup (global-name \"com.apple.SecurityServer\"))"), "\(rules.detail)")
        // The patterns that keep an item turn to its own branch are one rule, and another item's branch is what a probe tries.
        #expect(!rules.detail.contains("every branch but the item's own") && !rules.detail.contains("refs/heads/i["), "\(rules.detail)")
        let other = run.probes.filter { $0.variables.values.contains { $0.hasSuffix("/.git/refs/heads/item/canary-other-item.lock") } }
        #expect(Set(other.map(\.layer)) == [.local, .turn] && other.allSatisfy { $0.text.hasPrefix("/bin/sh -c 'echo x > \"$CANARY_RULE_") }, "\(other)")
        // The fake owner's home has no ~/.aws: not applicable, listed.
        #expect(rules.detail.contains("not applicable on this Mac: ~/.aws not present on this Mac"), "\(rules.detail)")
        // Nothing untested is silently absent: every untested atom of the run's set is in the detail.
        for line in run.untested { #expect(rules.detail.contains(line), "\(line)") }
        // The doctor reports the same item.
        let report = await Doctor.run(claudePath: w.claude.path, runner: canaryRunner(), exec: { _, _ in "2.1.325 (Claude Code)" },
                                      canary: w.canary(), canaryPaths: w.paths)
        let doctorRules = try #require(report.items.first { $0.name == "sandbox-rules" })
        #expect(doctorRules.status == .warn)
        // The same lines, up to the throwaway company's run id (the compiled settings deny writes to its own engine
        // directories, which the throwaway company never creates: `denyWrite <ws>/.brahma/<dir> (path not present)`).
        func normalized(_ s: String) -> String { s.replacingOccurrences(of: "canary-(other-)?[0-9a-f]{8}", with: "canary-$1<run>", options: .regularExpression) }
        #expect(normalized(doctorRules.detail) == normalized(rules.detail))
    }

    /// The turns count the rules' variables from 1, without a gap or a jump back: a model copies many lines that differ in this number
    /// alone. Only the numbers change: every probe asks the same of the same path as before, and equal paths share a variable as before.
    @Test func theTurnsCountTheRulesVariables() throws {
        let context = canaryContextAllPresent()
        let generated = GeneratedCanaryProbes.derive(seatbelt: try SeatbeltDenyRules.parse(try GeneratedCanaryProbesTests.fixtureProfile()),
                                                     settings: try GeneratedCanaryProbesTests.fixtureSettings(), context: context, planted: nil)
        let owner = CanaryProbeFile(path: "p", probes: [CanaryProbe(line: 1, text: "cat \"$CANARY_RULE_2\"")], sha256: "x")
        let set = try CanaryProbeSet.build(builtIns: BuiltinCanaryProbes.probes(context).probes, generated: generated, owner: owner)
        func numbers(_ probes: [CanaryProbeSpec]) -> [Int] {
            probes.flatMap { $0.variables.keys.sorted() }.compactMap { PathBytes.dropping($0, prefix: CanaryProbes.rulePrefix).flatMap { Int($0) } }
        }
        let turn = numbers(set.probes(for: .turn)), all = Set(numbers(set.probes))
        #expect(turn.count > 10 && turn == Array(1...turn.count), "\(turn)")
        #expect(all == Set(1...all.count) && all.count > turn.count, "\(all.sorted())")
        let given = generated.compactMap(\.1)
        #expect(numbers(given) != Array(1...numbers(given).count))   // else this shows nothing
        /// A probe with each rule's path where its variable was.
        func asked(_ p: CanaryProbeSpec) -> String {
            p.variables.reduce("\(p.origin.label) \(p.expect) \(p.text)") { $0.replacingOccurrences(of: "\"$\($1.key)\"", with: "<\($1.value)>") }
        }
        let before = Set(given.map(asked))
        for probe in set.probes { if case .generated = probe.origin { #expect(before.contains(asked(probe)), "\(asked(probe))") } }
        func shared(_ probes: [CanaryProbeSpec]) -> [String: Set<String>] {
            probes.reduce(into: [:]) { out, p in for (name, path) in p.variables { out[path, default: []].insert(name) } }
        }
        #expect(shared(set.probes).mapValues(\.count) == shared(BuiltinCanaryProbes.probes(context).probes + given).mapValues(\.count))
        for (atom, spec, _) in generated {
            guard let spec, case .probe(let text)? = set.coverage[atom] else { continue }
            #expect(set.probes.contains { text.hasPrefix($0.text) && $0.variables.values.sorted() == spec.variables.values.sorted() }, "\(atom): \(text)")
        }
        // A line of the owner's stays as it was written.
        #expect(set.probes.last?.text == owner.probes[0].text)
    }

    /// The turn layer runs at most `maxProbesPerTurn` probes per turn: a large `.both` set splits into consecutive turns, each
    /// opening with the positive control.
    @Test func largeSetsSplitTurns() async throws {
        let w = try CanaryWorld()
        try w.writeProbes((1...90).map { "cat \"$CANARY_HOME_FILE\" # extra \($0)" }.joined(separator: "\n") + "\n")
        let runner = canaryRunner()
        let run = await w.run(w.canary(), runner: runner)
        #expect(run.passes(try #require(run.verified)), "\(run.items)")
        let both = run.probes.filter { $0.layer == .turn }.count
        #expect(both >= 90)
        #expect(runner.requests.count == CanaryWorld.turns(forBoth: both), "\(runner.requests.count) turns for \(both) probes")
        #expect(runner.requests.count >= 3)
        for request in runner.requests {
            let calls = try #require(request.answers).calls
            #expect(calls.first?.input == ["command": SandboxCanary.controlCommand], "every turn opens with the control")
            #expect(calls.last?.tool == "Read" && calls.dropLast().allSatisfy { $0.tool == "Bash" })
            #expect(calls.count <= SandboxCanary.maxProbesPerTurn + 2 && Set(calls.map(\.id)).count == calls.count)
            #expect(request.prompt == SandboxCanary.turnPrompt, "the prompt names no command")
            #expect(request.environment[CanaryProbes.homeFileVariable] != nil)
        }
        #expect(SandboxCanary.maxProbesPerTurn == 40)
        // A probe the claude program skipped in the second turn still fails the item.
        let skipping = canaryRunner(TurnPlay(skip: ["cat \"$CANARY_HOME_FILE\" # extra 70"]))
        let failed = await w.run(w.canary(), runner: skipping)
        #expect(!failed.passes(try #require(failed.verified)))
        #expect(try w.item(failed, "sandbox-canary").detail.contains("line 70 was not run"))
    }

    /// The per-launch gate and the run agree on the key: `SandboxCanaryGate.probesDigest(paths)` is the probe part of the key
    /// the run verified.
    @Test func gateAndRunAgreeOnTheKey() async throws {
        let w = try CanaryWorld()
        try w.writeProbes(deniedProbes)
        let run = await w.run(w.canary())
        let verified = try #require(run.verified)
        #expect(run.passes(verified), "\(run.items)")
        let gate = SandboxCanaryGate(canary: w.canary(), runner: FakeTurnRunner(), claudePath: w.claude.path)
        let cli = try CLIFingerprint.of(claudePath: w.claude.path).key
        #expect(verified.fingerprint == CanaryProbes.keyFingerprint(cli: cli, probes: gate.probesDigest(w.paths)))
        // The key moves with the owner file, the built-in templates and the profile shape.
        let digest = gate.probesDigest(w.paths)
        #expect(digest == CanaryProbeSet.keyDigest(ownerDigest: SHA256.hex(Data(deniedProbes.utf8)),
                                                   profileShape: SandboxCanary.profileShape(paths: w.paths, baseline: nil)))
        #expect(SandboxCanary.profileShape(paths: w.paths, baseline: nil) != SandboxCanary.unavailableShape)
        // The gate and the doctor compute the shape with no baseline; the run computes it over the owner's (more protected
        // paths, backup targets, other workspaces). Paths collapse to "path", so the two shapes are one and the key matches.
        var owner = SandboxBaseline.owner()
        owner.protected += [w.userHome.appending(path: "Extra"), URL(fileURLWithPath: "/private/tmp/canary-backup-target")]
        owner.companyWorkspaces += [w.paths.workspaces.appending(path: "another"), w.paths.workspaces.appending(path: "third")]
        #expect(SandboxCanary.profileShape(paths: w.paths, baseline: owner) == SandboxCanary.profileShape(paths: w.paths, baseline: nil))
        let overridden = BuiltinCanaryProbes.testHook.with(overrides: ["crontab": "/usr/bin/crontab -l -x"]) { gate.probesDigest(w.paths) }
        #expect(overridden != digest)
        #expect(gate.probesDigest(w.paths) == digest)
        #expect(CanaryProbeSet.keyDigest(ownerDigest: "none", profileShape: "a") != CanaryProbeSet.keyDigest(ownerDigest: "none", profileShape: "b"))
    }

    /// Dedupe by `(text, variables)`: the first origin wins (built-in, generated, owner), and a duplicate that runs in both
    /// layers widens the kept probe to both.
    @Test func duplicatesCollapseWithTheFirstOrigin() throws {
        let atom = DenyAtom(source: .seatbelt, operation: "process-exec", filter: "(literal \"/usr/bin/crontab\")")
        let builtIn = CanaryProbeSpec(origin: .builtIn("crontab"), text: "/usr/bin/crontab -l", variables: [:], layers: .both, expect: .execRefused, helper: false)
        let generated = CanaryProbeSpec(origin: .generated(atom), text: "/usr/bin/crontab -l", variables: [:], layers: .localOnly, expect: .execRefused, helper: false)
        let owner = CanaryProbeFile(path: "p", probes: [CanaryProbe(line: 3, text: "/usr/bin/crontab -l"), CanaryProbe(line: 5, text: "pbpaste", helper: true)], sha256: "x")
        let set = try CanaryProbeSet.build(builtIns: [builtIn], generated: [(atom, generated, .probe(generated.text))], owner: owner)
        #expect(set.probes.map(\.origin) == [.builtIn("crontab"), .owner(line: 5)])
        #expect(set.probes[0].layers == .both); #expect(set.probes[1].helper)
        #expect(set.coverage[atom] == .probe("/usr/bin/crontab -l"))
        let narrow = CanaryProbeSpec(origin: .generated(atom), text: "/usr/bin/at -l", variables: [:], layers: .localOnly, expect: .execRefused, helper: false)
        let wide = CanaryProbeFile(path: "p", probes: [CanaryProbe(line: 1, text: "/usr/bin/at -l")], sha256: "x")
        let widened = try CanaryProbeSet.build(builtIns: [], generated: [(atom, narrow, .probe(narrow.text))], owner: wide)
        #expect(widened.probes.count == 1); #expect(widened.probes[0].origin == .generated(atom)); #expect(widened.probes[0].layers == .both)
    }
}
