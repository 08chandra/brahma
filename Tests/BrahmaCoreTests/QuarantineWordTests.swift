import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// Uncommitted work that the merge queue takes out of the main checkout: the owner is told where it is before it leaves, however much of it
/// there is and whatever becomes of the reset. Real git throughout.
@Suite(.scratch) struct QuarantineWordTests {
    typealias Place = TakeOutPlace

    /// A `main` with none of the engine's folders, `files` in it, and nothing uncommitted.
    private func place(_ files: [String: String] = [:]) throws -> Place {
        let p = try Place(.hook)
        try p.takeOut()
        guard !files.isEmpty else { return p }
        for (path, text) in files { try p.m.write(path, text, in: p.root); try p.git("add", path) }
        try p.git("commit", "-q", "-m", "more"); try p.adopt(nil)
        return p
    }
    private func asks(_ p: Place) throws -> [Ask] { try p.store.asks(companyId: p.m.company.id).filter { Store.quarantineRef(of: $0) != nil } }
    private func alerts(_ p: Place, _ reason: String) throws -> [Ask] { try MainGuardTests().openAlerts(p.m, reason: reason) }
    private func cycle(_ p: Place) async throws { p.m.world.clock.advance(120); try await p.m.cycle() }

    /// Something that happens at the engine's git calls.
    private final class AtEachCall: @unchecked Sendable {
        private let body: () throws -> Void
        private(set) var calls = 0
        init(_ body: @escaping () throws -> Void) { self.body = body }
        func watch(_ p: Place) -> GitWorkspace {
            var git = p.store.gitWorkspace(root: p.root, companyId: p.m.company.id)
            git.gitTempObserver = { [self] _ in
                calls += 1
                do { try body() } catch { Issue.record("at call \(calls): \(error)") }
            }
            return git
        }
    }

    // MARK: However much there is

    /// A copied folder, a package manager's: the ask is filed all the same, says how many more files there are than it lists, and gives all
    /// of them back when it is approved.
    @Test(arguments: [220, 600], [90, 140]) func manyNewFilesAreNamedInOneAsk(count: Int, length: Int) async throws {
        let p = try place(), i = try await p.m.approved(file: "src/work.txt")
        func path(_ n: Int) -> String {
            let name = "assets/vendor/" + String(format: "%04d-", n)
            return name + String(repeating: "x", count: length - name.count - 4) + ".txt"
        }
        for n in 0..<count { try p.m.write(path(n), "the owner's file \(n)\n", in: p.root) }
        try p.m.write("a.txt", "the owner's edit\n", in: p.root)
        let own = ["the owner's file 0\n", "the owner's file \(count - 1)\n", "the owner's edit\n"]
        try await cycle(p)
        let lost = try p.lost(own), filed = try asks(p)
        #expect(lost.isEmpty, "\(lost)")
        let ask = try #require(filed.first), ref = try #require(Store.quarantineRef(of: ask))
        #expect(filed.count == 1 && ask.status == .pendingOwner && ask.summary.contains(ref) && ask.summary.contains("was restored to main"))
        #expect(ask.summary.count <= Store.maxAskText, "\(ask.summary.count)")
        let listed = ask.summary.components(separatedBy: "\n").filter { $0.hasPrefix("    | A\t") || $0.hasPrefix("    | M\t") }.count
        #expect(listed >= 40 && ask.summary.contains("… and \(count + 1 - listed) more"), "\(listed) listed")
        #expect(try p.m.fresh(i).status == .inReview && p.git("status", "--porcelain").isEmpty)
        _ = try p.store.ownerDecide(askId: ask.id, approve: true, owner: .test)
        #expect(p.text(path(count - 1)) == "the owner's file \(count - 1)\n" && p.text("a.txt") == "the owner's edit\n")
        try await cycle(p)
        #expect(try p.m.fresh(i).status == .done)
    }

    /// All its lists full at once, and names that are longer to show than to write.
    @Test func theAskFitsWithEveryListFull() throws {
        let p = try place(), pad = String(repeating: "ü", count: 100)
        for n in 0..<260 { try p.m.write("new/\(pad)-\(n).txt", "new \(n)\n", in: p.root) }
        for n in 0..<120 { try p.m.write("private/\(pad)-\(n).txt", "private \(n)\n", in: p.root) }
        try p.m.write(".gitignore", "private/\n", in: p.root)
        try p.store.quarantineRoot(company: p.company, git: p.store.gitWorkspace(root: p.root, companyId: p.m.company.id), expectedMain: p.main, now: p.m.now)
        let summary = try #require(try asks(p).first?.summary), lines = summary.components(separatedBy: "\n")
        #expect(summary.count <= Store.maxAskText, "\(summary.count)")
        let stayed = lines.filter { $0.hasPrefix("    | private/") }.count, new = lines.filter { $0.hasPrefix("    | A\t") }.count
        #expect(stayed > 5 && summary.contains("… and \(120 - stayed) more") && new > 20 && summary.contains("… and \(261 - new) more"), "\(stayed) \(new)")
        #expect(try p.lost(["new 0\n", "new 259\n", "private 0\n", "private 119\n"]).isEmpty)
    }

