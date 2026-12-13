import Testing
import Foundation
@testable import BrahmaSafety

/// Plan S Task S7 (spec §6.3, §7.2): `SandboxPolicyFactory.decide` is the only source of Seatbelt policies. For every purpose
/// the decided policy is exactly the one its site built before Plan S (`<purpose>MatchesLegacy`, against a literal
/// `SandboxPolicy` holding the old site's values); Full is for agent-written commands only; the places must be the purpose's
/// own; grants come only from the set's common grants; a helper call never names a place outside its subjects' reach.
@Suite(.scratch) struct SandboxPolicyFactoryTests {
    /// A real temp tree, resolved (`$TMPDIR` sits behind `/var`), with the places every site names.
    struct Tree {
        let root: URL
        let workspace: URL, checkout: URL, run: URL, appData: URL, tools: URL, home: URL, upload: URL, held: URL, unzipped: URL
        let scratch: URL, claudeDir: URL, call: URL, helperDir: URL, helper: URL, ownLab: URL, otherLab: URL, gitDir: URL, out: URL

        init() throws {
            let base = try tempDir().resolvedForSandbox
            root = base
            func dir(_ path: String) throws -> URL {
                let url = base.appending(path: path, directoryHint: .notDirectory)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                return URL(fileURLWithPath: url.path, isDirectory: false)
            }
            workspace = try dir("ws"); checkout = try dir("home/run/checkouts/r1"); run = try dir("home/run/exports/p1")
            appData = try dir("ws/.brahma/preview/apps/mac"); tools = try dir("home/releases/tools/vercel")
            home = try dir("home/releases/R-1/home"); upload = try dir("home/releases/R-1/upload")
            held = try dir("staging/.zip"); unzipped = try dir("staging/.unzip"); scratch = try dir("scratch")
            claudeDir = try dir("bin/claude-dir"); call = try dir("helper-calls/c1"); helperDir = try dir("bin/helper")
            ownLab = try dir("ws/.brahma/labs/a"); otherLab = try dir("ws/.brahma/labs/b"); gitDir = try dir("ws/.git")
            out = try dir("pdf/out")
            helper = helperDir.appending(path: "brahma-helper")
            try Data("#!/bin/sh\n".utf8).write(to: helper)
        }

        func place(_ url: URL, _ kind: PlaceKind = .directory) throws -> Place { try Place.verify(url, kind: kind, under: root) }
    }

