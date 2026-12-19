import Foundation

/// What a sandboxed command may reach on the network.
public enum SandboxNetwork: Equatable, Sendable {
    /// Nothing at all.
    case none
    /// TLS to the allowed domains, only through the engine's egress proxy (`EgressProxy`).
    case outbound(allow: [String])
    /// As `.outbound`, plus listening on and connecting to its own loopback `ports` (a preview server).
    case loopbackListen(allow: [String], ports: [UInt16])
    /// Plan S Task S8 (spec §6.4.4): connecting to one loopback `port` and nothing else, with no egress proxy (a helper's
    /// `loopbackHTTP` to a preview, `selftest`'s port). Rendered `(deny network*)(allow network-outbound (remote ip
    /// "localhost:<port>"))`, so a request to any other local service is refused by the kernel.
    case loopbackConnect(port: UInt16)

    /// The domains the egress proxy lets through, or nil for `.none` and `.loopbackConnect` (no proxy).
    var allowedDomains: [String]? {
        switch self {
        case .none, .loopbackConnect: nil
        case .outbound(let allow): allow
        case .loopbackListen(let allow, _): allow
        }
    }

    /// The one loopback port `.loopbackConnect` reaches.
    var connectPorts: [UInt16] {
        if case .loopbackConnect(let port) = self { return [port] }
        return []
    }

    var loopbackPorts: [UInt16] {
        if case .loopbackListen(_, let ports) = self { return ports }
        return []
    }
}

/// What one sandboxed command may touch, as a policy is assembled inside `BrahmaSafety` (Plan S Task S7: only
/// `SandboxPolicyFactory` builds one, from verified `Place`s, and only `SandboxPolicyCheck.validate` turns one into the
/// `ValidatedPolicy` a runner accepts; `init` is internal, so nothing outside the kernel can name a path to the sandbox).
/// Every path is resolved (`URL.resolvedForSandbox`); a policy holding a path that resolves elsewhere (a link on the way)
/// is refused. `writable[0]` holds the command's `TMPDIR`; with `toolchain`, the last writable entry is the cache that holds
/// its `HOME` and tool caches.
public struct SandboxPolicy: Equatable, Sendable {
    public internal(set) var writable: [URL]
    public internal(set) var readable: [URL]
    public internal(set) var network: SandboxNetwork
    public internal(set) var toolchain: Bool
    /// C2b fix round 3: the most physical memory (summed footprint, bytes) the run may use (round 4: its own process,
    /// whatever group it is in, and its process group); past it the runner kills the run (`GroupRun.memoryExceeded`). nil:
    /// no limit.
    public internal(set) var memoryLimit: Int? = nil
    /// C2b fix round 3 (m-C): a deny-default profile instead of the standard allow-default one (`SeatbeltProfile`
    /// `renderConfined`). `readable` entries are then the only trees it may read beyond the system; `writable` entries are
    /// the runner's own (its `TMPDIR`), never written by the command.
    public internal(set) var confined: SandboxConfinement? = nil
    /// Plan S Task S7b fix round 2 (B19): places inside a re-allowed part of `.brahma` that stay unreadable (a turn-mirroring
    /// policy's sibling item worktrees: `SeatbeltProfile.readableDotBrahma` re-allows `.brahma/wt` whole). Rendered as a read
    /// and clone deny AFTER every read allowance, so it wins. Each is already resolved, like every other policy path.
    public internal(set) var denyRead: [URL] = []
    /// Ruling C5b-8 (FW-B2): places read-denied even inside a readable entry (a turn's `SandboxScope.hiddenReads`:
    /// `<ws>/.git/worktrees`); the policy's own readable and writable entries inside one stay readable. Hidden like the
    /// private parts of `.brahma` (`SeatbeltProfile`): stat-able, never listable or readable. Each is already resolved.
    public internal(set) var hiddenReads: [URL] = []
    /// Places strictly inside a writable entry that stay unwritable to a direct write (the canary's model-free layer mirroring
    /// a turn's `SandboxScope.denyWrite` entries inside its writable places: `.git/objects/info`, `.claude`, `.mcp.json`, a
    /// worktree's admin links). Rendered as a write and link deny after the write rule and every write allowance, so it wins
    /// over the writable entry around it. Each is already resolved; refused with the toolchain and on a confined policy.
    ///
    /// The limit (SVC-8 fix-check): it refuses writes AT and under each place, not a rename of an ancestor inside the
    /// writable entry: `mv W/.git W/.g2 && echo x > W/.g2/objects/info/f && mv W/.g2 W/.git` succeeds
    /// (`SeatbeltDenyWriteProcessTests.ancestorRenameIsNotRefused`). That is enough for the canary, whose probes write at
    /// the path, and NOT enough to guard a real run: one would also need `(deny file-write-unlink (literal <each ancestor
    /// up to the writable root>))`. Canary only.
    package internal(set) var denyWrite: [URL] = []

