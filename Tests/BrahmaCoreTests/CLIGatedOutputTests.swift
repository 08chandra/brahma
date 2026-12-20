import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Follow-up F1 (gated display design, 2026-12-12): the CLI commands from before Plan O never print a stored secret's value.
/// Each test runs the built CLI on a throwaway home whose text was written before the secret was stored (what a redactor can't
/// have caught). The home with no secret gives the expected lines: layout, order and exit codes stay, only the value changes.
final class CLIGateHome {
    static let value = "quokka-marmalade-7741"
    static let marker = "[redacted stored secret API_KEY]"
    let owner: OwnerTestHome
    let store: Store
    let company: Company
    let agent: Agent
    var db: any DatabaseWriter { store.writer }

    init() throws {
        owner = try OwnerTestHome()
        let paths = ownerPaths(owner.url)
        store = try Store(path: paths.database.path, backupsDir: paths.backupsDir, migrations: .apply)
        company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
        agent = try store.hire(companyId: company.id, name: "ceo", role: "CEO", model: "sonnet")
    }

    func storeSecret(_ value: String = CLIGateHome.value, name: String = "API_KEY", protectShort: Bool? = nil) throws {
        try store.setSecret(companyId: company.id, name: name, value: value, isTest: false, protectShort: protectShort,
                            vault: FileVault(home: ownerPaths(owner.url).home))
    }

    /// A stored secret the vault has no value for: the CLI can't know what to withhold.
    func storeUnreadableSecret() throws {
        try db.write { try store.upsertSecretMeta($0, companyId: company.id, name: "LOST_KEY", isTest: false, now: Date()) }
    }

    func sql(_ sql: String, _ arguments: StatementArguments = []) throws {
        try db.write { try $0.execute(sql: sql, arguments: arguments) }
    }

    func run(_ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) { try planOBrahma(args, home: owner.url) }

