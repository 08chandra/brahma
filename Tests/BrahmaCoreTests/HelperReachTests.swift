import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S8 (S7 fix re-review m3, spec §6.4.4): the engine builds an agent's helper reach with the WHOLE deny set: the
/// company workspace minus the `.git` internals (`SandboxScope.gitInternals`), minus the engine-only `.brahma` children
/// (`SandboxScope.engineOnlyDotBrahma`), minus other agents' labs, homes and notes, plus its own; and, consistent with B19
/// (Ruling S7b-R3), minus every item worktree but its own items'. Tested against the spec's list, place by place.
@Suite(.scratch) struct HelperReachTests {
    struct Tree {
        let root: URL, ws: URL
        init() throws {
            root = try tempDir().resolvedForSandbox
            ws = root.appending(path: "ws")
            try FileManager.default.createDirectory(at: ws.appending(path: "src"), withIntermediateDirectories: true)
        }
        @discardableResult
        func make(_ relative: String, file: Bool = false) throws -> URL {
            let url = ws.appending(path: relative)
            if file {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url)
            } else {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            return url
        }
        func place(_ url: URL, _ kind: PlaceKind = .directory) throws -> Place { try Place.verify(url, kind: kind, under: root) }
    }

    static func admitted(_ reach: Reach, _ place: Place) -> Bool {
        if case .allow = reach.admits(place) { return true }
        return false
    }

    @Test func agentReachDeniesTheSpecList() throws {
        let t = try Tree()
        let ws = try t.place(t.ws)
        let reach = HelperReach.agent(workspace: ws, handle: "ann", ownItemKeys: ["K-1"])
        #expect(reach.problem == nil, "\(String(describing: reach.problem))")
        // What every agent reads back inside `.brahma` (turn-readable, not engine-only, not `wt`): nothing since C5b-8 (FW-B2)
        // took `progress` off the turn-readable list; its own items' progress files come back below.
        #expect(HelperReach.dotBrahmaEveryAgentReads == [])
        // Every `.git` internal (files and directories alike).
        for name in SandboxScope.gitInternals {
            let dirLike = ["hooks", "info", "objects/info", "modules", "refs/tags", "refs/remotes", "refs/notes", "refs/replace",
                           "refs/original", "refs/bisect", "refs/prefetch"].contains(name)
            let url = try t.make(".git/\(name)", file: !dirLike)
            #expect(!Self.admitted(reach, try t.place(url, dirLike ? .directory : .file)), ".git/\(name) was in reach")
        }
        // Every engine-only `.brahma` child.
        for name in SandboxScope.engineOnlyDotBrahma {
            let url = try t.make(".brahma/\(name)")
            #expect(!Self.admitted(reach, try t.place(url)), ".brahma/\(name) was in reach")
        }
        // Other agents' labs, homes, notes and plans; a sibling item's worktree (B19); and every `.brahma` child the engine
        // keeps for itself today or adds later (S8 fix round 1, I1: `.brahma` is denied whole, only the agent's own parts
        // and what every turn reads come back).
        for relative in [".brahma/labs/bob", ".brahma/home/bob", ".brahma/wt/K-2", ".brahma/merge", ".brahma/conflicts",
                         ".brahma/plans/K-2", ".brahma/plans", ".brahma/zzz", ".brahma/wt", ".brahma/progress"] {
            #expect(!Self.admitted(reach, try t.place(try t.make(relative))), "\(relative) was in reach")
        }
        for relative in [".brahma/notes/agents/bob.md", ".brahma/zzz-file", ".brahma/notes/team.md"] {
            #expect(!Self.admitted(reach, try t.place(try t.make(relative, file: true), .file)), "\(relative) was in reach")
        }
        // What lies above a denied place is out too (its subtree holds one).
        for relative in ["", ".brahma", ".brahma/labs", ".git"] {
            let url = relative.isEmpty ? t.ws : t.ws.appending(path: relative)
            #expect(!Self.admitted(reach, try t.place(url)), "\(relative.isEmpty ? "the workspace" : relative) was in reach")
        }
        // Its own lab, home, notes, item worktree, progress file and item plan, and the workspace's own sources, are in; a
        // sibling item's progress file is not (C5b-8).
        for relative in [".brahma/labs/ann", ".brahma/home/ann", ".brahma/wt/K-1", ".brahma/plans/K-1", "src"] {
            #expect(Self.admitted(reach, try t.place(try t.make(relative))), "\(relative) was out of reach")
        }
        #expect(Self.admitted(reach, try t.place(try t.make(".brahma/progress/K-1.md", file: true), .file)))
        #expect(!Self.admitted(reach, try t.place(try t.make(".brahma/progress/K-2.md", file: true), .file)))
        #expect(Self.admitted(reach, try t.place(try t.make(".brahma/notes/agents/ann.md", file: true), .file)))
        // The spec's list (§6.4.4), written out here, not read back from the source: every place on it is out of reach, and
        // the builder's deny set covers each one.
        let specList = [".git/config", ".git/config.worktree", ".git/hooks", ".git/info", ".git/objects/info", ".git/packed-refs",
                        ".git/HEAD", ".git/ORIG_HEAD", ".git/FETCH_HEAD", ".git/MERGE_HEAD", ".git/index", ".git/commondir",
                        ".git/gitdir", ".git/shallow", ".git/modules", ".git/logs/HEAD", ".git/refs/heads/main",
                        ".git/logs/refs/heads/main", ".git/refs/tags", ".git/refs/remotes", ".git/refs/notes", ".git/refs/replace",
                        ".git/refs/stash", ".git/refs/original", ".git/refs/bisect", ".git/refs/prefetch", ".git/logs/refs/stash",
                        ".brahma/trash", ".brahma/cache", ".brahma/resources", ".brahma/checks", ".brahma/wt-check",
                        ".brahma/handoffs", ".brahma/releases", ".brahma/artifacts", ".brahma/wt/.preview", ".brahma/wt/.release",
                        ".brahma/wt/.merge", ".brahma/ext", ".brahma/ext-review", ".brahma/ext-try", ".brahma/hooks", ".brahma/bin",
                        ".brahma/kb", ".brahma/preview", ".brahma/labs/bob", ".brahma/notes/agents/bob.md"]
        for relative in specList {
            let url = t.ws.appending(path: relative)
            let kind: PlaceKind
            if FileManager.default.fileExists(atPath: url.path) {
                kind = SandboxPath.kind(url.path) == .directory ? .directory : .file
            } else {
                try t.make(relative, file: true)
                kind = .file
            }
            #expect(!Self.admitted(reach, try t.place(url, kind)), "\(relative) (spec §6.4.4) was in reach")
            #expect(HelperReach.agentDenied.contains { relative == $0 || relative.hasPrefix($0 + "/") }, "\(relative) is not denied by the builder")
        }
    }