    /// A stored value in the names is replaced by its own name, which can be longer than the value.
    @Test func aStoredValueInTheNamesDoesNotMakeTheAskTooLong() throws {
        let p = try place(), value = "q7Zk-29xw", name = "A" + String(repeating: "_LONG", count: 12), store = p.store
        try store.setSecret(companyId: p.m.company.id, name: name, value: value, isTest: false, vault: p.m.vault)
        _ = try store.reloadRedactorIfNeeded(vault: p.m.vault)
        for n in 0..<90 { try p.m.write("new/\(n)" + String(repeating: ".\(value)", count: 8), "new \(n)\n", in: p.root) }
        try store.quarantineRoot(company: p.company, git: store.gitWorkspace(root: p.root, companyId: p.m.company.id), expectedMain: p.main, now: p.m.now)
        let ask = try #require(try asks(p).first), ref = try #require(Store.quarantineRef(of: ask))
        #expect(ask.summary.count == Store.maxAskText && ask.summary.contains(ref) && ask.summary.contains(name) && !ask.summary.contains(value), "\(ask.summary)")
        #expect(try p.lost(["new 0\n", "new 89\n"]).isEmpty)
    }

    // MARK: The word before the reset

    /// Before every one of the engine's git calls, so wherever it dies: the owner's work is in the checkout still, or in a ref they were told of.
    @Test(arguments: [Place.Owner.dirty, .untracked, .editedAfterStaging, .onlyInTheIndex, .halfDoneMerge])
    func whatLeftTheCheckoutIsToldAlready(_ owner: Place.Owner) throws {
        var p = try place(); try p.stand(owner)
        try p.m.write("b.txt", "edited too\n", in: p.root); try p.m.write("new.txt", "a new file\n", in: p.root)
        let q = p, own = p.own + ["edited too\n", "a new file\n"]
        var bad: [String] = []
        let engine = AtEachCall { let lost = try q.lost(own); if !lost.isEmpty { bad.append("\(lost)") } }
        try p.store.quarantineRoot(company: p.company, git: engine.watch(p), expectedMain: p.main, now: p.m.now)
        #expect(engine.calls > 20 && bad.isEmpty, "\(bad)")
        #expect(try p.lost(own).isEmpty && p.git("status", "--porcelain").isEmpty)
    }

    /// The database refuses the ask: nothing leaves the checkout, as often as the queue tries. It is not the item's fault: that keeps its
    /// place, and the owner reads that merges are held.
    @Test func noWordNoReset() async throws {
        let p = try place(), i = try await p.m.approved(file: "src/work.txt"), main = try p.main
        try p.m.write("a.txt", "the owner's edit\n", in: p.root); try p.m.write("new.txt", "a new file\n", in: p.root)
        let before = try p.look()
        try p.m.exec("CREATE TRIGGER refuse BEFORE INSERT ON ask WHEN NEW.subjectId LIKE 'quarantine:%' BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END")
        for _ in 1...4 { try await cycle(p) }
        #expect(try p.look() == before && p.main == main)
        let request = try #require(try p.store.latestMergeRequest(itemId: i.id))
        #expect(try request.status == .queued && request.requeues == 0 && p.m.fresh(i).status == .inReview, "\(request)")
        #expect(try alerts(p, Store.mergeHoldAlertReason(p.m.company.id)).count == 1)
        try p.m.exec("DROP TRIGGER refuse")
        try await cycle(p)
        #expect(try asks(p).count == 1 && p.lost(["the owner's edit\n", "a new file\n"]).isEmpty && p.git("status", "--porcelain").isEmpty)
    }

