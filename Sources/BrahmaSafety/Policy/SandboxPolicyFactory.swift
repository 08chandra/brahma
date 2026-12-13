import Foundation

/// The company owner's Full opt-out for one action (spec §6.3.1): it carries the reason, and it is a distinct type that only
/// `SandboxPolicyFactory` creates, so the unsandboxed runner (`UnsandboxedRunning`) takes only a `FullOptOut` and cannot be
/// reached from a `Bool`.
public struct FullOptOut: Sendable, Equatable {
    public let reason: String

    init(reason: String) { self.reason = reason }
}

/// What the factory decided for one action.
public enum PolicyDecision: Sendable, Equatable {
    case sandboxed(ValidatedPolicy)
    /// The company owner's Full opt-out (`FullOptOut`).
    case fullOptOut(FullOptOut)
    /// Nothing runs; why, for the caller's existing refusal path (Ruling P2's shape: a `String`, the spec's `Refusal` being
    /// undefined).
    case refused(String)
}

/// The only source of Seatbelt policies (spec §6.3, Plan S Task S7). Every site that runs something under the sandbox names
/// its purpose, its subject principals (`PrincipalSet`, resolved once) and its verified places, and gets a decision:
/// - the places must be the purpose's own case (`PurposePlaces`); any other is refused;
/// - each purpose's writable, readable, network and toolchain are the values its site used before Plan S, moved in;
/// - Full opt-out only when the purpose runs agent-written commands, every subject is Full-eligible (`allFull`) and the
///   company's own profile is Full;
/// - network grants only from `principals.commonGrantDomains` (B3: the intersection of the members' grants; none with an
///   unknown, external or engine member), and only for a preview server, the one purpose whose site took grants;
/// - a helper call never runs Full, never gets grants or the toolchain, and is refused unless every place it names is
///   inside the subjects' reach (spec §6.4.4);
/// - the policy is validated (`SandboxPolicyCheck.validate`) against `baseline`; any throw is a refusal. The only way to
///   obtain a `ValidatedPolicy` is this.
public enum SandboxPolicyFactory {
    public static func decide(_ purpose: Purpose, principals: PrincipalSet, places: PurposePlaces, network: NetworkScope,
                              baseline: SandboxBaseline, reach: Reach? = nil) -> PolicyDecision {
        let policy: SandboxPolicy
        switch (purpose, places) {
        case (.check, .check(let checkout, let workspace)):
            policy = SandboxPolicy(writable: [checkout.url], readable: [workspace.url], network: .outbound(allow: network.allowedDomains),
                                   toolchain: true)
        case (.previewServer(let port), .previewServer(let run)):
            policy = SandboxPolicy(writable: [run.url], readable: [run.url],
                                   network: .loopbackListen(allow: withGrants(network.allowedDomains, principals.commonGrantDomains),
                                                            ports: port.ports),
                                   toolchain: true)
        case (.previewOneShot, .previewOneShot(let run)):
            policy = SandboxPolicy(writable: [run.url], readable: [run.url], network: .outbound(allow: network.allowedDomains), toolchain: false)
        case (.appleBuild, .appleBuild(let run)):
            policy = SandboxPolicy(writable: [run.url], readable: [run.url], network: .outbound(allow: network.allowedDomains), toolchain: true)
        case (.guiApp, .guiApp(let run, let appData)):
            policy = SandboxPolicy(writable: [appData.url], readable: [run.url], network: .outbound(allow: network.allowedDomains),
                                   toolchain: true)
        case (.releaseTool, .releaseTool(let writable, let readable)):
            policy = SandboxPolicy(writable: writable.map(\.url), readable: readable.map(\.url),
                                   network: .outbound(allow: network.allowedDomains), toolchain: true)
        case (.releaseSmoke, .releaseSmoke(let dir)):
            policy = SandboxPolicy(writable: [dir.url], readable: [dir.url], network: .outbound(allow: network.allowedDomains), toolchain: true)
        case (.providerProbe, .providerProbe(let writable, let readable)):
            policy = SandboxPolicy(writable: writable.map(\.url), readable: readable.map(\.url),
                                   network: .outbound(allow: network.allowedDomains), toolchain: true)
        case (.extensionValidate, .extensionValidate(let scratch, let readable)),
             (.doctorExtensions, .doctorExtensions(let scratch, let readable)):
            policy = SandboxPolicy(writable: [scratch.url], readable: readable.map(\.url), network: .none, toolchain: false)
        case (.canary, .canary(let writable, let readable, let denyRead, let hiddenReads)):
            policy = SandboxPolicy(writable: writable.map(\.url), readable: readable.map(\.url), network: .none, toolchain: false,
                                   denyRead: denyRead.map(\.url), hiddenReads: hiddenReads.map(\.url))
        case (.helper(let op), .helper(let placesOp, let targets, let call, let helperDir, let engine, let tools)) where op == placesOp:
            // The targets are the subjects' (checked against their reach, each with its whole subtree); the call directory,
            // the helper's directory and the engine's own places of the call (Ruling S7-R2: the git common dir a worktree op
            // reads, supplied by the engine from its records, never agent-named) are exempt.
            // S8 (m2): the exempt places are directories, and only a worktree op reads an engine place.
            guard call.kind == .directory, helperDir.kind == .directory, engine.allSatisfy({ $0.kind == .directory }) else {
                return .refused("a helper call's own places (call dir, helper dir, engine places) must be directories")
            }
            guard engine.isEmpty || HelperOp.worktreeOps.contains(op) else {
                return .refused("a \(purpose.name) call names no engine place (only the worktree ops read the git common dir)")
            }
            // S10: a worktree op's one tool, the engine's git (resolved by the client from `ToolPaths.git`); no other op names one.
            guard tools.isEmpty || (HelperOp.worktreeOps.contains(op) && tools.count == 1 && tools.allSatisfy { $0.kind == .file }) else {
                return .refused("a \(purpose.name) call names no tool (only a worktree op starts one program, the engine's git)")
            }
            if HelperOp.placelessOps.contains(op) {
                // S9: a placeless op reads none of its subjects' places, so it needs no reach; it may name none, and a reach
                // given must still be the set's own.
                guard targets.isEmpty else { return .refused("a \(purpose.name) call reads no place of its subjects") }
                if let reach, reach.subjects != principals { return .refused("the reach given was not built for the helper call's subjects") }
            } else if case .deny(let why) = inReach(targets, principals: principals, reach: reach, baseline: baseline) {
                return .refused(why)
            }
            let decidedNetwork: SandboxNetwork
            switch helperNetwork(op, network) {
            case .allow(let decided, _): decidedNetwork = decided
            case .deny(let why): return .refused(why)
            }
            // Ruling S8-R1 (spec §6.4.4, §6.4.6): deny-default (`SeatbeltProfile.renderConfined`). It runs only
            // `<helperDir>/brahma-helper` (the verified binary's own name; any other program, the shell included, is
            // denied), reads only the places above, the call dir and the named system paths, writes only the call dir, looks
            // up no mach service but the run's marker, and forks only when the op has a tool of its own (`helperTools`).
            var p = SandboxPolicy(writable: [call.url], readable: targets.map(\.url) + [helperDir.url] + engine.map(\.url),
                                  network: decidedNetwork, toolchain: false)
            p.confined = SandboxConfinement(executables: [URL(fileURLWithPath: helperDir.resolvedPath + "/" + HelperBinary.name, isDirectory: false)],
                                            readableFiles: helperFiles(op), listableDirectories: [], writableFiles: [], writableTrees: [call.url],
                                            childExecutables: helperTools(op) + tools.map(\.url))
            policy = p
        case (.pdfReader(let memoryLimit), .pdfReader(let helper, let held, let out)):
            var p = SandboxPolicy(writable: [out.url], readable: [held.url], network: .none, toolchain: false)
            p.confined = SandboxConfinement(executables: [helper.url], readableFiles: [helper.url],
                                            listableDirectories: [helper.url.deletingLastPathComponent()], writableFiles: [])
            p.memoryLimit = memoryLimit
            policy = p
        default:
            return .refused("the places given (\(places.name)) are not the places of a \(purpose.name)")
        }
        if purpose.runsAgentCommands, principals.allFull, principals.ownerProfile == .full {
            return .fullOptOut(FullOptOut(reason: "the company and every subject of this \(purpose.name) run Full"))
        }
        return validated(policy, baseline: baseline)
    }

