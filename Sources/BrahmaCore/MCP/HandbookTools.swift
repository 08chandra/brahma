import Foundation
import GRDB

/// Plan ML's handbook tools: `search_kb`, `kb_read` and `kb_write`. Reads are filtered per section by `KBAccess` before they
/// are rendered; page text is quoted as a `    | ` block (an `UntrustedBlock` for a tainted revision, after this session is
/// marked as having read it); every reply goes through the redactor.
extension CompanyTools {
    static func handbookToolSpecs() -> [ToolSpec] {
        [
            ToolSpec(name: "search_kb", description: "Search the company handbook. Returns cited sections you can read.",
                     inputSchema: schema([
                        "query": prop("string", "Words to look for"),
                        "limit": prop("integer", "At most 10 (default 5)"),
                     ], required: ["query"])),
            ToolSpec(name: "kb_read", description: "Read a handbook page, e.g. kb:Engineering/Deploy.",
                     inputSchema: schema([
                        "path": prop("string", "Page path"),
                        "section": prop("string", "One section only"),
                        "revision": prop("integer", "An older revision"),
                     ], required: ["path"])),
            ToolSpec(name: "kb_write", description: """
                Create or edit a handbook page for a work item you own or lease. Editing needs base_revision from kb_read; \
                pass section to replace one section.
                """, inputSchema: schema([
                    "path": prop("string", "Page path, e.g. Research/Pricing"),
                    "body": prop("string", "Markdown: the page, or the section's text"),
                    "item": prop("string", "Work item key"),
                    "base_revision": prop("integer", "Revision you read"),
                    "section": prop("string", "Section to replace or add"),
                    "title": prop("string", "Page title"),
                    "summary": prop("string", "What changed"),
                    "sources": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                        "description": .string("URLs and refs you used")]),
                    "status": prop("string", "draft or active"),
                    "release": prop("boolean", "Drop your edit lease"),
                ], required: ["path", "body", "item"])),
        ]
    }

    /// Runs a handbook tool, or returns nil when `name` is not one.
    func dispatchHandbook(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput? {
        switch name {
        case "kb_write": return try kbWrite(args).redacted(by: store.redactor)
        default: return nil
        }
    }

    /// Plan S Task S14a: the relaying handbook tools, typed; the redactor still gates the rendered text last.
    func dispatchHandbookRelaying(_ name: String, _ args: [String: JSONValue]) throws -> ToolOutput {
        (name == "kb_read" ? try kbRead(args) : try searchKB(args)).redacted(by: store.redactor)
    }

    // MARK: search_kb

    private func searchKB(_ args: [String: JSONValue]) throws -> ToolOutput {
        let query = try rawString(args, "query") ?? ""
        var limit = MemoryPolicy.defaultHits
        if let v = args["limit"], v != .null {
            guard let n = v.numberValue, n.isFinite else { throw ToolError(message: "argument limit must be a number") }
            limit = Int(min(max(n, 1), Double(MemoryPolicy.maxHits)))
        }
        // C4a fix round 4 (R4-2): matched, ranked and counted on the vault-blanked shadow; every field shown as its gated final
        // display string; a snippet only from a section holding no stored value; the query never echoed (`renderSearch`).
        guard MemoryQuery.expression(query) != nil else { return PromptBuilder.literal("Search needs at least one word.") }
        let gate = try memorySearchGate()
        let now = Store.now()
        let hits = try MemoryIndex(store: store).search(companyId: companyId, scope: .agent(agentId), query: query, sources: [.kb],
                                                        limit: limit, now: now, text: .visible(gate))
        // Plan S Task S14a: engine text and gated fields; each line checked by the gate as rendered.
        var shown: [(lines: [FieldLine], read: Int64?)] = []
        for hit in hits {
            guard let ref = gate.final(hit.ref, max: 200) else { continue }
            let n = shown.count + 1
            let from = Provenance.author(hit.authorId)
            if hit.tainted {
                let line: FieldLine = "\(n). \(shown: ref, from: from, taint: .clean) (untrusted) — read it with kb_read; that marks this session as having read outside content"
                if !gate.holdsSecret(line.renderedText) { shown.append(([line], nil)) }
                continue
            }
            let line: FieldLine = "\(n). \(shown: ref, from: from, taint: .clean) — \(shown: gate.final(hit.title, max: MemoryPolicy.maxTitleChars) ?? ref, from: from, taint: .clean)"
            guard !gate.holdsSecret(line.renderedText) else { continue }
            var lines = [line]
            if hit.level == .full, let body = try memoryDocBody(hit.docId),
               let snippet = gate.snippet(body, around: query, max: MemoryPolicy.snippetChars) {
                let snippetLine: FieldLine = "    | \(shown: snippet, from: from, taint: .clean)"
                if !gate.holdsSecret(snippetLine.renderedText) { lines.append(snippetLine) }
            }
            shown.append((lines, lines.count > 1 ? hit.docId : nil))
        }
        guard !shown.isEmpty else { return PromptBuilder.literal("No results you can read in the handbook.") }
        var b = PromptBuilder()
        b.fields("\(shown.count) result(s) in the handbook (only what you can read):")
        b.fields(shown.flatMap(\.lines))
        b.line("Open one with kb_read.")
        try store.recordRead(companyId: companyId, docIds: shown.compactMap(\.read), agentId: agentId, turnId: try runningTurnId(),
                             via: .search, now: now)
        return b.build()
    }

    // MARK: kb_read

    /// What `kb_read` answers for a path that names no page the agent can read (fixed text: the path is never echoed).
    static let kbReadNotFound = PromptBuilder.literal(kbReadNotFoundTrusted).text
    static let kbReadNotFoundTrusted: Trusted = "No handbook page you can read at that path. Try search_kb."

    private func kbRead(_ args: [String: JSONValue]) throws -> ToolOutput {
        let rawPath = try string(args, "path")
        let section = try optionalString(args, "section")
        let revision = try positiveInteger(args, "revision")
        guard let view = try store.kbRead(companyId: companyId, reader: .agent(agentId), path: rawPath, section: section,
                                          revision: revision) else {
            // Final wave B1 item 9: the agent's path is never echoed (through the redactor it would confirm a guessed value).
            return PromptBuilder.literal(Self.kbReadNotFoundTrusted)
        }
        let page = view.page
        let labels = try MemoryLabels(store: store, companyId: companyId)
        let source = "kb:\(page.path)@\(view.revision)"
        // Plan S Task S14a: the page path is its writer's text; the page text is quoted, or an untrusted block when tainted.
        let from = Provenance.author(page.ownerId)
        let path = Untrusted(page.path, from: from, taint: .clean)
        let pathField = { (u: Untrusted) -> FieldLine in "\(u, max: Int.max, whenTainted: .frame, style: FieldStyle(trim: false))" }
        var header: FieldLine = "kb:" + pathField(path) + " · rev \(view.revision) · \(engine: page.status.rawValue) · owner \(engine: labels.author(page.ownerId)) · updated \(engine: labels.date(view.revisionDate))"
        if view.tainted { header += " · untrusted" }
        // The bound applies to what the agent receives: at most `readLines` quoted lines, and the whole reply (header,
        // quoted block and trailer) at most `readBytes` bytes.
        let truncationNote: Trusted = "… (truncated; read one section with section)"
        var backlinks: FieldLine = "Backlinks: "
        if view.backlinks.isEmpty { backlinks += "none" }
        for (k, link) in view.backlinks.enumerated() {
            backlinks += (k == 0 ? FieldLine("kb:") : FieldLine(", kb:")) + pathField(Untrusted(link, from: .engine, taint: .clean))
        }
        let trailer: [FieldLine] = [backlinks, "To edit: kb_write with base_revision: \(page.revision)."]
        // Gated whole, before any cut below.
        let textLines = store.redactor.applyForReader(view.text).split(separator: "\n", omittingEmptySubsequences: false)
        var truncated = textLines.count > MemoryPolicy.readLines
        let shown = textLines.prefix(MemoryPolicy.readLines).joined(separator: "\n")
        var block = PromptBuilder()
        if view.tainted {
            // Taint first: the text is shown only once this session is marked as having read it (a failed mark refuses).
            try relayTaint(source)
            let reason = view.taintReason ?? "outside content"
            block.untrustedBlock(sourceLine: "kb:" + pathField(path) + "@\(view.revision) (\(engine: reason))",
                                 Untrusted(shown, from: from, taint: .tainted(reason: reason)), maxLines: MemoryPolicy.readLines)
        } else {
            block.quoteLines(Untrusted(shown, from: from, taint: .clean), whenTainted: .frame)
        }
        // Room for the header, the trailer and the truncation note, each on its own line.
        let fixed = ([header.renderedText, PromptBuilder.literal(truncationNote).text] + trailer.map(\.renderedText)).joined(separator: "\n")
        let budget = MemoryPolicy.readBytes - fixed.utf8.count - 1
        let cut = block.build().cut(toBytes: max(budget, 0))
        truncated = truncated || cut.truncated
        var b = PromptBuilder()
        b.fields(header)
        b.includeLine(cut.prompt)
        if truncated { b.line(truncationNote) }
        b.fields(trailer)

        let sourceIds = view.slugs.map { "\(page.id)#\($0)" }
        if !sourceIds.isEmpty {
            let docIds = try store.writer.read { [companyId] db in
                try Int64.fetchAll(db, sql: """
                    SELECT id FROM memoryDoc WHERE companyId = ? AND source = ? AND removedAt IS NULL
                      AND sourceId IN (\(sourceIds.map { _ in "?" }.joined(separator: ", ")))
                    """, arguments: StatementArguments([companyId, MemorySource.kb.rawValue]) + StatementArguments(sourceIds))
            }
            try store.recordRead(companyId: companyId, docIds: docIds, agentId: agentId, turnId: try runningTurnId(),
                                 via: .kbRead, now: Store.now())
        }
        return b.build()
    }

    /// `text` cut to at most `bytes` UTF-8 bytes, on a character boundary.
    static func cutToBytes(_ text: String, _ bytes: Int) -> (text: String, truncated: Bool) {
        guard text.utf8.count > bytes else { return (text, false) }
        var used = 0
        var cut = text.startIndex
        for index in text.indices {
            let size = text[index].utf8.count
            guard used + size <= bytes else { break }
            used += size
            cut = text.index(after: index)
        }
        return (String(text[..<cut]), true)
    }

    // MARK: kb_write

    static let redactedNote: Trusted = " Part of your text matched a stored secret and was saved as [redacted …]: read the page, and write it again without it."

    private func kbWrite(_ args: [String: JSONValue]) throws -> ToolOutput {
        let path = try string(args, "path")
        guard let body = try rawString(args, "body") else { throw ToolError(message: "missing required argument: body") }
        // An unknown key stays unresolvable, so the store answers in its own order (a page the agent cannot read first).
        var itemId: String?
        if let key = try optionalString(args, "item") {
            let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            itemId = try store.workItem(companyId: companyId, key: normalized)?.id ?? "unknown:\(normalized)"
        }
        let base = try positiveInteger(args, "base_revision")
        var status: KBStatus?
        if let raw = try optionalString(args, "status") {
            guard let s = KBStatus(rawValue: raw.trimmingCharacters(in: .whitespaces).lowercased()) else {
                throw ToolError(message: "status is draft or active")
            }
            status = s
        }
        var sources: [String]?
        if let v = args["sources"], v != .null { sources = try stringArray(args, "sources") }
        var release = false
        if let v = args["release"], v != .null {
            guard case .bool(let b) = v else { throw ToolError(message: "argument release must be true or false") }
            release = b
        }
        let known: [(name: String, value: String)]
        do { known = try store.knownSecretValues(companyId: companyId, vault: vault ?? UnavailableVault()) } catch {
            diagnostics("brahma mcp: could not read the stored secrets to check a handbook edit: \(error)")
            throw ToolError(message: "the page could not be checked for secrets right now, so it was not saved; try again next turn")
        }
        let result = try store.kbWrite(companyId: companyId, by: .agent(agentId), path: path, body: body,
                                       section: try optionalString(args, "section"), title: try optionalString(args, "title"),
                                       itemId: itemId, baseRevision: base, summary: try optionalString(args, "summary"),
                                       sources: sources, status: status, release: release, knownValues: known, paths: paths)
        var saved: FieldLine = "Saved kb:\(echo(result.page.path)) rev \(result.revision)."
        // Plan O gate fix round 2: what the store took out of the text is said, never left for the writer to find. A value of this
        // company's is refused above; this is one the engine holds besides (the page itself shows the marker too).
        let sent = [body, try optionalString(args, "section"), try optionalString(args, "title"), try optionalString(args, "summary")]
            .compactMap { $0 } + (sources ?? [])
        if sent.contains(where: { !store.redactor.applyForReader($0).hasSameScalars(as: $0) }) { saved += FieldLine(Self.redactedNote) }
        guard !release, let lease = try store.kbLeaseDescription(companyId: companyId, pageId: result.page.id) else {
            return out(saved + " Lease released.")
        }
        return out(saved + " You hold its edit lease for \(engine: lease.itemKey) until \(engine: lease.until); pass release: true when done.")
    }

    /// An optional whole number of at least 1 (absent or null: nil).
    private func positiveInteger(_ args: [String: JSONValue], _ key: String) throws -> Int? {
        guard let v = args[key], v != .null else { return nil }
        guard let n = v.numberValue, n.isFinite, n.rounded() == n, n >= 1, let i = Int(exactly: n) else {
            throw ToolError(message: "argument \(engine: key) must be a whole number of at least 1")
        }
        return i
    }
}
