import Foundation
import GRDB

/// Plan X6a Task 6 (spec §10 row 2 (3)): `brahma measure <co> --verify-landings`. Walks `main`'s first-parent history back
/// to the company's first commit (the import, else the root) and classifies every commit:
/// - **verified**: a commit the merge queue landed: a candidate of a landed request (`candidates[landedIds]`, 4a fast-forwards
///   `main` through each) or the batch's `landCommit`, of a batch at a landed step with a passed run;
/// - **owner-accepted**: a `mainAcceptance` row with `actor = 'owner'` whose full commit id equals the commit (T5–T8 fix round
///   1, MUST 1; the engine's own re-affirmation is not an acceptance). Before that table existed only the activity text
///   recorded it, with a 7-hex short id: such a row (owner-written: no agent, no turn, the adopt/accept kind and text, from
///   before `linksSince`) counts as **owner-accepted (short id)** only when exactly one commit in the whole repository has that
///   prefix; a prefix that names two (it can be ground to collide) or none explains nothing;
///   an acceptance explains only the commit it names. `brahma merge adopt-main` names the tip it adopted, so the commits
///   below that tip which no batch landed stay unverified unless each was verified or accepted itself (X6a final review);
/// - **imported**: `company.importedCommit`, or the root commit of a company Brahma created;
/// - **unverified**: everything else (a commit made on `main` outside Brahma).
/// Restores that moved `main` back (`restoreEpoch`, `restoreMain`) are reported as history changes. Read-only.
public enum LandingAudit {
    /// The most first-parent commits one audit reads.
    public static let maxCommits = 50_000

    public struct Commit: Equatable, Sendable {
        public var sha: String
        public var isRoot: Bool
        public var subject: String
        public init(sha: String, isRoot: Bool, subject: String) { self.sha = sha; self.isRoot = isRoot; self.subject = subject }
    }

    /// What the store says about the company's `main`.
    public struct Records: Equatable, Sendable {
        public var verified: Set<String>
        /// Full commit ids the owner adopted or accepted (`mainAcceptance`).
        public var accepted: Set<String>
        /// Short ids (7 hex) from owner adopt/accept activity rows written before `mainAcceptance` existed.
        public var legacyShort: [String] = []
        /// The commits those short ids name, each the only commit in the repository with its prefix (`run` resolves them).
        public var legacyResolved: Set<String> = []
        public var imported: String?
        /// Commits restores moved `main` back to.
        public var restores: [String]
    }

    static func short(_ sha: String) -> String { String(sha.prefix(12)) }

    static func records(_ db: Database, companyId: String) throws -> Records {
        var verified: Set<String> = []
        let batches = try Row.fetchAll(db, sql: """
            SELECT b.landCommit, b.candidates, b.landedIds FROM mergeBatch b
            WHERE b.companyId = ? AND b.landCommit IS NOT NULL AND b.step IN ('landed', 'recorded', 'cleaned', 'done')
              AND EXISTS (SELECT 1 FROM mergeRun r WHERE r.companyId = b.companyId AND r.batchId = b.id AND r.status = 'passed')
            """, arguments: [companyId])
        for b in batches {
            let candidates = try LandingMetrics.decode([String: String].self, b["candidates"])
            for id in try LandingMetrics.decode([String].self, b["landedIds"]) { if let c = candidates[id] { verified.insert(c) } }
            if let land: String = b["landCommit"] { verified.insert(land) }
        }
        let accepted = Set(try String.fetchAll(db, sql: """
            SELECT "commit" FROM mainAcceptance WHERE companyId = ? AND actor = 'owner'
            """, arguments: [companyId]))
        // Owner-written activity only (no agent, no turn, the kind each writer uses), and only from before the table existed.
        let since = try String.fetchOne(db, sql: "SELECT value FROM measureMeta WHERE key = 'linksSince'").flatMap(Double.init)
            .map { Date(timeIntervalSince1970: $0) } ?? .distantPast
        var legacy: [String] = []
        let texts = try String.fetchAll(db, sql: """
            SELECT text FROM activityEvent WHERE companyId = ? AND agentId IS NULL AND turnId IS NULL AND createdAt < ?
              AND ((kind = 'merge' AND text LIKE 'main adopted at % by the owner')
                OR (kind = 'work' AND text LIKE 'the owner accepted % into main at %')) ORDER BY id
            """, arguments: [companyId, since])
        for text in texts {
            if text.range(of: "^main adopted at [0-9a-f]{7} by the owner$", options: .regularExpression) != nil,
               let sha = PathBytes.dropping(text, prefix: "main adopted at ") {
                legacy.append(String(sha.prefix(7)))
            } else if let r = text.range(of: " into main at [0-9a-f]{7}( \\(.*\\))?$", options: .regularExpression),
                      text.hasPrefix("the owner accepted "), let sha = PathBytes.dropping(text[r], prefix: " into main at ") {
                legacy.append(String(sha.prefix(7)))
            }
        }
        let imported = try String.fetchOne(db, sql: "SELECT importedCommit FROM company WHERE id = ?", arguments: [companyId])
        let restores = try String.fetchAll(db, sql: """
            SELECT mainCommit FROM restoreEpoch WHERE companyId = ? AND mainCommit IS NOT NULL
            UNION SELECT mainCommit FROM restoreMain WHERE companyId = ? AND mainCommit IS NOT NULL
            """, arguments: [companyId, companyId])
        return Records(verified: verified, accepted: accepted, legacyShort: Array(Set(legacy)).sorted(), imported: imported,
                       restores: restores.sorted())
    }

