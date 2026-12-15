import Foundation
import GRDB

/// Plan O Task O3 (spec §6.1.1–6.1.2, M2, M5–M7): the owner's client tools, served by `brahma owner-mcp serve`. Read tools
/// only here (`status`, `facts`, `search`, `open`); the proposal tools come in O4.
///
/// Response rules (§6.1.2): every company-derived string is gated (`TextGate.final`) and, when an agent, the concierge or
/// the web wrote it, wrapped in an `UntrustedBlock`; engine words (keys, statuses, counts) are plain fields; tainted refs
/// are a `[tainted]` title with the body withheld; and the whole response text is gated once more before it leaves.
/// Every gate is built from the company's stored values read on this call: with the vault unreadable nothing is served.
public final class OwnerTools: MCPToolProviding, @unchecked Sendable {
    public static let readTools = ["status", "facts", "search", "open"]
    /// O4: the proposal tools (spec §6.1.1): filed as the client, never as the owner.
    public static let proposeTools = ["file_item", "file_ask", "comment"]
    /// O17: the Results numbers and the last 7 days' turning points (read-only).
    public static let resultsTool = "results"
    public static let withheldResponse = #"{"error":"withheld: the response held a stored secret"}"#
    static let searchLimit = 20

    let store: Store
    let vault: any SecretVault
    let principal: OwnerClientPrincipal
    /// The companies (by slug) this client may read; nil is every company.
    let companies: Set<String>?
    /// This serve process's session row (spec §7 `ownerClientSession`): set tainted by the first response that carries an
    /// `UntrustedBlock` or a `[tainted]` title; it stays set for this process.
    let session: (pid: Int32, startedAt: Date)
    /// Check 6 (§6.1.4) for one path or root URI: a refusal line, or nil. Injected by `serve`.
    let workspaceRefusal: @Sendable (String) -> String?
    private let lock = NSLock()
    private var tainted = false
    private var clientHasRoots = false
    /// Set when a root the client reported lies inside a workspace or the data home: every later call is refused.
    private var rootRefusal: String?
    /// A client that advertises roots is served only after its roots were listed and checked (fail closed).
    private var rootsChecked = false

    public var serverName: String { "brahma-owner" }

