import Foundation
import GRDB

public struct ToolSpec: Encodable, Sendable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue
    /// Listed with `annotations.readOnlyHint`: the CLI's plan mode lets such tools run and refuses the others (probe V-4).
    public var readOnly: Bool

    public init(name: String, description: String, inputSchema: JSONValue, readOnly: Bool = false) {
        self.name = name; self.description = description; self.inputSchema = inputSchema
        self.readOnly = readOnly || CompanyTools.readOnlyTools.contains(name)
    }

    private enum CodingKeys: String, CodingKey { case name, description, inputSchema, annotations }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(description, forKey: .description)
        try c.encode(inputSchema, forKey: .inputSchema)
        if readOnly { try c.encode(JSONValue.object(["readOnlyHint": .bool(true)]), forKey: .annotations) }
    }
}

/// Per-turn MCP quota counts. A real turn's server counts in the database by turn id (`Store.reserveTurnQuota`), so every server
/// process and every sub-agent of the turn shares one count; this in-memory counter serves tools built without a turn.
final class TurnQuotaCounter: @unchecked Sendable {
    enum Kind: String { case posts, items, comments, highRisk }
    private let lock = NSLock()
    private var used: [Kind: Int] = [:]

    func used(_ k: Kind) -> Int { lock.withLock { used[k] ?? 0 } }
    func reserve(_ k: Kind, limit: Int) -> Bool {
        lock.withLock {
            guard used[k, default: 0] < limit else { return false }
            used[k, default: 0] += 1
            return true
        }
    }
    func release(_ k: Kind) { lock.withLock { used[k] = max(0, (used[k] ?? 0) - 1) } }
}

/// A failure the agent should see as an `isError` tool result.
/// A tool's refusal. Plan S Task S14b: its text is built by the renderer like any tool output: engine wording, with what the
/// caller passed (or an engine error's own text) as flattened fields.
public struct ToolError: Error {
    public let output: RenderedPrompt
    public var message: String { output.text }

    public init(message: FieldLine) {
        var b = PromptBuilder()
        b.fields(message)
        output = b.build()
    }

    /// A refusal the renderer built whole (several lines).
    public init(output: RenderedPrompt) { self.output = output }

    /// An engine error's text (`WorkError`, `ThreadError`, a `GitError`'s description) as one flattened field: it may echo
    /// what the caller passed. S14 fix round 1 (ruling R10): cut at `maxEngineText` characters.
    public init(engineText: String) {
        self.init(message: "\(Untrusted.engine(engineText), max: Self.maxEngineText, whenTainted: .frame, style: FieldStyle(trim: false))")
    }

    /// Any other error's description (a database error, a failed `beforeCall`), as `init(engineText:)` shows it.
    public init(unexpected error: any Error) { self.init(engineText: String(describing: error)) }

    /// The most of an engine error's text a refusal shows.
    public static let maxEngineText = 2000
}

/// The tools one agent can call. Every call is attributed to `agentId` and writes straight to the shared store.
public struct CompanyTools: Sendable {
    let store: Store
    let companyId: String
    let agentId: String
    /// Receives diagnostics (stderr by default); stdout is reserved for JSON-RPC.
    let diagnostics: @Sendable (String) -> Void
    /// Set for the MCP server of a review turn: only the review tools, limited to this one item.
    let reviewItemId: String?
    /// Set for the MCP server of an audit turn (9c): only the `audit` tool, limited to the samples bound to this turn.
    let auditTurnId: String?

    /// The turn's mode quotas, from its credential row; nil: none (review turns, tools built without a turn).
    let quotas: ModeQuotas?
    /// The turn this server belongs to: its database counters hold the quotas, and every call needs its credential row live
    /// (`Store.turnCredentialIsLive`). nil: tools built without a turn (the in-memory counter, no credential check).
    let quotaTurnId: String?
    /// A plan turn's server: the mutating work and decision tools are not offered.
    let planTurn: Bool
    /// The session's taint flag file (`<home>/run/taint/<agent>`, Task 10): present means tainted. Nil: the store's data home's.
    let taintFlag: URL?
    /// The data home's places (`propose_extension` stages there, 10b); nil: derived from the store's database path.
    let paths: BrahmaPaths?
    /// The secret store `brahma mcp` resolved (Plan ML: `remember` refuses a fact holding a stored value). Nil: none, which
    /// refuses `remember` whenever the company has secrets (fail closed).
    let vault: (any SecretVault)?
    /// Plan C Task C3b: what reads archive members and PDFs at the secret gate of `share`, `open_ref` and attachments
    /// (`brahma mcp`: `CompanyTools.liveArchives`, the sandboxed unzip reader with the PDF helper). Nil: none, so archives and
    /// PDFs are refused (fail closed).
    let archives: (any ArchiveReader)?
    /// Plan C Task C4c: set for the concierge's server (`brahma mcp --agent concierge --show-request <id>`): exactly
    /// `find_refs`, `search`, `open_ref` and `show`, read as `.concierge`, for this one request's live run.
    let conciergeRequestId: String?
    let counter = TurnQuotaCounter()

