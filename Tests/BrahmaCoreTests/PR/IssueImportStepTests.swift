import Foundation
import Testing
import GRDB
@testable import BrahmaCore

/// The issue import step (Plan X8 Task 7): every `IssueImportStep.interval` per linked company, at most
/// `IssueImport.limits.perPoll` issues a poll (the oldest-updated first; the rest next time), the cursor moving to the last
/// `updated_at` processed through the engine-only setter (Ruling 24: it can change nothing but `cursor` and `lastPolled`);
/// a paused company, the owner's stop or no link means no GitHub call at all.
@Suite(.scratch, .serialized) struct IssueImportStepTests {
    typealias World = IssueImportTests.World
    static let t0 = IssueImportTests.t0

    static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    static func setStatus(_ store: Store, _ companyId: String, _ status: CompanyStatus) throws {
        try store.writer.write { db in try db.execute(sql: "UPDATE company SET status = ? WHERE id = ?", arguments: [status.rawValue, companyId]) }
    }

    static func issueRequests(_ w: World) -> [String] { w.github.requests.filter { $0.hasPrefix("GET /repos/acme/app/issues?") } }

    /// 60 issues with the label: the first poll imports the 50 updated earliest and stops; the next poll, after the interval,
    /// imports the other 10 from where the cursor stopped. Nothing is stretched to fit.
    @Test func capFiftyPerPoll() async throws {
        let w = try World()
        // Settled seconds (Ruling 47: more than `settleSeconds` before the poll), so the cursor carries the number.
        for n in 1...60 { w.issue(n, "Issue \(n)", body: "b\(n)", updatedAt: Self.t0.addingTimeInterval(Double(n) - 1000)) }
        await w.tick()
        let first = try w.imported()
        #expect(first.count == IssueImport.limits.perPoll, "\(first.count)")
        #expect(first.map(\.originId) == (1...50).map(String.init))
        var link = try #require(try w.store.issueLink(companyId: w.company.id, provider: .github))
        #expect(link.cursor == Self.iso(Self.t0.addingTimeInterval(-950)) + "#50", "\(link.cursor ?? "nil")")
        #expect(link.lastPolled == Self.t0)
        // Not due yet: no call.
        let calls = Self.issueRequests(w).count
        await w.tick(Self.t0.addingTimeInterval(1))
        #expect(Self.issueRequests(w).count == calls)
        await w.tick(Self.t0.addingTimeInterval(IssueImportStep.interval))
        #expect(try w.imported().count == 60)
        link = try #require(try w.store.issueLink(companyId: w.company.id, provider: .github))
        #expect(link.cursor == Self.iso(Self.t0.addingTimeInterval(-940)) + "#60")
        #expect(Self.issueRequests(w).count == calls + 1)
        #expect(Self.issueRequests(w).last?.contains("since=\(Self.iso(Self.t0.addingTimeInterval(-950)))") == true, "\(Self.issueRequests(w))")
    }