    /// Classifies `commits` (newest first, first parents), stopping after the imported commit.
    public static func classify(_ commits: [Commit], records: Records, truncatedAt: Int? = nil) -> LandingAuditResult {
        var result = LandingAuditResult(commits: 0, verified: 0, ownerAccepted: [], ownerAcceptedShortId: [], imported: [], unverified: [],
                                        historyChanged: records.restores.map(short), truncatedAt: truncatedAt)
        for commit in commits {
            result.commits += 1
            if records.verified.contains(commit.sha) {
                result.verified += 1
            } else if records.accepted.contains(commit.sha) {
                result.ownerAccepted.append(short(commit.sha))
            } else if records.legacyResolved.contains(commit.sha) {
                result.ownerAcceptedShortId.append(short(commit.sha))
            } else if commit.sha == records.imported || (records.imported == nil && commit.isRoot) {
                result.imported.append(short(commit.sha))
            } else {
                result.unverified.append("\(short(commit.sha)) \(Measure.flat(commit.subject, max: 100))")
            }
            if commit.sha == records.imported { break }
        }
        return result
    }

    /// The audit of the company's own workspace repository (`Measure.repositoryRoot`: an absolute path with a real `.git`).
    public static func run(store: Store, companyId: String) throws -> LandingAuditResult {
        guard let company = try store.company(id: companyId) else { throw MeasureError.notFound("no such company") }
        guard let root = Measure.repositoryRoot(company.workspacePath) else {
            throw MeasureError.invalid("\(Store.flat(company.name, max: 100)) has no workspace repository to audit")
        }
        return try run(store: store, git: store.gitWorkspace(root: root, companyId: companyId), companyId: companyId)
    }

    /// Reads the records (one store read), then walks git (never inside the read: a refused repository writes an alert).
    /// Each pre-table short id names the one commit `matches` finds for it, or nothing when it finds none or several.
    static func resolveLegacy(_ records: inout Records, matches: (String) throws -> [String]) throws {
        records.legacyResolved = []
        for prefix in records.legacyShort {
            let found = try matches(prefix)
            if found.count == 1, let only = found.first { records.legacyResolved.insert(only) }
        }
    }

    /// The walk is bounded by commit count only, never by date: committer dates are whatever the committer wrote.
    public static func run(store: Store, git: GitWorkspace, companyId: String) throws -> LandingAuditResult {
        var records = try store.writer.read { db in try Self.records(db, companyId: companyId) }
        try resolveLegacy(&records) { try git.commitsMatching(prefix: $0) }
        let (commits, truncated) = try git.firstParentMain(max: maxCommits)
        return classify(commits, records: records, truncatedAt: truncated ? maxCommits : nil)
    }
}

public struct LandingAuditResult: Codable, Equatable, Sendable {
    public var commits: Int
    public var verified: Int
    public var ownerAccepted: [String]
    /// Accepted before `mainAcceptance` existed, matched by a short id that names exactly one commit in the repository.
    public var ownerAcceptedShortId: [String]
    public var imported: [String]
    /// `<sha12> <subject>` of each commit nothing explains.
    public var unverified: [String]
    public var historyChanged: [String]
    public var truncatedAt: Int?

