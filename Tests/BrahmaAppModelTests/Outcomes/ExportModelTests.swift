import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan O Task O10 (spec §6.4.3, E7): the Export replay sheet's model.
@Suite(.scratch) @MainActor struct ExportModelTests {
    static func world() async throws -> (WorkWorld, WorkItem) {
        let w = try await WorkWorld.make()
        let item = try w.item("Streak counter")
        return (w, item)
    }

    /// A folder outside the data home and the workspaces.
    static func outDir() throws -> URL { try tempDir() }

    @Test func previewBytesAreExportBytes() async throws {
        let (w, item) = try await Self.world()
        let m = await w.model.makeExportModel(itemKey: item.key)
        await m.rebuild()
        let previewed = try #require(m.html, "\(String(describing: m.shownRefusal?.text))")
        let out = try Self.outDir().appending(path: "replay.html")
        #expect(await m.save(to: out))
        #expect(try Data(contentsOf: out) == previewed)
        #expect(m.savedName == "replay.html")
        let sha = try await w.store.writer.read { db in try String.fetchOne(db, sql: "SELECT sha256 FROM replayExport") }
        #expect(sha == SHA256.hex(previewed))
    }

    /// The Shipped tile's export: the week the tile counts, through the same preview, save and audit row.
    @Test func weekExportIsThisWeek() async throws {
        let (w, item) = try await Self.world()
        let old = try w.item("Last month's work")
        let now = Store.now()
        try await w.store.writer.write { db in
            try w.store.recordItemEvent(db: db, item: item, actor: "owner", kind: .merged, text: "merged", now: now)
            try w.store.recordItemEvent(db: db, item: old, actor: "owner", kind: .merged, text: "merged", now: now.addingTimeInterval(-30 * 86_400))
        }
        let m = await w.model.makeWeekExportModel()
        await m.rebuild()
        let html = String(decoding: try #require(m.html, "\(String(describing: m.shownRefusal?.text))"), as: UTF8.self)
        #expect(html.contains(item.key) && !html.contains(old.key))
        let tz = w.store.ownerTimeZone()
        let monday = Replay.dayString(DigestBuilder.weekStart(now: now, tz: tz), tz: tz)
        #expect(m.shownSubject.label.text == "WEEK" && m.shownSubject.value.text == "from \(monday)")
        #expect(m.suggestedFileName.text == "replay-week-\(monday).html")
        #expect(await m.save(to: try Self.outDir().appending(path: m.suggestedFileName.text)))
        let subject = try await w.store.writer.read { db in try String.fetchOne(db, sql: "SELECT subject FROM replayExport") }
        #expect(subject == "week:\(monday)")
        // An item's sheet names the item as before.
        let one = await w.model.makeExportModel(itemKey: item.key)
        #expect(one.shownSubject.value.text == item.key && one.suggestedFileName.text == "replay-\(item.key).html")
    }

    @Test func refusalShownNotWritten() async throws {
        let (w, item) = try await Self.world()
        // An unknown key: refused, nothing built.
        let missing = await w.model.makeExportModel(itemKey: "NOPE-99")
        await missing.rebuild()
        #expect(missing.html == nil)
        #expect(missing.shownRefusal != nil)
        #expect(!(await missing.save(to: try Self.outDir().appending(path: "x.html"))))
        // A target that exists: refused, the file unchanged, no audit row.
        let m = await w.model.makeExportModel(itemKey: item.key)
        await m.rebuild()
        let taken = try Self.outDir().appending(path: "taken.html")
        try Data("mine".utf8).write(to: taken)
        #expect(!(await m.save(to: taken)))
        #expect(m.shownRefusal != nil)
        #expect(try Data(contentsOf: taken) == Data("mine".utf8))
        // Inside the data home: refused.
        #expect(!(await m.save(to: w.paths.home.appending(path: "r.html"))))
        let rows = try await w.store.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM replayExport") }
        #expect(rows == 0)
    }

    @Test func togglesRebuild() async throws {
        let (w, item) = try await Self.world()
        try await w.store.writer.write { db in
            try db.execute(sql: """
                INSERT INTO workItemEvent (companyId, itemId, actorId, kind, text, createdAt, createdActive, taintedOrigin)
                VALUES (?, ?, ?, 'commented', 'mail ann@example.com', ?, 0, 0)
                """, arguments: [w.company.id, item.id, w.eng.id, Date()])
        }
        let m = await w.model.makeExportModel(itemKey: item.key)
        await m.rebuild()
        let without = try #require(m.html)
        #expect(m.counts.emails == 0)
        m.includeComments = true
        await m.rebuild()
        let with = try #require(m.html)
        #expect(with != without)
        #expect(m.counts.emails == 1)
        #expect(!String(decoding: with, as: UTF8.self).contains("ann@example.com"))
        #expect(m.shownCounts.contains { $0.label.text == "emails" && $0.count.text == "1" })
    }

    // MARK: Final review half B: the CLI's rule, every company's stored values, one unreadable holds the export.

    nonisolated static let otherValue = "kp4" + "Wn8Qz2Lr6Tx9"

    /// A second company with a stored value; that value written into the first company's item title (stored text, as an
    /// agent could copy it).
    static func leakFromOtherCompany(_ w: WorkWorld, _ item: WorkItem) async throws -> Company {
        let beta = try w.store.createCompany(name: "Beta", goal: "Other", workspacesRoot: w.paths.workspaces)
        try w.store.setSecret(companyId: beta.id, name: "BETA_KEY", value: otherValue, isTest: false, vault: w.model.secretVault)
        let title = "Rotate " + otherValue
        try await w.store.writer.write { db in try db.execute(sql: "UPDATE workItem SET title = ? WHERE id = ?", arguments: [title, item.id]) }
        await w.refresh()
        return beta
    }

    @Test func anotherCompanysValueNeverExported() async throws {
        let (w, item) = try await Self.world()
        _ = try await Self.leakFromOtherCompany(w, item)
        let m = await w.model.makeExportModel(itemKey: item.key)
        await m.rebuild()
        let html = String(decoding: try #require(m.html, "\(String(describing: m.shownRefusal?.text))"), as: UTF8.self)
        #expect(!html.contains(Self.otherValue))
        #expect(m.counts.withheld > 0)
    }

    @Test func unreadableValueAnywhereRefuses() async throws {
        let (w, item) = try await Self.world()
        let beta = try await Self.leakFromOtherCompany(w, item)
        // Beta's value can't be read any more (gone from the vault, its record kept).
        try w.model.secretVault.delete(companyId: beta.id, name: "BETA_KEY")
        let m = await w.model.makeExportModel(itemKey: item.key)
        await m.rebuild()
        #expect(m.html == nil)
        #expect(m.shownRefusal?.text == ExportModel.unreadRefusal)
    }

    /// Review minor 1: with the vault locked (the company's gate unread too), the refusal is still shown, in engine words.
    @Test func lockedVaultRefusalIsShown() async throws {
        let (w, item) = try await Self.world()
        let vault = LockableVault(w.model.secretVault)
        let app = AppModel(store: w.store, paths: w.paths, secretVault: vault)
        await app.load()
        await app.selectCompany(w.company.id)
        try w.store.setSecret(companyId: w.company.id, name: "PAY_KEY", value: "zq9" + "Xv7Lm2Pk4Rt8", isTest: false, vault: vault)
        vault.locked = true
        await app.refreshDisplayGates(force: true)
        let m = await app.makeExportModel(itemKey: item.key)
        #expect(!m.gate.isRead, "the case under test: an unread gate")
        await m.rebuild()
        #expect(m.html == nil)
        let shown = try #require(m.shownRefusal)
        #expect(!shown.isWithheld)
        #expect(shown == ExportModel.unreadRefusalShown)
    }

    // MARK: Save: messages and the Replace flow.

    /// NSSavePanel's Replace confirms an existing name; Brahma never replaces a file, and says so in those words.
    @Test func replaceIsRefusedPlainly() async throws {
        let (w, item) = try await Self.world()
        let m = await w.model.makeExportModel(itemKey: item.key)
        await m.rebuild()
        let taken = try Self.outDir().appending(path: "taken.html")
        try Data("mine".utf8).write(to: taken)
        #expect(!(await m.save(to: taken)))
        #expect(m.shownRefusal?.text == "Not saved: taken.html already exists, and Brahma never replaces a file, even after Replace. Choose another name.")
        #expect(try Data(contentsOf: taken) == Data("mine".utf8))
        // A save that works afterwards clears the refusal; one that fails clears the earlier "Saved" line.
        let fresh = try Self.outDir().appending(path: "fresh.html")
        #expect(await m.save(to: fresh))
        #expect(m.shownRefusal == nil && m.shownSavedName?.text == "Saved fresh.html")
        #expect(!(await m.save(to: fresh)))
        #expect(m.shownSavedName == nil)
        #expect(m.shownRefusal?.text.hasPrefix("Not saved: ") == true)
    }

    @Test func saveBeforeBuildSaysSo() async throws {
        let (w, item) = try await Self.world()
        let m = await w.model.makeExportModel(itemKey: item.key)
        #expect(!(await m.save(to: try Self.outDir().appending(path: "early.html"))))
        #expect(m.shownRefusal?.text == ExportModel.notBuiltRefusal)
    }

    @Test func ownerPrincipalRequired() async throws {
        let (w, item) = try await Self.world()
        w.model.owner = nil
        let m = await w.model.makeExportModel(itemKey: item.key)
        await m.rebuild()
        #expect(m.html == nil)
        #expect(m.shownRefusal?.text == ExportModel.ownerRefusal)
        #expect(!(await m.save(to: try Self.outDir().appending(path: "r.html"))))
    }
}