    /// A set's reach is the intersection of its members' (least privilege wins); an engine-only set needs none; a member whose
    /// agent record is missing (or of another company) reaches nothing; an unsafe handle or item key reaches nothing.
    @Test func setReach() throws {
        let t = try Tree()
        let ws = try t.place(t.ws)
        let lab = try t.place(try t.make(".brahma/labs/ann")), src = try t.place(t.ws.appending(path: "src"))
        func agent(_ id: String, company: String = "c1") -> Principal {
            .agent(AgentPrincipal(agentId: id, companyId: company, role: "engineer", profile: .workspace, grantDomains: []))
        }
        let known: [String: HelperReach.AgentLayout] = ["a1": .init(handle: "ann", itemKeys: []), "b1": .init(handle: "bob", itemKeys: [])]
        func reach(_ members: [Principal]) -> Reach? {
            HelperReach.of(PrincipalSet(companyId: "c1", members: members, ownerProfile: .workspace), workspace: CompanyWorkspace(companyId: "c1", place: ws)) { known[$0.agentId] }
        }
        #expect(reach([.engine]) == nil)
        #expect(reach([.external(source: "zip")]) == nil)
        let owner = try #require(reach([.owner(companyId: "c1")]))
        #expect(Self.admitted(owner, lab) && Self.admitted(owner, src))
        let ann = try #require(reach([agent("a1")]))
        #expect(Self.admitted(ann, lab) && Self.admitted(ann, src))
        let both = try #require(reach([agent("a1"), agent("b1")]))
        #expect(!Self.admitted(both, lab) && Self.admitted(both, src))
        let withOwner = try #require(reach([agent("a1"), .owner(companyId: "c1")]))
        #expect(Self.admitted(withOwner, lab))
        for broken in [[agent("zz")], [agent("a1", company: "c2")], [.owner(companyId: "c2")]] {
            let r = try #require(reach(broken))
            #expect(!Self.admitted(r, src), "\(broken) reached the workspace")
        }
        for (handle, keys) in [("../bob", [String]()), ("ann", ["../K"]), ("ann", ["K/1"]), ("", [])] {
            #expect(!Self.admitted(HelperReach.agent(workspace: ws, handle: handle, ownItemKeys: keys), src), "\(handle) \(keys)")
        }
    }
    // MARK: S8 fix round 2 (Ruling S8-R1): the helper's reach is derived from its principals

