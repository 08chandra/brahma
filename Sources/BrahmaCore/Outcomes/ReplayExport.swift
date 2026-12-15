import Foundation
import GRDB
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One line of a shareable replay, already scrubbed (`ReplayScrub`). `section` is engine words (an item key, `Releases`,
/// `Decisions`) or a scrubbed title line; nothing here is raw company text.
public struct ReplayLine: Codable, Equatable, Sendable {
    public var at: Date?
    public var section: String
    public var text: String
}

/// What the file says about itself (spec §6.4.2): the subject, the time, the version, the counts per rule and the statement.
/// It never lists a scrubbed value.
public struct ReplayManifest: Codable, Equatable, Sendable {
    public var subject: String
    public var generatedAt: Date
    public var brahmaVersion: String
    public var counts: ScrubCounts
    public var statement: String
}

public struct ReplayDocument: Codable, Equatable, Sendable {
    public var title: String
    public var lines: [ReplayLine]
    public var manifest: ReplayManifest
    public var counts: ScrubCounts { manifest.counts }
}

/// Why an export was refused whole (architect's call: no partial export).
public struct ExportRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Plan O Task O9 (spec §6.4, owner decision 7): a redacted, self-contained replay of a few items or of a week. Built from the
/// tables, kind by kind (spec §6.4.1): item events as engine words, check runs, asks (kind, decision, decider, the gated
/// title, never the payload), turns as counts only, releases, and item comments only when asked. Tool uses, transcripts,
/// memory, resources and handbook text are never read. Every company string passes `ReplayScrub` first.
public enum ReplayExport {
    public static let maxItems = 20
    public static let maxBytes = 4 << 20
    /// The version the manifest names (the app bundle's `CFBundleShortVersionString`, `scripts/make-app.sh`).
    public static let brahmaVersion = "0.2.0"
    public static let statement = "Generated locally by Brahma. Redacted: stored secrets, paths, personal data, external text."

    public enum Subject: Equatable, Sendable {
        /// Item keys (`INITE-3`), at most `maxItems`.
        case items([String])
        /// The week starting at this date (owner's time zone, seven days).
        case week(Date)
    }

    public struct Options: Equatable, Sendable {
        public var includeComments: Bool
        public var keepURL: Bool
        public init(includeComments: Bool = false, keepURL: Bool = false) { self.includeComments = includeComments; self.keepURL = keepURL }
    }

    /// The subject in engine words (`items:INITE-3,INITE-5`, `week:2026-12-07`): the audit row's and the manifest's.
    public static func subjectText(_ subject: Subject, tz: TimeZone) -> String {
        switch subject {
        case .items(let keys): "items:" + keys.joined(separator: ",")
        case .week(let start): "week:" + Replay.dayString(start, tz: tz)
        }
    }

    public static func build(store: Store, companyId: String, subject: Subject, options: Options, ctx: ScrubContext,
                             now: Date = Date(), version: String = ReplayExport.brahmaVersion) throws -> ReplayDocument {
        let tz = store.ownerTimeZone()
        var ctx = ctx
        var counts = ScrubCounts()
        var lines: [ReplayLine] = []
        func scrub(_ raw: String, tainted: Bool) -> String { ReplayScrub.line(raw, tainted: tainted, ctx: ctx, counts: &counts) }

        // O19 final review: each release line takes the release's own taint (`refTaint(rel:<n>)`: its proposer's session when it
        // wrote it), read before the export's read; a release this misses (made since) or whose taint can't be read is tainted.
        var releaseTaint: [Int: Bool] = [:]
        if case .week(let start) = subject {
            let numbers = try store.writer.read { db in
                try Int.fetchAll(db, sql: "SELECT number FROM release WHERE companyId = ? AND createdAt >= ? AND createdAt < ?",
                                 arguments: [companyId, start, start.addingTimeInterval(7 * 86_400)])
            }
            for n in numbers {
                do { releaseTaint[n] = try store.refTaint(WorkRef(kind: .release, id: String(n)), companyId: companyId).tainted } catch {
                    releaseTaint[n] = true
                }
            }
        }

        try store.writer.read { db in
            guard try Company.fetchOne(db, key: companyId) != nil else { throw ExportRefusal("no such company") }
            let handles = try Dictionary(Agent.filter(Column("companyId") == companyId).fetchAll(db).map { ($0.id, $0.name) },
                                         uniquingKeysWith: { a, _ in a })
            func actor(_ id: String) -> String {
                if id == "owner" || id == "system" { return id }
                if id.hasPrefix("client:") { return "client" }
                return "@" + (handles[id] ?? "agent")
            }

            var items: [WorkItem] = []
            var asksRange: DateInterval?
            switch subject {
            case .items(let keys):
                guard !keys.isEmpty else { throw ExportRefusal("name at least one item") }
                guard keys.count <= maxItems else { throw ExportRefusal("at most \(maxItems) items in one export") }
                for key in keys {
                    guard let item = try WorkItem.filter(Column("companyId") == companyId && Column("key") == key.uppercased()).fetchOne(db) else {
                        throw ExportRefusal("no item \(key.uppercased())")
                    }
                    items.append(item)
                }
            case .week(let start):
                let range = DateInterval(start: start, duration: 7 * 86_400)
                asksRange = range
                let ids = try String.fetchAll(db, sql: """
                    SELECT DISTINCT itemId FROM workItemEvent WHERE companyId = ? AND kind = 'merged' AND createdAt >= ? AND createdAt < ?
                    """, arguments: [companyId, range.start, range.end])
                items = try WorkItem.filter(ids.contains(Column("id"))).order(Column("key")).fetchAll(db)
                guard items.count <= maxItems else { throw ExportRefusal("more than \(maxItems) items merged that week; export them by item") }
                // The week's releases: the production hosts are kept with `keepURL`.
                let releases = try Release.filter(Column("companyId") == companyId && Column("createdAt") >= range.start
                                                  && Column("createdAt") < range.end).order(Column("number")).fetchAll(db)
                // A tainted release's version and URL are its proposer's text: omitted (counted), its host never kept.
                if options.keepURL {
                    for r in releases where releaseTaint[r.number] == false {
                        if let host = host(of: r.productionURL ?? r.deployURL) { ctx.keepHosts.insert(host) }
                    }
                }
                for r in releases {
                    let at = r.deployedAt ?? r.createdAt
                    guard releaseTaint[r.number] == false else {
                        _ = scrub(r.version, tainted: true)   // counted as external text omitted
                        var text = "\(r.ref) release \(r.status.rawValue)"
                        if let smoke = r.smokeStatus { text += " · smoke \(smoke)" }
                        lines.append(ReplayLine(at: at, section: "Releases", text: scrub(text, tainted: false) + " (version omitted: external)"))
                        continue
                    }
                    var text = "\(r.ref) release \(r.version) \(r.status.rawValue)"
                    if let smoke = r.smokeStatus { text += " · smoke \(smoke)" }
                    if let url = r.productionURL ?? r.deployURL { text += " · " + url }
                    lines.append(ReplayLine(at: at, section: "Releases", text: scrub(text, tainted: false)))
                }
            }

            for item in items {
                let tainted = item.carriesTaint
                if tainted { _ = scrub(item.title, tainted: true) }   // counted as external text omitted
                let title = tainted ? "\(item.key) (title omitted: external)" : item.key + " " + scrub(item.title, tainted: false)
                lines.append(ReplayLine(at: nil, section: item.key, text: title))
                for e in try WorkItemEvent.filter(Column("companyId") == companyId && Column("itemId") == item.id)
                    .order(Column("createdAt"), Column("id")).fetchAll(db) {
                    if e.kind == .commented {
                        guard options.includeComments else { continue }
                        let body = scrub(Replay.flatten(e.text), tainted: tainted || e.taintedOrigin || e.viaClientId != nil)
                        lines.append(ReplayLine(at: e.createdAt, section: item.key, text: scrub("comment by \(actor(e.actorId))", tainted: false) + ": " + body))
                        continue
                    }
                    guard !Self.textEvents.contains(e.kind) else { continue }
                    lines.append(ReplayLine(at: e.createdAt, section: item.key,
                                            text: scrub("\(item.key) \(Self.words(e.kind)) by \(actor(e.actorId))", tainted: false)))
                }
                for row in try Row.fetchAll(db, sql: """
                    SELECT purpose, status, createdAt, finishedAt FROM verificationRun WHERE companyId = ? AND itemId = ? ORDER BY createdAt
                    """, arguments: [companyId, item.id]) {
                    let text = "check " + (row["purpose"] as String) + " " + (row["status"] as String)
                    lines.append(ReplayLine(at: (row["finishedAt"] as Date?) ?? row["createdAt"], section: item.key, text: scrub(text, tainted: false)))
                }
                if let row = try Row.fetchOne(db, sql: """
                    SELECT COUNT(*) AS n, COALESCE(SUM((julianday(endedAt) - julianday(startedAt)) * 1440), 0) AS minutes
                    FROM turn WHERE companyId = ? AND itemId = ?
                    """, arguments: [companyId, item.id]), let n = row["n"] as Int?, n > 0 {
                    let minutes = Int(((row["minutes"] as Double?) ?? 0).rounded())
                    lines.append(ReplayLine(at: nil, section: item.key, text: "\(n) turn\(n == 1 ? "" : "s"), \(minutes) min"))
                }
                for ask in try Ask.filter(Column("companyId") == companyId && Column("itemId") == item.id).order(Column("number")).fetchAll(db) {
                    lines.append(askLine(ask, section: item.key, itemTainted: item.carriesTaint, scrub: scrub))
                }
            }
            if let range = asksRange {
                for ask in try Ask.filter(Column("companyId") == companyId && Column("ownerDecidedAt") >= range.start
                                          && Column("ownerDecidedAt") < range.end && Column("itemId") == nil)
                    .order(Column("number")).fetchAll(db) {
                    lines.append(askLine(ask, section: "Decisions", itemTainted: false, scrub: scrub))
                }
            }
        }
        let subjectText = subjectText(subject, tz: tz)
        let manifest = ReplayManifest(subject: subjectText, generatedAt: now, brahmaVersion: version, counts: counts, statement: statement)
        return ReplayDocument(title: "Brahma replay · " + subjectText, lines: lines, manifest: manifest)
    }

    /// Item event kinds whose row text is agent prose; their line is never built from it (comments are separate).
    static let textEvents: Set<WorkEventKind> = [.commented, .reviewComment, .prFeedback, .handoffWritten, .planWritten, .planTurnWrote]

    /// Engine words for an event kind (`statusChanged` → `status changed`).
    static func words(_ kind: WorkEventKind) -> String {
        var out = ""
        for c in kind.rawValue {
            if c.isUppercase { out += " " + c.lowercased() } else { out.append(c) }
        }
        return out
    }

    /// Fix round: an ask on an item that carries taint (`carriesTaint`: tainted or external origin) is external too, whatever
    /// its own flag says (asks filed before Plan O default to untainted).
    static func askLine(_ ask: Ask, section: String, itemTainted: Bool, scrub: (String, Bool) -> String) -> ReplayLine {
        var text = "\(ask.ref) \(ask.kind.title) \(ask.status.rawValue)"
        if let by = ask.decidedBy { text += " by " + (by == "owner" ? "owner" : by.hasPrefix("policy:") ? by : "an agent") }
        let external = itemTainted || ask.taintedOrigin || ask.viaClientId != nil
        if external { _ = scrub(ask.title, true) }   // counted as external text omitted
        let title = external ? "(title omitted: external)" : scrub(ask.title, false)
        return ReplayLine(at: ask.ownerDecidedAt ?? ask.createdAt, section: section, text: scrub(text, false) + ": " + title)
    }

    static func host(of url: String?) -> String? {
        guard let url, let split = PathBytes.splitScheme(url) else { return nil }
        let host = String(split.rest.prefix { !"/?#:".contains($0) })
        return host.isEmpty ? nil : host.lowercased()
    }

    // MARK: The second gate

    /// The rendered bytes, checked whole (spec §6.4.2 step 6): the HTML as written, and its text with the markup removed and
    /// entities decoded (a value the renderer joined from two lines, or one that shows only after unescaping). Any hit, any
    /// unreadable gate, or more than `maxBytes`, refuses the whole export.
    public static func finalCheck(_ data: Data, gate: GlobalSearch.TextGate?) -> Result<Data, ExportRefusal> {
        guard let gate else { return .failure(ExportRefusal("your stored values can't be read, so nothing can be checked; nothing was written")) }
        guard data.count <= maxBytes else { return .failure(ExportRefusal("the export is larger than \(maxBytes >> 20) MiB; export fewer items")) }
        guard let html = String(data: data, encoding: .utf8) else { return .failure(ExportRefusal("the export is not text; nothing was written")) }
        let text = ReplayHTML.visibleText(html)
        let joined = text.components(separatedBy: .whitespacesAndNewlines).joined()
        for candidate in [html, text, joined] where gate.holdsSecret(candidate) {
            let line = text.split(separator: "\n").firstIndex { gate.holdsSecret(String($0)) }.map { " (line \($0 + 1))" } ?? ""
            return .failure(ExportRefusal("the export would carry a stored secret\(line); nothing was written"))
        }
        return .success(data)
    }
}

extension Store {
    /// The audit row of a written export (spec §6.4.3): the subject, the counts, the SHA-256 of the bytes and the time. Never
    /// the path. Owner only.
    public func recordReplayExport(companyId: String, subject: String, counts: ScrubCounts, sha256: String, owner: OwnerPrincipal,
                                   now: Date = Store.now()) throws {
        try ProcessRole.refuseInAgentProcess()
        _ = try requireOwner(owner)
        try writer.write { db in try Self.insertReplayExport(db, companyId: companyId, subject: subject, counts: counts, sha256: sha256, now: now) }
    }

    static func insertReplayExport(_ db: Database, companyId: String, subject: String, counts: ScrubCounts, sha256: String, now: Date) throws {
        let json = String(decoding: try JSONEncoder().encode(counts), as: UTF8.self)
        try db.execute(sql: "INSERT INTO replayExport (companyId, subject, counts, sha256, createdAt) VALUES (?, ?, ?, ?, ?)",
                       arguments: [companyId, subject, json, sha256, now])
    }

    /// Writes an export's exact bytes to `destination` (owner only; spec §6.4.3):
    /// - the folder through `exportFolder` (no link on the walk; never in the data home, a workspace, the workspaces root, the
    ///   vault, a `.brahma` folder or a tool-config folder), and a parent path that is itself spelled through a link refused;
    /// - the name through `ExportName.sanitize` (`.html`); a name that exists already is refused (`linkat` never replaces);
    /// - the bytes from a temporary file created exclusively, synced and marked downloaded, linked to the name in the
    ///   transaction that writes the audit row (`replayExport`: no path), compared by SHA-256 with `expectedSHA256` first.
    @discardableResult
    public func writeReplayExport(_ data: Data, expectedSHA256: String, to destination: URL, companyId: String, subject: String,
                                  counts: ScrubCounts, paths: BrahmaPaths, owner: OwnerPrincipal, now: Date = Store.now()) throws -> URL {
        try ProcessRole.refuseInAgentProcess()
        _ = try requireOwner(owner)
        guard SHA256.hex(data) == expectedSHA256 else { throw ExportRefusal("the bytes changed since the preview; nothing was written") }
        let parent = destination.deletingLastPathComponent().path
        guard Self.spelledWithoutLinks(parent) else {
            throw ExportRefusal("the folder to save in is reached through a symbolic link; choose its real location")
        }
        let folder = try exportFolder(destination, paths: paths)
        let name = ExportName.sanitize(destination.lastPathComponent, realExt: "html")
        // Exclusive (never replaces), synced, marked downloaded, linked in the transaction that writes the audit row.
        return try writeExport(data, folder: folder, name: name, exclusive: true) { db, _ in
            try Self.insertReplayExport(db, companyId: companyId, subject: subject, counts: counts, sha256: expectedSHA256, now: now)
        }
    }

    /// The preview copy (spec §6.4.3): `<data home>/tmp/replay-export-<id>.html`, created exclusively, mode 0600. Never read
    /// back: what is written later is the caller's in-memory buffer.
    public static func writeReplayPreview(_ data: Data, paths: BrahmaPaths) throws -> URL {
        try EngineFiles.directory(workspace: paths.home, "tmp", mode: 0o700)
        let relative = "tmp/replay-export-\(UUID().uuidString.lowercased()).html"
        guard try EngineFiles.createNoFollow(data, under: paths.home, relative, mode: 0o600) else {
            throw ExportRefusal("the preview couldn't be written in the data home's tmp folder")
        }
        return paths.home.appending(path: relative)
    }

    /// Whether `path` names its folder without a symbolic link on the way (the system's own `/var`, `/tmp` and `/etc` aliases
    /// aside).
    static func spelledWithoutLinks(_ path: String) -> Bool {
        var given = PathBytes.trimmingTrailingSlashes(URL(fileURLWithPath: path).standardizedFileURL.path)
        for alias in ["/var", "/tmp", "/etc"] where PathBytes.equal(given, alias) || PathBytes.hasPrefix(given, dir: alias) {
            given = "/private" + given
        }
        return PathBytes.equal(PathBytes.trimmingTrailingSlashes(SandboxPath.resolve(given)), given)
    }
}