    /// The owner switches once the ask is filed: nothing left the checkout, so the ask is taken back and holds nobody up.
    @Test func theAskOfARootThatLeftMainIsTakenBack() throws {
        let p = try place()
        try p.git("branch", "feature")
        try p.m.write("a.txt", "the owner's edit\n", in: p.root)
        var switched = false
        let owner = AtEachCall {
            guard !switched, try !self.asks(p).isEmpty else { return }
            switched = true
            try p.git("switch", "-q", "feature")
        }
        #expect(throws: MergeInfrastructureError.self) {
            try p.store.quarantineRoot(company: p.company, git: owner.watch(p), expectedMain: p.main, now: p.m.now)
        }
        let ask = try #require(try asks(p).first)
        #expect(switched && ask.status == .superseded && ask.internalNote?.hasPrefix("voided: ") == true, "\(ask)")
        #expect(try !p.store.quarantineHeld(companyId: p.m.company.id) && p.company.mergeHold == nil)
        #expect(try p.text("a.txt") == "the owner's edit\n" && p.git("symbolic-ref", "HEAD") == "refs/heads/feature")
    }

    // MARK: A reset that stops

    enum Stop: String, CaseIterable, Sendable { case readOnlyFolder, lockedFile }

    /// Git cannot write one file, others are at `main` already. The queue is held, one alert says why and names the ref, the item is not blamed,
    /// and doing what the alert says gives everything back.
    @Test(arguments: Stop.allCases) func aResetThatStopsHalfWayIsTold(_ stop: Stop) async throws {
        let p = try place(["src/x.txt": "x\n", "z.txt": "z\n"]), i = try await p.m.approved(file: "lib/work.txt")
        let own = ["a.txt", "src/x.txt", "z.txt", "new.txt"], folder = p.root.appending(path: "src").path, file = p.root.appending(path: "src/x.txt").path
        for path in own { try p.m.write(path, "edited \(path)\n", in: p.root) }
        func free() { if stop == .readOnlyFolder { chmod(folder, 0o755) } else { chflags(file, 0) } }  // exec-bit fixture: a folder git cannot write, put back
        defer { free() }
        if stop == .readOnlyFolder { chmod(folder, 0o555) } else { chflags(file, UInt32(UF_IMMUTABLE)) }  // exec-bit fixture: a folder git cannot write
        for n in 1...4 {
            try await cycle(p)
            let lost = try p.lost(own.map { "edited \($0)\n" })
            #expect(lost.isEmpty, "cycle \(n): \(lost)")
        }
        let refs = try p.refs("refs/brahma/quarantine/"), ask = try #require(try asks(p).first)
        let ref = try #require(refs.keys.first), told = try alerts(p, Store.rootFilesAlertReason(p.m.company.id)), text = told.first?.summary ?? ""
        #expect(try refs.count == 1 && asks(p).count == 1 && told.count == 1, "\(refs) \(told)")
        #expect(text.contains(ref) && text.contains("src/x.txt") && !ask.summary.contains("was restored"), "\(text)\n\(ask.summary)")
        #expect(try p.company.mergeHold?.hasPrefix(Store.rootBehindHoldPrefix) == true)
        let request = try #require(try p.store.latestMergeRequest(itemId: i.id))
        #expect(try request.status == .queued && request.requeues == 0 && p.m.fresh(i).status == .inReview, "\(request)")

        func resume() throws { try p.store.resumeMergeQueue(companyId: p.m.company.id, by: .owner, now: p.m.now) }
        #expect(throws: WorkError.self) { try resume() }
        free()
        let steps = ["git reset --hard main", "untracked files", "brahma merge resume"].compactMap { text.range(of: $0)?.lowerBound }
        #expect(steps.count == 3 && steps == steps.sorted(), "\(text)")
        try p.git("reset", "-q", "--hard", "main"); try p.git("clean", "-q", "-f"); try resume()
        _ = try p.store.ownerDecide(askId: ask.id, approve: true, owner: .test)
        for path in own { #expect(p.text(path) == "edited \(path)\n") }
        try await cycle(p)
        #expect(try p.m.fresh(i).status == .done && alerts(p, Store.rootFilesAlertReason(p.m.company.id)).isEmpty)
    }

    /// Only the index had something, so there is no ask, and the reset fails: the alert names the ref that keeps it.
    @Test func aResetThatFailsOverStagedWorkIsTold() throws {
        var p = try place(); try p.stand(.onlyInTheIndex)
        let q = p, lock = p.root.appending(path: ".git/index.lock")
        let other = AtEachCall { if try !q.refs("refs/brahma/foreign/").keys.filter(q.said().contains).isEmpty { try Data().write(to: lock) } }
        try p.store.quarantineRoot(company: p.company, git: other.watch(p), expectedMain: p.main, now: p.m.now)
        try FileManager.default.removeItem(at: lock)
        let told = try alerts(p, Store.rootFilesAlertReason(p.m.company.id)), kept = try p.refs("refs/brahma/foreign/")
        #expect(try asks(p).isEmpty && p.lost().isEmpty && told.count == 1)
        #expect(try kept.keys.contains { told.first?.summary.contains($0) == true } && p.company.mergeHold?.hasPrefix(Store.rootBehindHoldPrefix) == true, "\(told)")
    }
}