    // removed in S12
    /// The one policy not decided by purpose until Plan S Task S12 moves text extraction into the helper
    /// (`.helper(.extractText)`): `SandboxedUnzipReader`'s, unchanged from before Plan S (writable `[unzipped]`, readable
    /// `[held]`, no network, no toolchain, `program` the only thing it runs, `memoryLimit`). The safety lint allows its one
    /// caller (`Refs/TextExtract.swift`) and no other.
    package static func legacyExtract(unzipped: Place, held: Place, program: Place, memoryLimit: Int,
                                      baseline: SandboxBaseline) -> PolicyDecision {
        var policy = SandboxPolicy(writable: [unzipped.url], readable: [held.url], network: .none, toolchain: false)
        policy.confined = SandboxConfinement(executables: [program.url], readableFiles: [], listableDirectories: [], writableFiles: [])
        policy.memoryLimit = memoryLimit
        return validated(policy, baseline: baseline)
    }

    private static func validated(_ policy: SandboxPolicy, baseline: SandboxBaseline) -> PolicyDecision {
        do { return .sandboxed(try SandboxPolicyCheck.validate(policy, baseline: baseline)) } catch { return .refused("\(error)") }
    }

    /// The company's domains plus the set's common grants (already the intersection, already none for an unknown, external
    /// or engine member), normalized, sorted and unique as `CompanyNetwork.scope` gives them; the company's list as it is
    /// when there is no grant.
    private static func withGrants(_ domains: [String], _ grants: [String]) -> [String] {
        guard !grants.isEmpty else { return domains }
        return Array(Set((domains + grants).map(SandboxDomains.normalize))).sorted()
    }