    public init(store: Store, companyId: String, agentId: String, reviewItemId: String? = nil, auditTurnId: String? = nil,
                quotas: ModeQuotas? = nil, quotaTurnId: String? = nil, planTurn: Bool = false, taintFlag: URL? = nil,
                paths: BrahmaPaths? = nil, vault: (any SecretVault)? = nil, archives: (any ArchiveReader)? = nil,
                conciergeRequestId: String? = nil) {
        self.init(store: store, companyId: companyId, agentId: agentId, reviewItemId: reviewItemId, auditTurnId: auditTurnId,
                  quotas: quotas, quotaTurnId: quotaTurnId, planTurn: planTurn, taintFlag: taintFlag, paths: paths, vault: vault,
                  archives: archives, conciergeRequestId: conciergeRequestId,
                  diagnostics: { line in FileHandle.standardError.write(Data((line + "\n").utf8)) })
    }

    init(store: Store, companyId: String, agentId: String, reviewItemId: String? = nil, auditTurnId: String? = nil,
         quotas: ModeQuotas? = nil, quotaTurnId: String? = nil, planTurn: Bool = false, taintFlag: URL? = nil,
         paths: BrahmaPaths? = nil, vault: (any SecretVault)? = nil, archives: (any ArchiveReader)? = nil,
         conciergeRequestId: String? = nil, diagnostics: @escaping @Sendable (String) -> Void) {
        self.store = store; self.companyId = companyId; self.agentId = agentId; self.diagnostics = diagnostics
        // The concierge identity and the concierge's request go together (fail closed: neither alone serves anything of it).
        self.conciergeRequestId = agentId == ConciergeCaps.agentId ? (conciergeRequestId ?? "") : nil
        self.paths = paths
        self.vault = vault
        self.archives = archives
        self.reviewItemId = reviewItemId
        self.auditTurnId = reviewItemId == nil ? auditTurnId : nil
        self.quotas = quotas; self.quotaTurnId = quotaTurnId; self.planTurn = planTurn
        self.taintFlag = taintFlag ?? store.dataHome.flatMap { TaintFlag.url(home: $0, agentId: agentId) }
    }

    static let turnEndedMessage = "this turn has ended; its tools no longer work"

    /// Tools that only read; they carry `readOnlyHint` and are never counted.
    static let readOnlyTools: Set<String> = ["read_channel", "list_channels", "list_agents", "list_work", "show_work_item",
                                             "search_memory", "recall", "search_kb", "kb_read", "search", "find_refs"]
    /// High-authority company tools (design §2.2): one call per turn when sub-agents are on, none on a plan turn, denied under
    /// taint (5-lite). `update_work_item` counts when it changes the spec or the assignee.
    /// Plan L's ops tools (`CompanyToolNames.ops`) count as high risk too; under taint they are refused by `TaintPolicy`
    /// (`reviewedHighRisk`, L-5lite 2t), which this set stays a subset of.
    public static let highRiskTools: Set<String> = Set(["decide", "propose_decision", "escalate_decision", "request_from_owner",
                                                        "request_mode", "plan_sprint", "close_sprint", "confirm_spec",
                                                        "request_access", "request_secret", "readopt_branch", "propose_extension"]).union(CompanyToolNames.ops)
    /// What a plan turn's server leaves out: everything that changes work, leases, decisions, channels or a turn's environment.
    static let planTurnExcluded: Set<String> = Set(["claim_lease", "release_lease", "submit_for_review", "update_work_item",
                                                    "create_work_item", "link_dependency", "write_handoff", "create_channel",
                                                    "set_blocked", "use_secret", "readopt_branch"])
        .union(highRiskTools)
    static let updateLowRiskFields: Set<String> = ["key", "status", "blockedReason", "blockedOnAsk", "notes", "linkedBranch"]

    func quotaKind(_ name: String, _ args: [String: JSONValue]) -> TurnQuotaCounter.Kind? {
        switch name {
        case "post_message", "send_dm", "share", "show": return .posts
        case "create_work_item": return .items
        case "comment_work_item": return .comments
        case "update_work_item": return Set(args.keys).isSubset(of: Self.updateLowRiskFields) ? nil : .highRisk
        default: return Self.highRiskTools.contains(name) ? .highRisk : nil
        }
    }

    /// Takes one unit of the turn's quota for this call. Returns whether a unit was taken (to give back if the call fails), or
    /// throws the refusal when the quota is used up. A counter the database cannot update refuses (fail closed).
    func reserveQuota(_ kind: TurnQuotaCounter.Kind) throws -> Bool {
        guard let q = quotas else { return false }
        let limit: Int?, what: String
        switch kind {
        case .posts: limit = q.posts; what = "\(q.posts) posts and DMs per turn"
        case .items: limit = q.itemsCreated; what = "\(q.itemsCreated) new items per turn"
        case .comments: limit = q.comments; what = "\(q.comments) comments per turn"
        case .highRisk: limit = q.highRisk; what = "\(q.highRisk ?? 0) high-risk company calls per turn"
        }
        guard let limit else { return false }
        let taken: Bool
        if let turnId = quotaTurnId {
            // Fail closed, and say why: a turn that ended takes nothing; a counter the database cannot update refuses too.
            do { taken = try store.reserveTurnQuota(turnId: turnId, kind: kind.rawValue, limit: limit) } catch is TurnNotLive {
                throw ToolError(engineText: Self.turnEndedMessage)
            } catch {
                diagnostics("brahma mcp: could not count a \(kind.rawValue) quota unit for turn \(turnId): \(error)")
                throw ToolError(message: "this turn's quota could not be counted, so nothing was done; say what you need in your final reply")
            }
        } else {
            taken = counter.reserve(kind, limit: limit)
        }
        guard taken else {
            throw ToolError(message: "this turn's limit is reached (\(engine: what)); carry on next turn or say what you need in your final reply")
        }
        return true
    }