    init(writable: [URL], readable: [URL], network: SandboxNetwork, toolchain: Bool, denyRead: [URL] = [], hiddenReads: [URL] = [],
         denyWrite: [URL] = []) {
        self.writable = writable; self.readable = readable; self.network = network; self.toolchain = toolchain
        self.denyRead = denyRead; self.hiddenReads = hiddenReads; self.denyWrite = denyWrite
    }

    /// The domains the egress proxy lets through, or nil for `.none`.
    var allowedDomains: [String]? { network.allowedDomains }

    var loopbackPorts: [UInt16] { network.loopbackPorts }
}

/// What a confined run (`SandboxPolicy.confined`) may do besides read the system's own libraries and frameworks: run
/// exactly these programs (round 4: no shell, no fork; such a run is one program, `SandboxedRunner.runProgramBlocking`),
/// read these files and list these directories, and create and write exactly these files and trees. No network but the
/// policy's own (`.none`, or a helper's `.loopbackConnect`), no mach service but the run's own marker, nothing else.
public struct SandboxConfinement: Equatable, Sendable {
    public internal(set) var executables: [URL]
    public internal(set) var readableFiles: [URL]
    public internal(set) var listableDirectories: [URL]
    public internal(set) var writableFiles: [URL]
    /// Plan S Task S8 fix round 1 (Ruling S8-R1): whole trees the run reads and writes (a `brahma-helper` call's call dir).
    /// Each must be one of the policy's own `writable` entries, so it gets every check a writable entry gets.
    public internal(set) var writableTrees: [URL]
    /// The extension point for S9–S12 (Ruling S8-R1): programs the run may START as children (an op's own tool: git, unzip,
    /// curl, from `ToolPaths`). Only a run with one may fork; S8's `selftest` has none.
    public internal(set) var childExecutables: [URL]

    init(executables: [URL], readableFiles: [URL], listableDirectories: [URL], writableFiles: [URL], writableTrees: [URL] = [],
         childExecutables: [URL] = []) {
        self.executables = executables; self.readableFiles = readableFiles
        self.listableDirectories = listableDirectories; self.writableFiles = writableFiles
        self.writableTrees = writableTrees; self.childExecutables = childExecutables
    }

    var all: [URL] { executables + readableFiles + listableDirectories + writableFiles + writableTrees + childExecutables }
}

/// A policy `SandboxPolicyCheck.validate` accepted (spec §6.3.3): it holds the exact path strings validation checked, and
/// `SeatbeltProfile.render` renders those strings and never resolves anything, so a link swapped in between the check and
/// the render cannot change the profile. The only way to obtain one is `SandboxPolicyFactory.decide` (its initializer is
/// internal to `SandboxPolicyCheck`); every sandboxed runner takes one, never a `SandboxPolicy`.
public struct ValidatedPolicy: Sendable, Equatable {
    public let writable: [String]
    public let readable: [String]
    public let network: SandboxNetwork
    public let toolchain: Bool
    /// `SandboxPolicy.memoryLimit`, as validated.
    let memoryLimit: Int?
    /// `SandboxPolicy.confined`, as validated (every path already resolved).
    let confined: SandboxConfinement?
    /// `SandboxPolicy.denyRead`, as validated (B19).
    public let denyRead: [String]
    /// `SandboxPolicy.hiddenReads`, as validated (C5b-8).
    public let hiddenReads: [String]
    /// `SandboxPolicy.denyWrite`, as validated.
    package let denyWrite: [String]

    /// Only `SandboxPolicyCheck.validate` calls this.
    init(writable: [String], readable: [String], network: SandboxNetwork, toolchain: Bool, memoryLimit: Int?,
         confined: SandboxConfinement?, denyRead: [String] = [], hiddenReads: [String] = [], denyWrite: [String] = []) {
        self.writable = writable; self.readable = readable; self.network = network; self.toolchain = toolchain
        self.memoryLimit = memoryLimit; self.confined = confined; self.denyRead = denyRead; self.hiddenReads = hiddenReads
        self.denyWrite = denyWrite
    }