    /// The programs a helper op may start under its confined profile (Ruling S8-R1's extension point): none in S8. S9–S12
    /// add each op's own tool here as it is implemented (`worktreeDiff`/`worktreeStatus`/`worktreeCommit`: the engine's
    /// `ToolPaths.git`; `extractText`: `/usr/bin/unzip`; `httpsProbe`: `ToolPaths.curl`), passed in from the engine's
    /// resolved `ToolPaths`, never agent-named. Until then no helper op forks. S10: a worktree op's git comes as its one
    /// `tools` place (`PurposePlaces.helper`), so it is not listed here.
    static func helperTools(_ op: HelperOp) -> [URL] {
        switch op {
        // S9b: the system curl (`ToolPaths.preferredCurl`, LibreSSL with a file CA bundle: no keychain or trustd service);
        // `HTTPSProbeArgs` refuses any other.
        case .httpsProbe: [URL(fileURLWithPath: ToolPaths.preferredCurl, isDirectory: false)]
        // S12: the system unzip (`ExtractTextArgs` refuses any other).
        case .extractText: [URL(fileURLWithPath: ExtractTextOp.unzip, isDirectory: false)]
        case .worktreeDiff, .worktreeStatus, .worktreeCommit, .loopbackHTTP, .stageCopy, .selftest: []
        }
    }

    /// Single system files a helper op's tool reads besides the confined system reads: `httpsProbe`'s curl reads LibreSSL's
    /// CA bundle and its configuration (S9b); every other op none.
    static func helperFiles(_ op: HelperOp) -> [URL] {
        switch op {
        case .httpsProbe: ["/private/etc/ssl/cert.pem", "/private/etc/ssl/openssl.cnf"].map { URL(fileURLWithPath: $0, isDirectory: false) }
        case .worktreeDiff, .worktreeStatus, .worktreeCommit, .loopbackHTTP, .stageCopy, .extractText, .selftest: []
        }
    }