    static let baseline = SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [],
                                          darwinUserTemp: nil, darwinUserCache: nil)

    static func agent(_ id: String = "a", profile: PermissionProfile = .workspace, grants: [String] = []) -> Principal {
        .agent(AgentPrincipal(agentId: id, companyId: "c1", role: "engineer", profile: profile, grantDomains: grants))
    }

    static func set(_ members: [Principal], owner: PermissionProfile = .workspace) -> PrincipalSet {
        PrincipalSet(companyId: "c1", members: members, ownerProfile: owner)
    }

    static let sandboxedSet = set([agent()])
    static let engineSet = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)
    static let domains = ["*.stripe.com", "registry.npmjs.org"]

    /// The legacy literal, validated the way the runner validated it before Plan S.
    static func legacy(_ writable: [URL], _ readable: [URL], _ network: SandboxNetwork, toolchain: Bool,
                       _ shape: (inout SandboxPolicy) -> Void = { _ in }) throws -> ValidatedPolicy {
        var p = SandboxPolicy(writable: writable, readable: readable, network: network, toolchain: toolchain)
        shape(&p)
        return try SandboxPolicyCheck.validate(p, baseline: baseline)
    }

    /// A helper call's policy shape (Ruling S8-R1): deny-default, running only `<helperDir>/brahma-helper`, writing only the
    /// call dir, with no tool of its own.
    static func helperShape(_ t: Tree) -> (inout SandboxPolicy) -> Void {
        { p in
            p.confined = SandboxConfinement(executables: [t.helper], readableFiles: [], listableDirectories: [], writableFiles: [],
                                            writableTrees: [t.call], childExecutables: [])
        }
    }

    static func sandboxed(_ d: PolicyDecision, sourceLocation: SourceLocation = #_sourceLocation) -> ValidatedPolicy? {
        guard case .sandboxed(let v) = d else { Issue.record("not sandboxed: \(d)", sourceLocation: sourceLocation); return nil }
        return v
    }

    /// A reach given is bound as `HelperReach.of` binds it: to the call's set, and (Ruling S8-R4) to its workspace (its first
    /// allowed entry), which the baseline then lists as a company workspace, the set's company's own (Ruling S9-R3).
    static func decide(_ purpose: Purpose, _ places: PurposePlaces, principals: PrincipalSet = sandboxedSet,
                       network given: NetworkScope? = nil, reach: Reach? = nil) -> PolicyDecision {
        // The company's domains by default; S9b: a helper call has none (`httpsProbe`: its one site host).
        let network: NetworkScope
        switch purpose {
        case _ where given != nil: network = given ?? .none
        case .helper(.httpsProbe): network = .fixed(["site.example"])
        case .helper: network = .none
        default: network = .fixed(domains)
        }
        let workspace = reach?.allowed.first
        var b = baseline
        if let workspace {
            b.companyWorkspaces = [URL(fileURLWithPath: workspace, isDirectory: false)]
            b.companyWorkspaceById = [principals.companyId: URL(fileURLWithPath: workspace, isDirectory: false)]   // S9-R3
        }
        return SandboxPolicyFactory.decide(purpose, principals: principals, places: places, network: network, baseline: b,
                                           reach: reach?.bound(to: principals, workspace: workspace))
    }

    // MARK: One per purpose: the decided policy is the old site's

    /// `Sandbox/SandboxedCheckRunner.swift`: writable `[checkout]`, readable `[workspace]`, `.outbound(companyDomains)`, toolchain.
    @Test func checkMatchesLegacy() throws {
        let t = try Tree()
        for kind in [CheckKind.submit, .merge, .mergeQueue] {
            let v = Self.sandboxed(Self.decide(.check(kind), .check(checkout: try t.place(t.checkout), workspace: try t.place(t.workspace))))
            #expect(v == (try Self.legacy([t.checkout], [t.workspace], .outbound(allow: Self.domains), toolchain: true)))
        }
    }

    /// `Preview/PreviewModel.swift` (`PreviewPolicy.server`): writable/readable `[run]`, `.loopbackListen(domains, [port])`, toolchain.
    @Test func previewServerMatchesLegacy() throws {
        let t = try Tree()
        let v = Self.sandboxed(Self.decide(.previewServer(port: LoopbackPort(41_000)), .previewServer(run: try t.place(t.run))))
        #expect(v == (try Self.legacy([t.run], [t.run], .loopbackListen(allow: Self.domains, ports: [41_000]), toolchain: true)))
        // A number that is no port gives no port, as `UInt16(exactly:)` did.
        let none = Self.sandboxed(Self.decide(.previewServer(port: LoopbackPort(70_000)), .previewServer(run: try t.place(t.run))))
        #expect(none == (try Self.legacy([t.run], [t.run], .loopbackListen(allow: Self.domains, ports: []), toolchain: true)))
    }

    /// `Preview/PreviewKinds.swift` (`oneShot`): writable/readable `[run]`, `.outbound(domains)`, no toolchain.
    @Test func previewOneShotMatchesLegacy() throws {
        let t = try Tree()
        let v = Self.sandboxed(Self.decide(.previewOneShot, .previewOneShot(run: try t.place(t.run))))
        #expect(v == (try Self.legacy([t.run], [t.run], .outbound(allow: Self.domains), toolchain: false)))
    }

    /// `Preview/PreviewKinds.swift` (`appleBuild`): as `oneShot`, with the toolchain.
    @Test func appleBuildMatchesLegacy() throws {
        let t = try Tree()
        let v = Self.sandboxed(Self.decide(.appleBuild, .appleBuild(run: try t.place(t.run))))
        #expect(v == (try Self.legacy([t.run], [t.run], .outbound(allow: Self.domains), toolchain: true)))
    }

    /// `Preview/PreviewKinds.swift` (`guiApp`): writable `[appData]` named logically, readable `[run]`, `.outbound`, toolchain.
    /// A link at the app-data place (left by the app's previous run) fails the policy check instead of widening the grant.
    @Test func guiAppMatchesLegacy() throws {
        let t = try Tree()
        let ws = try t.place(t.workspace)
        let logical = t.workspace.appending(path: ".brahma/preview/apps/mac", directoryHint: .notDirectory)
        let v = Self.sandboxed(Self.decide(.guiApp(surface: "mac"), .guiApp(run: try t.place(t.run), appData: try Place.logical(logical, under: ws))))
        #expect(v == (try Self.legacy([logical], [t.run], .outbound(allow: Self.domains), toolchain: true)))
        try FileManager.default.removeItem(at: t.appData)
        try FileManager.default.createSymbolicLink(at: t.appData, withDestinationURL: t.scratch)
        guard case .refused = Self.decide(.guiApp(surface: "mac"), .guiApp(run: try t.place(t.run), appData: try Place.logical(logical, under: ws))) else {
            Issue.record("a linked app-data place was not refused"); return
        }
    }

    /// `Release/ReleaseExecutor.swift`, both shapes: the tool install (writable/readable `[tools]`) and a token step
    /// (writable `[home, cwd]`, readable `[cwd, tools]`), each `.outbound(provider list)` with the toolchain.
    @Test func releaseToolMatchesLegacy() throws {
        let t = try Tree()
        let install = Self.sandboxed(Self.decide(.releaseTool, .releaseTool(writable: [try t.place(t.tools)], readable: [try t.place(t.tools)]),
                                                 principals: Self.engineSet, network: .fixed(["registry.npmjs.org"])))
        #expect(install == (try Self.legacy([t.tools], [t.tools], .outbound(allow: ["registry.npmjs.org"]), toolchain: true)))
        let token = Self.sandboxed(Self.decide(.releaseTool, .releaseTool(writable: [try t.place(t.home), try t.place(t.upload)],
                                                                          readable: [try t.place(t.upload), try t.place(t.tools)]),
                                               principals: Self.engineSet, network: .fixed(["api.vercel.com", "vercel.com"])))
        #expect(token == (try Self.legacy([t.home, t.upload], [t.upload, t.tools], .outbound(allow: ["api.vercel.com", "vercel.com"]),
                                          toolchain: true)))
    }

    /// `Store/Store+Release.swift` (`smokePolicy`, also the release build): writable/readable `[export]`, `.outbound`, toolchain.
    @Test func releaseSmokeMatchesLegacy() throws {
        let t = try Tree()
        let v = Self.sandboxed(Self.decide(.releaseSmoke, .releaseSmoke(dir: try t.place(t.run))))
        #expect(v == (try Self.legacy([t.run], [t.run], .outbound(allow: Self.domains), toolchain: true)))
    }

    /// `Hosting/ProviderProbe.swift`, both shapes (the executor's install and token step, as the probe runs them).
    @Test func providerProbeMatchesLegacy() throws {
        let t = try Tree()
        let install = Self.sandboxed(Self.decide(.providerProbe, .providerProbe(writable: [try t.place(t.tools)], readable: [try t.place(t.tools)]),
                                                 principals: Self.engineSet, network: .fixed(["registry.npmjs.org"])))
        #expect(install == (try Self.legacy([t.tools], [t.tools], .outbound(allow: ["registry.npmjs.org"]), toolchain: true)))
        let token = Self.sandboxed(Self.decide(.providerProbe, .providerProbe(writable: [try t.place(t.home), try t.place(t.upload)],
                                                                              readable: [try t.place(t.upload), try t.place(t.tools)]),
                                               principals: Self.engineSet, network: .fixed(["api.vercel.com"])))
        #expect(token == (try Self.legacy([t.home, t.upload], [t.upload, t.tools], .outbound(allow: ["api.vercel.com"]), toolchain: true)))
    }

    /// `Extensions/ExtensionValidator.swift`: writable `[scratch]`, readable the claude binary's directory, nothing else.
    @Test func extensionValidateMatchesLegacy() throws {
        let t = try Tree()
        let v = Self.sandboxed(Self.decide(.extensionValidate, .extensionValidate(scratch: try t.place(t.scratch), readable: [try t.place(t.claudeDir)]),
                                           principals: Self.set([.external(source: "acme/tool")]), network: .none))
        #expect(v == (try Self.legacy([t.scratch], [t.claudeDir], .none, toolchain: false)))
    }

    /// `Engine/Doctor+Extensions.swift`: as `extensionValidate`, for the doctor's fixture plugin.
    @Test func doctorExtensionsMatchesLegacy() throws {
        let t = try Tree()
        let v = Self.sandboxed(Self.decide(.doctorExtensions, .doctorExtensions(scratch: try t.place(t.scratch), readable: [try t.place(t.claudeDir)]),
                                           principals: Self.engineSet, network: .none))
        #expect(v == (try Self.legacy([t.scratch], [t.claudeDir], .none, toolchain: false)))
    }

    /// `Safety/SandboxCanary.swift`, both runs: the backend probe (writable `[cwd]`, nothing readable) and the local layer
    /// (writable the scratch then the turn's writable places, readable the turn's readable places), no network, no toolchain.
    @Test func canaryMatchesLegacy() throws {
        let t = try Tree()
        let backend = Self.sandboxed(Self.decide(.canary(.backend), .canary(writable: [try t.place(t.scratch)], readable: []),
                                                 principals: Self.engineSet, network: .none))
        #expect(backend == (try Self.legacy([t.scratch], [], .none, toolchain: false)))
        let local = Self.sandboxed(Self.decide(.canary(.localLayer), .canary(writable: [try t.place(t.scratch), try t.place(t.ownLab)],
                                                                             readable: [try t.place(t.workspace)]),
                                               principals: Self.engineSet, network: .none))
        #expect(local == (try Self.legacy([t.scratch, t.ownLab], [t.workspace], .none, toolchain: false)))
    }

    /// `.helper(op)` (spec §6.4.4; no site before Plan S): writable the call dir, readable the targets and the helper's own
    /// directory, no network (an https probe: its one base host), never the toolchain.
    @Test func helperMatchesLegacy() throws {
        let t = try Tree()
        let ws = try t.place(t.workspace)
        let places = PurposePlaces.helper(op: .worktreeDiff, targets: [try t.place(t.ownLab), try t.place(t.gitDir)], call: try t.place(t.call),
                                          helperDir: try t.place(t.helperDir))
        let v = Self.sandboxed(Self.decide(.helper(.worktreeDiff), places, network: .none, reach: .owner(workspace: ws)))
        #expect(v == (try Self.legacy([t.call], [t.ownLab, t.gitDir, t.helperDir], .none, toolchain: false, Self.helperShape(t))))
        let probe = Self.sandboxed(Self.decide(.helper(.httpsProbe), .helper(op: .httpsProbe, targets: [], call: try t.place(t.call),
                                                                             helperDir: try t.place(t.helperDir)),
                                               network: .fixed(["site.example"]), reach: .owner(workspace: ws)))
        // S9b: the probe's own tool (the system curl) and its CA bundle and LibreSSL configuration.
        #expect(probe == (try Self.legacy([t.call], [t.helperDir], .outbound(allow: ["site.example"]), toolchain: false) { p in
            p.confined = SandboxConfinement(executables: [t.helper],
                                            readableFiles: [URL(fileURLWithPath: "/private/etc/ssl/cert.pem"), URL(fileURLWithPath: "/private/etc/ssl/openssl.cnf")],
                                            listableDirectories: [], writableFiles: [], writableTrees: [t.call],
                                            childExecutables: [URL(fileURLWithPath: "/usr/bin/curl")])
        }))
    }

    /// S9b (plan: `.helper(.httpsProbe)` may carry `.outbound(allow: [host])` with exactly one domain, and no other helper op
    /// may have network except `loopbackConnect`): two domains, an IP literal, a wildcard, WebFetch domains or local binding
    /// are refused for the probe; any domain for every other op.
    @Test func helperNetworkIsOneHostForTheProbeOnly() throws {
        let t = try Tree()
        func places(_ op: HelperOp) throws -> PurposePlaces {
            .helper(op: op, targets: [], call: try t.place(t.call), helperDir: try t.place(t.helperDir))
        }
        let one = Self.sandboxed(Self.decide(.helper(.httpsProbe), try places(.httpsProbe), principals: Self.engineSet, network: .fixed(["site.example"])))
        #expect(one?.network == .outbound(allow: ["site.example"]))
        var web = NetworkScope.fixed(["site.example"]); web.webDomains = ["site.example"]
        var binding = NetworkScope.fixed(["site.example"]); binding.allowLocalBinding = true
        for scope in [NetworkScope.fixed(["a.example", "b.example"]), .fixed(["10.0.0.1"]), .fixed(["*.site.example"]), .fixed([]), web, binding] {
            guard case .refused = Self.decide(.helper(.httpsProbe), try places(.httpsProbe), principals: Self.engineSet, network: scope) else {
                Issue.record("httpsProbe took \(scope)"); continue
            }
        }
        // S9b fix round 1 (Ruling S9b-R1): `httpsProbe` is placeless, as `loopbackHTTP` is: it reads no place of its
        // subjects (its target is bound by the one-host policy, the egress proxy and the owner-approved release record),
        // so any subjects (an unknown member included) get the same policy with no reach, and a target named is refused.
        #expect(HelperOp.placelessOps == [.loopbackHTTP, .httpsProbe])
        for subjects in [Self.set([.unknown(reason: "ghost-agent")]), Self.sandboxedSet, Self.set([.owner(companyId: "c1")])] {
            #expect(Self.sandboxed(Self.decide(.helper(.httpsProbe), try places(.httpsProbe), principals: subjects,
                                               network: .fixed(["site.example"]))) == one, "\(subjects)")
            let named = PurposePlaces.helper(op: .httpsProbe, targets: [try t.place(t.ownLab)], call: try t.place(t.call), helperDir: try t.place(t.helperDir))
            guard case .refused = Self.decide(.helper(.httpsProbe), named, principals: subjects, network: .fixed(["site.example"]),
                                              reach: Self.agentReach(t, try t.place(t.workspace))) else {
                Issue.record("an httpsProbe call named a target"); continue
            }
        }
        var loopbackAndDomain = NetworkScope.loopback(4100); loopbackAndDomain.allowedDomains = ["site.example"]
        for op in HelperOp.allCases where op != .httpsProbe {
            let scope = op == .loopbackHTTP || op == .selftest ? loopbackAndDomain : NetworkScope.fixed(["site.example"])
            guard case .refused = Self.decide(.helper(op), try places(op), principals: Self.engineSet, network: scope) else {
                Issue.record("\(op) took a domain"); continue
            }
        }
    }

    /// `Refs/SandboxedPDFReader.swift` (spec §14.1's added site): the deny-default profile running only the helper, reading
    /// only the held copy, writing nothing of its own, with the memory limit.
    @Test func pdfReaderMatchesLegacy() throws {
        let t = try Tree()
        let v = Self.sandboxed(Self.decide(.pdfReader(memoryLimit: 1 << 30), .pdfReader(helper: try t.place(t.helper, .file), held: try t.place(t.held),
                                                                                        out: try t.place(t.out)),
                                           principals: Self.engineSet, network: .none))
        #expect(v == (try Self.legacy([t.out], [t.held], .none, toolchain: false) { p in
            p.confined = SandboxConfinement(executables: [t.helper], readableFiles: [t.helper], listableDirectories: [t.helperDir], writableFiles: [])
            p.memoryLimit = 1 << 30
        }))
    }

    /// `Refs/TextExtract.swift` until S12: `legacyExtract`, unchanged from today.
    @Test func legacyExtractMatchesLegacy() throws {
        let t = try Tree()
        let v = Self.sandboxed(SandboxPolicyFactory.legacyExtract(unzipped: try t.place(t.out), held: try t.place(t.held),
                                                                  program: try t.place(t.helper, .file), memoryLimit: 1 << 30,
                                                                  baseline: Self.baseline))
        #expect(v == (try Self.legacy([t.out], [t.held], .none, toolchain: false) { p in
            p.confined = SandboxConfinement(executables: [t.helper], readableFiles: [], listableDirectories: [], writableFiles: [])
            p.memoryLimit = 1 << 30
        }))
    }

    // MARK: The rules

    static let everyPurpose: [Purpose] = [
        .check(.submit), .previewServer(port: LoopbackPort(41_000)), .previewOneShot, .appleBuild, .guiApp(surface: "mac"), .releaseTool,
        .releaseSmoke, .providerProbe, .extensionValidate, .doctorExtensions, .canary(.backend), .helper(.worktreeDiff),
        .pdfReader(memoryLimit: 1 << 30),
    ]

    /// Each purpose with its own places, for the rule tests.
    static func places(_ purpose: Purpose, _ t: Tree) throws -> PurposePlaces {
        switch purpose {
        case .check: return .check(checkout: try t.place(t.checkout), workspace: try t.place(t.workspace))
        case .previewServer: return .previewServer(run: try t.place(t.run))
        case .previewOneShot: return .previewOneShot(run: try t.place(t.run))
        case .appleBuild: return .appleBuild(run: try t.place(t.run))
        case .guiApp: return .guiApp(run: try t.place(t.run), appData: try t.place(t.appData))
        case .releaseTool: return .releaseTool(writable: [try t.place(t.tools)], readable: [try t.place(t.tools)])
        case .releaseSmoke: return .releaseSmoke(dir: try t.place(t.run))
        case .providerProbe: return .providerProbe(writable: [try t.place(t.tools)], readable: [try t.place(t.tools)])
        case .extensionValidate: return .extensionValidate(scratch: try t.place(t.scratch), readable: [try t.place(t.claudeDir)])
        case .doctorExtensions: return .doctorExtensions(scratch: try t.place(t.scratch), readable: [try t.place(t.claudeDir)])
        case .canary: return .canary(writable: [try t.place(t.scratch)], readable: [])
        case .helper(let op): return .helper(op: op, targets: [try t.place(t.ownLab)], call: try t.place(t.call), helperDir: try t.place(t.helperDir))
        case .pdfReader: return .pdfReader(helper: try t.place(t.helper, .file), held: try t.place(t.held), out: try t.place(t.out))
        }
    }

    /// Full opt-out only for purposes that run agent-written commands, with every subject Full-eligible and the company's
    /// own profile Full (spec §6.3.2); a helper call never runs Full.
    @Test func fullOnlyForCodeRunningPurposes() throws {
        let t = try Tree()
        let allFull = Self.set([Self.agent(profile: .full), .owner(companyId: "c1")], owner: .full)
        #expect(allFull.allFull)
        let ws = try t.place(t.workspace)
        guard case .sandboxed = Self.decide(.helper(.worktreeDiff), try Self.places(.helper(.worktreeDiff), t), principals: allFull,
                                            reach: .owner(workspace: ws)) else {
            Issue.record("a helper call ran Full"); return
        }
        guard case .fullOptOut(let optOut) = Self.decide(.check(.submit), try Self.places(.check(.submit), t), principals: allFull) else {
            Issue.record("a Full company's check was not Full"); return
        }
        #expect(!optOut.reason.isEmpty)
        let codeRunning: Set<String> = ["check", "previewServer", "previewOneShot", "appleBuild", "guiApp", "releaseTool", "releaseSmoke"]
        for purpose in Self.everyPurpose {
            let places = try Self.places(purpose, t)
            let decided = Self.decide(purpose, places, principals: allFull, reach: .owner(workspace: ws))
            switch decided {
            case .fullOptOut: #expect(codeRunning.contains(places.name), "\(purpose) ran Full")
            case .sandboxed: #expect(!codeRunning.contains(places.name), "\(purpose) did not run Full in a Full company")
            case .refused(let why): Issue.record("\(purpose) refused: \(why)")
            }
            // The company's own profile not Full, or a member not Full-eligible: never Full.
            for spoiler in [Self.set([Self.agent(profile: .full)], owner: .workspace), Self.set([Self.agent(profile: .full), Self.agent("b")], owner: .full),
                            Self.set([Self.agent(profile: .full), .unknown(reason: "no setter")], owner: .full),
                            Self.set([.owner(companyId: "c1"), .engine], owner: .full), Self.set([.external(source: "x")], owner: .full)] {
                if case .fullOptOut = Self.decide(purpose, places, principals: spoiler, reach: .owner(workspace: ws)) {
                    Issue.record("\(purpose) ran Full for \(spoiler.members)")
                }
            }
        }
    }

    /// The places must be the purpose's own case (spec §6.3.1): anything else is refused, so a caller cannot slip extra
    /// places in.
    @Test func mismatchedPlacesRefused() throws {
        let t = try Tree()
        guard case .refused = Self.decide(.check(.submit), .previewServer(run: try t.place(t.run))) else {
            Issue.record("a check took a preview server's places"); return
        }
        for purpose in Self.everyPurpose {
            for other in Self.everyPurpose where other != purpose {
                let places = try Self.places(other, t)
                if places.name == (try Self.places(purpose, t)).name { continue }
                guard case .refused = Self.decide(purpose, places, reach: .owner(workspace: try t.place(t.workspace))) else {
                    Issue.record("\(purpose) took \(places.name)'s places"); continue
                }
            }
        }
        // A helper's places for another op.
        guard case .refused = Self.decide(.helper(.worktreeDiff), try Self.places(.helper(.stageCopy), t),
                                          reach: .owner(workspace: try t.place(t.workspace))) else {
            Issue.record("a helper call took another op's places"); return
        }
    }

    /// B3 through the factory: a preview server reaches the set's common grants; a set with an unknown (or external, or
    /// engine) member gets none (S6-8); no other purpose takes grants.
    @Test func unknownGetsNoGrants() throws {
        let t = try Tree()
        let place = PurposePlaces.previewServer(run: try t.place(t.run))
        func domains(_ d: PolicyDecision) -> [String] {
            guard case .sandboxed(let v) = d, case .loopbackListen(let allow, _) = v.network else { return ["<not a server>"] }
            return allow
        }
        let granted = Self.set([Self.agent("a", grants: ["grant.example", "both.example"]), Self.agent("b", grants: ["both.example"])])
        #expect(domains(Self.decide(.previewServer(port: LoopbackPort(41_000)), place, principals: granted))
                == (Self.domains + ["both.example"]).sorted())
        for spoiler: Principal in [.unknown(reason: "no setter"), .external(source: "x"), .engine] {
            let spoiled = Self.set([Self.agent("a", grants: ["grant.example"]), spoiler])
            #expect(domains(Self.decide(.previewServer(port: LoopbackPort(41_000)), place, principals: spoiled)) == Self.domains,
                    "\(spoiler) took no grant away")
        }
        // Grants are a preview server's only: a check of the same set reaches the company's domains alone.
        guard case .sandboxed(let check) = Self.decide(.check(.submit), try Self.places(.check(.submit), t), principals: granted) else {
            Issue.record("check refused"); return
        }
        #expect(check.network == .outbound(allow: Self.domains))
    }

    /// An agent's reach as the engine builds it from its layout (spec §6.4.4): the workspace minus the `.git` internals, the
    /// engine-only `.brahma` children and the OTHER agents' labs and notes, plus its own lab and notes.
    static func agentReach(_ t: Tree, _ ws: Place, me: String = "a", spell: (URL) -> String = { $0.path }) -> Reach {
        let other = me == "a" ? "b" : "a"
        let dot = t.workspace.appending(path: ".brahma")
        return .agent(workspace: ws, denied: [spell(t.gitDir), spell(dot.appending(path: "labs/\(other)")), spell(dot.appending(path: "notes/\(other)")),
                                              spell(dot.appending(path: "trash"))],
                      own: [spell(dot.appending(path: "labs/\(me)")), spell(dot.appending(path: "notes/\(me)"))])
    }

    static func helperCall(_ t: Tree, _ target: URL, _ kind: PlaceKind = .directory, _ principals: PrincipalSet, _ reach: Reach?) throws -> PolicyDecision {
        decide(.helper(.worktreeDiff), .helper(op: .worktreeDiff, targets: [try t.place(target, kind)], call: try t.place(t.call),
                                               helperDir: try t.place(t.helperDir)),
               principals: principals, network: .none, reach: reach)
    }

    /// A helper call is refused when a place it names is outside its subjects' reach (spec §6.4.4): another agent's lab,
    /// the repository's `.git` internals, a place outside the workspace; an agent or owner subject with no reach given is
    /// refused too; an engine-only set reaches its purpose's places.
    /// S7 fix round 1, I1: reach is the whole granted SUBTREE (spec §10.1, `readable ∪ writable ⊆ reach`): a directory whose
    /// subtree holds a denied place (the workspace, `.brahma`, `.brahma/labs`: other agents' labs, notes and the repository's
    /// `.git`) is refused for an agent, though the directory itself is not denied.
    @Test func placesOutsideReachRefused() throws {
        let t = try Tree()
        let ws = try t.place(t.workspace)
        let agentReach = Self.agentReach(t, ws)
        func call(_ target: URL, _ principals: PrincipalSet, _ reach: Reach?) throws -> PolicyDecision {
            try Self.helperCall(t, target, .directory, principals, reach)
        }
        let a = Self.set([Self.agent("a")])
        for outside in [t.otherLab, t.gitDir, t.scratch, t.root] {
            guard case .refused = try call(outside, a, agentReach) else { Issue.record("\(outside.path) was in the agent's reach"); continue }
        }
        // I1: the directories above the denied places. Each is no denied place itself, but its subtree holds one.
        let dot = t.workspace.appending(path: ".brahma", directoryHint: .notDirectory)
        for above in [t.workspace, dot, dot.appending(path: "labs", directoryHint: .notDirectory),
                      dot.appending(path: "notes", directoryHint: .notDirectory)] {
            try FileManager.default.createDirectory(at: above, withIntermediateDirectories: true)
            guard case .refused = try call(above, a, agentReach) else {
                Issue.record("\(above.path) was in the agent's reach, with other agents' places below it"); continue
            }
        }
        guard case .sandboxed = try call(t.ownLab, a, agentReach) else { Issue.record("its own lab was out of reach"); return }
        // A directory with no denied place below it, and a file, stay in reach.
        guard case .sandboxed = try call(t.appData.deletingLastPathComponent(), a, agentReach) else {
            Issue.record("a directory with nothing denied below it was out of reach"); return
        }
        let file = t.workspace.appending(path: "README.md")
        try Data("x".utf8).write(to: file)
        guard case .sandboxed = try Self.helperCall(t, file, .file, a, agentReach) else { Issue.record("a workspace file was out of reach"); return }
        guard case .sandboxed = try call(t.appData.deletingLastPathComponent(), Self.set([.owner(companyId: "c1")]), .owner(workspace: ws)) else {
            Issue.record("the owner's workspace was out of reach"); return
        }
        // The owner reaches the whole workspace, so the workspace itself too.
        guard case .sandboxed = try call(t.workspace, Self.set([.owner(companyId: "c1")]), .owner(workspace: ws)) else {
            Issue.record("the owner's own workspace was out of the owner's reach"); return
        }
        guard case .refused = try call(t.scratch, Self.set([.owner(companyId: "c1")]), .owner(workspace: ws)) else {
            Issue.record("outside the workspace was in the owner's reach"); return
        }
        // The intersection: the agent's own lab is outside another agent's reach.
        let bReach = Self.agentReach(t, ws, me: "b")
        guard case .refused = try call(t.ownLab, Self.set([Self.agent("a"), Self.agent("b")]), agentReach.intersection(bReach)) else {
            Issue.record("a lab was in both agents' reach"); return
        }
        guard case .refused = try call(t.ownLab, a, nil) else { Issue.record("an agent subject with no reach was not refused"); return }
        guard case .sandboxed = try call(t.scratch, Self.engineSet, nil) else { Issue.record("an engine call's own place was refused"); return }
    }

    /// S7 fix round 1, I2: the engine may spell a deny (or an own place) through a link above the workspace (the logical
    /// `/var` of `$TMPDIR` against the resolved `/private/var`, a workspace kept behind a link). Such a deny still denies;
    /// an entry that is not inside the resolved workspace at all refuses everything (a deny-all reach), never drops out.
    @Test func unresolvedDenySpellingStillDenies() throws {
        let t = try Tree()
        let ws = try t.place(t.workspace)
        // `alias` names the tree's root through a link, as `/var` names `/private/var` (kept inside the test's own scratch).
        let alias = t.root.appending(path: "alias", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: t.root)
        func spelled(_ url: URL) -> String { alias.path + String(url.path.dropFirst(t.root.path.count)) }
        #expect(spelled(t.otherLab) != t.otherLab.path)
        let reach = Self.agentReach(t, ws, spell: spelled)
        let a = Self.set([Self.agent("a")])
        for denied in [t.otherLab, t.gitDir] {
            guard case .refused = try Self.helperCall(t, denied, .directory, a, reach) else {
                Issue.record("\(denied.path), denied as \(spelled(denied)), was in the agent's reach"); continue
            }
        }
        // The own lab, spelled the same way, is still its own.
        guard case .sandboxed = try Self.helperCall(t, t.ownLab, .directory, a, reach) else { Issue.record("its own lab was out of reach"); return }
        // A deny or own entry outside the workspace (an engine bug, or a relative spelling) refuses every place.
        for broken in [Reach.agent(workspace: ws, denied: [t.scratch.path], own: [t.ownLab.path]),
                       Reach.agent(workspace: ws, denied: [t.otherLab.path], own: [t.scratch.path]),
                       Reach.agent(workspace: ws, denied: ["ws/.brahma/labs/b"], own: [t.ownLab.path])] {
            guard case .refused = try Self.helperCall(t, t.ownLab, .directory, a, broken) else {
                Issue.record("a reach with an entry outside the workspace admitted a place: \(broken)"); continue
            }
        }
        // An own place that is a link (the agent replaced its lab with one) is not followed into a widened grant.
        try FileManager.default.removeItem(at: t.ownLab)
        try FileManager.default.createSymbolicLink(at: t.ownLab, withDestinationURL: t.otherLab)
        guard case .refused = try Self.helperCall(t, t.otherLab, .directory, a, Self.agentReach(t, ws)) else {
            Issue.record("a linked own lab put another agent's lab in reach"); return
        }
    }

    /// S7 fix round 1, I2 (the controller's detail): both sides are compared canonically, resolved and case-folded. A deny or
    /// own entry the engine spelled in another case still meets the resolved target; a deny that cannot be resolved (a link
    /// at it, an unsafe character, a `..` part) is a deny of the whole workspace: the reach admits nothing, the own lab and a
    /// plain source directory included.
    @Test func canonicalComparisonAndUnresolvableDenies() throws {
        let t = try Tree()
        let ws = try t.place(t.workspace)
        let a = Self.set([Self.agent("a")])
        let src = t.workspace.appending(path: "src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        // Mixed case in the parent (`.BRAHMA`) and the entry itself (`B`, `A`, `.GIT`).
        func shout(_ url: URL) -> String {
            url.deletingLastPathComponent().path.replacingOccurrences(of: ".brahma", with: ".BRAHMA") + "/" + url.lastPathComponent.uppercased()
        }
        let mixed = Self.agentReach(t, ws, spell: shout)
        #expect(mixed.problem == nil, "\(String(describing: mixed.problem))")
        #expect(mixed.denied.contains { SandboxPath.key($0) == SandboxPath.key(t.otherLab.path) }, "\(mixed.denied)")
        guard case .refused = try Self.helperCall(t, t.otherLab, .directory, a, mixed) else { Issue.record("a deny spelled in another case did not deny"); return }
        guard case .refused = try Self.helperCall(t, t.gitDir, .directory, a, mixed) else { Issue.record(".GIT did not deny .git"); return }
        guard case .sandboxed = try Self.helperCall(t, t.ownLab, .directory, a, mixed) else { Issue.record("an own place spelled in another case was out of reach"); return }
        guard case .sandboxed = try Self.helperCall(t, src, .directory, a, mixed) else { Issue.record("a source directory was out of reach"); return }
        // Denies that cannot be resolved.
        let linked = t.workspace.appending(path: ".brahma/linked-deny")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: t.scratch)
        for deny in [linked.path, t.gitDir.path + "\u{0}x", t.workspace.path + "/.brahma/../.git", t.workspace.path] {
            let reach = Reach.agent(workspace: ws, denied: [deny], own: [t.ownLab.path])
            #expect(reach.problem != nil, "\(deny.debugDescription) was taken as a deny")
            for target in [t.ownLab, src] {
                guard case .refused = try Self.helperCall(t, target, .directory, a, reach) else {
                    Issue.record("an unresolvable deny \(deny.debugDescription) left \(target.lastPathComponent) in reach"); continue
                }
            }
        }
        // A deny missing on disk (the trash not yet made) resolves through its parent and denies nothing else.
        let absent = Reach.agent(workspace: ws, denied: [t.workspace.path + "/.brahma/trash"], own: [t.ownLab.path])
        #expect(absent.problem == nil)
        guard case .sandboxed = try Self.helperCall(t, src, .directory, a, absent) else { Issue.record("an absent deny closed the reach"); return }
    }

    /// Ruling S7-R2: a worktree op's git common dir is an ENGINE place (`engine:`), supplied from the engine's records: the
    /// helper reads it without its being in the agent's reach, while the same directory named as a target is refused.
    @Test func enginePlacesAreExemptFromReach() throws {
        let t = try Tree()
        let ws = try t.place(t.workspace)
        let a = Self.set([Self.agent("a")])
        let reach = Self.agentReach(t, ws)
        guard case .refused = try Self.helperCall(t, t.gitDir, .directory, a, reach) else { Issue.record(".git as a target was in the agent's reach"); return }
        let places = PurposePlaces.helper(op: .worktreeDiff, targets: [try t.place(t.ownLab)], call: try t.place(t.call),
                                          helperDir: try t.place(t.helperDir), engine: [try t.place(t.gitDir)])
        let v = Self.sandboxed(Self.decide(.helper(.worktreeDiff), places, principals: a, network: .none, reach: reach))
        #expect(v == (try Self.legacy([t.call], [t.ownLab, t.helperDir, t.gitDir], .none, toolchain: false, Self.helperShape(t))))
    }
    // MARK: Plan S Task S8

    /// S7 fix re-review m2: the helper's own places are directories, and an `engine:` place (the git common dir, Ruling S7-R2)
    /// only for the worktree ops; any other op naming one is refused.
    @Test func helperEnginePlacesOnlyForWorktreeOps() throws {
        let t = try Tree()
        let ws = try t.place(t.workspace)
        let a = Self.set([Self.agent("a")])
        let reach = Self.agentReach(t, ws)
        for op in HelperOp.allCases {
            let places = PurposePlaces.helper(op: op, targets: [try t.place(t.ownLab)], call: try t.place(t.call),
                                              helperDir: try t.place(t.helperDir), engine: [try t.place(t.gitDir)])
            let network: NetworkScope = op == .httpsProbe ? .fixed(["site.example"]) : (op == .loopbackHTTP ? .loopback(4000) : .none)
            let decided = Self.decide(.helper(op), places, principals: a, network: network, reach: reach)
            switch op {
            case .worktreeDiff, .worktreeStatus, .worktreeCommit:
                guard case .sandboxed = decided else { Issue.record("\(op) with its common dir was refused: \(decided)"); continue }
            case .loopbackHTTP, .httpsProbe, .stageCopy, .extractText, .selftest:
                guard case .refused = decided else { Issue.record("\(op) took an engine place"); continue }
            }
        }
        // A file is no call dir, helper dir or engine place.
        let file = t.helperDir.appending(path: "brahma-helper")
        for places in [PurposePlaces.helper(op: .worktreeDiff, targets: [], call: try t.place(file, .file), helperDir: try t.place(t.helperDir)),
                       .helper(op: .worktreeDiff, targets: [], call: try t.place(t.call), helperDir: try t.place(file, .file)),
                       .helper(op: .worktreeDiff, targets: [], call: try t.place(t.call), helperDir: try t.place(t.helperDir),
                               engine: [try t.place(file, .file)])] {
            guard case .refused = Self.decide(.helper(.worktreeDiff), places, principals: Self.engineSet, network: .none) else {
                Issue.record("a file was taken as a helper directory: \(places)"); continue
            }
        }
    }

    /// S8 fix round 3 (Ruling S8-R3 a): a set with an unknown member, or a reach that admits nothing (its own `problem` or a
    /// member's), is refused even when the call names no target: a worktree op with no target still reads its engine places
    /// (the git common dir), so the per-target check alone let it through.
    @Test func unknownOrUnplaceableReachRefusedWithoutTargets() throws {
        let t = try Tree()
        let ws = try t.place(t.workspace)
        func call(_ principals: PrincipalSet, _ reach: Reach?) throws -> PolicyDecision {
            let places = PurposePlaces.helper(op: .worktreeDiff, targets: [], call: try t.place(t.call), helperDir: try t.place(t.helperDir),
                                              engine: [try t.place(t.gitDir)])
            return Self.decide(.helper(.worktreeDiff), places, principals: principals, network: .none, reach: reach)
        }
        // The control: the agent's own reach, no target, its engine places: sandboxed.
        let a = Self.set([Self.agent("a")])
        guard case .sandboxed = try call(a, Self.agentReach(t, ws)) else { Issue.record("an agent's targetless worktree call was refused"); return }
        // An unknown member, with the reach the kernel builds for its set (a deny-all member reach), and with the owner's.
        let unknown = Self.set([.unknown(reason: "deleted agent"), .owner(companyId: "c1")])
        let built = HelperReach.of(unknown, workspace: CompanyWorkspace(companyId: "c1", place: ws), layout: { _ in nil })
        #expect(built != nil)
        guard case .refused = try call(unknown, built) else { Issue.record("an unknown member got engine places through its set's reach"); return }
        guard case .refused = try call(unknown, .owner(workspace: ws)) else { Issue.record("an unknown member got engine places with the owner's reach"); return }
        // A reach with a problem of its own, and one whose member reach has one.
        guard case .refused = try call(a, .denyAll("cannot place")) else { Issue.record("a deny-all reach admitted a targetless call"); return }
        guard case .refused = try call(a, Self.agentReach(t, ws).intersection(.denyAll("cannot place"))) else {
            Issue.record("a member's deny-all reach admitted a targetless call"); return
        }
    }

    /// S8 fix round 1, I3 (Ruling S8-R1): every helper policy renders deny-default (spec §6.4.4: it reads only its places;
    /// §6.4.6: no mach service but the run's marker), whatever the op.
    @Test func helperProfileIsDenyDefault() throws {
        let t = try Tree()
        let ws = try t.place(t.workspace)
        for op in HelperOp.allCases {
            let network: NetworkScope = op == .httpsProbe ? .fixed(["site.example"]) : (op == .loopbackHTTP ? .loopback(4100) : .none)
            let places = PurposePlaces.helper(op: op, targets: [], call: try t.place(t.call), helperDir: try t.place(t.helperDir))
            let v = try #require(Self.sandboxed(Self.decide(.helper(op), places, network: network, reach: .owner(workspace: ws))), "\(op)")
            let profile = SeatbeltProfile.render(v, baseline: Self.baseline, proxyPort: nil, marker: "brahma.run.test-marker")
            #expect(profile.hasPrefix("(version 1)\n(deny default)\n"), "\(op): \(profile)")
            #expect(!profile.contains("(allow default)"), "\(op)")
            let mach = profile.split(separator: "\n").filter { $0.contains("mach-lookup") }
            #expect(mach == [#"(allow mach-lookup (global-name "brahma.run.test-marker"))"#], "\(op): \(mach)")
            // S9b: `httpsProbe` starts a tool of its own (curl), and S12's `extractText` one (unzip): only they may fork here
            // (a worktree op's git comes as its `tools` place, none in this tree).
            #expect(profile.contains("process-fork") == [.httpsProbe, .extractText].contains(op), "\(op) fork")
        }
    }

    /// The helper's loopback network (spec §6.4.4): `.loopbackConnect(port)` for `loopbackHTTP` (which needs a port) and
    /// `selftest` (optional); any other op given a port is refused; port 0 is refused by the policy check.
    @Test func helperLoopbackConnect() throws {
        let t = try Tree()
        func places(_ op: HelperOp) throws -> PurposePlaces {
            .helper(op: op, targets: [], call: try t.place(t.call), helperDir: try t.place(t.helperDir))
        }
        let http = Self.sandboxed(Self.decide(.helper(.loopbackHTTP), try places(.loopbackHTTP), principals: Self.engineSet, network: .loopback(4100)))
        #expect(http?.network == .loopbackConnect(port: 4100))
        #expect(http == (try Self.legacy([t.call], [t.helperDir], .loopbackConnect(port: 4100), toolchain: false, Self.helperShape(t))))
        guard case .refused = Self.decide(.helper(.loopbackHTTP), try places(.loopbackHTTP), principals: Self.engineSet, network: .none) else {
            Issue.record("loopbackHTTP ran with no port"); return
        }
        #expect(Self.sandboxed(Self.decide(.helper(.selftest), try places(.selftest), principals: Self.engineSet, network: .loopback(4100)))?.network
                == .loopbackConnect(port: 4100))
        #expect(Self.sandboxed(Self.decide(.helper(.selftest), try places(.selftest), principals: Self.engineSet, network: .none))?.network == SandboxNetwork.none)
        for op in [HelperOp.worktreeDiff, .worktreeStatus, .worktreeCommit, .stageCopy, .extractText, .httpsProbe] {
            guard case .refused = Self.decide(.helper(op), try places(op), principals: Self.engineSet, network: .loopback(4100)) else {
                Issue.record("\(op) took a loopback port"); continue
            }
        }
        guard case .refused = Self.decide(.helper(.selftest), try places(.selftest), principals: Self.engineSet, network: .loopback(0)) else {
            Issue.record("port 0 was taken"); return
        }
        // S9: a placeless op needs no reach, whoever its subjects (an unconfirmed setter's preview included), and names no
        // target.
        for subjects in [Self.set([.unknown(reason: "ghost-agent")]), Self.sandboxedSet, Self.set([.owner(companyId: "c1")])] {
            #expect(Self.sandboxed(Self.decide(.helper(.loopbackHTTP), try places(.loopbackHTTP), principals: subjects, network: .loopback(4100))) == http)
            let named = PurposePlaces.helper(op: .loopbackHTTP, targets: [try t.place(t.ownLab)], call: try t.place(t.call), helperDir: try t.place(t.helperDir))
            guard case .refused = Self.decide(.helper(.loopbackHTTP), named, principals: subjects, network: .loopback(4100),
                                              reach: Self.agentReach(t, try t.place(t.workspace))) else {
                Issue.record("a loopbackHTTP call named a target"); continue
            }
        }
        // Rendered deny-default (Ruling S8-R1) with no proxy: the one outbound port is the only network rule.
        let profile = SeatbeltProfile.render(try #require(http), baseline: Self.baseline, proxyPort: 9999)
        let lines = profile.split(separator: "\n").map(String.init)
        #expect(lines.prefix(2) == ["(version 1)", "(deny default)"])
        #expect(lines.filter { $0.contains("network") } == [#"(allow network-outbound (remote ip "localhost:4100"))"#])
        #expect(!profile.contains("9999") && !profile.contains("network-bind"))
        // No port, no network rule at all.
        let quiet = try #require(Self.sandboxed(Self.decide(.helper(.selftest), try places(.selftest), principals: Self.engineSet, network: .none)))
        #expect(!SeatbeltProfile.render(quiet, baseline: Self.baseline, proxyPort: 9999).contains("network"))
        #expect(http?.allowedDomains == nil)
    }
}