    func releaseQuota(_ kind: TurnQuotaCounter.Kind) {
        if let turnId = quotaTurnId {
            do { try store.releaseTurnQuota(turnId: turnId, kind: kind.rawValue) } catch {
                diagnostics("brahma mcp: failed to give back a \(kind.rawValue) quota unit: \(error)")
            }
        } else {
            counter.release(kind)
        }
    }

    static func schema(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        .object(["type": .string("object"), "properties": .object(properties),
                 "required": .array(required.map { .string($0) })])
    }
    static func prop(_ type: String, _ description: String) -> JSONValue {
        .object(["type": .string(type), "description": .string(description)])
    }

    /// The same list for every role (a stable prompt prefix); `call` enforces what the caller's role may use.
    public func specs() -> [ToolSpec] {
        // The concierge sees its four tools only (`CompanyToolNames.concierge` is served to no one else).
        // Plan O Task O13: a What next run lists propose_next instead of show (a request that can't be read lists the read
        // tools only).
        if let request = conciergeRequestId {
            switch conciergeRunIsNext(request) {
            case false?: return Self.conciergeSpecs()
            case true?: return Self.conciergeNextSpecs()
            case nil: return Self.conciergeSpecs().filter { $0.name != "show" }
            }
        }
        let all = Self.allSpecs()
        // An audit turn sees the audit tool only (`audit` is listed only here).
        if auditTurnId != nil { return [Self.auditSpec()] }
        if planTurn, reviewItemId == nil { return all.filter { !Self.planTurnExcluded.contains($0.name) } }
        guard reviewItemId != nil else { return all }
        // A review turn sees the review tools only (`review` itself is listed only here).
        return all.filter { CompanyToolNames.review.contains($0.name) } + [Self.reviewSpec()]
    }

    /// Every tool group's specs (the stable, role-independent list).
    private static func allSpecs() -> [ToolSpec] {
        baseSpecs() + workSpecs() + inboxToolSpecs() + safetyToolSpecs() + previewToolSpecs() + deployToolSpecs() + queueToolSpecs() + humanTaskToolSpecs()
            + extensionToolSpecs() + memoryToolSpecs() + handbookToolSpecs() + collabToolSpecs()
    }

    private static let implemented: Set<String> = Set(allSpecs().map(\.name))

    /// Every tool an agent's server lists (C4c's tool-schema budget reads them).
    static func allToolSpecs() -> [ToolSpec] { allSpecs() }