    /// A helper call of `principals` naming `target`, with `reach`, decided by the factory.
    static func decide(_ t: Tree, _ target: URL, _ kind: PlaceKind = .directory, principals: PrincipalSet, reach: Reach?,
                       workspaces: [String: URL]? = nil) throws -> PolicyDecision {
        let call = try t.make("call"), helperDir = try t.make("helper")
        // The call dir and the helper dir live outside the workspace in a real call; here they only have to be directories.
        return SandboxPolicyFactory.decide(.helper(.worktreeDiff), principals: principals,
                                           places: .helper(op: .worktreeDiff, targets: [try t.place(target, kind)], call: try t.place(call),
                                                           helperDir: try t.place(helperDir)),
                                           network: .none, baseline: SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"),
                                                                                     protected: [], darwinUserTemp: nil, darwinUserCache: nil,
                                                                                     companyWorkspaces: Array((workspaces ?? ["c1": t.ws]).values),
                                                                                     companyWorkspaceById: workspaces ?? ["c1": t.ws]),
                                           reach: reach)
    }

    static func refused(_ d: PolicyDecision) -> Bool { if case .refused = d { return true }; return false }

    /// Review must-fix (S8 fix round 2): a reach built for one subject set never serves another. A caller naming an agent as the
    /// subject with the OWNER's reach (or another agent's, or a reach bound to no set) is refused, so `.brahma/merge` or another
    /// item's worktree can never be reached that way; the reach `HelperReach.of` built for the same set is accepted.
    @Test func reachMustBeTheSubjectSetsOwn() throws {
        let t = try Tree()
        let ws = try t.place(t.ws)
        func agent(_ id: String) -> Principal {
            .agent(AgentPrincipal(agentId: id, companyId: "c1", role: "engineer", profile: .workspace, grantDomains: []))
        }
        let known: [String: HelperReach.AgentLayout] = ["a1": .init(handle: "ann", itemKeys: ["K-1"]), "b1": .init(handle: "bob", itemKeys: ["K-2"])]
        func set(_ members: [Principal]) -> PrincipalSet { PrincipalSet(companyId: "c1", members: members, ownerProfile: .workspace) }
        func reach(_ s: PrincipalSet) -> Reach? { HelperReach.of(s, workspace: CompanyWorkspace(companyId: "c1", place: ws)) { known[$0.agentId] } }
        let ann = set([agent("a1")]), owner = set([.owner(companyId: "c1")]), bob = set([agent("b1")])
        let merge = try t.make(".brahma/merge"), bobsWorktree = try t.make(".brahma/wt/K-2"), src = t.ws.appending(path: "src")
        // The owner's reach (built for the owner's set) does not serve the agent's call.
        for target in [merge, bobsWorktree, src] {
            #expect(Self.refused(try Self.decide(t, target, principals: ann, reach: reach(owner))), "\(target.path) with the owner's reach")
        }
        // Nor another agent's, nor the owner's reach as a bare member reach (bound to no set).
        #expect(Self.refused(try Self.decide(t, bobsWorktree, principals: ann, reach: reach(bob))))
        #expect(Self.refused(try Self.decide(t, src, principals: ann, reach: Reach.owner(workspace: ws))))
        // The set's own reach: its sources in, `.brahma/merge` and the sibling's worktree out.
        #expect(!Self.refused(try Self.decide(t, src, principals: ann, reach: reach(ann))))
        #expect(Self.refused(try Self.decide(t, merge, principals: ann, reach: reach(ann))))
        #expect(Self.refused(try Self.decide(t, bobsWorktree, principals: ann, reach: reach(ann))))
        // The owner's own call with the owner's reach still runs.
        #expect(!Self.refused(try Self.decide(t, merge, principals: owner, reach: reach(owner))))
    }

    /// Review minor (S8 fix round 2): a set of `.unknown` subjects reaches nothing. Its reach admits no place (an op that reads
    /// agent places is refused, with or without the reach), where before it was treated like an engine set (no reach needed).
    @Test func unknownSubjectsReachNothing() throws {
        let t = try Tree()
        let ws = try t.place(t.ws)
        let unknown = PrincipalSet(companyId: "c1", members: [.unknown(reason: "no setter")], ownerProfile: .workspace)
        let src = t.ws.appending(path: "src")
        let r = try #require(HelperReach.of(unknown, workspace: CompanyWorkspace(companyId: "c1", place: ws)) { _ in nil }, "an unknown set gets a reach that denies everything")
        #expect(!Self.admitted(r, try t.place(src)))
        #expect(Self.refused(try Self.decide(t, src, principals: unknown, reach: r)))
        #expect(Self.refused(try Self.decide(t, src, principals: unknown, reach: nil)))
        // An engine set still reaches its purpose's places with no reach (unchanged).
        let engine = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)
        #expect(!Self.refused(try Self.decide(t, src, principals: engine, reach: nil)))
    }

    // MARK: S8 fix round 4 (Ruling S8-R4): the helper's reach is bound to its company

    /// A reach is built only in the workspace the store names for the set's own company (`CompanyWorkspace`, minted by
    /// `Store.companyWorkspace(id:)`): one of another company gives a reach that admits nothing, and the factory refuses a
    /// reach built in a workspace that is not one of the baseline's company workspaces.
    @Test func reachIsBoundToItsCompany() throws {
        let t = try Tree()
        let ws = try t.place(t.ws)
        let src = t.ws.appending(path: "src")
        let owner = PrincipalSet(companyId: "c1", members: [.owner(companyId: "c1")], ownerProfile: .workspace)
        // Another company's workspace record: nothing is reached, and the call is refused.
        let foreign = try #require(HelperReach.of(owner, workspace: CompanyWorkspace(companyId: "c2", place: ws)) { _ in nil })
        #expect(!Self.admitted(foreign, try t.place(src)))
        #expect(Self.refused(try Self.decide(t, src, principals: owner, reach: foreign)))
        // Its own company's: accepted when the workspace is a company workspace of the baseline, refused when it is not.
        let own = try #require(HelperReach.of(owner, workspace: CompanyWorkspace(companyId: "c1", place: ws)) { _ in nil })
        #expect(own.workspace == ws.resolvedPath)
        #expect(!Self.refused(try Self.decide(t, src, principals: owner, reach: own)))
        // A tree that is no company's (not in the baseline), with a target inside it: refused for that alone.
        let elsewhereURL = t.root.appending(path: "not-a-company")
        try FileManager.default.createDirectory(at: elsewhereURL.appending(path: "src"), withIntermediateDirectories: true)
        let stray = try #require(HelperReach.of(owner, workspace: CompanyWorkspace(companyId: "c1", place: try t.place(elsewhereURL))) { _ in nil })
        #expect(Self.admitted(stray, try t.place(elsewhereURL.appending(path: "src"))))
        let strayCall = try Self.decide(t, elsewhereURL.appending(path: "src"), principals: owner, reach: stray)
        #expect(Self.refused(strayCall), "a reach built in no company workspace of the baseline was accepted")
    }

    /// S9 fix round 1 (Ruling S9-R3): the reach must be built in exactly the workspace the baseline maps to the set's company.
    /// A path that is a company workspace of the engine, but another company's (as when c1's record names a path c2 reuses),
    /// is refused; c1's own is accepted; a company the baseline does not map is refused.
    @Test func reachMustBeItsOwnCompanysWorkspace() throws {
        let t = try Tree()
        let other = t.root.appending(path: "c2-ws")
        try FileManager.default.createDirectory(at: other.appending(path: "src"), withIntermediateDirectories: true)
        let owner = PrincipalSet(companyId: "c1", members: [.owner(companyId: "c1")], ownerProfile: .workspace)
        let map = ["c1": t.ws, "c2": other]
        let reused = try #require(HelperReach.of(owner, workspace: CompanyWorkspace(companyId: "c1", place: try t.place(other))) { _ in nil })
        #expect(Self.admitted(reused, try t.place(other.appending(path: "src"))), "the reach itself admits the reused tree")
        #expect(Self.refused(try Self.decide(t, other.appending(path: "src"), principals: owner, reach: reused, workspaces: map)),
                "a reach built in another company's workspace was accepted")
        let own = try #require(HelperReach.of(owner, workspace: CompanyWorkspace(companyId: "c1", place: try t.place(t.ws))) { _ in nil })
        #expect(!Self.refused(try Self.decide(t, t.ws.appending(path: "src"), principals: owner, reach: own, workspaces: map)))
        #expect(Self.refused(try Self.decide(t, t.ws.appending(path: "src"), principals: owner, reach: own, workspaces: ["c2": t.ws])),
                "the set's company is not in the baseline's map")
    }

    /// The store mints a company's workspace from its own row: its id and its resolved workspace; nil for no such company.
    @Test func storeMintsTheCompanyWorkspace() throws {
        let w = try World()
        let company = try w.company("Acme")
        let minted = try #require(try w.store.companyWorkspace(id: company.id))
        #expect(minted.companyId == company.id)
        #expect(minted.place.resolvedPath == SandboxPath.resolve(company.workspacePath))
        #expect(try w.store.companyWorkspace(id: "no-such-company") == nil)
    }
}
