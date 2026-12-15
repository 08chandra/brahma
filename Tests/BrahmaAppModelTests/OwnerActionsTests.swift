import Testing
import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Task 16a: what the owner can do from the backlog, the board and the inspector.
@MainActor @Suite(.scratch) struct OwnerActionsTests {
    private let all: [WorkItemStatus] = [.backlog, .ready, .inProgress, .inReview, .blocked, .done]

    @Test func everyOfferedMoveIsAcceptedByTheStore() async throws {
        let w = try await WorkWorld.make()
        var checked = 0
        for from in all {
            for target in OwnerMoves.targets(from: from) {
                let item = try w.item("\(from.rawValue) to \(target.rawValue)", status: .backlog)
                try w.setStatus(item, from)
                w.model.errorMessage = nil
                let moved = await w.model.moveItem(key: item.key, to: target)
                #expect(moved?.status == target, "\(from.rawValue) -> \(target.rawValue) was offered but refused: \(w.model.errorMessage ?? "-")")
                checked += 1
            }
        }
        #expect(checked == all.map { OwnerMoves.targets(from: $0).count }.reduce(0, +))
    }

    @Test func inReviewAndDoneAreNeverOffered() {
        for from in all {
            #expect(!OwnerMoves.targets(from: from).contains(.inReview), "\(from.rawValue)")
            #expect(!OwnerMoves.targets(from: from).contains(.done), "\(from.rawValue)")
            #expect(!OwnerMoves.allows(from: from, to: .inReview)); #expect(!OwnerMoves.allows(from: from, to: .done))
        }
    }

    @Test func itemDetailLoadsEventsDependenciesAndTheWorktreePath() async throws {
        let w = try await WorkWorld.make()
        let dep = try w.item("First", status: .ready)
        let item = try w.item("Second", status: .ready)
        try w.setStatus(item, .inProgress)
        try w.store.addDependency(itemId: item.id, dependsOn: dep.id, by: .owner)
        let epic = try w.item("Epic", type: .epic)
        _ = try w.store.updateWorkItem(id: item.id, by: .owner, patch: WorkItemPatch(parentId: .some(epic.id)))
        let fresh = try #require(try w.store.workItem(id: item.id))
        let detail = try ItemDetail.load(store: w.store, item: fresh, handles: w.model.handles, workspace: w.company.workspacePath)
        #expect(detail.key == item.key)
        #expect(detail.dependencies.map(\.key) == [dep.key])
        #expect(detail.parentKey == epic.key)
        #expect(!detail.events.isEmpty); #expect(detail.events.count <= ItemDetail.eventLimit)
        #expect(detail.branch == "item/\(item.key)")
        // The path is the git layer's, not a literal.
        let expected = GitWorkspace(root: URL(fileURLWithPath: w.company.workspacePath, isDirectory: true)).worktreePath(key: item.key).path
        #expect(detail.worktree == expected)
        // A backlog item without a lease or branch shows neither.
        let backlog = try w.item("Idle")
        let quiet = try ItemDetail.load(store: w.store, item: backlog, handles: [:], workspace: w.company.workspacePath)
        #expect(quiet.branch == nil); #expect(quiet.worktree == nil)
        // Through the model, off the main actor.
        await w.refresh()
        let viaModel = await w.model.itemDetail(key: item.key)
        #expect(viaModel?.worktree == expected)
    }

