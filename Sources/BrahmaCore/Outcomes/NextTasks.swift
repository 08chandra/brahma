import Foundation
import GRDB

/// Plan O Task O13 (spec §6.6, owner decision 8): "What next?". The owner asks (`requestNextTasks`); the concierge reads the
/// company and answers only with the concierge-only `propose_next` tool (`answerProposeNext`); the **engine** files one
/// owner-only ask (`fileNextTasksAsk`, kind `next`, reserved); the owner's pick (`ownerChoose`) makes one Backlog item authored
/// by the concierge, "chosen by the owner in A-<n>". The concierge never files an ask or creates an item itself.
public enum NextTasks {
    public static let optionRange = 2...3
    public static let titleMax = 80
    public static let whyMax = 300
    /// Requests per company per owner-calendar day (`nextRequestDay`).
    public static let dailyCap = 3
    public static let backlogMax = 30
    public static let mergesMax = 10
    /// Refs per option (as `show`).
    public static let refsMax = ShowLimits.maxRefs
    /// The request's query and reason, engine words.
    public static let query = "What next?"
    public static let reason = "what next"
    public static let question = "Which of these should be the next task?"

    /// Whether a What next can be asked now: `open` names the one open (`A-<n>` or `S-<n>`), `today` counts today's requests.
    public struct Status: Equatable, Sendable {
        public var open: String?
        public var today: Int
        public var capped: Bool { today >= NextTasks.dailyCap }
        public init(open: String?, today: Int) { self.open = open; self.today = today }
    }

    /// One option as the concierge proposes it.
    public struct Option: Codable, Equatable, Sendable {
        public var title: String
        public var why: String
        public var refs: [String]

        public init(title: String, why: String, refs: [String]) { self.title = title; self.why = why; self.refs = refs }
    }

    /// The options' shape, before any ref is resolved: 2…3 options, titles ≤ 80 and whys ≤ 300 characters, 1…6 refs each,
    /// every why citing its own refs (`CitationCheck`), and `recommended` naming one of them (1-based).
    public static func validate(_ options: [Option], recommended: Int) throws {
        guard optionRange.contains(options.count) else {
            throw WorkError.invalid("propose_next takes \(optionRange.lowerBound) or \(optionRange.upperBound) options")
        }
        guard (1...options.count).contains(recommended) else {
            throw WorkError.invalid("recommended is the number of one of your options (1 to \(options.count))")
        }
        var seen = Set<String>()
        for (i, o) in options.enumerated() {
            let n = i + 1
            let title = flatTitle(o.title)
            guard !title.isEmpty else { throw WorkError.invalid("option \(n) needs a title") }
            guard seen.insert(title.lowercased()).inserted else { throw WorkError.invalid("option \(n) repeats another option's title") }
            guard title.count <= titleMax else { throw WorkError.invalid("option \(n)'s title is at most \(titleMax) characters") }
            guard o.why.count <= whyMax else { throw WorkError.invalid("option \(n)'s why is at most \(whyMax) characters") }
            guard (1...refsMax).contains(o.refs.count) else { throw WorkError.invalid("option \(n) takes 1 to \(refsMax) refs") }
            guard CitationCheck.verify(note: o.why, refCount: o.refs.count).verified else {
                throw WorkError.invalid("option \(n)'s why must end every sentence with its refs, like [1], numbered within that option")
            }
        }
    }

    /// The first cited row-backed ref (an item, an ask, a message or thread, a resource) that is tainted as read in `db`. An
    /// ask's taint is known only here: a resolved ask ref carries none, and the input lists only the open asks. A row that can't be
    /// found counts as tainted, whatever its kind (its ref resolved a moment before, so nothing vouches for it now).
    static func rowTaint(_ db: Database, companyId: String, refs: [WorkRef]) throws -> String? {
        for ref in refs {
            // The row's taint; nil when there is no such row.
            let tainted: Bool?
            switch ref.kind {
            case .item: tainted = try RefAccess.item(db, companyId, ref.id)?.carriesTaint
            case .ask:
                tainted = try Int(ref.id).flatMap { n in
                    try Bool.fetchOne(db, sql: "SELECT taintedOrigin FROM ask WHERE companyId = ? AND number = ?", arguments: [companyId, n])
                }
            case .message, .thread:
                tainted = try Message.fetchOne(db, sql: "SELECT * FROM message WHERE companyId = ? AND id = ?", arguments: [companyId, ref.id])
                    .map { $0.fromTaintedSession || $0.taintedOrigin }
            case .resource:
                tainted = try Int(ref.id).flatMap { n in
                    try Bool.fetchOne(db, sql: "SELECT tainted FROM resource WHERE companyId = ? AND number = ?", arguments: [companyId, n])
                }
            default: tainted = false
            }
            if tainted != false { return "ref:\(ref.canonical)" }
        }
        return nil
    }