    public init(store: Store, vault: any SecretVault, principal: OwnerClientPrincipal, companies: [String]? = nil,
                pid: Int32 = getpid(), startedAt: Date = Store.now(),
                workspaceRefusal: @escaping @Sendable (String) -> String? = { _ in nil }) throws {
        self.store = store; self.vault = vault; self.principal = principal; self.workspaceRefusal = workspaceRefusal
        self.companies = companies.map(Set.init)
        self.session = (pid, startedAt)
        try store.writer.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO ownerClientSession (clientId, pid, startedAt, tainted) VALUES (?, ?, ?, 0)
                """, arguments: [principal.clientId, pid, startedAt])
        }
    }

    /// The refusal a reported root caused, if any (the serve loop reports it on stderr).
    public var refusedRoot: String? { lock.withLock { rootRefusal } }

    // MARK: Roots (check 6)

    public func clientInitializing(params: [String: JSONValue]) {
        let roots = params["capabilities"]?.objectValue?["roots"]
        // Sticky (fix round 1, C10): a second `initialize` without roots never clears a roots check still pending.
        // Re-review M2: an `initialize` that advertises roots needs a fresh check (its `roots/list` follows `initialized`).
        let advertises = roots != nil && roots != .null
        lock.withLock {
            clientHasRoots = clientHasRoots || advertises
            if advertises { rootsChecked = false }
        }
    }

    public func clientNotified(method: String, params: [String: JSONValue]) -> [(method: String, params: JSONValue)] {
        guard lock.withLock({ clientHasRoots }),
              PathBytes.equal(method, "notifications/initialized") || PathBytes.equal(method, "notifications/roots/list_changed") else { return [] }
        return [("roots/list", .object([:]))]
    }

    public func clientResponded(to method: String, result: JSONValue?, error: JSONValue?) {
        guard PathBytes.equal(method, "roots/list") else { return }
        guard let roots = result?.objectValue?["roots"]?.arrayValue else {
            // A client that advertised roots and then could not list them: fail closed.
            lock.withLock { rootRefusal = rootRefusal ?? "brahma owner-mcp: the client did not list its roots" }
            return
        }
        for root in roots {
            guard let uri = root.objectValue?["uri"]?.stringValue else { continue }
            if let why = workspaceRefusal(uri) {
                lock.withLock { rootRefusal = rootRefusal ?? why }
                return
            }
        }
        lock.withLock { rootsChecked = true }
    }

    /// Whether this serve process's session is tainted.
    public var sessionTainted: Bool { lock.withLock { tainted } }

    /// M13 (fix round 1, C5): the floor taint source of every proposal this process files after a tainted response.
    var sessionTaintSource: String? {
        sessionTainted ? "the client's session (serve pid \(session.pid)) had read untrusted text" : nil
    }

    public func specs() -> [ToolSpec] {
        func schema(_ props: [String: String], required: [String]) -> JSONValue {
            .object(["type": .string("object"),
                     "properties": .object(props.mapValues { .object(["type": .string("string"), "description": .string($0)]) }),
                     "required": .array(required.map(JSONValue.string)),
                     "additionalProperties": .bool(false)])
        }
        let company = "the company's slug (optional when there is one company)"
        return [
            ToolSpec(name: "status", description: "Every company's state: inbox waiting, merge queue, running agents, the first stall reason.",
                     inputSchema: schema(["company": company], required: []), readOnly: true),
            ToolSpec(name: "facts", description: "An engine-composed answer to a factual question (blocked, who is on, shipped, usage, …).",
                     inputSchema: schema(["company": company, "query": "the question"], required: ["query"]), readOnly: true),
            ToolSpec(name: "search", description: "Search items, asks, messages, memory, files and commits, as the owner sees them.",
                     inputSchema: schema(["company": company, "query": "the search text"], required: ["query"]), readOnly: true),
            ToolSpec(name: "open", description: "One item (KEY-n), ask (A-n) or other ref: its fields, with agent text marked untrusted.",
                     inputSchema: schema(["company": company, "ref": "an item key, an ask ref or another ref"], required: ["ref"]),
                     readOnly: true),
            ToolSpec(name: Self.resultsTool, description: "The company's Results: shipped this week, what is live, the week's spend, approvals waiting, and the last 7 days' turning points.",
                     inputSchema: schema(["company": company], required: []), readOnly: true),
            ToolSpec(name: "file_item", description: "Propose a backlog item (task, bug or story). It is filed as your client, not as the owner; agents treat it as unconfirmed until the owner confirms it in Brahma.",
                     inputSchema: schema(["company": company, "title": "the title", "description": "what and why",
                                          "type": "task, bug or story (default task)"], required: ["title"])),
            ToolSpec(name: "file_ask", description: "Ask the owner something in Brahma's Inbox: kind other (with an ordinary category: general, process, tooling, design, research) or info.",
                     inputSchema: schema(["company": company, "kind": "other or info", "category": "for other: an ordinary category",
                                          "title": "the title", "question": "the question"], required: ["kind", "title", "question"])),
            ToolSpec(name: "comment", description: "Comment on an item (at most 4000 characters). @mentions in it wake no one.",
                     inputSchema: schema(["company": company, "ref": "the item key", "text": "the comment"], required: ["ref", "text"])),
        ]
    }

    public func call(name: String, arguments: [String: JSONValue]) throws -> ToolOutput {
        var companyId: String?
        // Fix round 1 (C7): every call but a proposal (which has its own counter) counts against the day's reads before
        // anything is recorded, so refused and unknown calls cannot grow the call log without bound. Over the quota, nothing
        // is recorded.
        if !Self.proposeTools.contains(name) {
            do {
                let now = Store.now(), day = store.clientDay(now)
                try store.writer.write { db in
                    try store.countClientUse(db: db, clientId: principal.clientId, counter: .readsToday, limit: OwnerClientQuota.reads,
                                             day: day, now: now)
                }
            } catch let e as WorkError { throw ToolError(engineText: e.message) }
        }
        // Check 6: a root reported inside a workspace (now or by a later list_changed) revokes service for this process.
        let (why, pending) = lock.withLock { (rootRefusal, clientHasRoots && !rootsChecked) }
        if let why = why ?? (pending ? "brahma owner-mcp: the client's roots were not checked yet; try again" : nil) {
            try? recordRefusal(name, companyId: nil, outcome: .refused)
            throw ToolError(engineText: why)
        }
        do {
            let body: PromptJSON
            switch name {
            case "status":
                body = try status(arguments)
            case "facts":
                let c = try company(arguments); companyId = c.id
                body = try facts(c, query: try string(arguments, "query"), gate: try gate(c))
            case "search":
                let c = try company(arguments); companyId = c.id
                body = try search(c, query: try string(arguments, "query"), gate: try gate(c))
            case "open":
                let c = try company(arguments); companyId = c.id
                body = try openRef(c, ref: try string(arguments, "ref"), gate: try gate(c))
            case Self.resultsTool:
                let c = try company(arguments); companyId = c.id
                body = try results(c, gate: try gate(c))
            case "file_item", "file_ask", "comment":
                let c = try company(arguments); companyId = c.id
                body = try propose(name, c, arguments)
            default:
                throw ToolError(message: "unknown tool: \(engine: name)")
            }
            let output = try finish(body, gates: try gatesForResponse(companyId))
            let withheld = output.text == Self.withheldResponse
            // A filed proposal is recorded (with its ref) by the store, in the transaction that files it.
            if !Self.proposeTools.contains(name) || withheld {
                try record(name, companyId: companyId, outcome: withheld ? .refused : .ok)
            }
            noteTaint(output.text)
            return output
        } catch {
            try? recordRefusal(name, companyId: companyId, outcome: error is ToolError ? .refused : .error)
            throw error
        }
    }

    // MARK: The gate

    /// The company's stored values, all of them, or a refusal (a partial list never gates an output).
    func gate(_ company: Company) throws -> GlobalSearch.TextGate {
        do { return GlobalSearch.TextGate(knownValues: try store.allKnownSecretValues(companyId: company.id, vault: vault)) } catch {
            throw ToolError(message: "the stored secrets could not be read to check this response, so nothing was shown; try again")
        }
    }

    private func gatesForResponse(_ companyId: String?) throws -> [GlobalSearch.TextGate] {
        let ids: [String]
        if let companyId { ids = [companyId] } else { ids = try visibleCompanies().map(\.id) }
        return try ids.compactMap { id in try store.company(id: id) }.map { try gate($0) }
    }

    /// The whole response text, gated once more (spec §6.1.2): a hit replaces it with `withheldResponse`.
    static func finish(_ text: String, gates: [GlobalSearch.TextGate]) -> String {
        gates.contains { $0.holdsSecret(text) } ? withheldResponse : text
    }

    /// `withheldResponse` as the renderer builds it.
    static let withheldOutput = PromptJSON.object(["error": .trusted("withheld: the response held a stored secret")]).rendered()

    /// Plan S Task S14a: the body as the renderer's JSON, then gated whole.
    private func finish(_ body: PromptJSON, gates: [GlobalSearch.TextGate]) throws -> ToolOutput {
        let output = body.rendered()
        return Self.finish(output.text, gates: gates) == Self.withheldResponse ? Self.withheldOutput : output
    }

    /// Plan S final minors (3): every string of a response is typed where it is built, by who wrote it: engine values (keys,
    /// statuses, kinds, refs the engine made) are `.engine`; the owner's own words (a company's slug and name) `.owner`; an
    /// item's or ask's title and body their writer's (`Provenance.author`). Follow-up F12: a search hit, a fact line, a ref
    /// canonical and a stall reason are engine-composed lines that quote text of writers the line does not name (titles,
    /// handles, paths, hold and doctor detail; `ShowHit`, `FactLine` and `StallReport` carry no author), so each whole line
    /// is typed as its least-trusted part, `companyText`; a resolved ref's title and subtitle by its writer
    /// (`ResolvedRef.provenance`), never above `companyText` (`leastTrusted`). Rendering is the same for every kind (only a
    /// tainted value is framed or withheld); a tainted title is already the `[tainted]` block (`taintedTitle`), so no value
    /// here is tainted.
    static func text(_ s: String, from: Provenance) -> PromptJSON { .value(Untrusted(s, from: from, taint: .clean), whenTainted: .frame) }

    /// F12: an engine line quoting company text of writers it does not name: typed as agent-made company text (the
    /// resolver's fail-closed writer, `RefResolver.workspaceProvenance`).
    static let companyText = Provenance.agent("workspace")

    /// F12: the writer of a line that may also quote agent text: an agent's or outside text as it is, anything else (the
    /// owner's, the engine's) `companyText`.
    static func leastTrusted(_ p: Provenance) -> Provenance {
        switch p {
        case .agent, .external: p
        case .owner, .engine: companyText
        }
    }

    /// One field: gated, cut, and wrapped in an `UntrustedBlock` when `untrustedSource` names one; typed as `from` wrote it.
    /// Null when the gate holds the value.
    static func field(_ raw: String, max: Int, gate: GlobalSearch.TextGate, untrustedSource: String?, from: Provenance) -> PromptJSON {
        guard let shown = gate.final(raw, max: max) else { return .null }
        guard let source = untrustedSource else { return text(shown, from: from) }
        let wrapped = UntrustedBlock.render(source: source, text: shown)
        return gate.holdsSecret(wrapped) ? .null : text(wrapped, from: from)
    }

    /// Fix round 1 (C6): a tainted row's title, marked `[tainted]` and served inside an `UntrustedBlock`.
    static func taintedTitle(_ raw: String, gate: GlobalSearch.TextGate, from: Provenance) -> PromptJSON {
        guard let shown = gate.final(raw, max: 120) else { return .null }
        return field("[tainted] " + shown, max: 140, gate: gate, untrustedSource: "a title written by a session that read outside content", from: from)
    }

    /// Fix round 1 (C6): a ref's canonical form can carry agent-chosen text (a path, a branch, a commit subject): wrapped.
    static func refField(_ canonical: String, gate: GlobalSearch.TextGate) -> PromptJSON {
        field(canonical, max: 200, gate: gate, untrustedSource: "a ref that may quote agent text", from: companyText)
    }

    /// Who wrote it, as the untrusted source line; nil for the owner and the engine (their words are plain).
    private func source(_ what: String, authorId: String?) throws -> String? {
        guard let authorId, authorId != "owner", authorId != "system" else { return nil }
        let handle = try store.agent(id: authorId)?.name ?? "agent"
        return "\(what) written by @\(handle)"
    }

    private func noteTaint(_ text: String) {
        guard text.contains("Untrusted content from") || text.contains("[tainted]") else { return }
        let first = lock.withLock { () -> Bool in defer { tainted = true }; return !tainted }
        guard first else { return }
        try? store.writer.write { db in
            try db.execute(sql: """
                UPDATE ownerClientSession SET tainted = 1, taintSource = COALESCE(taintSource, 'a response carried untrusted text')
                WHERE clientId = ? AND pid = ? AND startedAt = ?
                """, arguments: [principal.clientId, session.pid, session.startedAt])
        }
    }

    /// A failed call's row. A proposal tool's failure (an extra argument, its own quota, roots pending) is not counted by its
    /// own counter, so it counts against the day's reads first (re-review S3); past that quota nothing is recorded.
    private func recordRefusal(_ tool: String, companyId: String?, outcome: OwnerClientCall.Outcome) throws {
        guard Self.proposeTools.contains(tool) else { return try record(tool, companyId: companyId, outcome: outcome) }
        let now = Store.now(), day = store.clientDay(now)
        try store.writer.write { db in
            try store.countClientUse(db: db, clientId: principal.clientId, counter: .readsToday, limit: OwnerClientQuota.reads,
                                     day: day, now: now)
            try Store.recordClientCall(db: db, clientId: principal.clientId, companyId: companyId, tool: tool, outcome: outcome,
                                       ref: nil, now: now)
        }
    }

    private func record(_ tool: String, companyId: String?, outcome: OwnerClientCall.Outcome) throws {
        try store.writer.write { db in
            try Store.recordClientCall(db: db, clientId: principal.clientId, companyId: companyId, tool: tool, outcome: outcome,
                                       ref: nil, now: Store.now())
        }
    }

    // MARK: Arguments

    private func string(_ args: [String: JSONValue], _ key: String) throws -> String {
        guard let s = args[key]?.stringValue, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError(message: "missing argument: \(engine: key)")
        }
        guard s.count <= 500 else { throw ToolError(message: "\(engine: key) is too long") }
        return s
    }

    private func visibleCompanies() throws -> [Company] {
        try store.companies().filter { companies?.contains($0.slug) ?? true }
    }

    private func company(_ args: [String: JSONValue]) throws -> Company {
        let all = try visibleCompanies()
        if let slug = args["company"]?.stringValue {
            guard let c = all.first(where: { $0.slug == slug }) else { throw ToolError(message: "no such company") }
            return c
        }
        guard all.count == 1, let only = all.first else { throw ToolError(message: "name the company (its slug)") }
        return only
    }

    // MARK: Proposals (O4)

    private func propose(_ name: String, _ c: Company, _ args: [String: JSONValue]) throws -> PromptJSON {
        let allowed: Set<String> = switch name {
        case "file_item": ["company", "title", "description", "type"]
        case "file_ask": ["company", "kind", "category", "title", "question"]
        default: ["company", "ref", "text"]
        }
        // Anything else (a status, a check, an assignee, a priority) is refused, not ignored.
        if let extra = args.keys.first(where: { !allowed.contains($0) }) {
            throw ToolError(message: "\(engine: name) does not take \(engine: Store.flat(extra, max: 40))")
        }
        func optional(_ key: String) -> String { args[key]?.stringValue ?? "" }
        do {
            switch name {
            case "file_item":
                let type = WorkItemType(args["type"]?.stringValue ?? "task")
                let item = try store.proposeItemFromClient(companyId: c.id, title: try string(args, "title"),
                                                           description: optional("description"), type: type, principal: principal,
                                                           sessionTaint: sessionTaintSource)
                return .object(["filed": .engine(item.key), "status": .engine(item.status.rawValue), "confirmed": .bool(false)])
            case "file_ask":
                let kind = AskKind(rawValue: try string(args, "kind"))
                let ask = try store.fileClientAsk(companyId: c.id, kind: kind, category: args["category"]?.stringValue,
                                                  title: try string(args, "title"), question: try longString(args, "question"),
                                                  principal: principal, sessionTaint: sessionTaintSource)
                return .object(["filed": .engine(ask.ref), "status": .engine(ask.status.rawValue), "confirmed": .bool(false)])
            default:
                let event = try store.commentFromClient(companyId: c.id, itemKey: try string(args, "ref").uppercased(),
                                                        text: try longString(args, "text"), principal: principal,
                                                        sessionTaint: sessionTaintSource)
                // The owner's client named the ref (an item key it typed); the event number is the engine's.
                return .object(["commented": Self.text("\(try string(args, "ref").uppercased())#\(event.id ?? 0)", from: .owner),
                                "confirmed": .bool(false)])
            }
        } catch let e as WorkError {
            throw ToolError(engineText: Store.flat(e.message, max: 300))
        }
    }

    private func longString(_ args: [String: JSONValue], _ key: String) throws -> String {
        guard let s = args[key]?.stringValue, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError(message: "missing argument: \(engine: key)")
        }
        guard s.count <= OwnerClientQuota.commentMax else { throw ToolError(message: "\(engine: key) is longer than \(OwnerClientQuota.commentMax) characters") }
        return s
    }

    // MARK: Tools

    func status(_ args: [String: JSONValue]) throws -> PromptJSON {
        let list = args["company"] == nil ? try visibleCompanies() : [try company(args)]
        var out: [PromptJSON] = []
        for c in list {
            let gate = try gate(c)
            let agents = try store.agents(companyId: c.id)
            let running = agents.filter { $0.state == .running }.count
            var row: [String: PromptJSON] = [
                "company": Self.field(c.slug, max: 80, gate: gate, untrustedSource: nil, from: .owner),
                "name": Self.field(c.name, max: 80, gate: gate, untrustedSource: nil, from: .owner),
                "status": .engine(c.status.rawValue),
                "usageMode": .engine(c.usageMode.rawValue),
                "inboxWaiting": .number(Double(try store.ownerWaitingCount(companyId: c.id))),
                "mergeQueueOpen": .number(Double(try store.mergeRequests(companyId: c.id, statuses: [.queued, .running, .landing],
                                                                         limit: 1000).count)),
                "agents": .number(Double(agents.count)),
                "running": .number(Double(running)),
            ]
            if running == 0, let reason = try store.stallReport(companyId: c.id).reasons.first {
                row["stall"] = Self.field(reason, max: 200, gate: gate, untrustedSource: "a stall reason naming agent work",
                                          from: Self.companyText)
            }
            out.append(.object(row))
        }
        var body: [String: PromptJSON] = ["companies": .array(out)]
        if try store.engineStopped() != nil { body["engine"] = .engine("stopped") }
        return .object(body)
    }

    /// O17 (spec §6.8): the Results. Numbers and engine words are plain; every company text (item titles, projects, versions,
    /// URLs, preview names) is a gated field inside an `UntrustedBlock` (agents can write any of them). The engine words are
    /// typed prompt text (`PromptTokens.word`, `pointLabel`), never a raw string.
    func results(_ c: Company, gate: GlobalSearch.TextGate) throws -> PromptJSON {
        let now = Store.now(), tz = store.ownerTimeZone()
        let s = try OutcomeSummary.compute(store: store, companyId: c.id, now: now, tz: tz)
        let t = try OutcomeTimeline.compute(store: store, companyId: c.id, days: 7, now: now, tz: tz)
        func text(_ raw: String?, _ max: Int, _ what: String) -> PromptJSON {
            raw.map { Self.field($0, max: max, gate: gate, untrustedSource: what, from: Self.companyText) } ?? .null
        }
        let iso = ISO8601DateFormatter()
        func date(_ d: Date?) -> PromptJSON { d.map { .trusted(PromptTokens.word(iso.string(from: $0))) } ?? .null }
        let shipped: PromptJSON = .object([
            "weekStart": date(s.shipped.weekStart), "items": .int(s.shipped.items), "releases": .int(s.shipped.releases),
            "newest": .array(s.shipped.newest.map { .object(["key": Self.refField($0.key, gate: gate),
                                                            "title": text($0.title, 120, "an item title written in the company")]) }),
        ])
        let live: [PromptJSON] = s.live.map { r in
            .object(["release": .trusted("R-\(r.number)"), "project": text(r.project, 80, "a hosting project name"),
                     "version": text(r.version, 60, "a release version written by an agent"), "deployedAt": date(r.deployedAt),
                     "productionURL": text(r.productionURL, 200, "a deploy URL"), "mainCheck": .trusted(PromptTokens.word(r.health)),
                     "rolledBack": .bool(r.rolledBack)])
        }
        let previews: [PromptJSON] = s.previews.map {
            .object(["name": text($0.name, 80, "a preview name written by an agent"), "status": .trusted(PromptTokens.word($0.status))])
        }
        var spend: [String: PromptJSON] = ["weekLE": .number((s.spend.weekLE * 100).rounded() / 100)]
        if let used = s.spend.used, let allowed = s.spend.allowed {
            spend["used"] = .number(used); spend["allowedByNow"] = .number(allowed)
        } else {
            spend["pace"] = .trusted("No weekly pace yet.")  // `OutcomeSummary.noPace` (pinned by `resultsServedGated`)
        }
        let points: [PromptJSON] = t.turningPoints.map {
            .object(["at": date($0.at), "kind": .trusted(PromptTokens.word($0.kind.rawValue)), "label": .trusted(Self.pointLabel($0)),
                     "ref": $0.ref.map { .trusted(PromptTokens.ref($0)) } ?? .null])
        }
        return .object([
            "company": Self.field(c.slug, max: 80, gate: gate, untrustedSource: nil, from: .owner),
            "shipped": shipped, "live": .array(live), "previews": .array(previews), "spend": .object(spend),
            "approvals": .object(["waiting": .int(s.approvals.waiting),
                                  "oldestWait": s.approvals.oldestWait.map { .int(Int($0)) } ?? .null]),
            "turningPoints": .array(points),
        ])
    }

    /// A turning point's `label`, built as engine text from its structured fields (the same words, pinned in `OutcomeTimelineTests`).
    static func pointLabel(_ p: OutcomeTimeline.TurningPoint) -> Trusted {
        func value(_ s: String?) -> Trusted { s.map { PromptTokens.word($0) } ?? "-" }
        switch p.kind {
        case .merge: return p.count == 1 ? "1 merge" : "\(p.count ?? 0) merges"
        case .deploy: return "R-\(p.release ?? 0) deployed"
        case .rollback: return "R-\(p.release ?? 0) rolled back"
        case .stop: return p.setting == .resume ? "Resumed" : "Stopped everything"
        case .setting: return "\(value(p.setting?.rawValue)): \(value(p.fromValue)) → \(value(p.toValue))"
        }
    }

    private func facts(_ c: Company, query: String, gate: GlobalSearch.TextGate) throws -> PromptJSON {
        guard let answer = try FactsResolver(store: store).answer(query, filters: SearchFilters(), companyId: c.id, reader: .owner,
                                                                    now: Store.now(), gate: gate) else {
            return .object(["answer": .null])
        }
        // Fact lines are engine-composed around agent text (titles, handles): served as untrusted.
        let lines: [PromptJSON] = answer.lines.map { line in
            .object(["text": Self.field(line.text, max: 300, gate: gate, untrustedSource: "a fact line quoting agent text", from: Self.companyText),
                     "refs": .array(line.refs.map { Self.refField($0.canonical, gate: gate) })])
        }
        // The answer's title and empty text are the resolver's own words.
        return .object(["kind": .engine(answer.kind.rawValue),
                        "title": Self.field(answer.title, max: 120, gate: gate, untrustedSource: nil, from: .engine),
                        "lines": .array(lines),
                        "empty": answer.emptyText.map { Self.field($0, max: 200, gate: gate, untrustedSource: nil, from: .engine) } ?? .null])
    }

    func search(_ c: Company, query: String, gate: GlobalSearch.TextGate) throws -> PromptJSON {
        let resolver = ShowResolver(store: store, files: CompanyTools.searchFiles, commits: CompanyTools.searchCommits)
        let result = try resolver.resolveNow(query, companyId: c.id, reader: .owner, gate: gate, now: Store.now())
        let hits: [PromptJSON] = result.hits.prefix(Self.searchLimit).compactMap { hit in
            guard gate.final(hit.ref.canonical, max: 200) != nil else { return nil }
            return .object([
                "ref": Self.refField(hit.ref.canonical, gate: gate),
                "group": .engine("\(hit.group)"),
                "title": Self.field(hit.title, max: 160, gate: gate, untrustedSource: "a search hit that may quote agent text", from: Self.companyText),
                "subtitle": Self.field(hit.subtitle, max: 160, gate: gate, untrustedSource: "a search hit that may quote agent text", from: Self.companyText),
                "snippet": hit.snippet.map { Self.field($0, max: 160, gate: gate, untrustedSource: "a search hit that may quote agent text", from: Self.companyText) }
                    ?? .null,
            ])
        }
        return .object(["hits": .array(hits)])
    }

    func openRef(_ c: Company, ref raw: String, gate: GlobalSearch.TextGate) throws -> PromptJSON {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let item = try store.workItem(companyId: c.id, key: text.uppercased()) {
            let resolved = try? store.resolveRef(WorkRef(kind: .item, id: item.key), for: .owner, companyId: c.id)
            let isTainted = item.taintedOrigin || resolved?.tainted == true
            let src = try source("an item", authorId: item.authorId)
            let writer = Provenance.author(item.authorId)
            var row: [String: PromptJSON] = [
                "ref": .engine(item.key), "type": .engine(item.type.rawValue), "status": .engine(item.status.rawValue),
                "priority": .number(Double(item.priority)),
            ]
            if isTainted {
                row["title"] = Self.taintedTitle(item.title, gate: gate, from: writer)
                row["body"] = .null; row["withheld"] = .engine("tainted")
            } else {
                row["title"] = Self.field(item.title, max: 200, gate: gate, untrustedSource: src.map { "\($0) (title)" }, from: writer)
                row["body"] = Self.field(item.description, max: 4000, gate: gate, untrustedSource: src, from: writer)
            }
            return .object(row)
        }
        if let ask = try store.ask(companyId: c.id, ref: text.uppercased()) {
            let src = try source("an ask", authorId: ask.requesterId)
            let writer = Provenance.author(ask.requesterId)
            var row: [String: PromptJSON] = [
                "ref": .engine("A-\(ask.number)"), "kind": .engine(ask.kind.rawValue), "status": .engine(ask.status.rawValue),
                "risk": .engine(ask.risk.rawValue),
            ]
            if ask.taintedOrigin {
                row["title"] = Self.taintedTitle(ask.title, gate: gate, from: writer)
                row["body"] = .null; row["withheld"] = .engine("tainted")
            } else {
                row["title"] = Self.field(ask.title, max: 200, gate: gate, untrustedSource: src.map { "\($0) (title)" }, from: writer)
                row["body"] = Self.field(ask.summary, max: 4000, gate: gate, untrustedSource: src, from: writer)
            }
            return .object(row)
        }
        let context = RefContext(companyId: c.id, keyPrefixes: [Store.keyPrefix(slug: c.slug)])
        guard let ref = WorkRef.parse(text, context: context),
              let resolved = try? store.resolveRef(ref, for: .owner, companyId: c.id), resolved.visibility == .full else {
            throw ToolError(message: "no such ref")
        }
        let canonical = Self.refField(ref.canonical, gate: gate)
        let writer = Self.leastTrusted(resolved.provenance)
        if resolved.tainted {
            return .object(["ref": canonical, "title": Self.taintedTitle(resolved.title, gate: gate, from: writer),
                            "body": .null, "withheld": .engine("tainted")])
        }
        return .object(["ref": canonical,
                        "title": Self.field(resolved.title, max: 200, gate: gate, untrustedSource: "a ref that may quote agent text", from: writer),
                        "subtitle": Self.field(resolved.subtitle, max: 200, gate: gate, untrustedSource: "a ref that may quote agent text", from: writer)])
    }
}