    /// A helper call's network (spec §6.4.4): `httpsProbe` its base host through the egress proxy (S9b: exactly one host name); `loopbackHTTP` exactly its
    /// one loopback port (`.loopbackConnect`, no proxy), which it needs; `selftest` its test port when given, else none; every
    /// other op none, and a loopback port given to one of them (or to `httpsProbe`) is refused.
    private static func helperNetwork(_ op: HelperOp, _ network: NetworkScope) -> Decision<SandboxNetwork> {
        // S9b: only `httpsProbe` reaches a domain (exactly one, its site's host name, through the egress proxy); no helper
        // call has WebFetch domains or local binding.
        guard network.webDomains.isEmpty, !network.allowLocalBinding else { return .deny("a helper call has no web domains and binds nothing") }
        if op != .httpsProbe, !network.allowedDomains.isEmpty {
            return .deny("a helper (\(op.rawValue)) call reaches no domain; only httpsProbe does, through the egress proxy")
        }
        switch (op, network.loopbackPort) {
        case (.httpsProbe, nil):
            guard network.allowedDomains.count == 1, let host = network.allowedDomains.first, HTTPSProbeOp.isSiteHost(host) else {
                return .deny("an httpsProbe call reaches exactly one site host name")
            }
            return .allow(.outbound(allow: [host]), because: "the probe's base host")
        case (.loopbackHTTP, let port?), (.selftest, let port?): return .allow(.loopbackConnect(port: port), because: "its one loopback port")
        case (.loopbackHTTP, nil): return .deny("a loopback request names its loopback port")
        case (.selftest, nil): return .allow(.none, because: "no test port")
        case (.worktreeDiff, nil), (.worktreeStatus, nil), (.worktreeCommit, nil), (.stageCopy, nil), (.extractText, nil):
            return .allow(.none, because: "no network")
        case (.worktreeDiff, _?), (.worktreeStatus, _?), (.worktreeCommit, _?), (.stageCopy, _?), (.extractText, _?), (.httpsProbe, _?):
            return .deny("a helper (\(op.rawValue)) call reaches no loopback port")
        }
    }

    /// Every target of a helper call inside the subjects' reach, its whole subtree included (spec §6.4.4, §10.1; S7 fix round
    /// 1, I1: `Reach.admits` takes the place with its kind). S8 fix round 2 (Ruling S8-R1): a reach given must be the one
    /// `HelperReach.of` built for exactly this set (`Reach.subjects`): one built for another set, or bound to none, is refused,
    /// so a caller can never pair an agent subject with the owner's reach. A set of engine and external members only reaches
    /// the purpose's places, which its targets are; an agent, owner or unknown member needs the set's reach (an unknown
    /// member's admits nothing), and every target must be in it.
    /// S8 fix round 4 (Ruling S8-R4): the reach must also have been built in one of the baseline's company workspaces
    /// (`Reach.workspace`, from the store's `CompanyWorkspace` of the set's company), so it cannot describe a tree that is no
    /// company's; S9 fix round 1 (Ruling S9-R3): in exactly the workspace the baseline maps to the set's company
    /// (`companyWorkspaceById`), so a path that is another company's (or reused by one) is refused.
    private static func inReach(_ targets: [Place], principals: PrincipalSet, reach: Reach?, baseline: SandboxBaseline) -> Decision<Void> {
        if let reach, reach.subjects != principals {
            return .deny("the reach given was not built for the helper call's subjects")
        }
        let needsReach = principals.members.contains { member in
            switch member {
            case .agent, .owner, .unknown: return true
            case .engine, .external: return false
            }
        }
        guard needsReach else { return .allow((), because: "the purpose's places only") }
        guard let reach else { return .deny("no reach was given for the helper call's subjects") }
        // S8 fix round 3 (Ruling S8-R3 a): a set with an unknown member, or a reach that admits nothing (a `problem`, its own
        // or a member's), is refused up front, whatever the targets: with none, the loop below would admit the call and its
        // engine places (a worktree op's git common dir) would still be read.
        if principals.hasUnknown { return .deny("a subject of unknown origin reaches nothing") }
        if let problem = reach.firstProblem { return .deny(problem) }
        // S9 fix round 1 (Ruling S9-R3): in exactly the workspace of the set's own company, as the baseline maps it.
        guard let workspace = reach.workspace, let own = baseline.companyWorkspaceById[principals.companyId],
              SandboxPath.key(own.path) == SandboxPath.key(workspace) else {
            return .deny("the reach given was not built in its company's workspace")
        }
        for target in targets {
            if case .deny(let why) = reach.admits(target) { return .deny(why) }
        }
        return .allow((), because: "every place is inside the subjects' reach")
    }
}
