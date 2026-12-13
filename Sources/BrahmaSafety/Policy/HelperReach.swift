import Foundation

/// What the subjects of a helper call may have it read (Plan S Task S8; spec §6.4.4; S7 fix re-review m3). Since S8 fix round
/// 2 (Ruling S8-R1) this builder lives in the kernel and is the ONLY way to obtain a reach the factory accepts: `of` binds the
/// reach to the exact `PrincipalSet` it was built for (`Reach.subjects`), and `SandboxPolicyFactory.decide` refuses a helper
/// call whose reach was built for another set (or for none). Every `Reach` constructor is internal to the kernel, so no caller
/// can pair an agent subject with an owner's (or another agent's) reach.
/// - An agent: the company workspace minus the common git dir's internals (`CompanyLayoutRules.gitInternals`), minus `.brahma`
///   WHOLE (S8 fix round 1, I1: an allow-list, so a `.brahma` child the engine adds later, or keeps today on neither list
///   (`merge`, `conflicts`, other items' `plans/<KEY>`), is never in reach); plus, inside it, what every turn reads and the
///   engine does not keep to itself (`dotBrahmaEveryAgentReads`: none since C5b-8), its own lab, home and notes, and the
///   worktree, progress file and plan directory of each item it holds (B19, Ruling S7b-R3; C5b-8, FW-B2: an item's progress
///   file is live content of its reader set). An allowance inside a denied area is its own.
/// - The owner: the company workspace.
/// - An engine or external member: nothing of its own (the purpose's places only; the factory needs no reach for a set of
///   those alone).
/// - An unknown member (S8 fix round 2, review minor): nothing at all. Its bytes are no one's the engine can name, so the
///   set's reach admits no place (least privilege wins over every other member's).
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
        CompanyLayoutRules.gitInternals.map { ".git/\($0)" } + [".brahma"]
    }

    /// The `.brahma` children every agent's helper reach re-allows: those a turn's profile re-allows
    /// (`SeatbeltProfile.readableDotBrahma`) minus every engine-only child or anything inside one
    /// (`CompanyLayoutRules.engineOnlyDotBrahma`), and minus `wt` (only the agent's own items' worktrees come back). Empty since
    /// C5b-8 took `progress` off the turn-readable list (pinned by `HelperReachTests`).
    public static var dotBrahmaEveryAgentReads: [String] {
        SeatbeltProfile.readableDotBrahma.filter { child in
            child != "wt" && !CompanyLayoutRules.engineOnlyDotBrahma.contains { child == $0 || PathBytes.hasPrefix(child, dir: $0) }
        }
    }

    /// The member reach of the agent with `handle`, holding the items `ownItemKeys`, in `workspace` (bound to no set: the
    /// factory accepts only what `of` returns).
    static func agent(workspace: Place, handle: String, ownItemKeys: [String]) -> Reach {
        guard CompanyLayoutRules.isSafeHandle(handle) else { return .denyAll("the agent's handle is not a safe name") }
        guard ownItemKeys.allSatisfy(CompanyLayoutRules.isSafeItemKey) else { return .denyAll("an item key is not a safe name") }
        let ws = workspace.resolvedPath
        let own = [".brahma/labs/\(handle)", ".brahma/home/\(handle)", ".brahma/notes/agents/\(handle).md"]
            + dotBrahmaEveryAgentReads.map { ".brahma/\($0)" }
            + ownItemKeys.flatMap { [".brahma/wt/\($0)", ".brahma/progress/\($0).md", ".brahma/plans/\($0)"] }
        return .agent(workspace: workspace, denied: agentDenied.map { ws + "/" + $0 }, own: own.map { ws + "/" + $0 })
    }

    /// The reach of `set` in `company`'s workspace, bound to `set` and that workspace; nil when every member is the engine or
    /// external (their calls reach the purpose's places only). `layout` gives the engine's record of an agent member (nil:
    /// unknown to the engine). S8 fix round 4 (Ruling S8-R4): `company` is the store's record (`CompanyWorkspace`); one of
    /// another company than the set's gives a reach that admits nothing, bound to no workspace.
    public static func of(_ set: PrincipalSet, workspace company: CompanyWorkspace, layout: (AgentPrincipal) -> AgentLayout?) -> Reach? {
        let needsReach = set.members.contains { member in
            switch member {
            case .agent, .owner, .unknown: return true
            case .engine, .external: return false
            }
        }
        guard needsReach else { return nil }
        guard company.companyId == set.companyId else {
            return Reach.denyAll("the workspace given is not the subjects' company's").bound(to: set, workspace: nil)
        }
        let workspace = company.place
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
            case .unknown:
                reaches.append(.denyAll("a subject of unknown origin reaches nothing"))
            case .engine, .external:
                continue
            }
        }
        guard let first = reaches.first else { return nil }
        return reaches.dropFirst().reduce(first) { $0.intersection($1) }.bound(to: set, workspace: workspace.resolvedPath)
    }
}
