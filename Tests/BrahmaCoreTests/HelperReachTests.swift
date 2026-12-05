import Testing
import Foundation
@testable import BrahmaCore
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
        // Other agents' labs, homes and notes; a sibling item's worktree (B19).
        for relative in [".brahma/labs/bob", ".brahma/home/bob", ".brahma/wt/K-2"] {
            #expect(!Self.admitted(reach, try t.place(try t.make(relative))), "\(relative) was in reach")
        }
        #expect(!Self.admitted(reach, try t.place(try t.make(".brahma/notes/agents/bob.md", file: true), .file)))
        // What lies above a denied place is out too (its subtree holds one).
        for relative in ["", ".brahma", ".brahma/labs", ".git"] {
            let url = relative.isEmpty ? t.ws : t.ws.appending(path: relative)
            #expect(!Self.admitted(reach, try t.place(url)), "\(relative.isEmpty ? "the workspace" : relative) was in reach")
        }
        // Its own lab, home, notes and item worktree, and the workspace's own sources, are in.
        for relative in [".brahma/labs/ann", ".brahma/home/ann", ".brahma/wt/K-1", "src"] {
            #expect(Self.admitted(reach, try t.place(try t.make(relative))), "\(relative) was out of reach")
        }
        #expect(Self.admitted(reach, try t.place(try t.make(".brahma/notes/agents/ann.md", file: true), .file)))
        // The deny list is exactly the spec's (relative to the workspace).
        #expect(Set(HelperReach.agentDenied) == Set(SandboxScope.gitInternals.map { ".git/\($0)" }
            + SandboxScope.engineOnlyDotBrahma.map { ".brahma/\($0)" } + [".brahma/labs", ".brahma/home", ".brahma/notes", ".brahma/wt"]))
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
            HelperReach.of(PrincipalSet(companyId: "c1", members: members, ownerProfile: .workspace), workspace: ws) { known[$0.agentId] }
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
}
