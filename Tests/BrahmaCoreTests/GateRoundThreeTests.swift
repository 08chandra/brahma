import Foundation
import GRDB
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O gate fix round 3: texts that were cut before any gate saw them (a check's output, the diffs a reviewer reads), and the
/// file scrub.
@Suite(.scratch) struct GateRoundThreeTests {
    typealias F = EncodedSecretGateTests
    static let value = F.value
    static let percent = F.percentAll(value)
    static let coder = "\u{1F469}\u{200D}\u{1F4BB}"   // one character, 11 bytes

    /// Whether `text` holds neither the value nor eight or more characters of it, as written or as `percent`.
    static func noPart(_ text: String) -> Bool {
        func parts(_ s: String, _ n: Int) -> [String] { (0...(s.count - n)).map { String(s.dropFirst($0).prefix(n)) } }
        return EncodedReaderPathTests.clean(text) && !parts(value, 6).contains { text.contains($0) } && !parts(percent, 18).contains { text.contains($0) }
            && !parts(F.jsonU(value), 36).contains { text.contains($0) }
    }

    /// Outputs whose last 4,000 characters, or whose last 16,000 bytes, begin inside a value.
    static let outputs: [(name: String, text: String)] = [
        ("raw", "head \(value) " + String(repeating: "z", count: 3990) + "\n"),
        ("percent", "head \(percent) " + String(repeating: "z", count: 3975) + "\n"),
        ("jsonU", "head \(F.jsonU(value)) " + String(repeating: "z", count: 3930) + "\n"),
        // The runner keeps 16,000 bytes, here fewer than 4,000 characters: 11 of the value's 16 bytes, 31 of its 48 as escapes.
        ("capture-raw", "head " + value + "zzzzz" + String(repeating: coder, count: 1453) + "\n"),
        ("capture-percent", "head " + percent + "zzzzzzz" + String(repeating: coder, count: 1451) + "\n"),
    ]

    /// What a real run that prints `text` and fails ends with.
    static func outcome(_ text: String) async throws -> CheckOutcome {
        let dir = try tempDir()
        try Data(text.utf8).write(to: dir.appending(path: "out.txt"))
        return await ProcessCheckRunner().run(command: "cat out.txt; exit 3", workingDirectory: dir, timeout: 60,
                                              outputURL: dir.appending(path: "log"), environment: ["PATH": "/usr/bin:/bin"])
    }

    static func fixture() throws -> MergeFixture {
        let m = try MergeFixture()
        try load(m)
        return m
    }

    static func load(_ m: MergeFixture) throws {
        try m.store.setSecret(companyId: m.company.id, name: "PAY_TOKEN", value: value, isTest: false, vault: m.vault)
        _ = try m.store.reloadRedactorIfNeeded(vault: m.vault)
    }

    static func failedRun(_ m: MergeFixture, _ i: WorkItem) throws -> VerificationRun? {
        try m.store.writer.read { try VerificationRun.filter(Column("itemId") == i.id && Column("status") == "failed").fetchOne($0) }
    }

    static func checkTail(_ name: String, _ tail: String?) {
        guard let tail else { Issue.record("\(name): no tail"); return }
        #expect(noPart(tail), "\(name): \(tail.prefix(80))")
        #expect(tail.count <= 4000 && tail.count > 1400, "\(name): \(tail.count)")
        #expect(tail.hasSuffix("zzz\n") || tail.hasSuffix(coder + "\n"), "\(name): \(tail.suffix(20))")
    }

    // MARK: 3. Check output

    @Test func aVerificationsOutputIsGatedBeforeItIsCut() async throws {
        for (name, text) in Self.outputs {
            let m = try Self.fixture(), outcome = try await Self.outcome(text)
            #expect(outcome.exitCode == 3 && outcome.tail.count <= 4000)
            m.world.checks.enqueue(outcome, outcome)
            let i = try m.item()
            try m.claimAndSubmit(i)
            try await m.cycle()
            Self.checkTail(name, try Self.failedRun(m, i)?.outputTail)
        }
    }

    @Test func aMergeChecksOutputIsGatedBeforeItIsCut() async throws {
        for (name, text) in Self.outputs {
            let m = try MergeFixture(), outcome = try await Self.outcome(text)
            // The branch is not level with main, so the queue checks the candidate itself.
            let i = try await m.approved()
            try m.write("other.txt", "x", in: m.root)
            try GitFixture.plainGit(["add", "-A"], in: m.root); try GitFixture.plainGit(["commit", "-q", "-m", "other"], in: m.root)
            try m.store.recordMainCommit(companyId: m.company.id, commit: try GitFixture.plainGit(["rev-parse", "refs/heads/main"], in: m.root))
            try Self.load(m)
            m.world.checks.onRun { _ in outcome }
            let queue = MergeQueue(store: m.store, paths: m.world.paths, checks: m.world.checks, knownValues: { _ in [] }, clock: { m.now })
            _ = await queue.runNextBatch(company: try #require(try m.store.company(id: m.company.id)))
            let request = try #require(try m.store.latestMergeRequest(itemId: i.id))
            let runs = try m.store.mergeRuns(requestId: request.id)
            #expect(!runs.isEmpty, "\(name)")
            for run in runs { Self.checkTail(name, run.outputTail) }
            Self.checkTail(name, request.outputTail)
        }
    }

    @Test func aSmokeChecksOutputIsGatedBeforeItIsCut() async throws {
        for (name, text) in Self.outputs {
            let fx = try MainSmokeTests.Fx()
            try fx.store.setSecret(companyId: fx.company.id, name: "PAY_TOKEN", value: Self.value, isTest: false, vault: fx.vault)
            _ = try fx.store.reloadRedactorIfNeeded(vault: fx.vault)
            try fx.setSmoke("cat out.txt; exit 3")
            try fx.merge(["out.txt": text])
            try await fx.w.cycle()
            Self.checkTail(name, try fx.runs().first?.outputTail)
        }
    }

    /// The provider probe's fallback, a run's capture when its output file can't be read: it may begin inside the pinned token.
    @Test func theProbesFallbackLosesTheEndOfAValueAtItsStart() async throws {
        for (name, text) in Self.outputs {
            let outcome = try await Self.outcome(text)
            let out = ProviderProbe.gated(outcome.captured, token: Self.value, redactor: EncodedReaderPathTests.redactor([]), cutAtStart: outcome.cutAtStart)
            #expect(Self.noPart(out) && out.contains("[redacted "), "\(name): \(out.prefix(80))")
            #expect(outcome.cutAtStart == name.hasPrefix("capture"), "\(name)")
        }
        // An ordinary start is kept.
        let plain = "4B%39 of it\nnext"
        #expect(EncodedReaderPathTests.redactor().applyForReader(plain, cutAtStart: true, cutAtEnd: false) == plain)
    }

    // MARK: 4. Diffs

    /// Files whose removal or change puts the value in a diff: on a removed line, and where the diff's own limit cuts it.
    static func files(limit: Int) -> [(name: String, text: String)] {
        [("raw", "let key = \"\(value)\"\n"), ("percent", "key=\(percent)\n"),
         ("cut-raw", String(repeating: "y", count: limit) + value + "\n"), ("cut-percent", String(repeating: "y", count: limit - 20) + percent + "\n")]
    }

    func commit(_ m: MergeFixture, _ files: [String: String]) throws {
        for (path, text) in files { try m.write(path, text, in: m.root) }
        try GitFixture.plainGit(["add", "-A"], in: m.root)
        try GitFixture.plainGit(["commit", "-q", "-m", "base"], in: m.root)
        try m.store.recordMainCommit(companyId: m.company.id, commit: try GitFixture.plainGit(["rev-parse", "refs/heads/main"], in: m.root))
    }

    /// Characters of a removed file's patch before its first line's text.
    static func header(_ path: String) -> Int {
        "diff --git a/\(path) b/\(path)\ndeleted file mode 100644\nindex 1234567..0000000\n--- a/\(path)\n+++ /dev/null\n@@ -1 +0,0 @@\n-".count
    }

    @Test func aReviewersDiffIsGated() async throws {
        for (name, text) in Self.files(limit: 40_000 - Self.header("src/cfg.txt") - 11) {
            let m = try MergeFixture()
            try commit(m, ["src/cfg.txt": text])
            let i = try m.item()
            _ = try m.tools(m.eng).call(name: "claim_lease", arguments: ["key": .string(i.key)]).text
            try FileManager.default.removeItem(at: m.ws.worktreePath(key: i.key).appending(path: "src/cfg.txt"))
            _ = try m.tools(m.eng).call(name: "submit_for_review", arguments: ["key": .string(i.key), "summary": .string("no more key in the source")]).text
            try await m.cycle()
            let verified = try m.fresh(i)
            let base = try #require(try m.ws.head(of: GitWorkspace.mainRef)), head = try #require(verified.verifiedCommit)
            let raw = try m.ws.diff(base: base, head: head)
            #expect(!Self.noPart(raw.text), "\(name): the case shows nothing")
            #expect(raw.truncated == name.hasPrefix("cut"), "\(name)")
            try Self.load(m)
            let review = try #require(try Orchestrator.prepareReview(store: m.store, agent: m.rev, company: m.company))
            #expect(Self.noPart(review.digest.text) && review.digest.text.contains("[redacted PAY_TOKEN]"), "\(name)")
            #expect(review.digest.text.contains("[diff truncated]") == raw.truncated, "\(name)")
            // The same change, sampled for an audit.
            try m.exec("INSERT INTO reviewAudit (itemId, companyId, sampledActive, authorId, baseCommit, mergedCommit, auditorId) VALUES (?, ?, 1, ?, ?, ?, ?)",
                       [i.id, m.company.id, m.eng.id, base, head, m.rev.id])
            let audit = try #require(try Orchestrator.prepareAudit(store: m.store, agent: m.rev, company: m.company))
            #expect(Self.noPart(audit.digest.text) && audit.digest.text.contains("[redacted PAY_TOKEN]"), "\(name)")
        }
    }

    @Test func aConflictBriefIsGated() async throws {
        let m = try MergeFixture()
        try commit(m, ["src/work.txt": "key=\(Self.value)\nother=\(Self.percent)\n"])
        let a = try await m.verified("a"), b = try await m.verified("b", by: m.eng2)
        try m.approve(a); try m.approve(b, flags: true)
        try Self.load(m)
        for _ in 0..<6 { try await m.cycle() }
        #expect(try m.fresh(a).status == .done && m.fresh(b).status == .inProgress)
        let dir = m.root.appending(path: ".brahma/conflicts", directoryHint: .isDirectory)
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0.hasPrefix("\(b.key)-") })
        let brief = try String(contentsOf: dir.appending(path: name), encoding: .utf8)
        #expect(Self.noPart(brief) && brief.contains("    | -key=[redacted PAY_TOKEN]"), "\(brief)")
    }

    // MARK: 6. The file scrub

    static func scrubbed(_ text: String, _ r: Redactor, times: Int = 1) throws -> String {
        let file = try tempDir().appending(path: "run.log")
        try Data(text.utf8).write(to: file)
        for _ in 0..<times { try r.scrubFile(file) }
        return String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }

    /// A value that its own marker spells is redacted once, however often the file is scrubbed.
    @Test func scrubbingAFileAgainChangesNothing() throws {
        for value in ["PAY_TOKEN", "redacted", "[redacted"] {
            let r = EncodedReaderPathTests.redactor([("PAY_TOKEN", value)])
            let text = "a \(value) b\nc \(value)\n"
            let once = try Self.scrubbed(text, r)
            #expect(once == "a [redacted PAY_TOKEN] b\nc [redacted PAY_TOKEN]\n", "\(once)")
            #expect(try Self.scrubbed(text, r, times: 4) == once, "\(value)")
        }
    }

    /// A short value is a whole token in a file as it is in a text.
    @Test func aFileKeepsWordsThatHoldAShortValue() throws {
        Redactor.protectShortValues(["qz4711w"])
        let r = EncodedReaderPathTests.redactor([("PIN", "qz4711w")])
        for text in ["pin qz4711w, not qz4711w0 or xqz4711w\n", "qz4711w", "\u{e9}qz4711w qz4711w\u{e9} (qz4711w)"] {
            #expect(try Self.scrubbed(text, r) == r.applyForReader(text), "\(text)")
        }
        #expect(try Self.scrubbed("id qz4711w0\n", r) == "id qz4711w0\n")
    }

    /// A log that stopped at its size limit may end in the start of a value.
    @Test func aCutLogLosesTheStartOfAValue() throws {
        let r = EncodedReaderPathTests.redactor()
        for part in [String(Self.value.prefix(11)), String(Self.percent.prefix(31))] {
            let out = try Self.scrubbed("ok\nkey \(part)\n[output truncated]\n", r)
            #expect(out == "ok\nkey [redacted PAY_TOKEN]\n[output truncated]\n", "\(out)")
        }
        #expect(try Self.scrubbed("ok\nkey\n[output truncated]\n", r) == "ok\nkey\n[output truncated]\n")
    }
}