    /// Every commit is verified, accepted or imported.
    public var passed: Bool { unverified.isEmpty }

    /// The CLI's exit status: 0 when every commit read is explained, 1 when any is unverified, 3 when the walk stopped at its
    /// bound with nothing unverified among the commits it read (older history was not checked).
    public var exitCode: Int32 { !passed ? 1 : truncatedAt != nil ? 3 : 0 }

    /// `landings verified: 100.0% (412/412); owner-accepted 2; imported 1`, then the unverified commits, restores and bound.
    public var summary: [String] {
        let judged = verified + unverified.count
        let rate = judged == 0 ? "none to verify (0/0)"
            : "\(MetricValue.fixed(Double(verified) / Double(judged) * 100, 1))% (\(verified)/\(judged))"
        let accepted = ownerAcceptedShortId.isEmpty ? "\(ownerAccepted.count)"
            : "\(ownerAccepted.count + ownerAcceptedShortId.count) (\(ownerAcceptedShortId.count) by short id)"
        var lines = ["landings verified: \(rate); owner-accepted \(accepted); imported \(imported.count)"]
        lines += unverified.map { "unverified: \($0)" }
        lines += historyChanged.map { "history changed by a restore: main moved back to \($0)" }
        if let truncatedAt { lines.append("stopped at \(truncatedAt) commits (the audit's bound); older history not read") }
        return lines
    }
}

extension GitWorkspace {
    /// `main`'s first-parent history, newest first, at most `max` commits (true when there were more), read through the
    /// workspace's hardened `GitCommand` with its output capped at the source.
    func firstParentMain(max: Int) throws -> (commits: [LandingAudit.Commit], truncated: Bool) {
        let args = ["log", "--first-parent", "--no-color", "--format=%H%x09%P%x09%s", "--max-count=\(max + 1)", Self.mainRef]
        let out = try main.runBounded(args, maxOutput: 64 << 20, timeout: 60)
        guard out.status == 0, !out.cut, !out.timedOut else {
            throw GitError.failed(command: "log --first-parent", status: out.status,
                                  stderr: out.cut ? "output over 64 MiB" : out.timedOut ? "over 60 s" : String(out.stderr.prefix(2000)))
        }
        var commits: [LandingAudit.Commit] = []
        for line in String(decoding: out.stdout, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            commits.append(LandingAudit.Commit(sha: String(parts[0]), isRoot: parts[1].isEmpty,
                                               subject: parts.count > 2 ? String(parts[2]) : ""))
        }
        let truncated = commits.count > max
        return (Array(commits.prefix(max)), truncated)
    }

    /// Every commit object in the repository whose id starts with `prefix` (hex, at least 4), through the hardened git with
    /// output capped. Other object types with the prefix are not commits and are left out. Throws when git fails: a candidate
    /// whose type could not be read must not leave the other one as the only match.
    func commitsMatching(prefix: String) throws -> [String] {
        guard prefix.range(of: "^[0-9a-f]{4,40}$", options: .regularExpression) != nil else { return [] }
        let out = try main.runBounded(["rev-parse", "--disambiguate=\(prefix)"], maxOutput: 1 << 20, timeout: 30)
        func check(_ out: BoundedGitOutput, _ command: String) throws {
            guard out.status == 0, !out.cut, !out.timedOut else {
                throw GitError.failed(command: command, status: out.status, stderr: out.cut || out.timedOut ? "bounded" : String(out.stderr.prefix(2000)))
            }
        }
        try check(out, "rev-parse --disambiguate")
        var commits: [String] = []
        for line in String(decoding: out.stdout, as: UTF8.self).split(separator: "\n") {
            let sha = String(line)
            guard sha.range(of: "^[0-9a-f]{40}([0-9a-f]{24})?$", options: .regularExpression) != nil else { continue }
            let type = try main.runBounded(["cat-file", "-t", sha], maxOutput: 64, timeout: 10)
            try check(type, "cat-file -t \(sha)")
            if type.text == "commit" { commits.append(sha) }
        }
        return commits
    }
}