    static func flatTitle(_ s: String) -> String {
        s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The ask's `details`: one line per option naming its sources (engine-written; `ownerChoose` reads them back).
    static func details(_ refs: [[String]], recommended: Int) -> String {
        (["Recommended: option \(recommended)"]
         + refs.enumerated().map { "Option \($0.offset + 1) sources: " + $0.element.joined(separator: ", ") }).joined(separator: "\n")
    }

    /// The recommended option's number (1-based) that `details` names; nil when it names none.
    public static func recommended(fromDetails details: String?) -> Int? {
        let lead = "Recommended: option "
        guard let line = details?.split(separator: "\n").first(where: { $0.hasPrefix(lead) }) else { return nil }
        return line.split(separator: " ").last.flatMap { Int($0) }
    }

    /// The sources `details` names for `option` (1-based); empty when it names none.
    public static func sources(fromDetails details: String?, option: Int) -> [String] {
        let lead = "Option \(option) sources: "
        guard let line = details?.split(separator: "\n").first(where: { $0.hasPrefix(lead) }) else { return [] }
        // The words after the label's colon (the first one: a ref such as `msg:x` comes after it).
        return (line.split(separator: ":", maxSplits: 1).last ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The day key of `now` in the owner's zone.
    static func day(_ now: Date, tz: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: now)
    }

    /// The concierge's input for a `next` run (`ConciergePrompt.nextInputPrompt`), every part gated as rendered against `gate`,
    /// and the first tainted input it read (`taint`; "unreadable input" when any part could not be read). A part that can't be
    /// read is listed as `unreadable`, never as empty.
    /// Taint round 2: building marks nothing. `ConciergeRun.perform` marks the run once it has begun, and refuses the run when
    /// that mark can't be written (fail closed).
    struct Input {
        var prompt: RenderedPrompt
        var taint: String?
    }

    static func inputPrompt(store: Store, companyId: String, gate: GlobalSearch.TextGate, now: Date) -> Input {
        let tz = store.ownerTimeZone()
        // Fail closed: a part that can't be read is logged, shown as unreadable, and taints the run.
        var unread = false
        func read<T>(_ what: String, _ body: () throws -> T) -> T? {
            do { return try body() } catch {
                unread = true
                // Never the error's own text: a row that does not decode describes itself with its values.
                let reason = (error as? DatabaseError).map { "SQLite \($0.extendedResultCode.rawValue)" } ?? "\(type(of: error))"
                FileHandle.standardError.write(Data("brahma: What next could not read \(what) (\(reason))\n".utf8))
                return nil
            }
        }
        let goal = read("the company's goal") {
            guard let company = try store.company(id: companyId) else { throw WorkError.notFound("no such company") }
            return company.goal
        }
        // Round 2 minors: the facts' taint is the items those answers read (their own windows), so the mark matches them.
        let answers = read("the fact answers") { try factAnswers(store: store, companyId: companyId, gate: gate, now: now) }
        // Fix round (Ruling 44): a tainted item's or ask's title is listed as "(untrusted)", never its text; and a tainted
        // input taints the run, so options built on it file a tainted ask (`answerProposeNext` checks again).
        let inputs = read("the backlog, merges and asks") { try store.writer.read { db in try Inputs.read(db, companyId: companyId) } }
        let prompt = ConciergePrompt.nextInputPrompt(
            goal: goal ?? unreadable, facts: answers,
            backlog: inputs.map { $0.backlog.map { "\($0.key) — \($0.listedTitle)" } } ?? [unreadable],
            merges: inputs.map { $0.merges.map { "\($0.item.key) merged \(day($0.at, tz: tz)) — \($0.item.listedTitle)" } } ?? [unreadable],
            asks: inputs.map { $0.asks.map { "\($0.ref) — \($0.kind.title): \($0.taintedOrigin ? "(untrusted)" : $0.title)" } } ?? [unreadable],
            gate: gate, tz: tz)
        return Input(prompt: prompt, taint: unread ? "unreadable input" : inputs?.taint ?? answers?.lazy.compactMap(\.taint).first)
    }

    /// What a part of the input that could not be read shows instead of its lines.
    static let unreadable = "(could not be read)"

    /// The three fact answers a What next input carries, as the concierge reads them.
    static func factAnswers(store: Store, companyId: String, gate: GlobalSearch.TextGate, now: Date) throws -> [FactAnswer] {
        let facts = FactsResolver(store: store)
        return try ["what shipped this week", "what is blocked", "failing checks"].compactMap {
            try facts.answer($0, filters: SearchFilters(), companyId: companyId, reader: .concierge, now: now, gate: gate)
        }
    }

    /// The store-read part of a What next run's input: the open backlog (≤ 30), the last 10 merges and the open asks.
    struct Inputs {
        var backlog: [WorkItem]
        var merges: [(item: WorkItem, at: Date)]
        var asks: [Ask]

        /// The first tainted input, as a taint source; nil when every one is clean.
        var taint: String? {
            if let i = backlog.first(where: \.carriesTaint) ?? merges.map(\.item).first(where: \.carriesTaint) { return "item \(i.key)" }
            if let a = asks.first(where: \.taintedOrigin) { return "ask \(a.ref)" }
            return nil
        }

        static func read(_ db: Database, companyId: String) throws -> Inputs {
            let backlog = try WorkItem.fetchAll(db, sql: """
                SELECT * FROM workItem WHERE companyId = ? AND status IN ('backlog', 'ready') ORDER BY priority, number LIMIT ?
                """, arguments: [companyId, NextTasks.backlogMax])
            let rows = try Row.fetchAll(db, sql: """
                SELECT e.itemId, e.createdAt FROM workItemEvent e
                WHERE e.companyId = ? AND e.kind = 'merged' ORDER BY e.createdAt DESC, e.id DESC LIMIT ?
                """, arguments: [companyId, NextTasks.mergesMax])
            let merges: [(item: WorkItem, at: Date)] = try rows.compactMap { row in
                guard let item = try WorkItem.fetchOne(db, key: row["itemId"] as String) else { return nil }
                return (item, row["createdAt"])
            }
            let asks = try Ask.fetchAll(db, sql: """
                SELECT * FROM ask WHERE companyId = ? AND status IN ('pendingOwner', 'pendingInternal') ORDER BY number
                """, arguments: [companyId])
            return Inputs(backlog: backlog, merges: merges, asks: asks)
        }
    }
}

extension Store {
    // MARK: Request

    /// What "What next" is open for the company: a pending `next` ask (`A-<n>`) or an open `.next` request, waiting or with
    /// its concierge run going (`S-<n>`); nil when none.
    static func openNextTasks(_ db: Database, companyId: String) throws -> String? {
        if let n = try Int.fetchOne(db, sql: """
            SELECT number FROM ask WHERE companyId = ? AND kind = 'next' AND status IN ('pendingOwner', 'pendingInternal')
            ORDER BY number LIMIT 1
            """, arguments: [companyId]) { return "A-\(n)" }
        if let n = try Int.fetchOne(db, sql: """
            SELECT number FROM showRequest WHERE companyId = ? AND kind = 'next' AND status = 'open' ORDER BY number LIMIT 1
            """, arguments: [companyId]) { return "S-\(n)" }
        return nil
    }

    public func openNextTasks(companyId: String) throws -> String? {
        try writer.read { db in try Store.openNextTasks(db, companyId: companyId) }
    }

    /// What the What next button needs (Plan O Task O14): what is open (`A-<n>` or `S-<n>`) and today's count.
    public func nextTasksStatus(companyId: String, now: Date = Store.now()) throws -> NextTasks.Status {
        let day = NextTasks.day(now, tz: ownerTimeZone())
        return try writer.read { db in
            NextTasks.Status(open: try Store.openNextTasks(db, companyId: companyId),
                             today: try Int.fetchOne(db, sql: "SELECT count FROM nextRequestDay WHERE companyId = ? AND day = ?",
                                                     arguments: [companyId, day]) ?? 0)
        }
    }

    /// The owner asks the concierge what to do next. Refused while one is open (`openNextTasks`, named) and past
    /// `NextTasks.dailyCap` requests today; otherwise one `.next` show request to the concierge, counted in `nextRequestDay`, in
    /// one write transaction (two presses can't both pass).
    @discardableResult
    public func requestNextTasks(companyId: String, now: Date = Store.now(), owner: OwnerPrincipal) throws -> ShowRequest {
        try ProcessRole.refuseInAgentProcess()
        let day = NextTasks.day(now, tz: ownerTimeZone())
        return try writer.write { db in
            guard try Company.fetchOne(db, key: companyId) != nil else { throw WorkError.notFound("no such company") }
            if let open = try Store.openNextTasks(db, companyId: companyId) {
                throw WorkError.conflict("What next is already open (\(open)); answer or wait for it first")
            }
            let today = try Int.fetchOne(db, sql: "SELECT count FROM nextRequestDay WHERE companyId = ? AND day = ?",
                                         arguments: [companyId, day]) ?? 0
            guard today < NextTasks.dailyCap else {
                throw WorkError.conflict("What next was asked \(NextTasks.dailyCap) times today; try again tomorrow")
            }
            try db.execute(sql: """
                INSERT INTO nextRequestDay (companyId, day, count) VALUES (?, ?, 1)
                ON CONFLICT(companyId, day) DO UPDATE SET count = count + 1
                """, arguments: [companyId, day])
            let active = try Store.activeNow(db: db, companyId: companyId)
            let number = try Store.nextRefNumber(db: db, companyId: companyId, kind: .showRequest, floor: 0)
            let request = ShowRequest(
                id: UUID().uuidString, companyId: companyId, number: number, kind: .next, query: NextTasks.query, attachedRef: nil,
                target: "concierge", targetAgentId: nil, routedBy: "owner", reason: NextTasks.reason, candidates: "[]", status: .open,
                answerMessageId: nil, turnId: nil, costUSD: nil, costShare5h: nil, autoOpenedAt: nil, createdAt: now, createdActive: active)
            try request.insert(db)
            try ActivityEvent(companyId: companyId, agentId: nil, turnId: nil, kind: .show,
                              text: "show request \(number) to Brahma (what next)", createdAt: now).insert(db)
            return request
        }
    }

    // MARK: Answer (the concierge's `propose_next`)

    /// The body of the concierge's `propose_next` for its run of `requestId`: the options are checked
    /// (`NextTasks.validate`), every ref is resolved `.full` for the concierge (any failure is the generic text for its
    /// position), no title or why may hold a stored value, and the engine files the one `next` ask (`fileNextTasksAsk`); the
    /// request becomes `answered`. The ask is tainted when the run read a tainted source (`conciergeRun.taintSource`; a run
    /// that can't be read counts as tainted) or any cited ref is tainted. Returns the engine's receipt for the concierge.
    public func answerProposeNext(companyId: String, requestId: String, options raw: [NextTasks.Option], recommended: Int,
                                  knownValues: [(name: String, value: String)], now: Date) throws -> Trusted {
        try NextTasks.validate(raw, recommended: recommended)
        guard let company = try company(id: companyId) else { throw WorkError.notFound(Self.refUnavailable) }
        let context = RefContext(companyId: companyId, keyPrefixes: [Self.keyPrefix(slug: company.slug)])
        let gate = GlobalSearch.TextGate(knownValues: knownValues)
        var options: [NextTasks.Option] = []
        var refTaint: String?
        var cited: [WorkRef] = []
        for (i, o) in raw.enumerated() {
            let title = NextTasks.flatTitle(o.title), why = o.why.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !gate.holdsSecret(title), !gate.holdsSecret(why) else {
                throw WorkError.invalid("option \(i + 1) holds a stored secret; leave it out")
            }
            var canon: [String] = []
            for (j, r) in o.refs.enumerated() {
                let unavailable = WorkError.notFound("option \(i + 1)'s ref \(j + 1) isn't available to you")
                let text = r.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let ref = WorkRef.parse(PasteableRef.decode(text) ?? text, context: context), ref.kind != .fact else { throw unavailable }
                let resolved: ResolvedRef
                do { resolved = try resolveRef(ref, for: .concierge, companyId: companyId) } catch { throw unavailable }
                guard resolved.visibility == .full, resolved.state != .purged else { throw unavailable }
                if resolved.tainted, refTaint == nil { refTaint = "ref:\(ref.canonical)" }
                canon.append(ref.canonical)
                cited.append(ref)
            }
            options.append(.init(title: title, why: why, refs: canon))
        }
        // The backstop for the facts in the input (they read outside a write transaction): asked again now.
        let factTaint: String?
        do { factTaint = try NextTasks.factAnswers(store: self, companyId: companyId, gate: gate, now: now).lazy.compactMap(\.taint).first }
        catch { factTaint = "unreadable input" }
        let ask: Ask = try writer.write { db in
            guard let request = try ShowRequest.fetchOne(db, sql: "SELECT * FROM showRequest WHERE companyId = ? AND id = ?",
                                                         arguments: [companyId, requestId]),
                  request.kind == .next, request.status == .open, request.targetAgentId == nil else {
                throw WorkError.conflict("that request isn't open")
            }
            let run = try Row.fetchOne(db, sql: "SELECT taintSource, endedAt FROM conciergeRun WHERE requestId = ? AND companyId = ?",
                                       arguments: [requestId, companyId])
            // Round 2 minors: only a live run answers (an ended one, e.g. after a failed taint mark, never files).
            if let run, (run["endedAt"] as Date?) != nil { throw WorkError.conflict("the concierge's run is over") }
            let runTaint: String? = run == nil ? "an unrecorded concierge run" : run?["taintSource"]
            // Fix round: the run's input is checked again at answer time (an item tainted since the input was built).
            let inputTaint = try NextTasks.Inputs.read(db, companyId: companyId).taint ?? factTaint
            // Round 2 minors: the row-backed refs are checked again in this transaction, so a ref tainted after it was resolved
            // still taints the ask.
            let citedTaint = try refTaint ?? NextTasks.rowTaint(db, companyId: companyId, refs: cited)
            let taint = runTaint.map { "concierge read \($0)" } ?? inputTaint.map { "concierge read tainted input (\($0))" }
                ?? citedTaint.map { "concierge cited \($0)" }
            let ask = try fileNextTasksAsk(db: db, request: request, options: options, recommended: recommended, taintSource: taint, now: now)
            try db.execute(sql: "UPDATE showRequest SET status = 'answered' WHERE companyId = ? AND id = ?", arguments: [companyId, requestId])
            try ActivityEvent(companyId: companyId, agentId: nil, turnId: nil, kind: .show,
                              text: "Brahma proposed \(options.count) next tasks (request \(request.number)); filed as \(ask.ref)",
                              createdAt: now).insert(db)
            return ask
        }
        return "Filed your \(options.count) options for the owner as \(PromptTokens.ref(ask.ref)). The owner chooses."
    }

    /// Engine-only (spec §6.6 step 4): the one `next` ask for `request`, requester `system`, owner-only (a reserved kind),
    /// each option a label (the title) with its why as `pros`, the recommendation its title, and `details` the sources.
    /// `taintSource` marks it tainted at filing (spec §17 item 5: one of the paths that set `taintedOrigin` when filed).
    func fileNextTasksAsk(db: Database, request: ShowRequest, options: [NextTasks.Option], recommended: Int, taintSource: String?,
                          now: Date) throws -> Ask {
        var payload = AskPayload()
        payload.question = NextTasks.question
        payload.options = options.map { AskOption(label: $0.title, pros: $0.why) }
        payload.recommendation = options[recommended - 1].title
        payload.details = NextTasks.details(options.map(\.refs), recommended: recommended)
        var ask = try propose(db: db, companyId: request.companyId, by: .system, kind: .next, risk: .low, category: nil,
                              title: "Next task: choose one of \(options.count) options (S-\(request.number))", summary: "",
                              payload: payload, document: nil, itemId: nil, subjectId: nil, supersedes: nil,
                              requestId: "next:\(request.id)", decisionClass: .taste, viaOwner: true, now: now)
        if let taintSource {
            try db.execute(sql: "UPDATE ask SET taintedOrigin = 1, filedTaint = ? WHERE id = ?", arguments: [taintSource, ask.id])
            ask.taintedOrigin = true
            ask.filedTaint = taintSource
        }
        return ask
    }

    // MARK: Choice

    /// The owner's pick on a `next` ask: `option` 1…n answers it with that option and creates one Backlog item authored by
    /// the concierge (no check, no assignee; tainted-origin when the ask was), with the item event "chosen by the owner in
    /// A-<n>"; nil rejects the ask and creates nothing. Returns the item (nil for a reject).
    @discardableResult
    public func ownerChoose(askId: String, option: Int?, now: Date = Store.now(), owner: OwnerPrincipal) throws -> WorkItem? {
        try ProcessRole.refuseInAgentProcess()
        return try writer.write { db in
            var ask = try requireAsk(db, askId)
            // Only the engine's own What next ask (requester `system`, request `next:<id>`) is chosen from.
            guard ask.kind == .next, ask.requesterId == "system", ask.requestId?.hasPrefix("next:") == true else {
                throw WorkError.invalid("\(ask.ref) is not a What next ask")
            }
            guard ask.status == .pendingOwner else { throw WorkError.conflict("\(ask.ref) is already \(ask.status.rawValue)") }
            let choices = ask.payload?.options ?? []
            guard let option else {
                ask.ownerNote = "none of the options"
                ask.ownerDecidedAt = now
                try settle(db, ask: &ask, status: .rejected, decidedBy: "owner", now: now)
                return nil
            }
            guard (1...max(1, choices.count)).contains(option), !choices.isEmpty else {
                throw WorkError.invalid("choose 1 to \(choices.count), or none")
            }
            let picked = choices[option - 1]
            // The owner's record names the pick, never the concierge's words (memory indexes `ownerAnswer` as the owner's).
            ask.ownerAnswer = "option \(option)"
            ask.ownerDecidedAt = now
            try settle(db, ask: &ask, status: .approved, decidedBy: "owner", now: now)
            let sources = NextTasks.sources(fromDetails: ask.payload?.details, option: option)
            var description = picked.pros
            description += (description.isEmpty ? "" : "\n\n") + "Suggested in \(ask.ref); sources: "
                + (sources.isEmpty ? "none" : sources.joined(separator: ", "))
            // Engine-internal: made by the engine, then authored by the concierge (never the owner, never `system`).
            var item = try createWorkItem(db: db, companyId: ask.companyId, by: .system,
                                          draft: WorkItemDraft(type: .task, title: picked.label, description: description), now: now)
            item.authorId = ConciergeCaps.agentId
            item.specConfirmedBy = nil
            item.tierSetBy = ConciergeCaps.agentId
            item.taintedOrigin = ask.taintedOrigin
            try db.execute(sql: """
                UPDATE workItem SET authorId = ?, specConfirmedBy = NULL, tierSetBy = ?, taintedOrigin = ? WHERE id = ?
                """, arguments: [ConciergeCaps.agentId, ConciergeCaps.agentId, ask.taintedOrigin, item.id])
            try db.execute(sql: "UPDATE workItemEvent SET actorId = ?, taintedOrigin = ? WHERE itemId = ? AND kind = 'created'",
                           arguments: [ConciergeCaps.agentId, ask.taintedOrigin, item.id])
            _ = try recordItemEvent(db: db, item: item, actor: "owner", kind: .edited, text: "chosen by the owner in \(ask.ref)",
                                    taintedOverride: false, now: now)
            return item
        }
    }
}