    private static func baseSpecs() -> [ToolSpec] {
        let s = Self.self
        let handles: JSONValue = .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                          "description": .string("Teammate handles")])
        let base: [ToolSpec] = [
            ToolSpec(name: "post_message", description: "Post a message to a channel you are a member of. Use @handle to mention teammates.",
                     inputSchema: s.schema(["channel": s.prop("string", "Channel name, e.g. general"),
                                            "text": s.prop("string", "Message text"),
                                            "reply_to": s.prop("string", "Reply in the thread of this channel message (msg:<id>)"),
                                            "attachments": s.refsProp("Refs to attach (at most 6), e.g. ENG-12:src/a.ts:40-88, F-3")],
                                           required: ["channel", "text"])),
            ToolSpec(name: "send_dm", description: "Send a direct message to a teammate or to the owner.",
                     inputSchema: s.schema(["to": s.prop("string", "Recipient handle, e.g. @cto, or owner"),
                                            "text": s.prop("string", "Message text"),
                                            "reply_to": s.prop("string", "Reply in the thread of this DM message (msg:<id>)"),
                                            "attachments": s.refsProp("Refs to attach (at most 6); the recipient must be able to read each")],
                                           required: ["to", "text"])),
            ToolSpec(name: "read_channel", description: "Read the latest messages of a channel or DM you are in, oldest first.",
                     inputSchema: s.schema(["channel": s.prop("string", "Channel name"),
                                            "limit": s.prop("integer", "How many messages (default 20, max 100)"),
                                            "thread": s.prop("string", "Read this message's thread instead (msg:<id>): root and latest 30 replies")],
                                           required: ["channel"])),
            ToolSpec(name: "list_channels", description: "List the channels you are a member of.",
                     inputSchema: s.schema([:], required: [])),
            ToolSpec(name: "list_agents", description: "List everyone in the company with role and state.",
                     inputSchema: s.schema([:], required: [])),
            ToolSpec(name: "create_channel", description: "Create a channel with the given teammates (you are always included).",
                     inputSchema: s.schema(["name": s.prop("string", "Channel name"), "members": handles],
                                           required: ["name", "members"])),
            ToolSpec(name: "set_blocked", description: "Declare you cannot continue until someone answers or a work item is done. Takes effect when your turn ends.",
                     inputSchema: s.schema(["on": s.prop("string", "Who or what you are waiting on: @handle, owner, or a work item key such as ACME-12"),
                                            "reason": s.prop("string", "What you need"),
                                            "ask": s.prop("string", "With on owner: the open ask you wait for, e.g. A-3")],
                     required: ["on", "reason"])),
        ]
        return base
    }

    /// Runs a tool and returns its text result. Appends one `toolUse` event whether it succeeds or fails.
    public func call(name: String, arguments: [String: JSONValue]) throws -> ToolOutput {
        if let request = conciergeRequestId { return try callAsConcierge(name, arguments, request: request) }
        defer { logUse(name) }
        // Validate the caller on every call: it may have been killed or removed since the server started.
        guard let me = try? store.agent(id: agentId), me.companyId == companyId, me.state != .killed else {
            throw ToolError(message: "this agent is not active in the company")
        }
        // A turn's server works only while its turn does: the turn must still be in progress and hold its credential row.
        if let turnId = quotaTurnId {
            let live: Bool
            do { live = try store.turnCredentialIsLive(turnId: turnId, companyId: companyId, agentId: agentId) } catch {
                diagnostics("brahma mcp: could not check the credential of turn \(turnId): \(error)")
                live = false
            }
            guard live else { throw ToolError(engineText: Self.turnEndedMessage) }
        }
        try refuseUnderTaint(name, me, arguments)
        if auditTurnId != nil { return try callInAuditTurn(name: name, arguments: arguments) }
        if reviewItemId != nil { return try callInReviewTurn(name: name, arguments: arguments) }
        if name == "review" { throw ToolError(engineText: Store.reviewTurnOnlyMessage) }
        if CompanyToolNames.audit.contains(name) { throw ToolError(engineText: Store.auditTurnOnlyMessage) }
        if planTurn, Self.planTurnExcluded.contains(name) {
            throw ToolError(message: "\(engine: name) is not available in a plan turn: write the plan; the next turn carries it out")
        }
        if Self.implemented.contains(name) {
            let packId = (try? store.company(id: companyId))??.packId ?? "software"
            guard store.catalog.template(role: me.role, pack: packId).companyTools.contains(name) else {
                throw ToolError(message: "\(engine: name) is not available to your role")
            }
        }
        // Quotas count calls that succeed; a refused or failed call costs nothing. The unit is taken before the call (so two
        // concurrent calls cannot both take the last one) and given back if it fails.
        try refuseItemsBeingMerged(name, arguments)
        let kind = quotaKind(name, arguments)
        let reserved = try kind.map(reserveQuota) ?? false
        do {
            return try dispatch(name, arguments)
        } catch {
            if reserved, let kind { releaseQuota(kind) }
            throw error
        }
    }

    /// Task 10's gate: a high-risk tool (anything outside `TaintPolicy.taintSafeTools`) on a tainted session (the agent row or
    /// the flag file) is refused, and the turn's end starts a fresh session.
    private func refuseUnderTaint(_ name: String, _ me: Agent, _ arguments: [String: JSONValue]) throws {
        guard TaintPolicy.isHighRisk(name) else { return }
        // DB1-R16 wave: a post-tool hook that met a schema mismatch hands its source over in a pending file
        // (`PendingTaint`) the engine absorbs only at turn end: until then it taints the session here too (fail closed).
        let pending = pendingTaint.map(TaintFlag.exists) ?? false
        // A call whose hook ended before it was checked (`HookCalls`) counts as outside content.
        let unchecked = uncheckedCall
        let flagged = taintFlag.map(TaintFlag.exists) ?? false || pending || unchecked
        // S19: the verdict of a review or audit turn is the only high-risk call a tainted session keeps (refusing it would
        // deadlock the review); everything else the turn writes carries the taint.
        if name == "review" || name == "audit", try verdictTurn(name) {
            // S22: the verdict is exempt only when the session's every taint source is the relay of the work under this review
            // or audit; a flag file, a direct read or any other relay refuses it.
            let relayOnly = me.sessionTainted ? try verdictRelayOnly(name, me) : true
            if !flagged, relayOnly { return }
        }
        // O19 final review (the S22 ruling, for an agent approver): the engine's DM that hands a tainted ask over taints its
        // reader, so `decide` is exempt only when every source of the session is the relay of an ask addressed to this agent and
        // the ask decided is one of them (`decideRelayOnly`). A flag file or a pending taint refuses it, as any other source does.
        if name == "decide", me.sessionTainted, !flagged, decideRelayOnly(arguments, me) { return }
        guard me.sessionTainted || flagged else { return }
        do { try store.requestFreshSession(agentId: agentId) } catch {
            diagnostics("brahma mcp: could not request a fresh session for \(agentId): \(error)")
        }
        var source = me.sessionTainted ? (try? store.latestTaintSource(agentId: agentId)) ?? nil : nil
        if source == nil, flagged { source = taintFlag.flatMap(TaintFlag.source) }
        if source == nil, pending { source = pendingTaint.flatMap { PendingTaint.sources($0).first } }
        if source == nil, unchecked { source = TaintPolicy.uncheckedSource }
        throw ToolError(engineText: TaintPolicy.refusal(tool: name, source: source ?? "outside content"))
    }

    /// `<home>/run/taint-pending/<agent>` (`PendingTaint`), next to the database.
    var pendingTaint: URL? { store.dataHome.flatMap { PendingTaint.url(home: $0, agentId: agentId) } }

    /// Whether a hook left one of the session's calls unchecked (`HookCalls`).
    var uncheckedCall: Bool {
        guard let home = store.dataHome else { return false }
        return HookCalls.left(home: home, agentId: agentId)
    }

    /// Whether this server belongs to the turn kind whose verdict `name` is (S19): `review` on a review turn, `audit` on an audit
    /// turn, by the turn's own recorded kind as well as the server's credential. Without a turn (in-process tools) the
    /// server's binding alone decides.
    func verdictTurn(_ name: String) throws -> Bool {
        let bound = name == "review" ? reviewItemId != nil : auditTurnId != nil
        guard bound else { return false }
        guard let turnId = quotaTurnId else { return true }
        let kind = try store.writer.read { db in try String.fetchOne(db, sql: "SELECT kind FROM turn WHERE id = ?", arguments: [turnId]) }
        return kind == (name == "review" ? TurnKind.review.rawValue : TurnKind.audit.rawValue)
    }

    /// Whether every taint source of the session is a relay of the item(s) this verdict is about (S22).
    func verdictRelayOnly(_ name: String, _ me: Agent) throws -> Bool {
        let sources = me.taintSources.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        guard !sources.isEmpty else { return false }
        var keys: [String] = []
        if name == "review", let id = reviewItemId, let key = try store.workItem(id: id)?.key { keys = [key] }
        if name == "audit", let turnId = auditTurnId { keys = try store.auditTurnKeys(turnId: turnId) }
        guard !keys.isEmpty else { return false }
        return sources.allSatisfy { s in
            s == TaintPolicy.auditRelaySource && name == "audit" || keys.contains { s.hasPrefix("relayed: \($0) ") }
        }
    }

    /// O19 final review: whether every taint source of the session is the relay of an ask addressed to this agent (the
    /// engine's DM handing it over, `TaintPolicy.askRelaySource`, or `open_ref` of the ask, `ref:A-<n>`), each ask readable
    /// now and still this agent's to decide, and the ask `decide` names is one of them (its note, a tainted session's words, is
    /// then stored on an ask that carries taint). Anything else, `(more sources)` included, or a read that fails: false.
    func decideRelayOnly(_ args: [String: JSONValue], _ me: Agent) -> Bool {
        let sources = me.taintSources.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        guard !sources.isEmpty else { return false }
        var relayed: [String] = []
        for source in sources {
            guard let asked = TaintPolicy.askRelayRef(source) else { return false }
            relayed.append(asked)
        }
        do {
            var numbers: Set<Int> = []
            for asked in relayed {
                guard let ask = try store.ask(companyId: companyId, ref: asked), ask.internalApproverId == agentId else { return false }
                numbers.insert(ask.number)
            }
            guard let named = args["ask"]?.stringValue, let decided = try store.ask(companyId: companyId, ref: named),
                  numbers.contains(decided.number), decided.status == .pendingInternal, decided.internalApproverId == agentId else { return false }
            return true
        } catch {
            diagnostics("brahma mcp: could not read the asks relayed to @\(me.name): \(error)")
            return false
        }
    }

    /// Marks this agent's session tainted because it is about to read what a tainted session wrote (I2). A mark that cannot be
    /// written refuses the read.
    func relayTaint(_ source: String) throws {
        // A review or audit turn is tainted like any other (S19); only its verdict tool is exempt from the gate.
        do { try store.markTainted(agentId: agentId, source: source) } catch {
            diagnostics("brahma mcp: could not mark @\(agentId) tainted: \(error)")
            throw ToolError(message: "this content could not be shown safely right now; try again next turn")
        }
    }

    /// Tools that only read an item stay available while it merges.
    static let readOnlyItemTools: Set<String> = ["show_work_item", "list_work"]

    /// While the engine merges an item, no tool may act on it (`"<KEY> is being merged"`).
    private func refuseItemsBeingMerged(_ name: String, _ arguments: [String: JSONValue]) throws {
        // A memory key is not an item key (`remember {key: "eng-7"}` touches no item).
        guard !Self.readOnlyItemTools.contains(name), !CompanyToolNames.memory.contains(name) else { return }
        for field in ["key", "dependsOn"] {
            guard let raw = arguments[field]?.stringValue else { continue }
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard let item = try? store.workItem(companyId: companyId, key: key) else { continue }
            if try store.isMerging(itemId: item.id) { throw ToolError(message: "\(engine: item.key) is being merged") }
        }
    }

    private func logUse(_ tool: String) {
        let handle = (try? store.agent(id: agentId))??.name ?? agentId
        do {
            try store.appendEvent(ActivityEvent(companyId: companyId, agentId: agentId, turnId: nil, kind: .toolUse,
                                                text: "@\(handle) \(tool)", createdAt: Store.now()))
        } catch {
            diagnostics("brahma mcp: failed to record toolUse event for @\(handle) \(tool): \(error)")
        }
    }

    func dispatch(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput {
        do {
            if let typed = try dispatchRelaying(name, args) { return typed }
            return try dispatchTool(name, args)
        } catch let e as ToolError {
            throw e
        } catch let e as WorkError {
            throw ToolError(engineText: e.message)
        } catch let e as GitError {
            throw ToolError(message: "\(engine: e)")
        } catch let e as RouterError {
            throw ToolError(message: Self.describe(e))
        } catch let e as ThreadError {
            throw ToolError(engineText: e.message)
        } catch StoreError.invalidName {
            throw ToolError(message: "invalid name: use letters, digits, '-' or '_' (max 64 chars)")
        } catch StoreError.duplicateName {
            throw ToolError(message: "a channel with that name already exists")
        } catch {
            throw ToolError(message: "\(engine: error)")
        }
    }

    /// Plan S Task S14a: the 12 relaying tools of spec §6.6.5 (the thread read is `read_channel`'s `thread`), typed. Nil for
    /// any other tool.
    /// Plan O gate fix round 2: each reply of stored rows goes through the redactor, as the memory and handbook tools' do: a
    /// row stored before its value was a secret, or before the gate read its encoding, was never redacted.
    private func dispatchRelaying(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput? {
        switch name {
        case "read_channel":
            return try readChannel(try string(args, "channel"), limit: try limit(args), thread: try optionalString(args, "thread"))
                .redacted(by: store.redactor)
        case "list_channels": return try listChannels().redacted(by: store.redactor)
        case "list_agents": return try listAgents().redacted(by: store.redactor)
        case "list_work", "show_work_item": return try callWorkRelaying(name, args).redacted(by: store.redactor)
        case "search_memory", "recall": return try dispatchMemoryRelaying(name, args)
        case "search_kb", "kb_read": return try dispatchHandbookRelaying(name, args)
        case "open_ref", "search": return try collabGeneric { try dispatchCollabRelaying(name, args) }
        default: return nil
        }
    }

    /// Every other tool (Plan S Task S14b: typed like the relaying ones).
    private func dispatchTool(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput {
        do {
            let router = MessageRouter(store: store)
            switch name {
            case "post_message":
                let channel = try string(args, "channel"), text = try string(args, "text")
                let attachments = try attachmentList(args)
                let result: PostResult
                if let attachments {
                    result = try postAttachments(to: "#" + Store.normalizeChannelName(channel), text: text, attachments: attachments,
                                                 replyTo: try optionalString(args, "reply_to"))
                } else {
                    result = try router.postDetailed(companyId: companyId, channel: channel, from: .agent(agentId), text: text,
                                                     replyTo: try optionalString(args, "reply_to"))
                }
                var reply: FieldLine = "Posted to #\(echo(Store.normalizeChannelName(channel)))\(engine: Self.attachedSuffix(attachments?.count))"
                reply += result.message.parentId.map { " in thread msg:\(engine: $0)." } ?? "."
                if let refusal = result.broadcastRefusal { reply += " \(engine: refusal)" }
                return out(reply)
            case "send_dm":
                let to = try string(args, "to"), text = try string(args, "text")
                let attachments = try attachmentList(args)
                let sent: Message
                if let attachments {
                    sent = try postAttachments(to: "@" + Self.handle(to), text: text, attachments: attachments,
                                               replyTo: try optionalString(args, "reply_to")).message
                } else {
                    sent = try router.sendDM(companyId: companyId, from: .agent(agentId), to: to, text: text,
                                             replyTo: try optionalString(args, "reply_to"))
                }
                var reply: FieldLine = "Sent DM to @\(echo(Self.handle(to)))\(engine: Self.attachedSuffix(attachments?.count))"
                reply += sent.parentId.map { " in thread msg:\(engine: $0)." } ?? "."
                return out(reply)
            case "create_channel":
                return try createChannel(name: try string(args, "name"), members: try stringArray(args, "members"))
            case "set_blocked":
                return try setBlocked(on: try string(args, "on"), reason: try string(args, "reason"), ask: try optionalString(args, "ask"))
            case "review":
                return try reviewTool(args)
            case "audit":
                return try auditTool(args)
            default:
                if let result = try callWork(name, args) { return result }
                if let result = try dispatchInbox(name, args) { return result }
                if let result = try dispatchSafety(name, args) { return result }
                if let result = try dispatchExtension(name, args) { return result }
                if let result = try dispatchPreview(name, args) { return result }
                if let result = try dispatchDeploy(name, args) { return result }
                if let result = try dispatchQueue(name, args) { return result }
                if let result = try dispatchHumanTask(name, args) { return result }
                if let result = try dispatchMemory(name, args) { return result }
                if let result = try dispatchHandbook(name, args) { return result }
                if let result = try dispatchCollab(name, args) { return result }
                throw ToolError(message: "unknown tool: \(engine: name)")
            }
        } catch let e as ToolError {
            throw e
        } catch let e as WorkError {
            throw ToolError(engineText: e.message)
        } catch let e as GitError {
            throw ToolError(message: "\(engine: e)")
        } catch let e as RouterError {
            throw ToolError(message: Self.describe(e))
        } catch let e as ThreadError {
            throw ToolError(engineText: e.message)
        } catch StoreError.invalidName {
            throw ToolError(message: "invalid name: use letters, digits, '-' or '_' (max 64 chars)")
        } catch StoreError.duplicateName {
            throw ToolError(message: "a channel with that name already exists")
        } catch {
            throw ToolError(message: "\(engine: error)")
        }
    }

    // MARK: Tools

    /// The latest messages of a channel or DM the agent is in, oldest first; with `thread` (C3a), that message's thread
    /// instead: its root, `(<k> earlier replies)` when some are left out, and the latest `ThreadPolicy.readLimit` replies. Every
    /// entry carries its id (what `reply_to` and `thread` take) and a reply its thread's root.
    private func readChannel(_ name: String, limit: Int, thread: String? = nil) throws -> ToolOutput {
        guard let channel = try store.channel(companyId: companyId, name: name) else {
            throw ToolError(message: "unknown channel: \(engine: Store.normalizeChannelName(name))")
        }
        guard try store.members(channelId: channel.id).contains(agentId) else {
            throw ToolError(message: "you are not a member of #\(echo(channel.name))")
        }
        let handles = Dictionary(try store.agents(companyId: companyId).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // JSON-encoded so a message body cannot forge another entry or sender.
        let messages: [Message]
        var earlier = 0
        if let thread {
            let read = try store.thread(companyId: companyId, rootId: thread, reader: .agent(agentId))
            guard read.root.channelId == channel.id else {
                throw ThreadError.notInConversation(Store.threadMessageId(thread) ?? read.root.id)
            }
            messages = [read.root] + read.replies
            earlier = read.earlier
        } else {
            messages = try store.messages(channelId: channel.id, limit: limit)
        }
        // I2: reading what a tainted session wrote taints this one (before the text is returned; fail closed).
        // O19 final review: every tainted message read is a source of its own; the engine's DM handing an ask to its approver
        // names that ask (`TaintPolicy.askRelaySource`), the others their channel and sender.
        var sources: [String] = []
        for m in messages where Self.writtenTainted(m) {
            let source = Store.askRelayRef(m).map { TaintPolicy.askRelaySource(ref: $0) }
                ?? "relayed: #\(channel.name) message from @\(handles[m.senderId] ?? "unknown")"
            if !sources.contains(source) { sources.append(source) }
        }
        for source in sources { try relayTaint(source) }
        // Plan S Task S14a: the body is the sender's text, framed by the renderer when a tainted session wrote it.
        var entries: [PromptJSON] = messages.map { m in
            let sender = m.senderId == "owner" ? "owner" : handles[m.senderId] ?? m.senderId
            let from: Provenance = m.senderId == "owner" ? .owner : .agent(m.senderId)
            let taint = TaintState.marked(Self.writtenTainted(m), "relayed: #\(channel.name) message from @\(sender)")
            var o: [String: PromptJSON] = ["sender": .engine("@" + sender),
                                           "text": .value(Untrusted(store.redactor.applyForReader(m.text), from: from, taint: taint), whenTainted: .frame),
                                           "at": .engine(iso.string(from: m.createdAt)), "id": .engine("msg:" + m.id)]
            if let root = m.parentId { o["thread"] = .engine("msg:" + root) }
            if m.flag == OwnerImpersonation.flag { o["unverified"] = .trusted("claims to be the owner; it is not") }
            return .object(o)
        }
        if earlier > 0 { entries.insert(.object(["earlier": .trusted("(\(earlier) earlier replies)")]), at: 1) }
        return PromptJSON.array(entries).rendered()
    }

    /// Plan S Task S14a: one `#name` line per channel the agent is in. A channel name is an agent's (normalized) text.
    private func listChannels() throws -> ToolOutput {
        let channels = try store.channels(companyId: companyId, memberId: agentId)
        var b = PromptBuilder()
        if channels.isEmpty { b.line("No channels.") }
        for c in channels { b.fields("#\(Untrusted(c.name, from: .engine, taint: .clean), max: 200, whenTainted: .frame)") }
        return b.build()
    }

    /// Plan S Task S14a: `@handle — role — state[ — reports to @manager]`. A role is the owner's or a manager's text.
    private func listAgents() throws -> ToolOutput {
        let agents = try store.agents(companyId: companyId)
        let handles = Dictionary(agents.map { ($0.id, $0.name) }, uniquingKeysWith: { f, _ in f })
        var b = PromptBuilder()
        if agents.isEmpty { b.line("No agents.") }
        for a in agents {
            var line: FieldLine = "@\(PromptTokens.handle(a.name)) — \(Untrusted.owner(a.role), max: 200, whenTainted: .frame, style: FieldStyle(trim: false)) — \(a.state)"
            if let m = a.managerId, let h = handles[m] { line += " — reports to @\(PromptTokens.handle(h))" }
            b.fields(line)
        }
        return b.build()
    }

    /// Written by a session that had read outside content: the write-time mark (Task 10) or the session's taint (Plan C).
    static func writtenTainted(_ m: Message) -> Bool { m.taintedOrigin || m.fromTaintedSession }

    private func createChannel(name: String, members handles: [String]) throws -> ToolOutput {
        var ids = [agentId]
        for h in handles {
            let handle = Self.handle(h)
            guard let a = try store.agent(companyId: companyId, name: handle) else {
                throw ToolError(message: Self.describe(.unknownAgent(handle)))
            }
            if !ids.contains(a.id) { ids.append(a.id) }
        }
        let channel = try store.createChannel(companyId: companyId, name: name, members: ids)
        return out("Created #\(echo(channel.name)) with \(engine: ids.count) members.")
    }

    private func setBlocked(on: String, reason: String, ask askRef: String?) throws -> ToolOutput {
        let target = Self.handle(on)
        let reason = try store.redact(reason)
        let raw = on.trimmingCharacters(in: .whitespaces)
        if askRef != nil, target != "owner" { throw ToolError(message: "ask applies only when you are blocked on the owner") }
        if askRef == nil, !raw.hasPrefix("@"), raw.range(of: "^[A-Z0-9]{1,8}-[0-9]+$", options: .regularExpression) != nil {
            if let result = try setBlockedOnItem(key: raw) { return result }
        }
        // Target check and write share one transaction, so a teammate killed in between cannot be waited on.
        // Touch only this column so a concurrent orchestrator save is not clobbered.
        let linked: String? = try store.writer.write { [companyId, agentId] db in
            var linkedRef: String?
            let blocker: Blocker
            if target == "owner" {
                // The ask link is the engine's: resolved by ref inside this company and checked open, never read from the reason.
                var askId: String?
                if let askRef {
                    guard let ask = try Store.ask(db: db, companyId: companyId, ref: askRef) else {
                        throw ToolError(message: "no ask \(engine: Store.flat(askRef, max: 20))")
                    }
                    guard ask.status.isPending else { throw ToolError(message: "\(engine: ask.ref) is no longer open") }
                    askId = ask.id
                    linkedRef = ask.ref
                }
                blocker = .owner(reason: reason, askId: askId)
            } else {
                guard let other = try Agent.filter(Column("companyId") == companyId && Column("name") == target).fetchOne(db) else {
                    throw ToolError(message: Self.describe(.unknownAgent(target)))
                }
                guard other.id != agentId else { throw ToolError(message: "you cannot be blocked on yourself") }
                guard other.state != .killed else { throw ToolError(message: "@\(engine: target) has been killed; you cannot wait on them") }
                blocker = .agent(other.id)
            }
            guard var me = try Agent.fetchOne(db, key: agentId) else { throw StoreError.notFound }
            me.requestedBlocker = blocker
            try me.update(db, columns: ["requestedBlocker"])
            return linkedRef
        }
        let waiting: FieldLine = linked.map { " waiting for \(engine: $0)" } ?? ""
        return out("Marked blocked on @\(echo(target))\(waiting); this takes effect when your turn ends.")
    }

    // MARK: Argument helpers

    func string(_ args: [String: JSONValue], _ key: String) throws -> String {
        guard let v = args[key], v != .null else { throw ToolError(message: "missing required argument: \(engine: key)") }
        guard let s = v.stringValue else { throw ToolError(message: "argument \(engine: key) must be a string") }
        guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError(message: "argument \(engine: key) must not be empty")
        }
        return s
    }

    /// An optional string argument; absent, null or blank is nil.
    func optionalString(_ args: [String: JSONValue], _ key: String) throws -> String? {
        guard let v = args[key], v != .null else { return nil }
        guard let s = v.stringValue else { throw ToolError(message: "argument \(engine: key) must be a string") }
        return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s
    }

    func stringArray(_ args: [String: JSONValue], _ key: String) throws -> [String] {
        guard let v = args[key], v != .null else { throw ToolError(message: "missing required argument: \(engine: key)") }
        guard let a = v.arrayValue else { throw ToolError(message: "argument \(engine: key) must be an array of strings") }
        return try a.map {
            guard let s = $0.stringValue else { throw ToolError(message: "argument \(engine: key) must be an array of strings") }
            return s
        }
    }

    private func limit(_ args: [String: JSONValue]) throws -> Int {
        guard let v = args["limit"], v != .null else { return 20 }
        guard let n = v.numberValue, n.isFinite else { throw ToolError(message: "argument limit must be a number") }
        return Int(min(max(n, 1), 100))
    }

    static func handle(_ s: String) -> String {
        var h = s.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("@") { h.removeFirst() }
        return h.lowercased()
    }

    static func describe(_ e: RouterError) -> FieldLine {
        switch e {
        case .unknownChannel(let c): "unknown channel: \(engine: c)"
        case .unknownAgent(let a): "unknown agent: @\(engine: a)"
        case .notAMember: "you are not a member of that channel"
        case .invalidChannel(let c): "channel \(engine: c) is not a direct message between the two parties"
        case .invalidSender: "invalid sender (you cannot message yourself, and killed agents cannot send)"
        }
    }
}

// MARK: Typed tool text (Plan S Task S14b)

extension CompanyTools {
    /// The caller's taint now: what it passes and gets echoed back is framed when its session read outside content — by its
    /// agent row or, like `refuseUnderTaint`, the turn's flag file (S14 fix round 1, item 5). A row that can't be read counts
    /// as tainted (fail closed).
    var callerTaint: TaintState {
        do {
            guard let me = try store.agent(id: agentId) else { return .tainted(reason: "unknown session") }
            if me.sessionTainted { return .tainted(reason: try store.latestTaintSource(agentId: agentId) ?? "outside content") }
            if let flag = taintFlag, TaintFlag.exists(flag) { return .tainted(reason: TaintFlag.source(flag) ?? "outside content") }
            // DB1-R16 wave: a pending hand-over taints the session until the engine absorbs it (fail closed).
            if let pending = pendingTaint, TaintFlag.exists(pending) {
                return .tainted(reason: PendingTaint.sources(pending).first ?? "outside content")
            }
            if uncheckedCall { return .tainted(reason: TaintPolicy.uncheckedSource) }
            return .clean
        } catch {
            return .tainted(reason: "unknown session")
        }
    }

    /// What the caller passed, echoed back: its text, flattened and cut at `max`, framed when its session is tainted.
    func echo(_ s: String, max: Int = 200) -> FieldLine {
        "\(Untrusted(s, from: .agent(agentId), taint: callerTaint), max: max, whenTainted: .frame, style: FieldStyle(trim: false))"
    }

    /// A tool's answer: engine wording and fields, on one or more lines (a literal's own `\n` starts a line).
    func out(_ l: FieldLine) -> ToolOutput {
        var b = PromptBuilder()
        b.fields(l)
        return b.build()
    }

    /// A reply the store composed (its own wording around the values it echoes): each of its lines a flattened engine field.
    func engineLines(_ s: String) -> ToolOutput {
        var b = PromptBuilder()
        for line in s.components(separatedBy: "\n") { b.fields("\(engine: line)") }
        return b.build()
    }
}