    /// The domains the egress proxy lets through, or nil for `.none`.
    public var allowedDomains: [String]? { network.allowedDomains }

    var loopbackPorts: [UInt16] { network.loopbackPorts }

    /// `writable[0]`, the entry that holds the run's `TMPDIR`.
    var tempRoot: URL? { writable.first.map { URL(fileURLWithPath: $0, isDirectory: false) } }
}

/// What makes a policy safe to render, checked before anything runs.
enum SandboxPolicyCheck {
    /// The policy's paths as the strings it will be rendered from, after the checks below. Throws when:
    /// - the baseline could not be built (`problem`);
    /// - there is no writable entry (`.invalidPath`);
    /// - a policy or baseline path is not absolute, or holds a character no profile string may carry (`.invalidPath`,
    ///   `.unsafePathCharacter`);
    /// - a policy path (a read deny or hidden read included, B19, C5b-8) is not already resolved (a link on the way, or `..`) (`.linkedPath`);
    /// - a policy path overlaps a protected path, or equals or contains the home, an engine home, `/Volumes` or `/`
    ///   (`.overlapsProtected`);
    /// - a writable path equals or contains a company workspace (the workspace deny covers reads only) (`.overlapsProtected`);
    /// - an allowed domain is Anthropic's or not a valid pattern; a loopback port (listened on or connected to) is 0.
    static func validate(_ policy: SandboxPolicy, baseline: SandboxBaseline) throws -> ValidatedPolicy {
        // A confinement keeps its paths as strings too (each a plain file URL of its path), so two policies naming the same
        // places are equal however their URLs were spelled.
        func plain(_ urls: [URL]) -> [URL] { urls.map { URL(fileURLWithPath: $0.path, isDirectory: false) } }
        let confined = policy.confined.map {
            SandboxConfinement(executables: plain($0.executables), readableFiles: plain($0.readableFiles),
                               listableDirectories: plain($0.listableDirectories), writableFiles: plain($0.writableFiles),
                               writableTrees: plain($0.writableTrees), childExecutables: plain($0.childExecutables))
        }
        let validated = ValidatedPolicy(writable: policy.writable.map(\.path), readable: policy.readable.map(\.path),
                                        network: policy.network, toolchain: policy.toolchain, memoryLimit: policy.memoryLimit,
                                        confined: confined, denyRead: policy.denyRead.map(\.path),
                                        hiddenReads: policy.hiddenReads.map(\.path), denyWrite: policy.denyWrite.map(\.path))
        try recheck(validated, baseline: baseline)
        return validated
    }

