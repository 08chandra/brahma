import Foundation

/// What a set of subjects may have a helper read (spec §6.4.4, architect's call). A place is in reach when its WHOLE subtree
/// is (spec §10.1, `readable ∪ writable ⊆ reach`): it lies at or under an `allowed` entry, under no `denied` entry that lies
/// inside that same allowed entry, and, for a directory, no such deny lies inside it either (S7 fix round 1, I1: an agent
/// reaches `ws/src`, never `ws` or `ws/.brahma`, whose subtrees hold other agents' places). A deny takes away part of the
/// allowance it sits in, and an allowance inside a denied area (an agent's own lab inside `.brahma/labs`) is its own.
/// - an agent: its company workspace, minus the `.git` internals (`SandboxScope.gitInternals`), minus the engine-only
///   children of `.brahma` (`SandboxScope.engineOnlyDotBrahma`), minus other agents' labs and notes; plus its own lab, home
///   and notes (`agent(workspace:denied:own:)`, built by the engine from its layout);
/// - the owner: the company workspace (`owner(workspace:)`);
/// - an engine or external subject: the purpose's places only. `SandboxPolicyFactory.decide` applies this itself: it needs
///   no reach for such a set, and checks the given one whenever an agent, the owner or an unknown subject is a member;
/// - an unknown subject: nothing (S8 fix round 2);
/// - a set: the intersection of its members' reaches (`intersection`), least privilege winning (spec §6.2.4).
/// The call directory, the helper's own directory and the engine's own places of a call (the git common dir, Ruling S7-R2)
/// are always in reach (the factory exempts them).
///
/// Every entry is compared canonically (S7 fix round 1, I2): a place is carried resolved (`Place`), and an agent's `denied`
/// and `own` entries are canonicalized by `agent(workspace:denied:own:)` against the resolved workspace, so a deny the
/// engine spelled through a link above the workspace (`/var` for `/private/var`) still denies, and spellings differing only
/// in case meet in `SandboxPath.isInside` (case-folded on Darwin, both sides resolved). An entry that cannot be canonicalized
/// makes the reach admit nothing (`problem`): fail closed, never a dropped deny.
public struct Reach: Hashable, Sendable {
    public let allowed: [String]
    public let denied: [String]
    /// The reaches of the set's other members: a path must be in every one of them too.
    let alsoWithin: [Reach]
    /// Why this reach admits nothing at all: an agent entry outside its resolved workspace, or one that cannot be
    /// canonicalized (a link at it, a relative or unsafe spelling). nil for a reach that admits what its entries say.
    let problem: String?
    /// S8 fix round 2 (Ruling S8-R1): the subject set this reach was built for (`HelperReach.of`), or nil for a member reach
    /// not yet bound to a set. `SandboxPolicyFactory.decide` accepts a helper call's reach only when this is exactly the
    /// call's `PrincipalSet`, so an agent subject can never be paired with the owner's reach (or another agent's).
    public let subjects: PrincipalSet?
    /// S8 fix round 4 (Ruling S8-R4): the resolved company workspace the reach was built in (`HelperReach.of`, from a
    /// `CompanyWorkspace` of the set's own company), or nil for a member reach, or a reach bound to no company's workspace.
    /// `SandboxPolicyFactory.decide` accepts a helper call's reach only when this is one of the baseline's company workspaces.
    public let workspace: String?

    /// Internal (S7 fix re-review m1; S8 fix round 2): every constructor is internal to the kernel. Production obtains a
    /// `Reach` only from `HelperReach.of`, which builds the members' reaches (`owner`, `agent`, `denyAll`), intersects them
    /// and binds the result to the set (`bound(to:)`), never from raw strings and never for another set.
    init(allowed: [String], denied: [String]) {
        self.init(allowed: allowed, denied: denied, alsoWithin: [], problem: nil)
    }

    init(allowed: [String], denied: [String], alsoWithin: [Reach], problem: String?, subjects: PrincipalSet? = nil,
         workspace: String? = nil) {
        self.allowed = allowed; self.denied = denied; self.alsoWithin = alsoWithin; self.problem = problem; self.subjects = subjects
        self.workspace = workspace
    }

    /// The owner's member reach: the company workspace.
    static func owner(workspace: Place) -> Reach { Reach(allowed: [workspace.resolvedPath], denied: []) }

    /// This reach, bound to the subject set it was built for and the company workspace it was built in (only `HelperReach.of`
    /// calls it).
    func bound(to set: PrincipalSet, workspace: String?) -> Reach {
        Reach(allowed: allowed, denied: denied, alsoWithin: alsoWithin, problem: problem, subjects: set, workspace: workspace)
    }

