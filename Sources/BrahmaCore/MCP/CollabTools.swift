import Foundation

/// Plan C Task C4c (design §7): what Collab adds to every turn's tool list, in tokens (characters ÷ 4): the schema JSON of
/// `share`, `open_ref`, `show` and `search`, plus the new parameters of existing tools (`attachments`, `reply_to`,
/// `thread`, and C5's `wants_file`). `brahma doctor`'s `collab-tools` item passes while it is at most `maxTokens`.
public enum CollabToolBudget {
    public static let maxTokens = 900
    static let tools = ["share", "open_ref", "show", "search"]
    static let parameters = [("post_message", "attachments"), ("post_message", "reply_to"), ("read_channel", "thread"),
                             ("request_from_owner", "wants_file")]

    public static func addedTokens() -> Int {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let specs = CompanyTools.allToolSpecs()
        var chars = 0
        for name in tools {
            guard let spec = specs.first(where: { $0.name == name }), let data = try? encoder.encode(spec) else { continue }
            chars += data.count
        }
        for (tool, parameter) in parameters {
            guard let spec = specs.first(where: { $0.name == tool }),
                  case .object(let schema) = spec.inputSchema, case .object(let props)? = schema["properties"],
                  let p = props[parameter], let data = try? encoder.encode(p) else { continue }
            chars += parameter.count + 3 + data.count
        }
        return chars / 4
    }
}