    /// The first poll carries no `since`; afterwards the cursor is the last `updated_at` processed and every later request
    /// carries it; a poll that imports nothing still records `lastPolled`; the owner's `target` and `label` never move.
    @Test func cursorAdvances() async throws {
        let w = try World()
        w.issue(1, "One", updatedAt: Self.t0.addingTimeInterval(-1000))
        w.issue(2, "Two", updatedAt: Self.t0.addingTimeInterval(-500))
        w.issue(9, "Not labelled", labels: [], updatedAt: Self.t0.addingTimeInterval(-10))
        await w.tick()
        let requests = Self.issueRequests(w)
        #expect(requests.count == 1 && requests[0].contains("labels=brahma") && requests[0].contains("state=open") && !requests[0].contains("since="), "\(requests)")
        #expect(try w.imported().map(\.originId) == ["1", "2"])
        var link = try #require(try w.store.issueLink(companyId: w.company.id, provider: .github))
        #expect(link.cursor == Self.iso(Self.t0.addingTimeInterval(-500)) + "#2" && link.lastPolled == Self.t0)
        #expect(link.target == "acme/app" && link.label == "brahma")
        // Nothing new: the cursor stays, the poll time moves.
        let t1 = Self.t0.addingTimeInterval(IssueImportStep.interval)
        await w.tick(t1)
        #expect(Self.issueRequests(w).last?.contains("since=\(Self.iso(Self.t0.addingTimeInterval(-500)))") == true, "\(Self.issueRequests(w))")
        link = try #require(try w.store.issueLink(companyId: w.company.id, provider: .github))
        #expect(link.cursor == Self.iso(Self.t0.addingTimeInterval(-500)) + "#2" && link.lastPolled == t1)
        // A new issue: imported, the cursor follows it.
        w.issue(3, "Three", updatedAt: Self.t0.addingTimeInterval(10))
        let t2 = t1.addingTimeInterval(IssueImportStep.interval + IssueImportStep.settleSeconds)
        await w.tick(t2)
        #expect(try w.imported().map(\.originId) == ["1", "2", "3"])
        link = try #require(try w.store.issueLink(companyId: w.company.id, provider: .github))
        #expect(link.cursor == Self.iso(Self.t0.addingTimeInterval(10)) + "#3" && link.lastPolled == t2)
        #expect(link.target == "acme/app" && link.label == "brahma")
        // GitHub down: nothing imported, the cursor stays, the step backs off and retries.
        w.github.setDown(true)
        w.issue(4, "Four", updatedAt: Self.t0.addingTimeInterval(20))
        let t3 = t2.addingTimeInterval(IssueImportStep.interval)
        await w.tick(t3)
        #expect(try w.imported().count == 3)
        link = try #require(try w.store.issueLink(companyId: w.company.id, provider: .github))
        #expect(link.cursor == Self.iso(Self.t0.addingTimeInterval(10)) + "#3" && link.lastPolled == t2)
        w.github.setDown(false)
        let calls = Self.issueRequests(w).count
        await w.tick(t3.addingTimeInterval(IssueImportStep.interval))
        #expect(Self.issueRequests(w).count == calls, "the back-off was not applied")
        await w.tick(t3.addingTimeInterval(IssueImportStep.firstBackoff))
        #expect(try w.imported().count == 4)
    }

    /// "Paused" (no X4 channel pause on this tree): the company not running, the owner's stop, or no issue link — no GitHub
    /// call, no write. Running and linked again: the poll resumes.
    @Test func pausedChannelDoesNotPoll() async throws {
        let w = try World()
        w.issue(1, "One")
        let company = w.company.id
        func expectHeld(_ why: String, at now: Date) async throws {
            let calls = w.github.requests.count
            await w.tick(now)
            #expect(w.github.requests.count == calls, "\(why): GitHub was called")
            #expect(try w.imported().isEmpty, "\(why): an item was created")
            #expect(try w.store.issueLink(companyId: company, provider: .github)?.lastPolled == nil, "\(why): the link was written")
        }
        try Self.setStatus(w.store, company, .paused)
        try await expectHeld("paused company", at: Self.t0)
        try Self.setStatus(w.store, company, .running)
        _ = try w.store.emergencyStop(note: nil, by: "owner", now: Self.t0)
        try await expectHeld("owner stop", at: Self.t0.addingTimeInterval(IssueImportStep.interval))
        _ = try w.store.resumeAfterStop(now: Self.t0)
        try w.store.clearIssueLink(companyId: company, provider: .github, by: .owner)
        let calls = w.github.requests.count
        await w.tick(Self.t0.addingTimeInterval(2 * IssueImportStep.interval))
        #expect(try w.github.requests.count == calls && w.imported().isEmpty, "unlinked: GitHub was called")
        // A link to a repository name GitHub cannot have: no call.
        try w.store.setIssueLink(IssueLink(companyId: company, provider: .github, target: "not a repo", label: "brahma"), by: .owner)
        await w.tick(Self.t0.addingTimeInterval(3 * IssueImportStep.interval))
        #expect(w.github.requests.count == calls, "a bad target reached GitHub")
        // Linked again, running, not stopped: polled.
        try w.link()
        await w.tick(Self.t0.addingTimeInterval(4 * IssueImportStep.interval))
        #expect(try w.imported().count == 1)
    }