    /// An agent's reach: the company workspace minus `denied` (git internals, engine-only `.brahma` children, other agents'
    /// labs and notes), plus `own` (its lab, home and notes). Each entry is canonicalized (`canonical`): its parent resolved
    /// (`SandboxPath.resolve`, realpath-based), the entry itself never followed, strictly inside the resolved workspace. One
    /// entry that cannot be is a deny of the whole workspace: the reach admits nothing (I2, fail closed).
    static func agent(workspace: Place, denied: [String], own: [String]) -> Reach {
        var canonicalDenied: [String] = [], canonicalOwn: [String] = []
        for entry in denied {
            switch canonical(entry, in: workspace) {
            case .allow(let path, _): canonicalDenied.append(path)
            case .deny(let why): return denyAll("a denied place of the reach cannot be resolved: \(why)")
            }
        }
        for entry in own {
            switch canonical(entry, in: workspace) {
            case .allow(let path, _): canonicalOwn.append(path)
            case .deny(let why): return denyAll("an own place of the reach cannot be resolved: \(why)")
            }
        }
        return Reach(allowed: [workspace.resolvedPath] + canonicalOwn, denied: canonicalDenied, alsoWithin: [], problem: nil)
    }

    /// A reach that admits nothing, saying why (the engine's builder uses it for a subject it cannot place, S8).
    static func denyAll(_ why: String) -> Reach { Reach(allowed: [], denied: [], alsoWithin: [], problem: why) }

    /// `entry` as the engine's layout names it, canonical: absolute, safe, no `.`/`..` part; its parent resolved by
    /// `SandboxPath.resolve` (realpath where the path exists); the entry itself kept as spelled and never followed, so a link
    /// planted at it (by the one agent that can write there) is refused instead of resolved into a wider allowance; strictly
    /// inside the resolved workspace. Case is not folded here: `admits` compares with `SandboxPath.isInside`, which folds it
    /// on Darwin, both sides resolved.
    static func canonical(_ entry: String, in workspace: Place) -> Decision<String> {
        var path = entry
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard path.hasPrefix("/"), path != "/" else { return .deny("\(entry) is not an absolute path below /") }
        if SandboxPath.isUnsafe(path) { return .deny("\(entry) holds a character no profile string may carry") }
        guard !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return .deny("\(entry) has a . or .. part") }
        let url = URL(fileURLWithPath: path)
        let parent = SandboxPath.resolve(url.deletingLastPathComponent().path)
        let spelled = (parent == "/" ? "" : parent) + "/" + url.lastPathComponent
        guard SandboxPath.kind(spelled) != .link else { return .deny("\(entry) is a symbolic link") }
        guard SandboxPath.isInside(spelled, workspace.resolvedPath), SandboxPath.key(spelled) != SandboxPath.key(workspace.resolvedPath) else {
            return .deny("\(entry) is not inside the workspace \(workspace.resolvedPath)")
        }
        return .allow(spelled, because: "inside the workspace")
    }

    /// The first reason this reach, or any reach it must also lie within, admits nothing (S8 fix round 3, Ruling S8-R3 a);
    /// nil when none has a `problem`.
    var firstProblem: String? {
        if let problem { return problem }
        for other in alsoWithin { if let why = other.firstProblem { return why } }
        return nil
    }

    /// The paths in both reaches (a member-level operation: the result is bound to no set).
    func intersection(_ other: Reach) -> Reach {
        Reach(allowed: allowed, denied: denied, alsoWithin: alsoWithin + [other], problem: problem)
    }

    /// Whether `place` and its whole subtree are in this reach: `.allow(path)`, or `.deny(why)`. The place lies at or under
    /// an allowed entry `a`; of the denies inside `a` (a deny equal to `a` denies all of it), none is at or above the place,
    /// and, for a directory, none is inside it.
    public func admits(_ place: Place) -> Decision<String> {
        if let problem { return .deny(problem) }
        let path = place.resolvedPath
        let inOwn = allowed.contains { a in
            guard SandboxPath.isInside(path, a) else { return false }
            let counted = denied.filter { SandboxPath.isInside($0, a) }
            if counted.contains(where: { SandboxPath.isInside(path, $0) }) { return false }
            if place.kind == .directory, counted.contains(where: { SandboxPath.isInside($0, path) }) { return false }
            return true
        }
        guard inOwn else { return .deny("\(path) is outside the subjects' reach") }
        for other in alsoWithin {
            if case .deny(let why) = other.admits(place) { return .deny(why) }
        }
        return .allow(path, because: "inside the subjects' reach")
    }
}
