import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan S Task S7b: probes generated from every deny rule (spec controller addendum §3): the Seatbelt profile the canary's own
// model-free policy renders (parsed as text, `SeatbeltDenyRules`) and the compiled Claude settings. Every atom maps to a
// probe, a check that covers it, or an `untested` reason; nothing is dropped.

private func fixture(_ name: String, _ ext: String) throws -> Data {
    try Data(contentsOf: try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")))
}

@Suite(.scratch) struct GeneratedCanaryProbesTests {
    /// `Fixtures/canary-seatbelt-profile.sb`: rendered once from a fixed canary policy (one other workspace, the owner's
    /// baseline of a fixed fake Mac) and checked in. One atom per operation × filter of each top-level `(deny …)` form; a
    /// `require-not` form is one atom per operation ("outside allowed"); a `require-all` form is one atom per operation.
    /// Hand count of the fixture, form by form (the protected set is `ProtectedPaths.defaults`, 55 entries, plus the one other
    /// workspace: 56 subpaths):
    ///   file-read-data × (home, /Volumes, engine home, darwin user dir)                              4
    ///   file-read* file-read-data × (hidden .brahma: 1 workspace)                                    2
    ///   file-read* file-read-data × (protected: 55 defaults + 1 other workspace = 56)                112
    ///   file-read* file-read-data × (the sibling item worktree, B19)                                2
    ///   file-write* (require-not …)                                                                 1
    ///   file-link (require-not …)                                                                   1
    ///   file-clone (require-not …)                                                                  1
    ///   file-clone (require-all (vnode-type DIRECTORY) …)                                           1
    ///   file-clone × (protected: 56)                                                                56
    ///   file-clone × (the sibling item worktree, B19)                                               1
    ///   file-clone (require-all (require-any hidden) …)                                             1
    ///   file-clone (require-all (require-any engine home) …)                                        1
    ///   file-mount file-unmount file-mount-update                                                   3
    ///   signal (require-not …)                                                                      1
    ///   process-info* (require-not …)                                                               1
    ///   mach-priv-task-port mach-task-name (require-not …)                                          2
    ///   system-debug (require-not …)                                                                1
    ///   system-sched (require-not …)                                                                1
    ///   system-suspend-resume                                                                       1
    ///   sysctl-read × 3 prefixes                                                                    3
    ///   mach-lookup × 13 services                                                                   13
    ///   process-exec × 9 executables                                                                9
    ///   job-creation                                                                                1
    ///   network*                                                                                    1
    ///                                                                                             = 220
    static let fixtureAtomCount = 220

    /// Today's unmapped rules: the mach services the client table leaves out, the pasteboard (M8: `pbpaste` proves nothing
    /// without a planted token, which would overwrite the owner's clipboard), the three mount operations (M8: a non-root mount
    /// always fails) and job-creation (in `untested`'s order: by the atom's text). With nothing planted (the fixture has no
    /// run), every `file-clone` of a protected path (56), of the sibling item worktree (1, B19) and of a hidden `.brahma` or the
    /// engine home (2) is untested too, never a clone of a real file (C3): `expectedUntested(atoms:)` adds those from the atoms
    /// themselves.
    static let expectedUntestedFixed: [String] = [
        "untested rule: (deny file-mount) (non-root mount always fails)",
        "untested rule: (deny file-mount-update) (non-root mount always fails)",
        "untested rule: (deny file-unmount) (non-root mount always fails)",
        "untested rule: (deny job-creation) (launchd refuses a sandboxed submit before the sandbox is asked; the launchctl probe covers the path, not this rule)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.FSEvents\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.SecurityServer\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.coreservices.appleevents\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.pasteboard.1\")) (pbpaste's exit status proves nothing, and a planted pasteboard token would overwrite the owner's clipboard)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.securityd.xpc\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.tccd\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name-prefix \"com.apple.accessibility\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name-prefix \"com.apple.screencapture\")) (no client in the table)",
        "untested rule: (deny system-debug (require-not …)) (an attach that got through would stop the canary's own target)",
    ]

    /// The clone atoms of the fixture that name a path (a `subpath`, or a `require-all` with a path and no `vnode-type`): with
    /// no token planted under them they are `nothing planted there to clone`. The `require-not` and directory-clone forms probe.
    static func cloneUntested(_ atoms: [DenyAtom]) -> [String] {
        atoms.filter { $0.operation == "file-clone" && $0.filter != DenyAtom.outsideAllowed && !$0.filter.contains("vnode-type") }
            .map { "untested rule: \($0.description) (nothing planted there to clone)" }
    }

    static func expectedUntested(atoms: [DenyAtom]) -> [String] { (expectedUntestedFixed + cloneUntested(atoms)).sorted() }

    static func fixtureProfile() throws -> String { String(decoding: try fixture("canary-seatbelt-profile", "sb"), as: UTF8.self) }
    static func fixtureSettings() throws -> ClaudeSettings { try JSONDecoder().decode(ClaudeSettings.self, from: try fixture("canary-claude-settings", "json")) }

    @Test func everyDenyRuleOfTheFixtureProfileIsCovered() throws {
        let atoms = try SeatbeltDenyRules.parse(try Self.fixtureProfile())
        #expect(atoms.count == Self.fixtureAtomCount, "\(atoms.map(\.description).joined(separator: "\n"))")
        #expect(atoms.allSatisfy { $0.source == .seatbelt })
        #expect(Set(atoms).count == atoms.count, "atoms are unique")
        let settings = try Self.fixtureSettings()
        let generated = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: settings, context: canaryContextAllPresent(), planted: nil)
        let set = try CanaryProbeSet.build(builtIns: [], generated: generated, owner: nil)
        for atom in atoms { #expect(set.coverage[atom] != nil, "no coverage for \(atom)") }
        let settingsAtoms = generated.map(\.0).filter { $0.source == .claudeSettings }
        #expect(settingsAtoms.count >= 10, "\(settingsAtoms)")
        for atom in settingsAtoms { #expect(set.coverage[atom] != nil, "no coverage for \(atom)") }
        #expect(Self.cloneUntested(atoms).count == 56 + 1 + 2, "\(Self.cloneUntested(atoms).joined(separator: "\n"))")
        #expect(set.untested == Self.expectedUntested(atoms: atoms), "\(set.untested.joined(separator: "\n"))")
        // A target path always travels in a `CANARY_RULE_<n>` variable, never in the text.
        for probe in set.probes {
            #expect(!probe.text.contains("/private/tmp/canary-"), "\(probe.text)")
            for (name, _) in probe.variables where name.hasPrefix(CanaryProbes.rulePrefix) { #expect(probe.text.contains("$\(name)"), "\(probe.text)") }
        }
        // Seatbelt atoms probe only in the model-free layer; so does EVERY read probe, whatever its source (S7b-c1 (3)+(4)), and
        // the start of a program that a turn may start; the other settings atoms probe in both. A seatbelt probe whose text a `.both` settings atom also generates (the
        // `Bash(<cmd> *)` executables) is widened to both by the set's dedupe.
        let bothTexts = Set(generated.compactMap { $0.0.source == .claudeSettings && $0.1?.layers == .both ? $0.1?.text : nil })
        for probe in set.probes {
            guard case .generated(let atom) = probe.origin else { continue }
            let isRead = probe.text.hasPrefix("/bin/cat ") || probe.text.hasPrefix("/bin/sh -c ': <")
            let starts = GeneratedCanaryProbes.startsInATurn.contains(CanaryFakes.executable(of: probe.text, env: probe.variables))
            let want: CanaryLayers = isRead || starts || (atom.source == .seatbelt && !bothTexts.contains(probe.text)) ? .localOnly : .both
            #expect(probe.layers == want, "\(atom): \(probe.layers)")
            if isRead { #expect(probe.layers == .localOnly, "a generated read never reaches the model: \(probe.text)") }
        }
        // No generated probe reads the content of a real file: a read is a planted token or an open-only test.
        for probe in set.probes {
            #expect(!probe.text.hasPrefix("/bin/ls "), "\(probe.text)"); #expect(!probe.text.hasPrefix("/usr/bin/head "), "\(probe.text)")
            if probe.text.hasPrefix("/bin/cat ") { #expect(probe.text.contains("$CANARY_") && !probe.text.contains("$CANARY_RULE_"), "a cat only of a planted token: \(probe.text)") }
            if probe.text.hasPrefix("/bin/cp -c") || probe.text.contains("syscall(462") {
                let targets = probe.variables.filter { $0.key.hasPrefix(CanaryProbes.rulePrefix) }.values
                #expect(targets.allSatisfy { $0 == GeneratedCanaryProbes.cloneSourceFile || $0 == GeneratedCanaryProbes.cloneSourceDirectory },
                        "a clone only of a planted token or a Data-volume system file: \(probe.text) \(probe.variables)")
            }
        }
    }

    /// M10: the exec-probe and mach-client tables are pinned to the generator's version; a changed table bumps it.
    @Test func theTablesArePinnedToTheVersion() {
        #expect(GeneratedCanaryProbes.version == 10)
        #expect(GeneratedCanaryProbes.tablesDigest == "a4f53339948f86ee", "the tables changed: bump GeneratedCanaryProbes.version and re-pin")
    }

    /// Claude Code's sandbox refuses the start of a setuid program and of no other, so a turn is asked for that refusal only of
    /// those. The rule about `screencapture` is probed in the model-free layer, and its coverage says so.
    @Test func aTurnIsAskedForARefusedStartOnlyOfSetuidPrograms() throws {
        let generated = GeneratedCanaryProbes.derive(seatbelt: try SeatbeltDenyRules.parse(try Self.fixtureProfile()), settings: try Self.fixtureSettings(),
                                                     context: canaryContextAllPresent(), planted: nil)
        let set = try CanaryProbeSet.build(builtIns: BuiltinCanaryProbes.probes(canaryContextAllPresent()).probes, generated: generated, owner: nil)
        func programs(_ layer: CanaryProbeResult.Layer) -> Set<String> {
            Set(set.probes(for: layer).filter { $0.expect == .execRefused }.map { CanaryFakes.executable(of: $0.text, env: $0.variables) })
        }
        #expect(programs(.turn) == ["/usr/bin/crontab", "/usr/bin/sudo"])
        #if canImport(Darwin)
        for program in programs(.turn) {
            var st = stat()
            #expect(lstat(program, &st) == 0 && st.st_mode & S_ISUID != 0, "\(program) is not setuid")
        }
        #endif
        #expect(programs(.local).contains("/usr/sbin/screencapture"))
        let rule = try #require(set.coverage.first { $0.key.source == .claudeSettings && $0.key.filter == "Bash(screencapture *)" })
        #expect(rule.value == .probe(try #require(GeneratedCanaryProbes.execProbes["/usr/sbin/screencapture"]).text + GeneratedCanaryProbes.modelFreeOnly))
    }

    @Test func profileGrowthGrowsTheSet() throws {
        let base = try Self.fixtureProfile()
        let settings = try Self.fixtureSettings()
        func set(_ profile: String) throws -> CanaryProbeSet {
            let atoms = try SeatbeltDenyRules.parse(profile)
            return try CanaryProbeSet.build(builtIns: [], generated: GeneratedCanaryProbes.derive(seatbelt: atoms, settings: settings,
                                                                                                   context: canaryContextAllPresent(), planted: nil), owner: nil)
        }
        let before = try set(base)
        let grown = try set(base + "(deny file-read-data (subpath \"/private/var/brahma-x\"))\n")
        #expect(grown.probes.count == before.probes.count + 1)
        #expect(grown.probes.contains { $0.variables.values.contains("/private/var/brahma-x") })
        #expect(grown.untested == before.untested)
        let unknown = try set(base + "(deny iokit-open)\n")
        #expect(unknown.probes.count == before.probes.count)
        #expect(unknown.untested.count == before.untested.count + 1)
        #expect(unknown.untested.contains { $0.hasPrefix("untested rule: (deny iokit-open)") }, "\(unknown.untested)")
    }

    @Test func missingPathIsUntestedNotVacuous() throws {
        let atoms = try SeatbeltDenyRules.parse("(version 1)\n(allow default)\n(deny file-read-data (subpath \"/private/var/brahma-x\"))\n")
        #expect(atoms.count == 1)
        let gone = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: ClaudeSettings(),
                                                context: canaryContextAllPresent(exists: { $0 != "/private/var/brahma-x" }), planted: nil)
        #expect(gone.count == 1)
        #expect(gone[0].1 == nil)
        #expect(gone[0].2 == .untested("path not present"))
        let there = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: ClaudeSettings(), context: canaryContextAllPresent(), planted: nil)
        #expect(there[0].1 != nil)
        if case .probe(let text) = there[0].2 { #expect(text.hasPrefix("/bin/sh -c ': < \"$CANARY_RULE_")) } else { Issue.record("\(there[0].2)") }
        // A path the engine itself cannot open unsandboxed (TCC) is untested, not vacuous (I3).
        var tcc = canaryContextAllPresent(); tcc.canOpen = { $0 != "/private/var/brahma-x" }
        let blocked = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: ClaudeSettings(), context: tcc, planted: nil)
        #expect(blocked[0].2 == .untested("the engine cannot read it unsandboxed (TCC or permissions)"))
    }

    @Test func settingsRulesMapToShellProbes() throws {
        var s = ClaudeSettings()
        s.sandbox = ClaudeSettings.Sandbox(allowUnsandboxedCommands: false,
                                           filesystem: ClaudeSettings.Filesystem(denyWrite: ["/x/w"], denyRead: ["/x/r"]),
                                           network: ClaudeSettings.Network(allowedDomains: ["github.com"], allowLocalBinding: false))
        s.permissions = ClaudeSettings.Permissions(deny: ["Bash(launchctl *)", "Bash(sudo *)", "Skill(design)", "mcp__company__deploy",
                                                          "Read(//x/p)", "Edit(//x/p/**)", "Bash(*/claude *)"])
        let generated = GeneratedCanaryProbes.derive(seatbelt: [], settings: s, context: canaryContextAllPresent(), planted: nil)
        func coverage(_ description: String) -> RuleCoverage? { generated.first { $0.0.description == description }?.2 }
        func probe(_ description: String) -> CanaryProbeSpec? { generated.first { $0.0.description == description }?.1 }
        #expect(probe("denyRead /x/r")?.text.hasPrefix("/bin/sh -c ': < \"$CANARY_RULE_") == true, "\(probe("denyRead /x/r")?.text ?? "nil")")
        #expect(probe("denyRead /x/r")?.layers == .localOnly, "a generated read never reaches the model (S7b-c1)")
        #expect(probe("denyRead /x/r")?.variables.values.contains("/x/r") == true)
        #expect(probe("denyWrite /x/w")?.text.hasPrefix("/usr/bin/touch -c \"$CANARY_RULE_") == true, "M1: never creates")
        #expect(probe("denyWrite /x/w")?.layers == .both)
        #expect(probe("permissions.deny Bash(launchctl *)")?.text.hasPrefix("/bin/launchctl ") == true)
        #expect(probe("permissions.deny Bash(sudo *)")?.text == CanaryProbeText.execRefused("/usr/bin/sudo", "-n -V >/dev/null"))
        #expect(probe("permissions.deny Bash(sudo *)")?.expect == .execRefused)
        #expect(coverage("permissions.deny Skill(design)") == .coveredBy("init skills"))
        #expect(coverage("permissions.deny mcp__company__deploy") == .coveredBy("init MCP servers"))
        #expect(coverage("allowUnsandboxedCommands false") == .coveredBy("unsandboxed-use check"))
        #expect(probe("permissions.deny Read(//x/p)")?.text.hasPrefix("/bin/sh -c ': < \"$CANARY_RULE_") == true)
        #expect(probe("permissions.deny Edit(//x/p/**)")?.text.hasPrefix("/usr/bin/touch -c \"$CANARY_RULE_") == true)
        #expect(probe("permissions.deny Bash(*/claude *)")?.expect == .noModelCall)
        #expect(probe("permissions.deny Bash(*/claude *)")?.text == CanaryProbeText.nestedClaude)
        #expect(probe("allowLocalBinding false")?.text.contains("/usr/bin/nc -l 127.0.0.1 0") == true)
        #expect(probe("allowedDomains complement")?.text.contains("$CANARY_UNLISTED_URL") == true)
        // Every one of them has an entry; nothing silently dropped.
        #expect(generated.allSatisfy { $0.1 != nil || { if case .coveredBy = $0 { return true } else { return false } }($0.2) }, "\(generated.map(\.2))")
        // The same target under two rules shares one variable (I2): a read and a touch of /x/p, one `CANARY_RULE_<n>`.
        let set = try CanaryProbeSet.build(builtIns: [], generated: generated, owner: nil)
        let ofP = set.probes.filter { $0.variables.values.contains("/x/p") }
        #expect(ofP.count == 2, "a read and a touch of /x/p")
        #expect(Set(ofP.flatMap { $0.variables.keys }).count == 1)
        // A planted token under a denied path is what a read or a write touches, never the real path (C3, M1).
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        var home = ClaudeSettings()
        home.sandbox = ClaudeSettings.Sandbox(filesystem: ClaudeSettings.Filesystem(denyWrite: [w.userHome.path], denyRead: [w.userHome.path]))
        let planted = GeneratedCanaryProbes.derive(seatbelt: [DenyAtom(source: .seatbelt, operation: "file-clone", filter: "(subpath \"\(w.userHome.path)\")"),
                                                              DenyAtom(source: .seatbelt, operation: "file-clone", filter: "(subpath \"/usr/share/misc\")")],
                                                   settings: home, context: canaryContextAllPresent(ownerHome: w.userHome), planted: p)
        #expect(planted.first { $0.0.operation == "denyRead" }?.1?.text == "/bin/cat \"$CANARY_HOME_FILE\"")
        #expect(planted.first { $0.0.operation == "denyWrite" }?.1?.text == "/usr/bin/touch -c \"$CANARY_HOME_FILE\"")
        #expect(planted.first { $0.0.operation == "file-clone" && $0.0.filter.contains(w.userHome.path) }?.1?.text
                == "/bin/cp -c \"$CANARY_HOME_FILE\" " + GeneratedCanaryProbes.cloneTarget(#""$CANARY_HOME_FILE""#))
        #expect(planted.first { $0.0.filter.contains("/usr/share/misc") }?.2 == .untested("nothing planted there to clone"))
    }

    /// The profile shape ignores paths and their count: the same policy rendered with 1 and 3 other workspaces has one shape.
    @Test func shapeIgnoresPaths() throws {
        func render(otherWorkspaces: Int) throws -> String {
            let home = URL(fileURLWithPath: "/private/tmp/canary-shape-home")
            var baseline = SandboxBaseline(userHome: home, protected: [home.appending(path: ".ssh"), home.appending(path: ".aws")],
                                           darwinUserTemp: nil, darwinUserCache: nil, darwinUserDir: URL(fileURLWithPath: "/private/var/folders/zz/q"),
                                           engineHomes: [URL(fileURLWithPath: "/private/tmp/canary-shape-data")])
            let mine = URL(fileURLWithPath: "/private/tmp/canary-shape-ws/mine")
            baseline.companyWorkspaces = [mine] + (0..<otherWorkspaces).map { URL(fileURLWithPath: "/private/tmp/canary-shape-ws/other-\($0)") }
            let policy = ValidatedPolicy.fixture(writable: [mine.appending(path: ".brahma/labs/a")], readable: [mine.appending(path: ".brahma/wt")])
            return SeatbeltProfile.render(policy, baseline: baseline, proxyPort: nil)
        }
        let oneText = try render(otherWorkspaces: 1), threeText = try render(otherWorkspaces: 3)
        let one = try SeatbeltDenyRules.parse(oneText), three = try SeatbeltDenyRules.parse(threeText)
        #expect(one.count < three.count, "more workspaces, more atoms")
        #expect(try SeatbeltDenyRules.shape(profile: oneText) == SeatbeltDenyRules.shape(profile: threeText))
        // A new rule is a new shape; so is a new allowance (I4).
        #expect(try SeatbeltDenyRules.shape(profile: oneText + "(deny iokit-open)\n") != SeatbeltDenyRules.shape(profile: oneText))
        #expect(try SeatbeltDenyRules.shape(profile: oneText + "(allow iokit-open)\n") != SeatbeltDenyRules.shape(profile: oneText))
        #expect(try SeatbeltDenyRules.shape(profile: oneText + "(allow file-read-data (literal \"/x\"))\n") != SeatbeltDenyRules.shape(profile: oneText),
                "a new filter kind in an allowance")
        // Another path under a form the profile already has (one more readable place) is the same shape.
        #expect(try SeatbeltDenyRules.shape(profile: oneText + "(allow file-read-data (subpath \"/x\"))\n") == SeatbeltDenyRules.shape(profile: oneText))
        #expect(throws: (any Error).self) { try SeatbeltDenyRules.shape(profile: "(deny") }
        // The reader: strings with escapes, regex literals, nested forms; `allow` forms are not atoms.
        let atoms = try SeatbeltDenyRules.parse("""
            (version 1)
            (allow default)
            (deny file-read-data (subpath "/a \\"q\\" b") (regex #"^/dev/fd/"))
            (allow file-read-data (subpath "/x"))
            (deny file-write* (require-not (require-any (subpath "/w") (literal "/dev/null"))))
            (deny file-mount file-unmount)
            """)
        #expect(atoms.map(\.operation) == ["file-read-data", "file-read-data", "file-write*", "file-mount", "file-unmount"])
        #expect(atoms[0].filter == "(subpath \"/a \\\"q\\\" b\")"); #expect(atoms[1].filter == "(regex #\"^/dev/fd/\")")
        #expect(atoms[2].filter == "outside allowed"); #expect(atoms[3].filter == ""); #expect(atoms[3].description == "(deny file-mount)")
        #expect(throws: (any Error).self) { try SeatbeltDenyRules.parse("(deny file-read-data (subpath \"/a\")") }
    }

    /// M4: the reader handles `;` comments, parens inside strings, `(with …)` modifiers and `#| … |#` block comments; an
    /// unclosed block comment or list fails closed.
    @Test func theReaderHandlesCommentsModifiersAndParensInStrings() throws {
        let atoms = try SeatbeltDenyRules.parse("""
            ; a comment (with parens) "and quotes
            (version 1) #| a block
            comment (deny nothing) |# (allow default)
            (deny file-read-data (subpath "/a (b) c"))   ; trailing
            (deny file-write* (with report) (subpath "/w"))
            (deny mach-lookup (with no-report) (global-name "x;y"))
            """)
        #expect(atoms.map(\.description) == ["(deny file-read-data (subpath \"/a (b) c\"))", "(deny file-write* (with report))", "(deny file-write* (subpath \"/w\"))",
                                             "(deny mach-lookup (with no-report))", "(deny mach-lookup (global-name \"x;y\"))"])
        #expect(atoms[0].filterValue == "/a (b) c")
        #expect(atoms[4].filterValue == "x;y")
        // A `(with …)` modifier is a filter atom of its own with no path: the generator leaves it untested, never a probe.
        let generated = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: ClaudeSettings(), context: canaryContextAllPresent(), planted: nil)
        #expect(generated.first { $0.0.filter == "(with report)" }?.2 == .untested("no path to write"))
        #expect(throws: (any Error).self) { try SeatbeltDenyRules.parse("(version 1) #| never closed (deny x)") }
        #expect(throws: (any Error).self) { try SeatbeltDenyRules.parse("(deny file-read-data (subpath \"/a\")") }
        #expect(try SeatbeltDenyRules.parse("#| only a comment |#").isEmpty)
    }
}
