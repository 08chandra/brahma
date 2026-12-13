import Foundation
import GRDB

/// Plan ML's memory tools: `search_memory`, `recall` and `remember`. Every result is filtered by the access engine
/// (`MemoryIndex`) before it is rendered; every agent-written string is flattened to one line or quoted as a `    | ` block,
/// and the whole reply goes through the redactor. A tainted doc is never shown by search; `recall(ref:)` of one marks this
/// session as having read outside content before it renders the text as an `UntrustedBlock`.
extension CompanyTools {
    /// The source names `search_memory` accepts; others are ignored.
    static let memorySources: [String: MemorySource] = Dictionary(uniqueKeysWithValues: [
        MemorySource.message, .item, .ask, .decision, .handoff, .retro, .kb, .resource, .memory,
    ].map { ($0.rawValue, $0) })

    static func memoryToolSpecs() -> [ToolSpec] {
        [
            ToolSpec(name: "search_memory", description: """
                Search company memory you can read — messages, items, asks, hand-offs, handbook, retros, resources and \
                remembered facts. Returns cited snippets.
                """, inputSchema: schema([
                    "query": prop("string", "Words to look for"),
                    "sources": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                        "description": .string("Only these: message, item, ask, decision, handoff, retro, kb, resource, memory")]),
                    "limit": prop("integer", "At most 10 (default 5)"),
                ], required: ["query"])),
            ToolSpec(name: "recall", description: """
                Your memory. Pass query to search remembered facts and your past work, or ref (mem:12, F-3, ENG-7, kb:Path, \
                A-4) to read one entry in full.
                """, inputSchema: schema([
                    "query": prop("string", "Words to look for"),
                    "ref": prop("string", "One ref to read"),
                ], required: [])),
            ToolSpec(name: "remember", description: """
                Save a durable fact for later turns. The same key updates it; a different fact under the same key is kept as \
                a contradiction.
                """, inputSchema: schema([
                    "fact": prop("string", "Up to 600 characters"),
                    "key": prop("string", "Optional, e.g. staging.port"),
                    "type": prop("string", "fact (default), preference, howto, person or decision"),
                    "scope": prop("string", "mine (default), item, team or company"),
                    "confidence": prop("number", "0 to 1 (default 0.7)"),
                    "ttl_days": prop("integer", "Forget after 1-90 active days"),
                ], required: ["fact"])),
        ]
    }

    /// Runs a memory tool, or returns nil when `name` is not one.
    func dispatchMemory(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput? {
        switch name {
        case "remember": return try remember(args).redacted(by: store.redactor)
        default: return nil
        }
    }

    /// Plan S Task S14a: the relaying memory tools, typed; the redactor still gates the rendered text last.
    func dispatchMemoryRelaying(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput {
        (name == "recall" ? try recall(args) : try searchMemory(args)).redacted(by: store.redactor)
    }

    // MARK: search_memory

    private func searchMemory(_ args: [String: JSONValue]) throws -> ToolOutput {
        let query = try rawString(args, "query") ?? ""
        var limit = MemoryPolicy.defaultHits
        if let v = args["limit"], v != .null {
            guard let n = v.numberValue, n.isFinite else { throw ToolError(message: "argument limit must be a number") }
            limit = Int(min(max(n, 1), Double(MemoryPolicy.maxHits)))
        }
        var sources: Set<MemorySource>?
        if let v = args["sources"], v != .null {
            let known = Set(try stringArray(args, "sources").compactMap {
                Self.memorySources[$0.trimmingCharacters(in: .whitespaces).lowercased()]
            })
            sources = known.isEmpty ? nil : known
        }
        return try renderSearch(query: query, sources: sources, limit: limit, memoryLines: false)
    }

    /// Search and its rendering, shared by `search_memory` and `recall(query:)` (`memoryLines`: `mem:` lines with the fact).
    ///
    /// C4a fix round 4 (R4-2, Rulings 53, 55-57): the search matches, ranks and counts only on the vault-blanked shadow
    /// (`MemoryText.visible`, with every stored value read now from the injected vault; values that can't be read refuse the
    /// search), and every field is shown as its gated final display string: a ref holding a value drops the hit, a title
    /// falls back to the ref, and a snippet (or a fact) is cut by the engine from the doc's whole text only when that text
    /// holds no value at all. The query itself is never echoed: the reply's redactor would otherwise answer whether it was a
    /// stored value.
    private func renderSearch(query: String, sources: Set<MemorySource>?, limit: Int, memoryLines: Bool) throws -> ToolOutput {
        guard MemoryQuery.expression(query) != nil else { return PromptBuilder.literal("Search needs at least one word.") }
        let gate = try memorySearchGate()
        let now = Store.now()
        let hits = try MemoryIndex(store: store).search(companyId: companyId, scope: .agent(agentId), query: query,
                                                        sources: sources, limit: limit, now: now, text: .visible(gate))
        let labels = try MemoryLabels(store: store, companyId: companyId)
        let entries = memoryLines ? try memoryEntriesByRef(hits) : [:]
        // Plan S Task S14a: every line is engine text and gated fields; each is checked by the gate as rendered.
        var shown: [(lines: [FieldLine], read: Int64?)] = []
        for hit in hits {
            guard let ref = gate.final(hit.ref, max: 200) else { continue }
            let n = shown.count + 1
            let from = Provenance.author(hit.authorId)
            if hit.tainted {
                let line: FieldLine = "\(n). \(engine: ref) · \(engine: hit.source.rawValue) (untrusted) — read it with recall(ref: \"\(engine: ref)\"); that marks this session as having read outside content"
                if !gate.holdsSecret(line.renderedText) { shown.append(([line], nil)) }
                continue
            }
            let body = hit.level == .full ? try memoryDocBody(hit.docId) : nil
            if memoryLines, let entry = entries[hit.ref] {
                var line: FieldLine = "\(n). \(engine: ref) · \(engine: entry.type.rawValue) · confidence \(engine: Self.confidenceText(entry.confidence)) · \(engine: labels.date(hit.updatedAt))"
                if let old = entry.contradictsId, let number = entries.oldNumbers[old] { line += " · contradicts mem:\(number)" }
                guard !gate.holdsSecret(line.renderedText) else { continue }
                var lines = [line]
                // The fact is the doc's whole text: shown only when it holds no value at all.
                if body != nil, let fact = gate.final(entry.fact, max: MemoryPolicy.maxFactChars) {
                    let factLine: FieldLine = "    | \(shown: fact, from: from, taint: .clean)"
                    if !gate.holdsSecret(factLine.renderedText) { lines.append(factLine) }
                }
                shown.append((lines, lines.count > 1 ? hit.docId : nil))
                continue
            }
            let title = gate.final(hit.title, max: MemoryPolicy.maxTitleChars) ?? ref
            let line: FieldLine = "\(n). \(engine: ref) · \(engine: hit.source.rawValue) · \(engine: labels.author(hit.authorId)) · \(engine: labels.date(hit.updatedAt)) — \(shown: title, from: from, taint: .clean)"
            guard !gate.holdsSecret(line.renderedText) else { continue }
            var lines = [line]
            if let body, let snippet = gate.snippet(body, around: query, max: MemoryPolicy.snippetChars) {
                let snippetLine: FieldLine = "    | \(shown: snippet, from: from, taint: .clean)"
                if !gate.holdsSecret(snippetLine.renderedText) { lines.append(snippetLine) }
            }
            shown.append((lines, lines.count > 1 ? hit.docId : nil))
        }
        guard !shown.isEmpty else { return PromptBuilder.literal("No results you can read.") }
        var b = PromptBuilder()
        b.fields("\(shown.count) result(s) (only what you can read):")
        b.fields(shown.flatMap(\.lines))
        b.line("Open one with recall(ref: \"<ref>\"), kb_read or show_work_item.")
        try store.recordRead(companyId: companyId, docIds: shown.compactMap(\.read), agentId: agentId, turnId: try runningTurnId(),
                             via: .search, now: now)
        return b.build()
    }

    /// The secret gate of an agent's memory search: every stored value, read now from the injected vault. Values that can't
    /// be read refuse the search (fail closed, as the `search` tool and `open_ref`).
    func memorySearchGate() throws -> GlobalSearch.TextGate {
        do { return GlobalSearch.TextGate(knownValues: try store.allKnownSecretValues(companyId: companyId, vault: vault ?? UnavailableVault())) } catch {
            diagnostics("brahma mcp: could not read the stored secrets to check memory search results: \(error)")
            throw ToolError(message: "search results could not be checked for secrets right now, so nothing was shown; try again next turn")
        }
    }

    /// A live doc's stored body, bound to the company (for a snippet the gate cuts).
    func memoryDocBody(_ docId: Int64) throws -> String? {
        try store.writer.read { [companyId] db in
            try String.fetchOne(db, sql: "SELECT body FROM memoryDoc WHERE companyId = ? AND id = ? AND removedAt IS NULL",
                                arguments: [companyId, docId])
        }
    }

    /// The memory entries the hits cite (`mem:<n>`), and the numbers of the entries they contradict.
    private func memoryEntriesByRef(_ hits: [MemoryHit]) throws -> MemoryEntriesByRef {
        let numbers = hits.compactMap { hit -> Int? in
            guard hit.source == .memory, hit.ref.hasPrefix("mem:") else { return nil }
            return Int(hit.ref.dropFirst(4))
        }
        guard !numbers.isEmpty else { return [:] }
        return try store.writer.read { [companyId] db in
            let found = try MemoryEntry.fetchAll(db, sql: """
                SELECT * FROM memoryEntry WHERE companyId = ? AND number IN (\(numbers.map { _ in "?" }.joined(separator: ", ")))
                """, arguments: StatementArguments([companyId]) + StatementArguments(numbers))
            var out = MemoryEntriesByRef(byRef: Dictionary(found.map { ($0.ref, $0) }, uniquingKeysWith: { a, _ in a }))
            let olds = found.compactMap(\.contradictsId)
            if !olds.isEmpty {
                for row in try Row.fetchAll(db, sql: """
                    SELECT id, number FROM memoryEntry WHERE companyId = ? AND id IN (\(olds.map { _ in "?" }.joined(separator: ", ")))
                    """, arguments: StatementArguments([companyId]) + StatementArguments(olds)) {
                    out.oldNumbers[row["id"]] = row["number"]
                }
            }
            return out
        }
    }

    // MARK: recall

    /// What `recall(ref:)` answers for a ref that names nothing the agent can read (fixed text: the ref is never echoed).
    static let recallNotFound = PromptBuilder.literal(recallNotFoundTrusted).text
    static let recallNotFoundTrusted: Trusted = "No memory you can read at that ref."

    private func recall(_ args: [String: JSONValue]) throws -> ToolOutput {
        let query = try optionalString(args, "query"), ref = try optionalString(args, "ref")
        guard (query == nil) != (ref == nil) else { throw ToolError(message: "pass query or ref") }
        if let query {
            return try renderSearch(query: query, sources: [.memory], limit: MemoryPolicy.defaultHits, memoryLines: true)
        }
        let raw = ref ?? ""
        let now = Store.now()
        if let answer = try resourceRecall(raw, now: now) { return answer }
        // Final wave B1 item 9: never echo the agent's own text (a ref that equals a stored value would come back through the
        // redactor as "[redacted NAME]", confirming the guess): one fixed answer for every ref that names nothing readable.
        let notFound = PromptBuilder.literal(Self.recallNotFoundTrusted)
        guard let doc = try MemoryIndex(store: store).document(companyId: companyId, scope: .agent(agentId), ref: raw, now: now) else {
            return notFound
        }
        let shownRef = Store.flat(doc.hit.ref, max: 200)
        let from = Provenance.author(doc.hit.authorId)
        var b = PromptBuilder()
        if doc.hit.tainted {
            // Taint first: the text is shown only once this session is marked as having read it (a failed mark refuses).
            try relayTaint("memory:\(doc.hit.ref)")
            let reason = doc.hit.taintReason ?? "outside content"
            b.untrustedBlock(sourceLine: "\(engine: shownRef) (\(engine: reason))", Untrusted(doc.text, from: from, taint: .tainted(reason: reason)),
                             maxLines: MemoryPolicy.readLines)
        } else {
            let labels = try MemoryLabels(store: store, companyId: companyId)
            b.fields("\(engine: shownRef) · \(engine: doc.hit.source.rawValue) · \(engine: labels.author(doc.hit.authorId)) · \(engine: labels.date(doc.hit.updatedAt))")
            b.quoteLines(Untrusted(doc.text, from: from, taint: .clean), whenTainted: .frame)
        }
        if doc.truncated { b.line("… (truncated)") }
        let out = b.build()
        try store.markRecalled(companyId: companyId, docId: doc.hit.docId, now: now)
        try store.recordRead(companyId: companyId, docIds: [doc.hit.docId], agentId: agentId, turnId: try runningTurnId(),
                             via: .recall, now: now)
        return out
    }

    /// `recall(ref: "F-<n>")` answers the engine gives without the doc text, for a resource this agent can read in full:
    /// purged, flagged (the vault is never read), a link, a folder, or a file whose text is not indexed. Nil otherwise: the
    /// generic path then shows the indexed text (taint first), or answers like a missing ref.
    ///
    /// A tainted row is read like the generic path reads a tainted doc: this session is marked first (`relayTaint`; a failed
    /// mark refuses), and anything the row holds that an outside source chose (a link's address) is an `UntrustedBlock`. Every
    /// answer about the row (not purged or flagged ones, which read nothing) is recorded like a generic recall.
    private func resourceRecall(_ raw: String, now: Date) throws -> ToolOutput? {
        let (source, canonical) = MemoryRefs.implied(raw)
        guard source == .resource, canonical.hasPrefix("F-"), let number = Int(canonical.dropFirst(2)), canonical == "F-\(number)",
              let found = try store.resourceForReader(companyId: companyId, number: number, reader: .agent(agentId)),
              found.level == .full
        else { return nil }
        let r = found.resource
        let ref: Trusted = PromptTokens.ref(r.ref)
        if r.purgedAt != nil { return PromptBuilder.literal("\(ref) was purged by the owner.") }
        guard r.removedAt == nil else { return nil }
        if r.secretScan == .flagged { return PromptBuilder.literal("\(ref) was flagged by the owner as containing a secret; it can't be read by agents.") }
        if r.kind == .file, r.textIndexed { return nil }        // the generic path: its text, taint first
        // Taint first: nothing about an untrusted row is shown before this session is marked (a failed mark refuses).
        if r.tainted { try relayTaint("memory:\(r.ref)") }
        var b = PromptBuilder()
        let from = Provenance(raw: r.provenance) ?? .engine
        switch r.kind {
        case .link:
            let shown = Store.flat(Store.linkShown(r.url ?? ""), max: 200)
            if r.tainted {
                let reason = r.taintReason ?? "outside content"
                b.line("\(ref) is a link; it was not fetched.")
                b.untrustedBlock(sourceLine: "\(ref) (\(Untrusted.engine(reason), max: 120, whenTainted: .frame, style: FieldStyle(trim: false)))",
                                 Untrusted(shown, from: from, taint: .tainted(reason: reason)), maxLines: 1)
            } else {
                b.fields("\(ref) is a link to \(shown: shown, from: from, taint: .clean); it was not fetched.")
            }
        case .folder:
            b.fields("\(ref) is a folder (\(engine: ResourceText.size(r.bytes))). Its contents can't be read as text yet.")
        case .file:
            b.fields("\(ref) is a \(Untrusted(r.fileKind ?? "file", from: from, taint: .clean), max: 20, whenTainted: .frame, style: FieldStyle(trim: false)) (\(engine: ResourceText.size(r.bytes))). Its contents can't be read as text yet.")
        }
        try recordRecall(ref: r.ref, now: now)
        return b.build()
    }

    /// Records a recall of the doc `ref` names exactly as the generic path does: its ranking age (`markRecalled`) and the read
    /// itself (`memoryRead`, with this turn's id).
    private func recordRecall(ref: String, now: Date) throws {
        guard let doc = try MemoryIndex(store: store).document(companyId: companyId, scope: .agent(agentId), ref: ref, now: now),
              doc.hit.level == .full else { return }
        try store.markRecalled(companyId: companyId, docId: doc.hit.docId, now: now)
        try store.recordRead(companyId: companyId, docIds: [doc.hit.docId], agentId: agentId, turnId: try runningTurnId(),
                             via: .recall, now: now)
    }

    // MARK: remember

    private func remember(_ args: [String: JSONValue]) throws -> ToolOutput {
        let fact = try rawString(args, "fact") ?? ""
        let key = try optionalString(args, "key")
        var type = MemoryEntryType.fact
        if let raw = try optionalString(args, "type") {
            guard let t = MemoryEntryType(rawValue: raw.trimmingCharacters(in: .whitespaces).lowercased()), t != .episode else {
                throw ToolError(message: "type is one of fact, preference, howto, person or decision")
            }
            type = t
        }
        var scope = RememberScope.mine
        if let raw = try optionalString(args, "scope") {
            guard let s = RememberScope(rawValue: raw.trimmingCharacters(in: .whitespaces).lowercased()) else {
                throw ToolError(message: "scope is one of mine, item, team or company")
            }
            scope = s
        }
        var confidence = MemoryPolicy.defaultConfidence
        if let v = args["confidence"], v != .null {
            guard let n = v.numberValue else { throw ToolError(message: "confidence is between 0 and 1") }
            confidence = n
        }
        var ttlDays: Int?
        if let v = args["ttl_days"], v != .null {
            guard let n = v.numberValue, n.isFinite, n.rounded() == n, let days = Int(exactly: n) else {
                throw ToolError(message: "ttl_days is 1–90")
            }
            ttlDays = days
        }
        let known: [(name: String, value: String)]
        do { known = try store.knownSecretValues(companyId: companyId, vault: vault ?? UnavailableVault()) } catch {
            diagnostics("brahma mcp: could not read the stored secrets to check a remembered fact: \(error)")
            throw ToolError(message: "the fact could not be checked for secrets right now, so it was not saved; try again next turn")
        }
        let result = try store.remember(companyId: companyId, by: agentId, fact: fact, key: key, type: type, scope: scope,
                                        confidence: confidence, ttlDays: ttlDays, knownValues: known, paths: paths)
        switch result {
        case .created(let e): return out("Remembered \(engine: e.ref) (\(engine: scope.rawValue)).")
        case .confirmed(let e): return out("Already remembered as \(engine: e.ref); confirmed.")
        case .contradicts(let new, let old):
            // A trusted session is not shown what a tainted one wrote: the old fact stays one recall (that taints) away.
            if old.tainted && !new.tainted {
                return out("Remembered \(PromptTokens.ref(new.ref)). It contradicts \(PromptTokens.ref(old.ref)) (untrusted: read it with recall(ref: \"\(PromptTokens.ref(old.ref))\")); both are kept and the newer ranks first.")
            }
            // S14 fix round 1 (S14-R13 item 4): the old fact is its writer's text, framed with its own taint.
            let fact = Untrusted(old.fact, from: .author(old.authorId), taint: .marked(old.tainted, old.taintReason ?? "outside content"))
            return out("Remembered \(PromptTokens.ref(new.ref)). It contradicts \(PromptTokens.ref(old.ref)) (\"\(fact, max: 80, whenTainted: .frame, style: FieldStyle(inertQuotes: true))\"); both are kept and the newer ranks first.")
        }
    }

    // MARK: Helpers

    /// A string argument as given (absent or null: nil); blank is allowed so the store's own refusal answers.
    func rawString(_ args: [String: JSONValue], _ key: String) throws -> String? {
        guard let v = args[key], v != .null else { return nil }
        guard let s = v.stringValue else { throw ToolError(message: "argument \(engine: key) must be a string") }
        return s
    }

    /// The turn a read belongs to: this server's turn, else the agent's running one.
    func runningTurnId() throws -> String? {
        if let quotaTurnId { return quotaTurnId }
        return try store.writer.read { [agentId] db in try Store.runningTurnId(db: db, agentId: agentId) }
    }

    /// `0.7`, `1`, `0.85`: at most two decimals, no trailing zeros.
    static func confidenceText(_ c: Double) -> String {
        var s = String(format: "%.2f", c)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}

/// The memory entries a list of hits cites, by ref, and the numbers of the entries they contradict (by id).
struct MemoryEntriesByRef: ExpressibleByDictionaryLiteral {
    var byRef: [String: MemoryEntry]
    var oldNumbers: [String: Int] = [:]

    init(byRef: [String: MemoryEntry]) { self.byRef = byRef }
    init(dictionaryLiteral elements: (String, MemoryEntry)...) { byRef = Dictionary(elements, uniquingKeysWith: { a, _ in a }) }

    subscript(ref: String) -> MemoryEntry? { byRef[ref] }
}

/// How a hit names its author and date: `@handle`, `owner` or `engine`; `yyyy-MM-dd` in the owner's time zone.
struct MemoryLabels {
    let handles: [String: String]
    let formatter: DateFormatter

    init(store: Store, companyId: String) throws {
        handles = Dictionary(try store.agents(companyId: companyId).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = store.ownerTimeZone()
        formatter.dateFormat = "yyyy-MM-dd"
    }

    func author(_ id: String?) -> String {
        switch id {
        case nil, "system"?: return "engine"
        case "owner"?: return "owner"
        case let id?: return "@" + Store.flat(handles[id] ?? "unknown", max: 64)
        }
    }

    func date(_ d: Date) -> String { formatter.string(from: d) }
}