    /// The same checks again, on the strings a `ValidatedPolicy` holds, against `baseline` (the runner's, taken when the run
    /// starts): a link planted since the policy was validated, or a protected path added since, refuses the run. It resolves
    /// to check and never to render: what is rendered is always the validated strings.
    static func recheck(_ policy: ValidatedPolicy, baseline: SandboxBaseline) throws {
        if let problem = baseline.problem { throw SandboxError.invalidPath("sandbox baseline unavailable: \(problem)") }
        guard !policy.writable.isEmpty else { throw SandboxError.invalidPath("a sandbox policy needs a writable directory") }
        let baselinePaths = ([baseline.userHome] + baseline.protected + baseline.engineHomes + baseline.companyWorkspaces
            + [baseline.darwinUserTemp, baseline.darwinUserCache, baseline.darwinUserDir].compactMap { $0 }).map(\.path)
        let confined = (policy.confined?.all ?? []).map(\.path)
        for path in policy.writable + policy.readable + policy.denyRead + policy.hiddenReads + policy.denyWrite + baselinePaths + confined {
            if SandboxPath.isUnsafe(path) { throw SandboxError.unsafePathCharacter(path) }
            if !PathBytes.isAbsolute(path) { throw SandboxError.invalidPath(path) }
        }
        // B19: a read deny is rendered as validated, never resolved, so it must already be the resolved path (a deny spelled
        // through a link would miss what it names); it never coexists with a confinement (a deny-default profile).
        // C5b-8: a hidden read likewise (rendered as validated).
        for path in policy.denyRead + policy.hiddenReads + policy.denyWrite {
            if SandboxPath.resolve(path) != path || PathBytes.hasDotPart(path) {
                throw SandboxError.linkedPath(path)
            }
        }
        if policy.confined != nil, !policy.denyRead.isEmpty || !policy.hiddenReads.isEmpty {
            throw SandboxError.invalidPath("a confined policy takes no read deny")
        }
        // A write deny narrows a writable entry: it lies strictly inside one (elsewhere nothing is writable to begin with), and
        // never in a confined policy.
        if policy.confined != nil, !policy.denyWrite.isEmpty { throw SandboxError.invalidPath("a confined policy takes no write deny") }
        // The toolchain brings write allowances of its own (temp creation); a write deny is the canary's, which never asks for
        // the toolchain, so the two together are refused rather than ordered.
        if policy.toolchain, !policy.denyWrite.isEmpty { throw SandboxError.invalidPath("a toolchain policy takes no write deny") }
        for path in policy.denyWrite where !policy.writable.contains(where: { SandboxPath.isInside(path, $0) && SandboxPath.key(path) != SandboxPath.key($0) }) {
            throw SandboxError.invalidPath("the write deny \(path) lies inside no writable entry")
        }
        // A confined run's own paths are literals: each must already be resolved (no link on the way).
        for path in confined where SandboxPath.resolve(path) != path {
            throw SandboxError.linkedPath(path)
        }
        // S8 fix round 1 (Ruling S8-R1): a confined run writes a tree only when it is one of the policy's writable entries (so
        // every writable check below applies to it), and its network is none, the egress proxy, or one loopback port: never
        // a listener.
        if let confinement = policy.confined {
            for tree in confinement.writableTrees.map(\.path) where !policy.writable.contains(tree) {
                throw SandboxError.invalidPath("a confined run's writable tree \(tree) is not one of its writable entries")
            }
            if case .loopbackListen = policy.network { throw SandboxError.invalidPath("a confined run listens on no port") }
        }
        let roots = [baseline.userHome] + baseline.engineHomes + [URL(fileURLWithPath: "/Volumes"), URL(fileURLWithPath: "/")]
        // The same alias/identity helper as turn scopes (`SandboxPath.checkAllowed`): no alias spelling, and overlaps judged by
        // spelling and by device and inode (a firmlink spelling of a protected place is that place).
        let identities = (SandboxPath.IdentityRoots(baseline.protected), SandboxPath.IdentityRoots(roots))
        for path in policy.writable + policy.readable {
            if SandboxPath.resolve(path) != path || PathBytes.hasDotPart(path) {
                throw SandboxError.linkedPath(path)
            }
            try SandboxPath.checkAllowed(URL(fileURLWithPath: path), protected: baseline.protected, deniedRoots: roots, byIdentity: identities)
        }
        for path in policy.writable {
            if let hit = baseline.companyWorkspaces.first(where: { SandboxPath.isInside($0.path, path) }) {
                throw SandboxError.overlapsProtected(path: path, protected: hit.path)
            }
        }
        // Plan R Task 18 (SVC-8, ruling R-R1): the engine-socket rules name each engine home and its run directory as
        // rendered; Seatbelt matches the real (firmlink-resolved) path, so an engine home spelled under an alias prefix
        // (`/System/Volumes/Data/…`, which `realpath` keeps) would leave them inert: refuse it. No writable entry is, or
        // contains, a run directory (the rules except the policy's own writable entries inside it).
        for home in baseline.engineHomes.map(\.path) {
            if let prefix = SandboxPath.alias(home) { throw SandboxError.aliasSpelling(path: home, alias: prefix) }
            let run = home + "/" + SeatbeltProfile.engineRunDirectory
            if let hit = policy.writable.first(where: { SandboxPath.isInside(run, $0) }) {
                throw SandboxError.overlapsProtected(path: hit, protected: run)
            }
        }
        for domain in policy.allowedDomains ?? [] {
            if SandboxDomains.isForbidden(domain) { throw SandboxError.forbiddenDomain(SandboxDomains.normalize(domain)) }
            if !DomainMatcher.isValidPattern(domain) { throw SandboxError.invalidDomain(domain) }
        }
        if policy.loopbackPorts.contains(0) || policy.network.connectPorts.contains(0) { throw SandboxError.invalidPath("loopback port 0") }
    }
}