    @Test func autoMergeToggleGoesThroughTheStoreAndRevokes() async throws {
        let w = try await WorkWorld.make()
        #expect(w.model.autoMergeSmall == false, "off by default")
        await w.model.setAutoMergeSmall(true)
        #expect(w.model.autoMergeSmall == true)
        #expect(try w.store.company(id: w.company.id)?.autoMergeSmall == true)
        // An auto-approved item waiting to land is taken back when the owner switches it off.
        let item = try w.item("Small change", status: .ready)
        try await w.store.writer.write { db in
            try db.execute(sql: """
                UPDATE workItem SET status = 'inReview', autoApproved = 1, mergeState = 'pending', reviewRound = 1, reviewedRound = 1
                WHERE id = ?
                """, arguments: [item.id])
        }
        await w.model.setAutoMergeSmall(false)
        #expect(w.model.autoMergeSmall == false)
        let after = try #require(try w.store.workItem(id: item.id))
        #expect(after.autoApproved == false); #expect(after.mergeState == .none); #expect(after.reviewedRound == 0)
    }

    @Test func confirmReportedPlanTakesTheReportedTier() async throws {
        let w = try await WorkWorld.make()
        try w.store.setPlanTier(.max20x)
        try w.store.saveProbe(DoctorReport(cliVersion: "2.1.306", items: [DoctorItem(name: "probe", status: .pass, detail: "ok")],
                                           checkedAt: Date(), reportedSubscription: "pro"))
        await w.model.confirmReportedPlan()
        #expect(w.store.planTier() == .pro)
        #expect(w.model.errorMessage == nil)
        // A subscription the engine cannot map changes nothing.
        try w.store.saveProbe(DoctorReport(cliVersion: "2.1.306", items: [], checkedAt: Date(), reportedSubscription: "enterprise"))
        await w.model.confirmReportedPlan()
        #expect(w.store.planTier() == .pro)
    }

    @Test func afterTickRunsAfterEveryTick() async throws {
        let w = try await WorkWorld.make()
        var runs = 0
        w.model.afterTick = { runs += 1 }
        await w.model.tick()
        await w.model.tick(forceSnapshot: true)
        #expect(runs == 2)
        w.model.afterTick = nil
        await w.model.tick()
        #expect(runs == 2)
    }

    /// Plan G9 (owner decision 6): "Open in…" checks the file through `gatedBytes` first; a file holding a stored value asks.
    @Test func handoffOfAFileHoldingAValueAsks() async throws {
        let w = try await WorkWorld.make()
        let value = "abcdef" + "123456"
        let dir = try tempDir()
        let clean = dir.appending(path: "notes.txt"), held = dir.appending(path: "keys.txt")
        try Data("nothing here\n".utf8).write(to: clean)
        try Data("deploy with \(value)\n".utf8).write(to: held)
        func check(_ url: URL) async -> HandoffVerdict { await w.model.handoffCheck(url: url, canonical: "AR-7", kinds: nil).verdict }
        #expect(await check(clean) == .clean)
        #expect(await check(held) == .clean, "not a value yet")
        try w.store.setSecret(companyId: w.company.id, name: "DEPLOY_KEY", value: value, isTest: false, vault: w.model.secretVault)
        #expect(await check(held) == .holds(names: ["DEPLOY_KEY"]))
        #expect(await check(clean) == .clean)
        if case .refused = await check(dir.appending(path: "missing.txt")) {} else {
            Issue.record("a missing file is refused")
        }
    }