/// Plan C Task C3b's agent tools: `share` (refs to a teammate or channel, pinned and gated) and `open_ref` (the one read path
/// for shared content), plus the `attachments` argument of `post_message` and `send_dm`. Every secret-gate read point here
/// gets the injected vault's stored values (`Store.knownSecretValues`) and the archive reader (`archives`: in `brahma mcp`,
/// `EngineGateArchives`, which has the engine run the sandboxed helpers outside the turn's sandbox (Ruling 48); none refuses
/// archives and PDFs). Owner-only paths (`purge`, `viewOriginal`) have no tool.
extension CompanyTools {
    static func refsProp(_ description: String) -> JSONValue {
        .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string(description)])
    }

    static func collabToolSpecs() -> [ToolSpec] {
        let s = Self.self
        return [
            ToolSpec(name: "share", description: "Share refs (files, diffs, items, F-/AR- refs, msg:<id> quotes) with @handle or #channel. Pinned as they are now; nothing is pasted.",
                     inputSchema: s.schema(["refs": s.refsProp("1-6 refs, e.g. ENG-12:src/a.ts:40-88"),
                                            "to": s.prop("string", "@handle, @owner or #channel"),
                                            "note": s.prop("string", "Short note (max 600 chars)"),
                                            "reply_to": s.prop("string", "Reply in this message's thread (msg:<id>)")],
                                           required: ["refs", "to"])),
            ToolSpec(name: "open_ref", description: "Read a ref you can access (bounded; lines a-b). copy: true copies it into your lab's in/ folder.",
                     inputSchema: s.schema(["ref": s.prop("string", "The ref, e.g. ENG-12:src/a.ts@a1b2c3d or F-3"),
                                            "lines": s.prop("string", "Line window, e.g. 40-120"),
                                            "copy": s.prop("boolean", "Copy the whole content into your lab")],
                                           required: ["ref"])),
            // Plan C Task C4a: the Show bar's search (no LLM), with your access.
            ToolSpec(name: "search", description: "Search the company (items, messages, files, commits, kb, people…) for what you can read. One line per hit; open_ref to read.",
                     inputSchema: s.schema(["query": s.prop("string", "Words, a ref or a phrase, e.g. checkout blocked this week"),
                                            "kind": s.prop("string", "Only this kind: item, message, file, commit, kb, agent, run…"),
                                            "since": s.prop("string", "yyyy-mm-dd"),
                                            "by": s.prop("string", "@handle or @owner"),
                                            "limit": s.prop("integer", "At most 20 (default 10)")],
                                           required: ["query"])),
            showSpec(),
        ]
    }

    // MARK: show and find_refs (Plan C Task C4c)

    /// `show`: refs for the owner's preview, with a note citing them.
    static func showSpec() -> ToolSpec {
        let s = Self.self
        return ToolSpec(name: "show", description: "Show the owner 1-6 refs in their preview. End each sentence of the note with the refs it relies on, like [1].",
                        inputSchema: s.schema(["request": s.prop("string", "The show request you answer (optional)"),
                                               "refs": s.refsProp("1-6 refs, in showing order"),
                                               "notes": s.refsProp("Optional: one note per ref (max 280 chars each)"),
                                               "note": s.prop("string", "What the owner reads (max 600 chars)")],
                                              required: ["refs", "note"]))
    }

    /// The concierge's whole surface, in this order: `find_refs`, `search`, `open_ref` (no `copy`), `show`.
    static func conciergeSpecs() -> [ToolSpec] {
        let s = Self.self
        let search = collabToolSpecs().first { $0.name == "search" }!
        return [
            ToolSpec(name: "find_refs", description: "Find refs for words (items, files, people, runs, kb…). One line per hit; open_ref to read.",
                     inputSchema: s.schema(["query": s.prop("string", "Words or a ref")], required: ["query"]), readOnly: true),
            search,
            ToolSpec(name: "open_ref", description: "Read a ref (bounded; lines a-b).",
                     inputSchema: s.schema(["ref": s.prop("string", "The ref, e.g. ENG-12:src/a.ts or F-3"),
                                            "lines": s.prop("string", "Line window, e.g. 40-120")], required: ["ref"]), readOnly: true),
            showSpec(),
        ]
    }

    /// Plan O Task O13 (spec §6.6 step 3): the concierge-only answer of a What next run. Listed only for a run whose request
    /// is `.next` (`conciergeNextSpecs`), where `show` is not listed; it only delivers cited options: the engine files the ask.
    static func proposeNextSpec() -> ToolSpec {
        let s = Self.self
        let option: JSONValue = .object([
            "type": .string("object"),
            "properties": .object(["title": s.prop("string", "At most 80 characters"),
                                   "why": s.prop("string", "At most 300 characters; end every sentence with this option's refs, like [1]"),
                                   "refs": s.refsProp("1-6 refs this option relies on")]),
            "required": .array([.string("title"), .string("why"), .string("refs")]),
        ])
        return ToolSpec(name: "propose_next",
                        description: "Send the owner 2-3 options for the next task, one recommended. The owner chooses; nothing is created until then.",
                        inputSchema: s.schema(["options": .object(["type": .string("array"), "items": option,
                                                                   "description": .string("2 or 3 options")]),
                                               "recommended": s.prop("integer", "The number of the option you recommend (1-3)")],
                                              required: ["options", "recommended"]))
    }

    /// A What next run's whole surface: `find_refs`, `search`, `open_ref`, `propose_next` (no `show`).
    static func conciergeNextSpecs() -> [ToolSpec] {
        conciergeSpecs().filter { $0.name != "show" } + [proposeNextSpec()]
    }

    /// Whether the concierge's run answers a What next request (nil: the request can't be read).
    func conciergeRunIsNext(_ request: String) -> Bool? {
        guard !request.isEmpty else { return false }
        do { return try store.showRequest(companyId: companyId, id: request)?.kind == .next } catch {
            diagnostics("brahma mcp: could not read the concierge's request: \(error)")
            return nil
        }
    }

    /// The concierge's calls (`brahma mcp --agent concierge`): only while its run of `request` is live; read as `.concierge`
    /// (the owner's access minus secret values); `show` answers that request only. Refusals are the generic texts.
    func callAsConcierge(_ name: String, _ args: [String: JSONValue], request: String) throws -> ToolOutput {
        let live: Bool
        do { live = try !request.isEmpty && store.conciergeRunIsLive(companyId: companyId, requestId: request) } catch {
            diagnostics("brahma mcp: could not check the concierge's run: \(error)")
            live = false
        }
        // Plan O Task O13: a What next run answers only with propose_next; any other run never sees it (fail closed: a request
        // that can't be read is refused like an ended run).
        guard live, let isNext = conciergeRunIsNext(request) else { throw ToolError(engineText: Self.turnEndedMessage) }
        do {
            return try collabGeneric {
                switch name {
                // Fix round 1 (I-1, Ruling 60 (1)): what the run reads from a tainted source is recorded on the run (before any
                // byte of it is read), and the run's answer carries it. A record that can't be written refuses the read.
                case "find_refs":
                    return try findRefsTool(args, onResult: { try noteTaintedHits($0, request: request) })
                case "search":
                    return try searchTool(args, reader: .concierge, onResult: { try noteTaintedHits($0, request: request) })
                case "open_ref":
                    var copy = false
                    if let v = args["copy"], v != .null {
                        guard case .bool(let b) = v else { throw ToolError(message: "argument copy must be true or false") }
                        copy = b
                    }
                    let raw = try string(args, "ref")
                    let context = try conciergeContext()
                    if let ref = WorkRef.parse(PasteableRef.decode(raw) ?? raw, context: context),
                       let resolved = try? store.resolveRef(ref, for: .concierge, companyId: companyId), resolved.visibility == .full,
                       resolved.tainted {
                        try markRunTainted(request, "ref:\(ref.canonical)" + (resolved.taintReason.map { " (\($0))" } ?? ""))
                    }
                    let env = try collabEnvironment()
                    let opened = try store.openRef(companyId: companyId, reader: .concierge, ref: raw, lines: try optionalString(args, "lines"),
                                                   copy: copy, turnId: nil, context: context, knownValues: env.known, paths: env.paths,
                                                   now: Store.now(), archives: env.archives)
                    if opened.tainted { try markRunTainted(request, "ref:\(opened.canonical)") }
                    return opened.prompt
                case "show" where !isNext:
                    return try showTool(args, caller: .concierge, request: request)
                case "propose_next" where isNext:
                    return try proposeNextTool(args, request: request)
                default:
                    throw ToolError(message: "unknown tool: \(engine: name)")
                }
            }
        } catch let e as WorkError {
            throw ToolError(engineText: e.message)
        } catch let e as RouterError {
            throw ToolError(message: Self.describe(e))
        }
    }

    /// The concierge's run read tainted content: recorded, or the read is refused (fail closed).
    func markRunTainted(_ request: String, _ source: String) throws {
        do { try store.markConciergeTainted(companyId: companyId, requestId: request, source: source) } catch {
            diagnostics("brahma mcp: could not record the concierge's taint: \(error)")
            throw ToolError(message: "this content could not be shown safely right now")
        }
    }

    /// A search result that lists a tainted source counts as reading it (conservative: only its engine title is shown).
    func noteTaintedHits(_ result: ShowResult, request: String) throws {
        if let hit = result.hits.first(where: { $0.subtitle == GlobalSearch.taintedSubtitle }) {
            try markRunTainted(request, "search hit \(hit.ref.canonical)")
        }
    }

    /// `show {request?, refs, notes?, note}` for `caller`. An agent's `request` defaults to the open request its running
    /// `.show` turn took; the concierge's is always its run's.
    func showTool(_ args: [String: JSONValue], caller: Reader, request: String?) throws -> ToolOutput {
        let refs = try stringArray(args, "refs")
        var notes: [String]?
        if let v = args["notes"], v != .null { notes = try stringArray(args, "notes") }
        guard let v = args["note"], v != .null, let note = v.stringValue else { throw ToolError(message: "missing required argument: note") }
        let known: [(name: String, value: String)]
        do { known = try store.allKnownSecretValues(companyId: companyId, vault: vault ?? UnavailableVault()) } catch {
            diagnostics("brahma mcp: could not read the stored secrets to check a show note: \(error)")
            throw ToolError(message: "the note could not be checked for secrets right now, so nothing was shown; try again next turn")
        }
        return engineLines(try store.answerShow(companyId: companyId, caller: caller, request: request, refs: refs, notes: notes,
                                                note: note, knownValues: known, now: Store.now()))
    }

    /// `propose_next {options: [{title, why, refs}], recommended}` for the concierge's What next run of `request`.
    func proposeNextTool(_ args: [String: JSONValue], request: String) throws -> ToolOutput {
        guard let list = args["options"]?.arrayValue else { throw ToolError(message: "options must be a list of {title, why, refs}") }
        let options: [NextTasks.Option] = try list.map { v in
            guard let o = v.objectValue, let title = o["title"]?.stringValue, let why = o["why"]?.stringValue,
                  let refs = o["refs"]?.arrayValue else { throw ToolError(message: "each option is {title, why, refs}") }
            return NextTasks.Option(title: title, why: why, refs: try refs.map {
                guard let s = $0.stringValue else { throw ToolError(message: "refs are strings") }
                return s
            })
        }
        guard let n = args["recommended"]?.numberValue, n == n.rounded(), abs(n) < 100 else {
            throw ToolError(message: "recommended is the number of one of your options")
        }
        let known: [(name: String, value: String)]
        do { known = try store.allKnownSecretValues(companyId: companyId, vault: vault ?? UnavailableVault()) } catch {
            diagnostics("brahma mcp: could not read the stored secrets to check the options: \(error)")
            throw ToolError(message: "the options could not be checked for secrets right now, so nothing was sent; try again")
        }
        return PromptBuilder.literal(try store.answerProposeNext(companyId: companyId, requestId: request, options: options,
                                                                 recommended: Int(n), knownValues: known, now: Store.now()))
    }

    /// `find_refs {query}`: the Show bar's resolver for the concierge, printed as `search` prints.
    func findRefsTool(_ args: [String: JSONValue], onResult: (ShowResult) throws -> Void = { _ in }) throws -> ToolOutput {
        let query = try string(args, "query")
        let known: [(name: String, value: String)]
        do { known = try store.allKnownSecretValues(companyId: companyId, vault: vault ?? UnavailableVault()) } catch {
            diagnostics("brahma mcp: could not read the stored secrets to check refs: \(error)")
            throw ToolError(message: "search results could not be checked for secrets right now, so nothing was shown; try again next turn")
        }
        let gate = GlobalSearch.TextGate(knownValues: known)
        let now = Store.now()
        let resolver = ShowResolver(store: store, files: Self.searchFiles, commits: Self.searchCommits)
        let result = try resolver.resolveNow(query, companyId: companyId, reader: .concierge, gate: gate, now: now)
        try onResult(result)
        return Self.searchLines(result, limit: Self.searchDefaultLimit, now: now, tz: store.ownerTimeZone(), gate: gate)
    }

    /// What the concierge's refs resolve against: the company's key prefix, no acting agent.
    func conciergeContext() throws -> RefContext {
        guard let company = try store.company(id: companyId) else { throw ToolError(engineText: Store.refUnavailable) }
        return RefContext(companyId: companyId, keyPrefixes: [Store.keyPrefix(slug: company.slug)])
    }

    func dispatchCollab(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput? {
        try collabGeneric { try dispatchCollabTool(name, args) }
    }

    /// Fix round 1 (I-3): what reaches the agent from a collab tool is its own refusal or the generic text; an engine failure's
    /// detail goes to diagnostics only.
    func collabGeneric<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as ToolError { throw e } catch let e as WorkError { throw e } catch let e as RouterError {
            throw e
        } catch let e as ThreadError { throw e } catch {
            diagnostics("brahma mcp: a collab tool failed: \(error)")
            throw ToolError(engineText: Store.refUnavailable)
        }
    }

    /// Plan S Task S14a: the relaying collab tools (`open_ref`, `search`), typed.
    func dispatchCollabRelaying(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput {
        if name == "search" { return try searchTool(args) }
        let ref = try string(args, "ref")
        var copy = false
        if let v = args["copy"], v != .null {
            guard case .bool(let b) = v else { throw ToolError(message: "argument copy must be true or false") }
            copy = b
        }
        let env = try collabEnvironment()
        return try store.openRef(companyId: companyId, reader: .agent(agentId), ref: ref, lines: try optionalString(args, "lines"),
                                 copy: copy, turnId: try runningTurnId(), context: try refContext(), knownValues: env.known,
                                 paths: env.paths, now: Store.now(), archives: env.archives).prompt
    }

    private func dispatchCollabTool(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput? {
        switch name {
        case "share":
            let refs = try stringArray(args, "refs")
            let env = try collabEnvironment()
            return engineLines(try store.share(companyId: companyId, by: agentId, refs: refs, to: try string(args, "to"),
                                               note: try optionalString(args, "note"), replyTo: try optionalString(args, "reply_to"),
                                               context: try refContext(), knownValues: env.known, paths: env.paths, now: Store.now(),
                                               archives: env.archives))
        case "show":
            let bound = try optionalString(args, "request") ?? (try store.boundShowRequest(agentId: agentId, turnId: try runningTurnId()))
            return try showTool(args, caller: .agent(agentId), request: bound)
        default:
            return nil
        }
    }

    // MARK: search (Plan C Task C4a)

    /// The engine's search caches for this process (`brahma mcp` serves one agent's turn).
    static let searchFiles = FileIndexCache()
    static let searchCommits = CommitIndexCache()
    static let searchDefaultLimit = 10

    /// `search {query, kind?, since?, by?, limit?}`: `ShowResolver` for this agent (never the owner's view), one line per hit
    /// `[<kind> <canonical> · <title> · <HH:mm or yyyy-mm-dd>]` with its snippet quoted on the next line (`    | `); nothing
    /// found: `"Nothing found in what you can read."`. No count of what the agent can't read is ever printed. C4b: a fact
    /// answer for the agent comes first (`FactsResolver.block`, gated as the assembled block).
    func searchTool(_ args: [String: JSONValue], reader: Reader? = nil, onResult: (ShowResult) throws -> Void = { _ in }) throws -> ToolOutput {
        let query = try string(args, "query")
        var forced = SearchFilters()
        let tz = store.ownerTimeZone()
        let now = Store.now()
        if let k = try optionalString(args, "kind") {
            guard let kind = SearchKind.parse(k.trimmingCharacters(in: .whitespaces)) else {
                throw ToolError(engineText: "kind must be one of: " + SearchKind.allCases.map(\.rawValue).joined(separator: ", "))
            }
            forced.kinds = [kind]
        }
        if let since = try optionalString(args, "since") {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            guard let start = SearchFilters.day(since.trimmingCharacters(in: .whitespaces), cal: cal) else {
                throw ToolError(message: "since must be a date like 2026-10-01")
            }
            forced.window = TimeWindow(start: start, end: now, label: "SINCE \(since.trimmingCharacters(in: .whitespaces))")
        }
        if let by = try optionalString(args, "by") {
            let h = by.trimmingCharacters(in: .whitespaces).lowercased()
            let handle = h.hasPrefix("@") ? String(h.dropFirst()) : h
            guard RefGrammar.isHandle(handle) else { throw ToolError(message: "by must be @handle or @owner") }
            forced.actor = handle
        }
        var limit = Self.searchDefaultLimit
        if let v = args["limit"], v != .null {
            guard let n = v.numberValue, n.isFinite else { throw ToolError(message: "argument limit must be a number") }
            limit = Int(min(max(n, 1), Double(GlobalSearch.toolLimit)))
        }
        // Rulings 53/54: every text a hit shows is checked against the stored values, read from the injected vault; values that
        // can't be read refuse the search (fail closed, as `open_ref`).
        let known: [(name: String, value: String)]
        do { known = try store.allKnownSecretValues(companyId: companyId, vault: vault ?? UnavailableVault()) } catch {
            diagnostics("brahma mcp: could not read the stored secrets to check search results: \(error)")
            throw ToolError(message: "search results could not be checked for secrets right now, so nothing was shown; try again next turn")
        }
        let gate = GlobalSearch.TextGate(knownValues: known)
        let resolver = ShowResolver(store: store, files: Self.searchFiles, commits: Self.searchCommits)
        let result = try resolver.resolveNow(query, companyId: companyId, reader: reader ?? .agent(agentId), gate: gate, forced: forced, now: now)
        try onResult(result)
        return Self.searchLines(result, limit: limit, now: now, tz: tz, gate: gate)
    }

    /// The `search` tool's text for a result (also the concierge's, C4c). Ruling 55: every agent-written field is built as
    /// it is printed (the display pipeline with the inert mapping: one line, `"` → `'`, `[` `]` → `(` `)`, so nothing can close
    /// the line's `[…]` or forge another), then gated as that exact string, quotes included; a field holding a value is
    /// withheld (a canonical: the whole hit). Nothing changes a field after its gate.
    static func searchLines(_ result: ShowResult, limit: Int, now: Date, tz: TimeZone, gate: GlobalSearch.TextGate) -> ToolOutput {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        func stamp(_ d: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = tz
            f.dateFormat = cal.isDate(d, inSameDayAs: now) ? "HH:mm" : "yyyy-MM-dd"
            return f.string(from: d)
        }
        func field(_ s: String, max: Int, quoted: Bool) -> String? {
            guard let shown = gate.final(s, max: max, inert: true) else { return nil }
            let out = quoted ? "\"" + shown + "\"" : shown
            return gate.holdsSecret(out) ? nil : out
        }
        // Plan S Task S14a: every hit field is a gated display string (a tainted source shows only its engine title, the gate's
        // `taintedSubtitle` hit), placed by the renderer.
        func shown(_ s: String) -> FieldLine { "\(shown: s, from: .engine, taint: .clean)" }
        var lines: [FieldLine] = []
        // C4b: a fact answer comes first (`Answer (<title>, as of HH:mm):`, then one line per fact line with its ref chips).
        // Fix round 1 (I-3): gated as the assembled block (`FactsResolver.block`), the wrapper included.
        if let answer = result.answer { lines += FactsResolver.block(answer, tz: tz, gate: gate, wrap: { "Answer (\($0)):" }).map(shown) }
        var printed = 0
        for hit in result.hits where !hit.inlineOnly && printed < limit {
            let kind = hit.kind?.rawValue ?? hit.ref.kind.rawValue
            // A canonical is one token (it opens with `open_ref`), unless it holds white space (a kb page name): then quoted.
            let raw = hit.ref.canonical
            guard let canonical = field(raw, max: RefGrammar.maxLength, quoted: raw.contains(where: { $0.isWhitespace }) || raw.contains("·"))
            else { continue }
            let title = field(hit.title, max: SafeTitle.max, quoted: true) ?? "\"(withheld)\""
            var line: FieldLine = "[\(engine: kind) " + shown(canonical) + " · " + shown(title)
            if let at = hit.at { line += " · \(engine: stamp(at))" }
            line += "]"
            // M-2: the assembled line is gated as printed too.
            guard !gate.holdsSecret(line.renderedText) else { continue }
            lines.append(line)
            // Fix round 3 (controller ruling 2) and fix round 4 (R4-4, Ruling 58 (3)): when the line had to show the ref changed
            // (brackets mapped, quoted), the ref itself follows on its own line as an escaped JSON string literal
            // (`PasteableRef`: no `[`, `]`, `"`, `·` or any non-ASCII character survives unescaped, so nothing on the line can
            // read as a hit), which `open_ref` takes. It is the engine's canonical of a ref that passed every gate
            // (`TextGate.hit`, the raw canonical included), printed only when the display pipeline leaves it unchanged (no
            // hidden characters) and the literal fits `RefGrammar.maxLength`, and gated again as printed.
            if canonical != raw, GlobalSearch.TextGate.display(raw, inert: false) == raw, let literal = PasteableRef.literal(raw) {
                let refLine: FieldLine = "    ref: \(engine: literal)"
                if !gate.holdsSecret(refLine.renderedText) { lines.append(refLine) }
            }
            if let snippet = hit.snippet.flatMap({ gate.final($0, max: GlobalSearch.snippetMax) }), !snippet.isEmpty,
               !gate.holdsSecret("    | " + snippet) {
                lines.append("    | " + shown(snippet))
            }
            printed += 1
        }
        // (An answer is itself what was found.)
        if lines.isEmpty { lines.append("Nothing found in what you can read.") }
        // Fix round 1 (I-3): what couldn't be searched in full is said, never dropped silently.
        for group in ShowGroup.allCases where result.incomplete.contains(group) {
            let name: String = switch group {
            case .files: "file"
            case .commits: "commit"
            case .items: "item"
            default: group.rawValue
            }
            lines.append("(\(engine: name) results incomplete)")
        }
        // Fix round 4 (Ruling 58 (1)): static notes, the same for every reader, matched or not.
        for note in result.notes { lines.append("(\(engine: note))") }
        var b = PromptBuilder()
        b.fields(lines)
        return b.build()
    }

    /// `post_message` / `send_dm` with `attachments` (`Store.postWithAttachments`); `to` is `#channel` or `@handle`.
    func postAttachments(to: String, text: String, attachments: [String], replyTo: String?) throws -> PostResult {
        try collabGeneric {
            let env = try collabEnvironment()
            return try store.postWithAttachmentsDetailed(companyId: companyId, by: agentId, to: to, text: text, attachments: attachments,
                                                         replyTo: replyTo, context: try refContext(), knownValues: env.known, paths: env.paths,
                                                         now: Store.now(), archives: env.archives)
        }
    }

    /// The `attachments` argument: nil when absent, null or empty; at most `ShareLimits.maxRefs`.
    func attachmentList(_ args: [String: JSONValue]) throws -> [String]? {
        guard let v = args["attachments"], v != .null else { return nil }
        let list = try stringArray(args, "attachments")
        guard !list.isEmpty else { return nil }
        guard list.count <= ShareLimits.maxRefs else { throw ToolError(message: "attachments takes at most \(engine: ShareLimits.maxRefs) refs") }
        return list
    }

    static func attachedSuffix(_ n: Int?) -> String {
        guard let n else { return "" }
        return " with \(n) attachment" + (n == 1 ? "" : "s")
    }

    /// The data home's places, the stored secrets' values (from the injected vault; one that can't be read refuses: fail
    /// closed) and the archive reader.
    func collabEnvironment() throws -> (paths: BrahmaPaths, known: [(name: String, value: String)], archives: any ArchiveReader) {
        guard let paths = paths ?? store.dataHome.map({ BrahmaPaths(home: $0, workspaces: BrahmaPaths.fromEnvironment().workspaces) }) else {
            throw ToolError(message: "shared content can't be read here")
        }
        let known: [(name: String, value: String)]
        do { known = try store.allKnownSecretValues(companyId: companyId, vault: vault ?? UnavailableVault()) } catch {
            diagnostics("brahma mcp: could not read the stored secrets to check shared content: \(error)")
            throw ToolError(message: "the content could not be checked for secrets right now, so nothing was shared or shown; try again next turn")
        }
        return (paths, known, archives ?? UnavailableArchiveReader())
    }

    /// What an agent's refs resolve against: the company's item key prefix, the agent as the actor.
    func refContext() throws -> RefContext {
        guard let company = try store.company(id: companyId) else { throw ToolError(message: "this agent is not active in the company") }
        return RefContext(companyId: companyId, keyPrefixes: [Store.keyPrefix(slug: company.slug)], actingAgentId: agentId)
    }
}
