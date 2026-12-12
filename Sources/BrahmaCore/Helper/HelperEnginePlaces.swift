import Foundation

/// What the subjects of a helper call may have it read (Plan S Task S8; spec §6.4.4; S7 fix re-review m3): the engine builds
/// the reach from its own layout, the WHOLE deny set here, and `SandboxPolicyFactory.decide` refuses any target outside it.
/// - An agent: the company workspace minus the common git dir's internals (`SandboxScope.gitInternals`), minus `.brahma`
///   WHOLE (S8 fix round 1, I1: like a turn's profile, an allow-list, so a `.brahma` child the engine adds later, or keeps
///   today on neither list (`merge`, `conflicts`, other items' `plans/<KEY>`), is never in reach); plus, inside it, what
///   every turn reads and the engine does not keep to itself (`dotBrahmaEveryAgentReads`: none since C5b-8), its own lab,
///   home and notes, and the worktree, progress file and plan directory of each item it holds (B19, Ruling S7b-R3: an item
///   turn reads only its own worktree; C5b-8, FW-B2: an item's progress file is live content of its reader set). An
///   allowance inside a denied area is its own.
/// - The owner: the company workspace.
/// - An engine, external or unknown member: nothing of its own (the purpose's places only; the factory needs no reach for a
///   set of those alone).
/// - A set: the intersection of its members' reaches (least privilege wins, spec §6.2.4).
/// A member the engine cannot place (no agent record, another company, an unsafe handle or item key) reaches nothing.
public enum HelperReach {
    /// What the engine knows of an agent for its reach: its handle (`Agent.name`, the layout's) and the keys of the items it
    /// holds.
    public struct AgentLayout: Sendable, Equatable {
        public let handle: String
        public let itemKeys: [String]
        public init(handle: String, itemKeys: [String]) { self.handle = handle; self.itemKeys = itemKeys }
    }

    /// The agent deny set, relative to the workspace (spec §6.4.4): the git internals and `.brahma` whole, which covers the
    /// spec's engine-only children and other agents' labs and notes, B19's sibling worktrees, and every child yet to come.
    public static var agentDenied: [String] {
        SandboxScope.gitInternals.map { ".git/\($0)" } + [".brahma"]
    }

    /// The `.brahma` children every agent's helper reach re-allows: those a turn's profile re-allows
    /// (`SeatbeltProfile.readableDotBrahma`) minus every engine-only child or anything inside one
    /// (`SandboxScope.engineOnlyDotBrahma`), and minus `wt` (only the agent's own items' worktrees come back). Empty since
    /// C5b-8 took `progress` off the turn-readable list (pinned by `HelperReachTests`).
    public static var dotBrahmaEveryAgentReads: [String] {
        SeatbeltProfile.readableDotBrahma.filter { child in
            child != "wt" && !SandboxScope.engineOnlyDotBrahma.contains { child == $0 || child.hasPrefix($0 + "/") }
        }
    }

    /// The reach of the agent with `handle`, holding the items `ownItemKeys`, in `workspace`.
    public static func agent(workspace: Place, handle: String, ownItemKeys: [String]) -> Reach {
        do { try SandboxLayout.validate(handle: handle) } catch { return .denyAll("the agent's handle is not a safe name") }
        guard ownItemKeys.allSatisfy({ $0.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$", options: .regularExpression) != nil }) else {
            return .denyAll("an item key is not a safe name")
        }
        let ws = workspace.resolvedPath
        let own = [".brahma/labs/\(handle)", ".brahma/home/\(handle)", ".brahma/notes/agents/\(handle).md"]
            + dotBrahmaEveryAgentReads.map { ".brahma/\($0)" }
            + ownItemKeys.flatMap { [".brahma/wt/\($0)", ".brahma/progress/\($0).md", ".brahma/plans/\($0)"] }
        return .agent(workspace: workspace, denied: agentDenied.map { ws + "/" + $0 }, own: own.map { ws + "/" + $0 })
    }

    /// The reach of `set` in `workspace` (its company's), or nil when no member is an agent or the owner. `layout` gives the
    /// engine's record of an agent member (nil: unknown to the engine).
    public static func of(_ set: PrincipalSet, workspace: Place, layout: (AgentPrincipal) -> AgentLayout?) -> Reach? {
        var reaches: [Reach] = []
        for member in set.members {
            switch member {
            case .owner(let companyId):
                reaches.append(companyId == set.companyId ? .owner(workspace: workspace) : .denyAll("the owner of another company"))
            case .agent(let agent):
                guard agent.companyId == set.companyId, let known = layout(agent) else {
                    reaches.append(.denyAll("an agent the engine cannot place in this company"))
                    continue
                }
                reaches.append(Self.agent(workspace: workspace, handle: known.handle, ownItemKeys: known.itemKeys))
            case .engine, .external, .unknown:
                continue
            }
        }
        guard let first = reaches.first else { return nil }
        return reaches.dropFirst().reduce(first) { $0.intersection($1) }
    }
}

extension GitWorkspace {
    /// The repository's git common dir as an engine place of a helper call (Ruling S7-R2; S7 fix re-review m2): made from
    /// the repository record only (this workspace's root, resolved), a real directory `<root>/.git` reached without a link.
    /// A `.git` that is a link or a file (a linked worktree's) is refused.
    public func helperCommonDir() throws -> HelperEnginePlace {
        let resolved = URL(fileURLWithPath: SandboxPath.resolve(root.path), isDirectory: false)
        return HelperEnginePlace(place: try Place.verify(resolved.appending(path: ".git"), kind: .directory, under: resolved))
    }
}