    /// G6–G9 fix round 1: the copy handed over is written from the bytes the check scanned (one descriptor): a file swapped
    /// after the check never reaches the opener; a refusal names the ref's canonical, never the file's name on disk; `.holds`
    /// is typed, not read from the refusal's wording.
    @Test func handoffCopiesTheCheckedBytesUnderTheRefsCanonical() async throws {
        let w = try await WorkWorld.make()
        let value = "abcdef" + "654321"
        let dir = try tempDir()
        let file = dir.appending(path: "notes.txt")
        try Data("first bytes\n".utf8).write(to: file)
        let checked = await w.model.handoffCheck(url: file, canonical: "AR-7", kinds: nil)
        #expect(checked.verdict == .clean)
        try Data("swapped after the check \(value)\n".utf8).write(to: file)
        let copy = try #require(checked.copy)
        #expect(try Data(contentsOf: copy) == Data("first bytes\n".utf8))
        #expect(copy.deletingLastPathComponent().standardizedFileURL == OpenInHandoff.folder(paths: w.model.paths).standardizedFileURL)
        w.model.discardHandoffCopy(checked)
        #expect(!FileManager.default.fileExists(atPath: copy.path))

        // A binary holding a secret pattern can't be redacted: refused, the reason naming the canonical.
        let binary = dir.appending(path: "on-disk-name.txt")
        try (Data([0, 1, 2]) + Data("AKIA\("ABCDEFGHIJKLMNOP")".utf8)).write(to: binary)
        guard case .refused(let why) = await w.model.handoffCheck(url: binary, canonical: "AR-7", kinds: nil).verdict else {
            Issue.record("a binary with a pattern is refused"); return
        }
        #expect(why.text.contains("AR-7") && !why.text.contains("on-disk-name"))
        #expect(await w.model.handoffCheck(url: binary, canonical: "AR-7", kinds: nil).copy == nil)

        // A stored value in a binary (the gate refuses it whole): `.holds`, told by type.
        try w.store.setSecret(companyId: w.company.id, name: "BIN_KEY", value: value, isTest: false, vault: w.model.secretVault)
        let held = dir.appending(path: "held.txt")
        try (Data([0, 1, 2]) + Data(" \(value) ".utf8)).write(to: held)
        let verdict = await w.model.handoffCheck(url: held, canonical: "AR-8", kinds: nil)
        guard case .holds = verdict.verdict else { Issue.record("held binary: \(verdict.verdict)"); return }
        #expect(verdict.copy != nil)
    }

