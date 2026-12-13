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
            let body: JSONValue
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
    private func finish(_ body: JSONValue, gates: [GlobalSearch.TextGate]) throws -> ToolOutput {
        let output = Self.promptJSON(body).rendered()
        return Self.finish(output.text, gates: gates) == Self.withheldResponse ? Self.withheldOutput : output
    }

    /// Plan S Task S14a: a response body built here as the renderer's JSON. Every string in it is engine words or a field this
    /// file already gated (`TextGate.final`) and, when an agent, the concierge or the web wrote it, wrapped in an
    /// `UntrustedBlock` (`field`, `taintedTitle`, `refField`): engine-assembled text, shown with its hidden characters as markers.
    static func promptJSON(_ v: JSONValue) -> PromptJSON {
        switch v {
        case .null: .null
        case .bool(let b): .bool(b)
        case .number(let n): .number(n)
        case .string(let s): .engine(s)
        case .array(let a): .array(a.map(promptJSON))
        case .object(let o): .object(o.mapValues(promptJSON))
        }
    }

    /// One field: gated, cut, and wrapped when `author` is not the owner or the engine. Nil when the field holds a value.
    static func field(_ raw: String, max: Int, gate: GlobalSearch.TextGate, untrustedSource: String?) -> JSONValue {
        guard let shown = gate.final(raw, max: max) else { return .null }
        guard let source = untrustedSource else { return .string(shown) }
        let wrapped = UntrustedBlock.render(source: source, text: shown)
        return gate.holdsSecret(wrapped) ? .null : .string(wrapped)
    }

    /// Fix round 1 (C6): a tainted row's title, marked `[tainted]` and served inside an `UntrustedBlock`.
    static func taintedTitle(_ raw: String, gate: GlobalSearch.TextGate) -> JSONValue {
        guard let shown = gate.final(raw, max: 120) else { return .null }
        return field("[tainted] " + shown, max: 140, gate: gate, untrustedSource: "a title written by a session that read outside content")
    }

    /// Fix round 1 (C6): a ref's canonical form can carry agent-chosen text (a path, a branch, a commit subject): wrapped.
    static func refField(_ canonical: String, gate: GlobalSearch.TextGate) -> JSONValue {
        field(canonical, max: 200, gate: gate, untrustedSource: "a ref that may quote agent text")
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

    private func propose(_ name: String, _ c: Company, _ args: [String: JSONValue]) throws -> JSONValue {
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
                return .object(["filed": .string(item.key), "status": .string(item.status.rawValue), "confirmed": .bool(false)])
            case "file_ask":
                let kind = AskKind(rawValue: try string(args, "kind"))
                let ask = try store.fileClientAsk(companyId: c.id, kind: kind, category: args["category"]?.stringValue,
                                                  title: try string(args, "title"), question: try longString(args, "question"),
                                                  principal: principal, sessionTaint: sessionTaintSource)
                return .object(["filed": .string(ask.ref), "status": .string(ask.status.rawValue), "confirmed": .bool(false)])
            default:
                let event = try store.commentFromClient(companyId: c.id, itemKey: try string(args, "ref").uppercased(),
                                                        text: try longString(args, "text"), principal: principal,
                                                        sessionTaint: sessionTaintSource)
                return .object(["commented": .string("\(try string(args, "ref").uppercased())#\(event.id ?? 0)"), "confirmed": .bool(false)])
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

    private func status(_ args: [String: JSONValue]) throws -> JSONValue {
        let list = args["company"] == nil ? try visibleCompanies() : [try company(args)]
        var out: [JSONValue] = []
        for c in list {
            let gate = try gate(c)
            let agents = try store.agents(companyId: c.id)
            let running = agents.filter { $0.state == .running }.count
            var row: [String: JSONValue] = [
                "company": Self.field(c.slug, max: 80, gate: gate, untrustedSource: nil),
                "name": Self.field(c.name, max: 80, gate: gate, untrustedSource: nil),
                "status": .string(c.status.rawValue),
                "usageMode": .string(c.usageMode.rawValue),
                "inboxWaiting": .number(Double(try store.ownerWaitingCount(companyId: c.id))),
                "mergeQueueOpen": .number(Double(try store.mergeRequests(companyId: c.id, statuses: [.queued, .running, .landing],
                                                                         limit: 1000).count)),
                "agents": .number(Double(agents.count)),
                "running": .number(Double(running)),
            ]
            if running == 0, let reason = try store.stallReport(companyId: c.id).reasons.first {
                row["stall"] = Self.field(reason, max: 200, gate: gate, untrustedSource: "a stall reason naming agent work")
            }
            out.append(.object(row))
        }
        var body: [String: JSONValue] = ["companies": .array(out)]
        if try store.engineStopped() != nil { body["engine"] = .string("stopped") }
        return .object(body)
    }

    private func facts(_ c: Company, query: String, gate: GlobalSearch.TextGate) throws -> JSONValue {
        guard let answer = try FactsResolver(store: store).answer(query, filters: SearchFilters(), companyId: c.id, reader: .owner,
                                                                    now: Store.now(), gate: gate) else {
            return .object(["answer": .null])
        }
        // Fact lines are engine-composed around agent text (titles, handles): served as untrusted.
        let lines: [JSONValue] = answer.lines.map { line in
            .object(["text": Self.field(line.text, max: 300, gate: gate, untrustedSource: "a fact line quoting agent text"),
                     "refs": .array(line.refs.map { Self.refField($0.canonical, gate: gate) })])
        }
        return .object(["kind": .string(answer.kind.rawValue),
                        "title": Self.field(answer.title, max: 120, gate: gate, untrustedSource: nil),
                        "lines": .array(lines),
                        "empty": answer.emptyText.map { Self.field($0, max: 200, gate: gate, untrustedSource: nil) } ?? .null])
    }

    private func search(_ c: Company, query: String, gate: GlobalSearch.TextGate) throws -> JSONValue {
        let resolver = ShowResolver(store: store, files: CompanyTools.searchFiles, commits: CompanyTools.searchCommits)
        let result = try resolver.resolveNow(query, companyId: c.id, reader: .owner, gate: gate, now: Store.now())
        let hits: [JSONValue] = result.hits.prefix(Self.searchLimit).compactMap { hit in
            guard gate.final(hit.ref.canonical, max: 200) != nil else { return nil }
            return .object([
                "ref": Self.refField(hit.ref.canonical, gate: gate),
                "group": .string("\(hit.group)"),
                "title": Self.field(hit.title, max: 160, gate: gate, untrustedSource: "a search hit that may quote agent text"),
                "subtitle": Self.field(hit.subtitle, max: 160, gate: gate, untrustedSource: "a search hit that may quote agent text"),
                "snippet": hit.snippet.map { Self.field($0, max: 160, gate: gate, untrustedSource: "a search hit that may quote agent text") }
                    ?? .null,
            ])
        }
        return .object(["hits": .array(hits)])
    }

    private func openRef(_ c: Company, ref raw: String, gate: GlobalSearch.TextGate) throws -> JSONValue {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let item = try store.workItem(companyId: c.id, key: text.uppercased()) {
            let resolved = try? store.resolveRef(WorkRef(kind: .item, id: item.key), for: .owner, companyId: c.id)
            let isTainted = item.taintedOrigin || resolved?.tainted == true
            let src = try source("an item", authorId: item.authorId)
            var row: [String: JSONValue] = [
                "ref": .string(item.key), "type": .string(item.type.rawValue), "status": .string(item.status.rawValue),
                "priority": .number(Double(item.priority)),
            ]
            if isTainted {
                row["title"] = Self.taintedTitle(item.title, gate: gate)
                row["body"] = .null; row["withheld"] = .string("tainted")
            } else {
                row["title"] = Self.field(item.title, max: 200, gate: gate, untrustedSource: src.map { "\($0) (title)" })
                row["body"] = Self.field(item.description, max: 4000, gate: gate, untrustedSource: src)
            }
            return .object(row)
        }
        if let ask = try store.ask(companyId: c.id, ref: text.uppercased()) {
            let src = try source("an ask", authorId: ask.requesterId)
            var row: [String: JSONValue] = [
                "ref": .string("A-\(ask.number)"), "kind": .string(ask.kind.rawValue), "status": .string(ask.status.rawValue),
                "risk": .string(ask.risk.rawValue),
            ]
            if ask.taintedOrigin {
                row["title"] = Self.taintedTitle(ask.title, gate: gate)
                row["body"] = .null; row["withheld"] = .string("tainted")
            } else {
                row["title"] = Self.field(ask.title, max: 200, gate: gate, untrustedSource: src.map { "\($0) (title)" })
                row["body"] = Self.field(ask.summary, max: 4000, gate: gate, untrustedSource: src)
            }
            return .object(row)
        }
        let context = RefContext(companyId: c.id, keyPrefixes: [Store.keyPrefix(slug: c.slug)])
        guard let ref = WorkRef.parse(text, context: context),
              let resolved = try? store.resolveRef(ref, for: .owner, companyId: c.id), resolved.visibility == .full else {
            throw ToolError(message: "no such ref")
        }
        let canonical = Self.refField(ref.canonical, gate: gate)
        if resolved.tainted {
            return .object(["ref": canonical, "title": Self.taintedTitle(resolved.title, gate: gate),
                            "body": .null, "withheld": .string("tainted")])
        }
        return .object(["ref": canonical,
                        "title": Self.field(resolved.title, max: 200, gate: gate, untrustedSource: "a ref that may quote agent text"),
                        "subtitle": Self.field(resolved.subtitle, max: 200, gate: gate, untrustedSource: "a ref that may quote agent text")])
    }
}