    @discardableResult
    func item(_ title: String) throws -> WorkItem {
        try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: title))
    }

    /// One row of each table the first four commands read, with `text` in every agent-written field.
    func seedWork(_ text: String) throws {
        let blocker = try item("plain blocker")
        let i = try item("plain title")
        try store.addDependency(itemId: i.id, dependsOn: blocker.id, by: .owner)
        try sql("UPDATE workItem SET title = ? WHERE id = ?", ["Blocks \(text) end", blocker.id])
        try sql("""
            UPDATE workItem SET title = ?, description = ?, acceptanceCriteria = ?, team = ?, status = 'blocked', blockedReason = ? WHERE id = ?
            """, ["Title \(text) end", "first\ndesc \(text) end\nlast", "crit \(text) end", "team \(text)", "reason \(text) end", i.id])
        try sql("INSERT INTO workItemEvent (companyId, itemId, actorId, kind, text, createdAt, createdActive) VALUES (?, ?, 'owner', 'edited', ?, ?, 0)",
                [company.id, i.id, "event \(text) end", Date(timeIntervalSince1970: 1_781_107_200)])
        _ = try store.propose(companyId: company.id, by: .agent(agent.id), kind: .other, risk: .high, category: "general", title: "plain title", summary: "plain")
        try sql("UPDATE ask SET status = 'pendingOwner', title = ?, summary = ?, payload = ?, internalNote = ?", [
            "Ask \(text) end", "sum \(text) end",
            String(decoding: try JSONEncoder().encode(["question": "q \(text) end", "details": "a\nd \(text) end", "stakes": "s \(text) end",
                                                       "recommendation": "r \(text) end", "proposal": "p \(text) end"]), as: UTF8.self),
            "note \(text) end"])
        try sql("""
            INSERT INTO "grant" (id, companyId, number, kind, value, scope, scopeRef, duration, approvedBy, createdAt)
            VALUES ('g-1', ?, 1, 'network_domain', ?, 'role', ?, 'always', ?, ?)
            """, [company.id, "docs.\(text).example", "role \(text)", "by \(text)", Date()])
    }

    /// The same for the other commands that print stored text. Every row is written as the engine stores it.
    func seedRest(_ text: String) throws {
        let now = Date(timeIntervalSince1970: 1_781_107_200)
        let router = MessageRouter(store: store)
        let sent = try router.sendDM(companyId: company.id, from: .owner, to: "@ceo", text: "findme")
        try sql("UPDATE message SET text = ? WHERE id = ?", ["findme \(text) end", sent.id])
        try sql("UPDATE company SET mergeHold = ? WHERE id = ?", ["hold \(text) end", company.id])
        var blocked = try #require(try store.agent(id: agent.id))
        blocked.blocker = .owner(reason: "needs \(text) end")
        try db.write { try blocked.update($0) }
        try sql("INSERT INTO engineHold (id, reason, detail, since) VALUES (1, 'cli', ?, ?)", ["detail \(text) end", now])
        for companyId in [company.id, nil] {
            try sql("INSERT INTO ownerNotice (companyId, kind, urgency, title, body, createdAt) VALUES (?, 'system', 'normal', ?, ?, ?)",
                    [companyId, "notice \(text) end", "body \(text) end", now])
        }
        _ = try store.upsertTimer(companyId: company.id, name: "timer \(text)", action: .job("digest"), schedule: .every(seconds: 3600), now: now)
        try sql("INSERT INTO sprint (id, companyId, number, team, goal, status, createdAt) VALUES ('s-1', ?, 1, ?, ?, 'active', ?)",
                [company.id, "team \(text)", "goal \(text) end", now])
        try sql("""
            INSERT INTO sprint (id, companyId, number, goal, status, createdAt, summary) VALUES ('s-2', ?, 2, 'plain', 'closed', ?, ?)
            """, [company.id, now, "summary \(text) end\nmore"])
        try sql("INSERT INTO ownerDigest (id, companyId, periodStart, periodEnd, markdown, createdAt) VALUES ('d-1', ?, ?, ?, ?, ?)",
                [company.id, now, now, "# Acme\n\n- Blocked: \(text) end\n- Done: 0\n", now])
        let plan = try DeployPlan(steps: [DeployStep(label: "deploy", argv: ["vercel", "deploy", text])], stageFrom: [], cwdPath: "/tmp",
                                  network: [], tokenSecret: "VERCEL_TOKEN", build: nil, outputDir: nil)
        let json = JSONEncoder()
        let planText = String(decoding: try json.encode(plan), as: UTF8.self)
        let smoke = [SmokeResult(url: "https://x.example/\(text)", method: "GET", status: nil, millis: 1, bodyPrefix: "", ok: false, error: "err \(text) end")]
        try sql("""
            INSERT INTO release (id, companyId, number, version, status, provider, project, "commit", build, outputDir, plan, commandsHash, rollbackPlan,
                                 notes, proposedById, deployURL, productionURL, smokeResults, outputTail, failedReason, rollbackOutputTail, createdAt)
            VALUES ('r-1', ?, 1, ?, 'failed', 'vercel', ?, 'abcdef1234', ?, ?, ?, 'h', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [company.id, "v \(text)", "proj \(text)", "build \(text) end", "out \(text)", planText, planText, "a\nnote \(text) end", agent.id,
                  "https://d.example/\(text)", "https://p.example/\(text)", String(decoding: try json.encode(smoke), as: UTF8.self),
                  "x\ntail \(text) end", "why \(text) end", "back \(text) end", now])
        let landed = try item("plain landed")
        try sql("""
            INSERT INTO mergeRequest (id, companyId, itemId, number, status, headCommit, detail, enqueuedAt) VALUES ('m-1', ?, ?, 1, 'failed', 'abcdef1234', ?, ?)
            """, [company.id, landed.id, "conflict \(text) end", now])
        try sql("""
            INSERT INTO previewSurface (id, companyId, name, kind, position, url, setById, createdAt, updatedAt)
            VALUES ('p-1', ?, 'web', 'web', 1, ?, 'owner', ?, ?), ('p-2', ?, 'api', 'web', 2, NULL, 'owner', ?, ?)
            """, [company.id, "http://127.0.0.1/\(text)", now, now, company.id, now, now])
        try sql("INSERT INTO previewState (surfaceId, companyId, status, message, updatedAt) VALUES ('p-2', ?, 'failed', ?, ?)",
                [company.id, "boot \(text) end", now])
        try sql("INSERT INTO issueLink (companyId, provider, target, label) VALUES (?, 'github', ?, ?)", [company.id, "acme/\(text)", "label \(text)"])
        try sql("INSERT INTO trustedLogin (companyId, login, addedBy, addedAt) VALUES (?, ?, 'owner', ?)", [company.id, "login-\(text)", now])
        try sql("""
            INSERT INTO hosting (companyId, provider, project, productionURL, customDomain, build, outputDir, expectText, updatedAt)
            VALUES (?, 'vercel', ?, ?, ?, ?, ?, ?, ?)
            """, [company.id, "proj-\(text)", "https://h.example/\(text)", "\(text).example", "make \(text) end", "dist-\(text)", "expect \(text) end", now])
        try sql("""
            INSERT INTO artifact (id, companyId, number, title, kind, storedPath, entryFile, sourcePath, publishedById, bytes, createdAt)
            VALUES ('a-1', ?, 1, ?, 'html', 'x', 'index.html', 'x', ?, 1, ?)
            """, [company.id, "artifact \(text) end", agent.id, now])
        try sql("INSERT INTO orgVacancy (companyId, role, handle, team, note, createdAt) VALUES (?, ?, 'eng', ?, ?, ?)",
                [company.id, "role \(text)", "team \(text)", "note \(text)", now])
        try sql("""
            INSERT INTO itemFact (itemId, companyId, type, tier, firstPass, checkAuthorId, checkAuthorRole, completedAt) VALUES (?, ?, 'task', 's', 1, ?, ?, ?)
            """, [landed.id, company.id, agent.id, "role \(text)", now])
        try sql("""
            INSERT INTO companyExtension (companyId, id, hash, installedAt, publisher, sourceType, sourceUrl) VALUES (?, 'ext', 'hash', ?, ?, 'git', ?)
            """, [company.id, now, "pub \(text)", "https://e.example/\(text)"])
        try sql("INSERT INTO extensionEvent (companyId, extId, kind, detail, createdAt) VALUES (?, 'ext', 'installed', ?, ?)",
                [company.id, "detail \(text) end", now])
        try sql("INSERT INTO accessRefusal (companyId, agentId, kind, value, detail, createdActive, createdAt) VALUES (?, ?, 'web', ?, ?, 0, ?)",
                [company.id, agent.id, "v-\(text)", "refused \(text) end", now])
        try sql("""
            INSERT INTO ask (id, companyId, number, kind, requesterId, title, summary, risk, status, createdAt, updatedAt)
            SELECT 'grant-ask', companyId, 90, 'grant', requesterId, 'plain', ?, risk, 'pendingOwner', createdAt, updatedAt FROM ask LIMIT 1
            """, ["wants \(text) end"])
    }

    /// One human task, whose link must be a real URL: only for a value that can stand in one.
    func seedTask(_ text: String) throws -> String {
        try store.requestHumanTask(companyId: company.id, by: agent.id, template: nil, title: "plain task", steps: ["step \(text) end"],
                                   links: [HumanTaskLink(title: "link \(text)", url: "https://docs.example.com/\(text)")],
                                   fields: [HumanTaskField(name: "site", label: "label \(text)", kind: .url, required: true)],
                                   reason: "because \(text) end").ask.ref
    }

    static let rest: [[String]] = [["log", "acme", "@ceo"], ["search", "acme", "findme"], ["status"], ["notices"], ["timers"], ["timers", "acme"],
                                   ["sprint", "acme"], ["sprint", "list", "acme"], ["digest", "acme"], ["release", "list", "acme"],
                                   ["release", "show", "acme", "R-1"], ["merge", "list", "acme"], ["merge", "settings", "acme"], ["preview", "list", "acme"],
                                   ["issues", "acme"], ["hosting", "show", "acme"], ["artifacts", "acme"], ["org", "vacancies", "acme"],
                                   ["perf", "facts", "acme"], ["ext", "list", "acme"], ["ext", "show", "acme", "ext"], ["access", "acme"],
                                   ["replay", "acme", "ACME-2"]]

    static let work: [[String]] = [["items", "list", "acme"], ["items", "acme"], ["items", "show", "acme", "ACME-2"], ["items", "show", "acme", "ACME-1"],
                                   ["inbox", "list", "acme"], ["inbox", "list", "acme", "--all"], ["grants", "list", "acme"],
                                   ["grants", "list", "acme", "--all"]]
}

@Suite(.scratch, .processTier) struct CLIGatedOutputTests {
    /// With the value stored, each command prints the same lines with the value replaced by its marker, and nothing else differs.
    @Test func onlyTheValueIsReplaced() throws {
        let h = try CLIGateHome()
        try h.seedWork(CLIGateHome.value)
        try h.seedRest(CLIGateHome.value)
        let commands = CLIGateHome.work + CLIGateHome.rest + [["task", "show", "acme", try h.seedTask(CLIGateHome.value)]]
        let before = try commands.map { try h.run($0) }
        try h.storeSecret()
        for (args, plain) in zip(commands, before) {
            #expect(plain.stdout.contains(CLIGateHome.value), "\(args): the fixture must show the value while it is no secret")
            let r = try h.run(args)
            #expect(r.status == plain.status && r.status == 0, "\(args): \(r.stderr)")
            #expect(!(r.stdout + r.stderr).contains(CLIGateHome.value), "\(args)")
            // An ask's title is the owner's final string (`Store.ownerShownTitle`), withheld whole as before.
            // A vacancy's note keeps the marker it had (`Store.redactedForDisplay`).
            let expected = plain.stdout.replacingOccurrences(of: "Ask \(CLIGateHome.value) end", with: FileRequestCard.withheld)
                .replacingOccurrences(of: "  note: note \(CLIGateHome.value)", with: "  note: note [redacted API_KEY]")
                .replacingOccurrences(of: CLIGateHome.value, with: CLIGateHome.marker)
            #expect(r.stdout == expected, "\(args)\n\(expected)")
        }
    }

    /// No stored value in the text: byte for byte what is printed with no secret stored, a secret's look-alike included.
    @Test func textWithoutAStoredValueIsUntouched() throws {
        let h = try CLIGateHome()
        try h.seedWork("a  b\t100% &amp; \u{202E}x AKIAIOSFODNN7EXAMPLE sk-aaaaaaaaaaaaaaaaaaaaaaaa")
        try h.seedRest("a  b\t100% &amp; \u{202E}x AKIAIOSFODNN7EXAMPLE sk-aaaaaaaaaaaaaaaaaaaaaaaa")
        let commands = CLIGateHome.work + CLIGateHome.rest
        let before = try commands.map { try h.run($0) }
        try h.storeSecret("unrelated-value-9921")
        for (args, plain) in zip(commands, before) {
            let r = try h.run(args)
            #expect(r.status == 0 && r.stdout == plain.stdout, "\(args): \(r.stdout)")
        }
    }

    /// A value written in an encoding: the span that spells it, or the field, is withheld, whatever decodes back to it.
    @Test func encodedValueIsWithheld() throws {
        let percent = EncodedSecretGateTests.percentAll(CLIGateHome.value)
        let entity = EncodedSecretGateTests.entityDec(CLIGateHome.value)
        for encoded in [percent, entity] {
            let h = try CLIGateHome()
            try h.seedWork(encoded)
            try h.seedRest(encoded)
            try h.storeSecret()
            for args in CLIGateHome.work + CLIGateHome.rest {
                let r = try h.run(args)
                #expect(r.status == 0, "\(args): \(r.stderr)")
                #expect(!r.stdout.contains(encoded), "\(args): \(r.stdout)")
                #expect(r.stdout.contains("(withheld)") || r.stdout.contains("[redacted"), "\(args): \(r.stdout)")
            }
        }
    }

    /// A value that spans the lines a command splits a text into, and one longer than any column.
    @Test func valueAcrossLinesAndLongValue() throws {
        let long = "xylophone-" + String(repeating: "0123456789abcdef", count: 40)
        let split = "first-half-of-it\nsecond-half-of-it"
        for value in [long, split] {
            let h = try CLIGateHome()
            try h.seedWork(value)
            try h.seedRest(value)
            try h.storeSecret(value)
            for args in CLIGateHome.work + CLIGateHome.rest {
                let r = try h.run(args)
                #expect(r.status == 0, "\(args): \(r.stderr)")
                for piece in [String(long.prefix(24)), String(long.suffix(24)), "first-half-of-it", "second-half-of-it"] {
                    #expect(!r.stdout.contains(piece), "\(args): \(r.stdout)")
                }
            }
        }
    }

    /// A short value the owner opted in to protect is withheld as a whole word.
    @Test func protectedShortValue() throws {
        let h = try CLIGateHome()
        try h.seedWork("zq7!x")
        try h.storeSecret("zq7!x", protectShort: true)
        for args in CLIGateHome.work {
            let r = try h.run(args)
            #expect(r.status == 0 && !r.stdout.contains("zq7!x"), "\(args): \(r.stdout)")
        }
    }

    /// A stored secret that can't be read: company text is held, the lines stay, and stderr says why and what to do, once.
    @Test func unreadableSecretHoldsCompanyText() throws {
        let h = try CLIGateHome()
        try h.seedWork(CLIGateHome.value)
        try h.seedRest(CLIGateHome.value)
        let commands = CLIGateHome.work + CLIGateHome.rest
        let before = try commands.map { try h.run($0) }
        try h.storeUnreadableSecret()
        for (args, plain) in zip(commands, before) {
            let r = try h.run(args)
            #expect(r.status == plain.status, "\(args): \(r.stderr)")
            #expect(!r.stdout.contains(CLIGateHome.value) && r.stdout.contains("(held)"), "\(args): \(r.stdout)")
            #expect(r.stderr.components(separatedBy: "company text is held").count == 2, "\(args): \(r.stderr)")
            #expect(r.stderr.contains("brahma secret load"), "\(args): \(r.stderr)")
        }
        // `inbox show` refuses: it prints the ask in full or not at all.
        let show = try h.run(["inbox", "show", "acme", "A-1"])
        #expect(show.status != 0 && show.stdout.isEmpty && show.stderr.contains("brahma secret load"), "\(show)")
    }

    /// SVC-10: what to do about a restore that has not finished is the engine's own words: only the name and the path are held.
    @Test func anUnfinishedRestoreIsSaidWhileASecretCantBeRead() throws {
        let h = try CLIGateHome()
        try h.storeUnreadableSecret()
        let paths = ownerPaths(h.owner.url)
        var service = BackupService(paths: paths, writer: h.store.writer)
        let snapshot = try service.snapshot(reason: .manual)
        try h.store.close()
        service.searchRebuild = { _ in throw RestoreError.failed("stub") }
        #expect(throws: RestoreError.self) { _ = try service.restore(try service.planRestore(snapshot: snapshot)) }
        for args in [["status"], ["resume"], ["backup", "now"], ["stop"]] {
            let r = try h.run(args), said = args == ["resume"] ? r.stderr : r.stdout
            #expect((r.status == 0) == (args != ["resume"]), "\(args): \(r)")
            #expect(said.contains("has not finished. ") && said.contains("run this before you resume: brahma restore (held)"), "\(args): \(r)")
            #expect(!said.contains(snapshot.lastPathComponent), "\(args): \(r)")
        }
    }

    /// Final cross-lane review, low 2: `inbox list` prints the internal approver's note of an ask that carries taint with the
    /// engine's words saying it was written after reading outside content, within the same line.
    @Test func inboxListMarksAnApproversNoteOnATaintedAsk() throws {
        let h = try CLIGateHome()
        let a = try h.store.propose(companyId: h.company.id, by: .agent(h.agent.id), kind: .other, risk: .high, category: "general",
                                    title: "plain", summary: "plain")
        try h.sql("UPDATE ask SET status = 'pendingOwner', internalApproverId = ?, internalNote = 'looks fine' WHERE id = ?", [h.agent.id, a.id])
        let clean = try h.run(["inbox", "list", "acme"])
        #expect(clean.status == 0 && clean.stdout.contains("\n    approver @ceo: looks fine\n"), "\(clean)")
        try h.sql("UPDATE ask SET taintedOrigin = 1 WHERE id = ?", [a.id])
        let tainted = try h.run(["inbox", "list", "acme"])
        #expect(tainted.status == 0 && tainted.stdout.contains("\n    approver @ceo (written after reading outside content): looks fine\n"),
                "\(tainted)")
        #expect(tainted.stdout.split(separator: "\n").count == clean.stdout.split(separator: "\n").count)
    }

    // MARK: JSON

    /// A captured turn holding `texts`, one assistant record each.
    private func capture(_ h: CLIGateHome, _ texts: [String]) throws {
        let source = TranscriptSource(configDir: h.owner.url.appending(path: "claude", directoryHint: .isDirectory))
        let capture = TranscriptCapture(paths: ownerPaths(h.owner.url), source: source, compressor: .gzip)
        let sid = UUID().uuidString
        let file = source.projectsDir.appending(path: "-ws/\(sid).jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        let lines = try texts.map { text in
            let shown = String(decoding: try encoder.encode(text), as: UTF8.self)
            return #"{"type":"assistant","n":12345678901234567,"message":{"role":"assistant","content":[{"type":"text","text":\#(shown)}]}}"#
        }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        let turn = try h.store.startTurn(agentId: h.agent.id, now: Date(timeIntervalSince1970: 1_781_107_200))
        guard case .captured = capture.capture(turn: turn, sessionId: sid, store: h.store) else { throw CocoaError(.fileReadUnknown) }
    }

    private func jsonLines(_ text: String) -> [Substring] { text.split(separator: "\n").filter { !$0.hasPrefix("==") } }

    /// `transcript --raw`: each line stays valid JSON and keeps its other bytes; the readable form cuts only after the gate.
    @Test func transcriptJSONAndReadable() throws {
        let h = try CLIGateHome()
        let value = CLIGateHome.value
        // The readable form cuts a text at 300 characters: here in the middle of the value.
        let texts = ["say \(value) \"quoted\" end", String(repeating: "x", count: 288) + " " + value, "plain / text"]
        try capture(h, texts)
        let rawBefore = try h.run(["transcript", "acme", "@ceo", "--raw"]), readable = try h.run(["transcript", "acme", "@ceo"])
        #expect(rawBefore.stdout.contains(value) && readable.stdout.contains(value.prefix(8)), "\(readable)")
        try h.storeSecret()
        let raw = try h.run(["transcript", "acme", "@ceo", "--raw"])
        #expect(raw.status == 0)
        #expect(raw.stdout == rawBefore.stdout.replacingOccurrences(of: value, with: CLIGateHome.marker))
        for line in jsonLines(raw.stdout) { #expect(throws: Never.self) { try JSONSerialization.jsonObject(with: Data(line.utf8)) } }
        let shown = try h.run(["transcript", "acme", "@ceo"])
        #expect(shown.status == 0 && !shown.stdout.contains(value.prefix(8)) && shown.stdout.contains("plain / text"), "\(shown.stdout)")
    }

    @Test func transcriptEncodedAndUnreadable() throws {
        let h = try CLIGateHome()
        let encoded = EncodedSecretGateTests.percentAll(CLIGateHome.value)
        try capture(h, ["say \(encoded) end", "plain"])
        try h.storeSecret()
        for extra in [[], ["--raw"]] {
            let r = try h.run(["transcript", "acme", "@ceo"] + extra)
            #expect(r.status == 0 && !r.stdout.contains(encoded) && r.stdout.contains("[redacted API_KEY]") && r.stdout.contains("plain"), "\(r.stdout)")
            if !extra.isEmpty { for line in jsonLines(r.stdout) { #expect(throws: Never.self) { try JSONSerialization.jsonObject(with: Data(line.utf8)) } } }
        }
        try h.storeUnreadableSecret()
        let held = try h.run(["transcript", "acme", "@ceo", "--raw"])
        #expect(held.status == 0 && jsonLines(held.stdout).allSatisfy { $0 == "\"(held)\"" } && !jsonLines(held.stdout).isEmpty, "\(held.stdout)")
        #expect(held.stderr.contains("company text is held"))
        let readable = try h.run(["transcript", "acme", "@ceo"])
        #expect(readable.status == 0 && !readable.stdout.contains("plain") && readable.stdout.contains("(held)"), "\(readable.stdout)")
    }

    // MARK: Text the engine cut before the CLI has it

    /// A digest's blocked reason is cut at 80 characters and escaped as Markdown, a merge's detail at 200: no piece is printed.
    @Test func cutValuesAreWithheld() throws {
        let value = "quokka_marmalade_7741_tail"
        let h = try CLIGateHome()
        let i = try h.item("plain")
        try h.sql("UPDATE workItem SET status = 'blocked', blockedReason = ? WHERE id = ?", [String(repeating: "r", count: 60) + " " + value, i.id])
        try h.sql("""
            INSERT INTO mergeRequest (id, companyId, itemId, number, status, headCommit, detail, enqueuedAt) VALUES ('m-1', ?, ?, 1, 'failed', 'abcdef1234', ?, ?)
            """, [h.company.id, i.id, String(repeating: "d", count: 180) + " " + value, Date()])
        let digest = ["digest", "acme", "--preview"], merge = ["merge", "list", "acme"]
        #expect(try h.run(digest).stdout.contains("quokka\\_marmalade"))
        #expect(try h.run(merge).stdout.contains("quokka_marmalade"))
        try h.storeSecret(value)
        for args in [digest, merge] {
            let r = try h.run(args)
            #expect(r.status == 0 && !r.stdout.contains("quokka"), "\(args): \(r.stdout)")
            #expect(r.stdout.contains("[redacted"), "\(args): \(r.stdout)")
        }
    }

    /// A handbook page is redacted whole, so a value that spans its lines goes too.
    @Test func handbookValueAcrossLines() throws {
        let h = try CLIGateHome()
        _ = try h.store.kbWrite(companyId: h.company.id, by: .owner, path: "ops/keys", body: "# Keys\n\nintro\nfirst-half-of-it\nsecond-half-of-it\nend\n",
                                knownValues: [])
        let before = try h.run(["kb", "acme", "show", "ops/keys"])
        #expect(before.status == 0 && before.stdout.contains("second-half-of-it"), "\(before)")
        try h.storeSecret("first-half-of-it\nsecond-half-of-it")
        let r = try h.run(["kb", "acme", "show", "ops/keys"])
        #expect(r.status == 0 && !r.stdout.contains("first-half-of-it") && !r.stdout.contains("second-half-of-it"), "\(r.stdout)")
        #expect(r.stdout.contains("intro") && r.stdout.contains("end"), "\(r.stdout)")
    }

    /// The gate `results` uses is the same one: a title holding a stored value is withheld, as before.
    @Test func resultsSharesTheGate() throws {
        let h = try CLIGateHome()
        let i = try h.item("plain")
        try h.sql("UPDATE workItem SET title = ?, status = 'done', doneAt = ? WHERE id = ?", ["Ship \(CLIGateHome.value) end", Date(), i.id])
        try h.storeSecret()
        for args in [["results", "acme"], ["results", "acme", "--json"]] {
            let r = try h.run(args)
            #expect(r.status == 0 && !r.stdout.contains(CLIGateHome.value) && r.stdout.contains("(withheld)"), "\(r.stdout)")
        }
    }

    /// A search snippet is a piece of a longer text: a value cut at its ends is withheld with the value itself.
    @Test func memorySnippetCutsAValue() throws {
        let h = try CLIGateHome()
        let value = (0..<30).map { "piece\($0)" }.joined(separator: "-")
        _ = try h.store.remember(companyId: h.company.id, by: h.agent.id, fact: "osprey queue \(value) end", scope: .company, knownValues: [])
        #expect(try h.run(["memory", "acme", "search", "osprey"]).stdout.contains("piece3-piece4"))
        try h.storeSecret(value)
        let r = try h.run(["memory", "acme", "search", "osprey"])
        #expect(r.status == 0 && r.stdout.contains("osprey queue"), "\(r.stdout)\(r.stderr)")
        #expect(!r.stdout.contains("piece3-piece4"), "\(r.stdout)")
    }

    /// `measure`: the company name and the landings' commit subjects, in both forms; the JSON stays the report's.
    @Test func measureJSON() throws {
        let h = try CLIGateHome()
        let value = CLIGateHome.value
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", h.company.workspacePath, "-c", "user.name=Someone", "-c", "user.email=someone@example.com",
                         "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-qm", "outside \(value) end"]
        git.environment = ["PATH": "/usr/bin:/bin", "HOME": h.owner.url.path, "GIT_CONFIG_NOSYSTEM": "1"]
        try git.run(); TestReap.wait(git, limit: TestReap.runLimit)
        try #require(git.terminationStatus == 0)
        try h.sql("UPDATE company SET name = ? WHERE id = ?", ["Acme \(value)", h.company.id])
        let landings = [["measure", "acme", "--verify-landings"], ["measure", "acme", "--verify-landings", "--format", "json"]]
        let before = try landings.map { try h.run($0) }
        try h.storeSecret()
        for (args, plain) in zip(landings, before) {
            let r = try h.run(args)
            #expect(plain.stdout.contains(value) && r.status == plain.status, "\(r.stderr)")
            #expect(r.stdout == plain.stdout.replacingOccurrences(of: value, with: CLIGateHome.marker), "\(r.stdout)")
        }
        let report = try h.run(["measure", "acme", "--format", "json"])
        #expect(try MeasureReport.decode(json: Data(report.stdout.utf8)).company == "Acme \(CLIGateHome.marker)")
        #expect(!(try h.run(["measure", "acme"])).stdout.contains(value))
    }

    // MARK: Names, settings and engine-written lines

    /// A value in a handle, a company's name, a setting or a line the engine composed: the same rule.
    @Test func namesSettingsAndReasons() throws {
        let h = try CLIGateHome()
        let value = CLIGateHome.value
        try h.sql("UPDATE company SET name = ? WHERE id = ?", ["Acme \(value)", h.company.id])
        try h.sql("UPDATE agent SET name = ?, team = ? WHERE id = ?", [value, "team \(value)", h.agent.id])
        try h.sql("INSERT INTO engineHold (id, reason, detail, since) VALUES (1, 'cli', ?, ?)", ["detail \(value) end", Date()])
        try h.store.setHotPaths(["src/\(value)/**"])
        try h.store.setAutoMergePaths(["docs/\(value)"])
        try h.sql("INSERT INTO restoreEpoch (id, companyId, listed, source, createdAt) VALUES ('e-1', ?, 0, ?, ?), ('e-2', ?, 0, 'plain', ?)",
                  [h.company.id, "from \(value) end", Date(), h.company.id, Date()])
        let router = MessageRouter(store: h.store)
        let sent = try router.sendDM(companyId: h.company.id, from: .owner, to: "@" + value, text: "findme")
        try h.sql("UPDATE message SET senderId = ? WHERE id = ?", [h.agent.id, sent.id])
        let commands = [["why", "acme"], ["org", "acme"], ["status"], ["company", "list"], ["network", "acme"], ["settings", "hot-paths"],
                        ["settings", "auto-merge-paths"], ["vouch", "restore", "acme"], ["search", "acme", "findme"],
                        ["replay", "acme", "@" + value], ["issues", "acme"], ["presets", "acme"]]
        let before = try commands.map { try h.run($0) }
        try h.storeSecret()
        for (args, plain) in zip(commands, before) {
            #expect(plain.stdout.contains(value), "\(args): \(plain)")
            let r = try h.run(args)
            #expect(r.status == plain.status && r.stdout == plain.stdout.replacingOccurrences(of: value, with: CLIGateHome.marker), "\(args): \(r)")
        }
        try h.storeUnreadableSecret()
        for args in commands {
            let r = try h.run(args)
            #expect(!r.stdout.contains(value) && r.stdout.contains("(held)"), "\(args): \(r)")
        }
    }

    /// The commands that had a gate of their own (`Store.redactedForDisplay`) use this one: the value's marker, only the span of
    /// an encoded value, and `(held)` while a secret can't be read.
    @Test func handbookMemoryAndLibrary() throws {
        let h = try CLIGateHome()
        let value = CLIGateHome.value, encoded = EncodedSecretGateTests.percentAll(value)
        _ = try h.store.kbWrite(companyId: h.company.id, by: .owner, path: "ops/keys", body: "# Keys\n\nraw \(value) end\ncoded \(encoded) end\n", knownValues: [])
        _ = try h.store.remember(companyId: h.company.id, by: h.agent.id, fact: "osprey \(value) end", scope: .company, knownValues: [])
        let file = h.owner.url.appending(path: "notes-\(value).md")
        try Data("plain".utf8).write(to: file)
        let added = try h.run(["resource", "acme", "add", file.path])
        #expect(added.status == 0 && added.stdout.contains(value), "\(added)")
        let commands = [["kb", "acme", "show", "ops/keys"], ["memory", "acme", "list"], ["resource", "acme", "list"]]
        let before = try commands.map { try h.run($0) }
        try h.storeSecret()
        for (args, plain) in zip(commands, before) {
            #expect(plain.stdout.contains(value), "\(args): \(plain)")
            let r = try h.run(args)
            #expect(r.status == 0 && r.stdout == plain.stdout.replacingOccurrences(of: value, with: CLIGateHome.marker)
                .replacingOccurrences(of: encoded, with: "[redacted API_KEY]"), "\(args): \(r)")
        }
        try h.storeUnreadableSecret()
        for args in commands {
            let r = try h.run(args)
            #expect(r.status == 0 && !r.stdout.contains(value) && !r.stdout.contains(encoded) && r.stdout.contains("(held)"), "\(args): \(r)")
            #expect(r.stderr.components(separatedBy: "company text is held").count == 2, "\(args): \(r)")
        }
    }

    // MARK: Two companies

    /// A value stored in one company stands in an older text of another: replaced there too, and one company's unreadable secret
    /// holds the other's text.
    @Test func everyCompanysValuesAreGated() throws {
        let h = try CLIGateHome()
        let value = CLIGateHome.value
        try h.seedWork(value); try h.seedRest(value)
        _ = try h.store.kbWrite(companyId: h.company.id, by: .owner, path: "ops/keys", body: "# Keys\n\nraw \(value) end\n", knownValues: [])
        _ = try h.store.remember(companyId: h.company.id, by: h.agent.id, fact: "osprey \(value) end", scope: .company, knownValues: [])
        let file = h.owner.url.appending(path: "notes-\(value).md")
        try Data("plain".utf8).write(to: file)
        #expect(try h.run(["resource", "acme", "add", file.path]).status == 0)
        let beta = try h.store.createCompany(name: "Beta", goal: "g", workspacesRoot: ownerPaths(h.owner.url).workspaces)
        let commands = CLIGateHome.work + CLIGateHome.rest
            + [["kb", "acme", "show", "ops/keys"], ["memory", "acme", "list"], ["memory", "acme", "search", "osprey"], ["resource", "acme", "list"]]
        for args in commands { #expect(try h.run(args).stdout.contains(value), "\(args)") }
        try h.store.setSecret(companyId: beta.id, name: "BETA_KEY", value: value, isTest: false, vault: FileVault(home: ownerPaths(h.owner.url).home))
        for args in commands {
            let r = try h.run(args)
            #expect(r.status == 0 && !r.stdout.contains(value) && (r.stdout.contains("BETA_KEY]") || r.stdout.contains("withheld")), "\(args): \(r)")
        }
        try h.db.write { _ = try h.store.upsertSecretMeta($0, companyId: beta.id, name: "LOST_KEY", isTest: false, now: Date()) }
        for args in commands {
            let r = try h.run(args)
            #expect(!r.stdout.contains(value) && r.stdout.contains("(held)"), "\(args): \(r)")
        }
    }

    /// The lines owner commands write around a company's name and slug.
    @Test func companyNamesInConfirmations() throws {
        let h = try CLIGateHome()
        let value = CLIGateHome.value
        try h.sql("UPDATE company SET name = ?, slug = ? WHERE id = ?", ["Acme \(value)", value, h.company.id])
        let commands = [["company", "pause", value], ["company", "trust-import", value], ["vouch", "restore", value], ["vouch", "taint-hold", value],
                        ["hosting", "set", value, "--provider", "vercel", "--project", value], ["issues", value, "trust", "someone"],
                        ["issues", value, "untrust", "someone"], ["company", "resume", value]]
        let before = try commands.map { try h.run($0) }
        try h.storeSecret()
        for (args, plain) in zip(commands, before) {
            #expect(plain.status == 0 && plain.stdout.contains(value), "\(args): \(plain)")
            let r = try h.run(args)
            #expect(r.status == 0 && r.stdout == plain.stdout.replacingOccurrences(of: value, with: CLIGateHome.marker), "\(args): \(r)")
        }
        try h.storeUnreadableSecret()
        for args in commands {
            let r = try h.run(args)
            #expect(!r.stdout.contains(value) && r.stdout.contains("(held)"), "\(args): \(r)")
        }
    }
}
