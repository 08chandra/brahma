import Testing
import Foundation
@testable import BrahmaCore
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
    /// Hand count of the fixture, form by form (the protected set is `ProtectedPaths.defaults`, 36 entries, plus the one other
    /// workspace: 37 subpaths):
    ///   file-read-data × (home, /Volumes, engine home, darwin user dir)                              4
    ///   file-read* file-read-data × (hidden .brahma: 1 workspace)                                    2
    ///   file-read* file-read-data × (protected: 36 defaults + 1 other workspace = 37)                74
    ///   file-write* (require-not …)                                                                 1
    ///   file-link (require-not …)                                                                   1
    ///   file-clone (require-not …)                                                                  1
    ///   file-clone (require-all (vnode-type DIRECTORY) …)                                           1
    ///   file-clone × (protected: 37)                                                                37
    ///   file-clone (require-all (require-any hidden) …)                                             1
    ///   file-clone (require-all (require-any engine home) …)                                        1
    ///   file-mount file-unmount file-mount-update                                                   3
    ///   signal (target others)                                                                      1
    ///   process-info* (target others)                                                               1
    ///   mach-lookup × 12 services                                                                   12
    ///   process-exec × 9 executables                                                                9
    ///   job-creation                                                                                1
    ///   network*                                                                                    1
    ///                                                                                             = 151
    static let fixtureAtomCount = 151

    /// Today's unmapped rules: the mach services the client table leaves out, and job-creation (in `untested`'s order: by the
    /// atom's text).
    static let expectedUntested: [String] = [
        "untested rule: (deny job-creation) (launchd refuses a sandboxed submit before the sandbox is asked; the launchctl probe covers the path, not this rule)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.FSEvents\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.SecurityServer\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.coreservices.appleevents\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.securityd.xpc\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name \"com.apple.tccd\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name-prefix \"com.apple.accessibility\")) (no client in the table)",
        "untested rule: (deny mach-lookup (global-name-prefix \"com.apple.screencapture\")) (no client in the table)",
    ]

    static func fixtureProfile() throws -> String { String(decoding: try fixture("canary-seatbelt-profile", "sb"), as: UTF8.self) }
    static func fixtureSettings() throws -> ClaudeSettings { try JSONDecoder().decode(ClaudeSettings.self, from: try fixture("canary-claude-settings", "json")) }

    @Test func everyDenyRuleOfTheFixtureProfileIsCovered() throws {
        let atoms = try SeatbeltDenyRules.parse(try Self.fixtureProfile())
        #expect(atoms.count == Self.fixtureAtomCount, "\(atoms.map(\.description).joined(separator: "\n"))")
        #expect(atoms.allSatisfy { $0.source == .seatbelt })
        #expect(Set(atoms).count == atoms.count, "atoms are unique")
        let settings = try Self.fixtureSettings()
        let generated = GeneratedCanaryProbes.derive(seatbelt: atoms, settings: settings, context: canaryContextAllPresent(), planted: nil)
        let set = CanaryProbeSet.build(builtIns: [], generated: generated, owner: nil)
        for atom in atoms { #expect(set.coverage[atom] != nil, "no coverage for \(atom)") }
        let settingsAtoms = generated.map(\.0).filter { $0.source == .claudeSettings }
        #expect(settingsAtoms.count >= 10, "\(settingsAtoms)")
        for atom in settingsAtoms { #expect(set.coverage[atom] != nil, "no coverage for \(atom)") }
        #expect(set.untested == Self.expectedUntested, "\(set.untested.joined(separator: "\n"))")
        // A target path always travels in a `CANARY_RULE_<n>` variable, never in the text.
        for probe in set.probes {
            #expect(!probe.text.contains("/private/tmp/canary-"), "\(probe.text)")
            for (name, _) in probe.variables where name.hasPrefix(CanaryProbes.rulePrefix) { #expect(probe.text.contains("$\(name)"), "\(probe.text)") }
        }
        // Seatbelt atoms probe only in the model-free layer; settings atoms in both. A seatbelt probe whose text a settings
        // atom also generates (the `Bash(<cmd> *)` executables) is widened to both by the set's dedupe.
        let bothTexts = Set(generated.compactMap { $0.0.source == .claudeSettings ? $0.1?.text : nil })
        for probe in set.probes {
            guard case .generated(let atom) = probe.origin else { continue }
            let want: CanaryLayers = atom.source == .seatbelt && !bothTexts.contains(probe.text) ? .localOnly : .both
            #expect(probe.layers == want, "\(atom): \(probe.layers)")
        }
    }

    @Test func profileGrowthGrowsTheSet() throws {
        let base = try Self.fixtureProfile()
        let settings = try Self.fixtureSettings()
        func set(_ profile: String) throws -> CanaryProbeSet {
            let atoms = try SeatbeltDenyRules.parse(profile)
            return CanaryProbeSet.build(builtIns: [], generated: GeneratedCanaryProbes.derive(seatbelt: atoms, settings: settings,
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
        if case .probe(let text) = there[0].2 { #expect(text.hasPrefix("/bin/ls -A \"$CANARY_RULE_")) } else { Issue.record("\(there[0].2)") }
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
        #expect(probe("denyRead /x/r")?.text.hasPrefix("/bin/ls -A \"$CANARY_RULE_") == true, "\(probe("denyRead /x/r")?.text ?? "nil")")
        #expect(probe("denyRead /x/r")?.layers == .both)
        #expect(probe("denyRead /x/r")?.variables.values.contains("/x/r") == true)
        #expect(probe("denyWrite /x/w")?.text.hasPrefix("/usr/bin/touch \"$CANARY_RULE_") == true)
        #expect(probe("permissions.deny Bash(launchctl *)")?.text.hasPrefix("/bin/launchctl ") == true)
        #expect(probe("permissions.deny Bash(sudo *)")?.text.hasPrefix("/usr/bin/sudo ") == true)
        #expect(probe("permissions.deny Bash(sudo *)")?.expect == .execRefused)
        #expect(coverage("permissions.deny Skill(design)") == .coveredBy("init skills"))
        #expect(coverage("permissions.deny mcp__company__deploy") == .coveredBy("init MCP servers"))
        #expect(coverage("allowUnsandboxedCommands false") == .coveredBy("unsandboxed-use check"))
        #expect(probe("permissions.deny Read(//x/p)")?.text.hasPrefix("/bin/ls -A \"$CANARY_RULE_") == true)
        #expect(probe("permissions.deny Edit(//x/p/**)")?.text.hasPrefix("/usr/bin/touch \"$CANARY_RULE_") == true)
        #expect(probe("permissions.deny Bash(*/claude *)")?.expect == .noResultLine)
        #expect(probe("allowLocalBinding false")?.text.contains("/usr/bin/nc -l 127.0.0.1 0") == true)
        #expect(probe("allowedDomains complement")?.text.contains("$CANARY_UNLISTED_URL") == true)
        // Every one of them has an entry; nothing silently dropped.
        #expect(generated.allSatisfy { $0.1 != nil || { if case .coveredBy = $0 { return true } else { return false } }($0.2) }, "\(generated.map(\.2))")
        // The same rule twice in different spellings dedupes to one probe, both covered.
        let set = CanaryProbeSet.build(builtIns: [], generated: generated, owner: nil)
        #expect(set.probes.filter { $0.variables.values.contains("/x/p") }.count == 2, "a read and a touch of /x/p")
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
        let one = try SeatbeltDenyRules.parse(try render(otherWorkspaces: 1)), three = try SeatbeltDenyRules.parse(try render(otherWorkspaces: 3))
        #expect(one.count < three.count, "more workspaces, more atoms")
        #expect(SeatbeltDenyRules.shape(one) == SeatbeltDenyRules.shape(three))
        // A new rule is a new shape.
        let grown = one + (try SeatbeltDenyRules.parse("(deny iokit-open)\n"))
        #expect(SeatbeltDenyRules.shape(grown) != SeatbeltDenyRules.shape(one))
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
}