    /// Ruling 24: the engine's setter accepts `.system`, moves only `cursor` and `lastPolled` of an existing row, and never
    /// creates one; an agent is refused; `target` and `label` stay the owner's (`setIssueLink`, Ruling 21).
    @Test func cursorSetterCannotChangeTargetOrLabel() throws {
        let w = try World()
        let company = w.company.id
        try w.store.recordIssuePoll(companyId: company, provider: .github, target: "acme/app", label: "brahma", cursor: "2026-01-01T00:00:00Z", lastPolled: Self.t0, by: .system)
        var link = try #require(try w.store.issueLink(companyId: company, provider: .github))
        #expect(link.cursor == "2026-01-01T00:00:00Z" && link.lastPolled == Self.t0)
        #expect(link.target == "acme/app" && link.label == "brahma")
        // Nothing but those two columns changed.
        let row = try w.store.writer.read { db in try Row.fetchOne(db, sql: "SELECT * FROM issueLink WHERE companyId = ?", arguments: [company]) }
        #expect(Set(try #require(row).columnNames) == ["companyId", "provider", "target", "label", "cursor", "lastPolled"])
        // The owner may call it too; an agent may not.
        try w.store.recordIssuePoll(companyId: company, provider: .github, target: "acme/app", label: "brahma", cursor: nil, lastPolled: Self.t0.addingTimeInterval(1), by: .owner)
        link = try #require(try w.store.issueLink(companyId: company, provider: .github))
        #expect(link.cursor == nil && link.lastPolled == Self.t0.addingTimeInterval(1))
        #expect(throws: WorkError.forbidden(Store.prOwnerOnly)) {
            try w.store.recordIssuePoll(companyId: company, provider: .github, target: "acme/app", label: "brahma", cursor: "x", lastPolled: Self.t0, by: .agent("eng-1"))
        }
        link = try #require(try w.store.issueLink(companyId: company, provider: .github))
        #expect(link.cursor == nil)
        // No row: refused, and none is created (the owner links; the engine only moves the cursor).
        #expect(throws: WorkError.self) {
            try w.store.recordIssuePoll(companyId: company, provider: .linear, target: "acme/app", label: "brahma", cursor: "x", lastPolled: Self.t0, by: .system)
        }
        #expect(try w.store.issueLink(companyId: company, provider: .linear) == nil)
        // Fix round 1: only the link that was polled is written — another target or label (the owner relinked meanwhile) is
        // refused and leaves the row as it is.
        for (target, label) in [("acme/web", "brahma"), ("acme/app", "other"), ("acme/app", nil)] as [(String, String?)] {
            #expect(throws: WorkError.self, "\(target) \(label ?? "nil")") {
                try w.store.recordIssuePoll(companyId: company, provider: .github, target: target, label: label, cursor: "y", lastPolled: Self.t0,
                                            by: .system)
            }
        }
        link = try #require(try w.store.issueLink(companyId: company, provider: .github))
        #expect(link.cursor == nil && link.lastPolled == Self.t0.addingTimeInterval(1))
        // The engine never reaches `setIssueLink`.
        #expect(throws: WorkError.forbidden(Store.prOwnerOnly)) {
            try w.store.setIssueLink(IssueLink(companyId: company, provider: .github, target: "evil/repo", label: nil), by: .system)
        }
        #expect(try w.store.issueLink(companyId: company, provider: .github)?.target == "acme/app")
    }
}