    /// Ruling G-R10: a PDF the owner vouched for is handed over (Open in…, Reveal in Finder) as the flattened copy the gate
    /// checked, never its original bytes; with the values unread too.
    @Test func vouchedPDFHandsOverTheCheckedFlattenedCopy() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        w.model.refArchives = { _, _, _ in FlaggedPDFReader() }
        let original = Data("%PDF-1.4 the original, never handed over".utf8)
        let dir = try tempDir()
        let file = dir.appending(path: "spec.pdf")
        try original.write(to: file)
        guard case .refused = await w.model.handoffCheck(url: file, canonical: "AR-9", kinds: nil).verdict else {
            Issue.record("an unvouched PDF the helper can't verify is refused"); return
        }
        _ = try w.store.vouchFile(companyId: w.company.id, fileId: Store.canonicalHash("AR-9"), sha256: SHA256.hex(original),
                                  now: Date(), owner: try #require(w.model.owner))
        let checked = await w.model.handoffCheck(url: file, canonical: "AR-9", kinds: nil)
        #expect(checked.verdict == .clean)
        let copy = try #require(checked.copy)
        let handed = try Data(contentsOf: copy)
        #expect(handed.starts(with: FlaggedPDFReader.copyMark) && handed != original, "the flattened copy, not the original")
        #expect(copy.pathExtension == "pdf")
        w.model.discardHandoffCopy(checked)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    /// Re-review minors: a copy is removed only inside the copies folder (by the folder's descriptor); the check reads at
    /// most `maxCheckedBytes` into memory; a refused link says why.
    @Test func discardStaysInTheCopiesFolderAndReadsAreCapped() async throws {
        let w = try await WorkWorld.make()
        let dir = try tempDir()
        let outside = dir.appending(path: "keep.txt")
        try Data("keep".utf8).write(to: outside)
        let folder = OpenInHandoff.folder(paths: w.model.paths)
        try BrahmaPaths.ensurePrivateDirectory(folder)
        OpenInHandoff.discard(outside, folder: folder)
        #expect(FileManager.default.fileExists(atPath: outside.path), "outside the copies folder: left alone")
        OpenInHandoff.discard(folder.appending(path: "../keep-too.txt"), folder: folder)
        let link = folder.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        OpenInHandoff.discard(link, folder: folder)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil, "a link is not a copy: left alone")
        try FileManager.default.removeItem(at: link)
        w.model.discardHandoffCopy(HandoffCheck(verdict: .clean, copy: outside))
        #expect(FileManager.default.fileExists(atPath: outside.path))

        #expect(OpenInHandoff.maxCheckedBytes < OpenInHandoff.maxBytes)
        let big = dir.appending(path: "big.txt")
        try Data(repeating: 0x61, count: 2048).write(to: big)
        if case .failure(let why) = OpenInHandoff.readVetted(big, kinds: nil, cap: 1024) {
            #expect(why == .tooLargeToCheck)
            #expect(OpenInHandoff.message(why).contains("too large to check"))
        } else {
            Issue.record("over the cap: refused before it is read")
        }
        if case .success(let read) = OpenInHandoff.readVetted(big, kinds: nil, cap: 4096) { #expect(read.data.count == 2048) } else {
            Issue.record("under the cap: read")
        }
        // G re-review minor: `vet` (what disables Reveal up front) uses the check's limit, so a file the check would refuse
        // is refused before the click, with the same reason.
        #expect(OpenInHandoff.vet(big, kinds: nil, cap: 1024) == .tooLargeToCheck)
        #expect(OpenInHandoff.vet(big, kinds: nil, cap: 4096) == nil)
        let sparse = dir.appending(path: "sparse.png")
        let fd = open(sparse.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        #expect(fd >= 0)
        #expect(ftruncate(fd, off_t(OpenInHandoff.maxCheckedBytes) + 1) == 0)
        close(fd)
        #expect(OpenInHandoff.vet(sparse, kinds: nil) == .tooLargeToCheck, "disabled up front, not refused on click")
        if case .failure(let why) = OpenInHandoff.readVetted(sparse, kinds: nil) { #expect(why == .tooLargeToCheck) } else {
            Issue.record("the check refuses it too")
        }
        try FileManager.default.removeItem(at: sparse)

        let value = "abcdef" + "313131"
        let url = try #require(URL(string: "https://deploy.example.com/?t=\(value)"))
        #expect(await w.model.linkHandoffRefusal(url, companyId: w.company.id) == nil)
        try w.store.setSecret(companyId: w.company.id, name: "LINK_KEY", value: value, isTest: false, vault: w.model.secretVault)
        let why = try #require(await w.model.linkHandoffRefusal(url, companyId: w.company.id))
        #expect(why.text.contains("stored secret") && !why.text.contains(value))
    }

    /// G6–G9 fix round 1: a release's deploy URL is checked at the click with the values read now; a pasteboard copy is the
    /// exact text or nothing (never cut, never display-altered).
    @Test func releaseLinkAndCopiesAreCheckedAtTheClick() async throws {
        let w = try await WorkWorld.make()
        let value = "abcdef" + "777999"
        let url = try #require(URL(string: "https://deploy.example.com/?t=\(value)"))
        #expect(await w.model.linkHandoffAllowed(url, companyId: w.company.id))
        try w.store.setSecret(companyId: w.company.id, name: "DEPLOY_KEY", value: value, isTest: false, vault: w.model.secretVault)
        #expect(!(await w.model.linkHandoffAllowed(url, companyId: w.company.id)), "a value stored after the row was drawn")

        let gate = DisplayGate(knownValues: [("K", value)])
        #expect(gate.exact("https://ok.example/a", max: 4000).text == "https://ok.example/a")
        #expect(gate.exact("https://ok.example/\u{200B}a", max: 4000).isWithheld, "altered by the display")
        #expect(gate.exact("a  b", max: 4000).isWithheld, "white space folded by the display")
        #expect(gate.exact(String(repeating: "a", count: 50), max: 40).isWithheld, "cut")
        #expect(gate.exact("x " + value, max: 4000).isWithheld)
        #expect(DisplayGate.unread.exact("ok", max: 10).isWithheld)
    }
}
