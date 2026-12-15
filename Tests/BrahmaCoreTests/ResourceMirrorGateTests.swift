import Foundation
import GRDB
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O gate fix round 3, item 5: what `.brahma/resources/company` may hold of a resource with a stored secret in it: files
/// mirrored before the value was stored, or before these rules, and archives.
@Suite(.scratch) struct ResourceMirrorGateTests {
    typealias W = ResourceStoreTests.W
    static let value = EncodedSecretGateTests.value
    static let none: [(name: String, value: String)] = []
    static let body = "top\nkey \(value) end\ntwo %5A%71%37%52%76%4B%32%6D%57%70%39%58%74%42%34%6E\nlast\n"

    func store(_ w: W, _ value: String = Self.value, name: String = "PAY_TOKEN") throws {
        try w.store.setSecret(companyId: w.company.id, name: name, value: value, isTest: false, vault: w.vault)
        _ = try w.store.reloadRedactorIfNeeded(vault: w.vault)
    }

    @discardableResult
    func sweep(_ w: W) -> ResourceMirrorResult { w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault) }

    func mirrored(_ w: W, _ name: String) -> Data? { FileManager.default.contents(atPath: w.mirror.appending(path: name).path) }
    func text(_ w: W, _ name: String) -> String? { mirrored(w, name).map { String(decoding: $0, as: UTF8.self) } }
    func lines(_ w: W, _ part: String) throws -> [String] { try w.activity().map(\.text).filter { $0.contains(part) } }
    func row(_ w: W, _ number: Int) throws -> Resource {
        try #require(try w.store.writer.read { try Resource.fetchOne($0, sql: "SELECT * FROM resource WHERE companyId = ? AND number = ?", arguments: [w.company.id, number]) })
    }
    func drop(_ w: W, _ name: String, _ data: Data) throws {
        let url = w.drops.appending(path: name)
        try data.write(to: url)
        // A zip is untrusted, so not mirrored, until the owner vouches for it.
        try w.add([url], ResourceDrop(trust: .vouched), known: Self.none)
    }

    // MARK: Files mirrored before

    @Test func aFileMirroredBeforeItsSecretWasStoredIsRedacted() throws {
        let w = try W()
        try drop(w, "notes.txt", Data(Self.body.utf8))
        try drop(w, "plain.txt", Data(EncodedReaderPathTests.plain.utf8))
        #expect(text(w, "F-1.txt") == Self.body)
        sweep(w)
        #expect(sweep(w) == ResourceMirrorResult())
        try store(w)
        let first = sweep(w)
        let want = "top\nkey [redacted PAY_TOKEN] end\ntwo [redacted PAY_TOKEN]\nlast\n"
        #expect(text(w, "F-1.txt") == want)
        #expect(text(w, "F-2.txt") == EncodedReaderPathTests.plain, "an ordinary file keeps its bytes")
        #expect(first.repaired.isEmpty && first.removed.isEmpty, "\(first)")
        #expect(try row(w, 1).mirrorSha256 == SHA256.hex(Data(want.utf8)))
        #expect(try lines(w, "Redacted a stored secret in the resource mirror file").count == 1)
        // Steady, also when it is swept again and again, and put back as redacted.
        #expect(sweep(w) == ResourceMirrorResult()); #expect(sweep(w) == ResourceMirrorResult())
        try FileManager.default.removeItem(at: w.mirror.appending(path: "F-1.txt"))
        #expect(sweep(w).repaired == ["F-1.txt"]); #expect(text(w, "F-1.txt") == want)
        try FileManager.default.removeItem(at: w.mirror.appending(path: "F-1.txt"))
        try Data(Self.body.utf8).write(to: w.mirror.appending(path: "F-1.txt"))
        sweep(w)
        #expect(text(w, "F-1.txt") == want, "the raw text is not taken back")
    }

    /// The cursor of an engine from before this round says a raw file was verified.
    @Test func aFileAnOlderEngineVerifiedIsCheckedAgain() throws {
        let w = try W()
        try store(w)
        try drop(w, "notes.txt", Data("top\nkey SLOT end\n".utf8))
        // As it was mirrored then: raw.
        let raw = Data(Self.body.utf8), r = try row(w, 1), file = w.mirror.appending(path: "F-1.txt")
        let vaultFile = w.paths.vaultDir(companyId: w.company.id).appending(path: try #require(r.vaultPath))
        for url in [vaultFile, file] {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try raw.write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: url == file ? 0o444 : 0o600], ofItemAtPath: url.path)
        }
        var st = stat()
        #expect(lstat(file.path, &st) == 0)
        let sha = SHA256.hex(raw), cursor = "{\"F-1.txt\":\"\(Store.mirrorFingerprint(st))|\(sha)\"}"
        try w.store.writer.write { db in
            try db.execute(sql: "UPDATE resource SET sha256 = ?, bytes = ?, mirrorSha256 = ? WHERE id = ?", arguments: [sha, raw.count, sha, r.id])
            try Store.setMemoryCursorPosition(db: db, companyId: w.company.id, source: Store.resourceMirrorCursor, cursor)
        }
        sweep(w)
        #expect(text(w, "F-1.txt") == "top\nkey [redacted PAY_TOKEN] end\ntwo [redacted PAY_TOKEN]\nlast\n")
        #expect(sweep(w) == ResourceMirrorResult())
    }

    // MARK: Archives

    static func zip(_ text: String) throws -> Data { try SecretGateTests.stored([("ok.txt", Data("fine\n".utf8)), ("dir/notes.txt", Data(text.utf8))]) }

    /// Through the engine's own reader, whether it can run here or not.
    @Test func anArchiveHoldingAValueIsNotMirrored() throws {
        let w = try W()
        try drop(w, "bundle.zip", try Self.zip(Self.body))
        try store(w)
        sweep(w)
        #expect(mirrored(w, "F-1.zip") == nil)
        #expect(try lines(w, "F-1 is not mirrored into").count == 1)
        #expect(try row(w, 1).mirrorPath == nil && row(w, 1).mirrorSha256 == nil)
    }

    @discardableResult
    func sweep(_ w: W, _ archives: any ArchiveReader, now: Date = Store.now()) -> ResourceMirrorResult {
        w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: now, archives: .now(archives))
    }

    static func reader(_ text: String) -> StubArchiveReader {
        StubArchiveReader(members: [(name: "ok.txt", data: Data("fine\n".utf8)), (name: "dir/notes.txt", data: Data(text.utf8))])
    }

    @Test func anArchiveIsMirroredOnlyWhenItsMembersPass() throws {
        // Every encoded form inside a member keeps it out, said once.
        for form in EncodedReaderPathTests.forms {
            let w = try W(), text = "key \(form.text) end\n"
            try drop(w, "bundle.zip", try Self.zip(text))
            try store(w)
            #expect(sweep(w, Self.reader(text)).withheld == ["F-1.zip"], "\(form.name)")
            #expect(mirrored(w, "F-1.zip") == nil, "\(form.name)")
            #expect(sweep(w, Self.reader(text)) == ResourceMirrorResult(), "\(form.name)")
            try store(w, "unrelated-value-xyzw", name: "OTHER")   // a new load: it is checked again
            #expect(sweep(w, Self.reader(text)) == ResourceMirrorResult(), "\(form.name)")
            let why = try lines(w, "F-1 is not mirrored into")
            #expect(why.count == 1 && why[0].hasSuffix("it holds a stored secret"), "\(form.name): \(why)")
        }
        let w = try W()
        try drop(w, "bundle.zip", try Self.zip("fine\n"))
        let vault = try #require(try w.contentVaultBytes(1))
        // It can't be opened: out, with the reason.
        try store(w, "another-value-0123", name: "ANOTHER")
        sweep(w, StubArchiveReader(members: [], error: ArchiveMemberScan.unscannableMethod))
        #expect(mirrored(w, "F-1.zip") == nil)
        #expect(try lines(w, "compression or encryption that can't be scanned").count == 1)
        // Clean: whole, byte for byte, and steady.
        try store(w, "another-value-4567", name: "ANOTHER")
        sweep(w, Self.reader("fine\n"))
        #expect(mirrored(w, "F-1.zip") == vault)
        sweep(w, Self.reader("fine\n"))
        #expect(sweep(w, Self.reader(Self.body)) == ResourceMirrorResult())
        #expect(mirrored(w, "F-1.zip") == vault)
    }

    /// A reason that may pass is tried again, later each time; not on every sweep.
    @Test func aScanThatRanOutOfTimeIsTriedAgainLater() throws {
        let w = try W(), start = Store.now()
        try drop(w, "bundle.zip", try Self.zip("fine\n"))
        try store(w)
        sweep(w, StubArchiveReader(members: [], error: ArchiveMemberScan.outOfTime), now: start)
        #expect(mirrored(w, "F-1.zip") == nil)
        sweep(w, Self.reader("fine\n"), now: start.addingTimeInterval(30))
        #expect(mirrored(w, "F-1.zip") == nil)
        sweep(w, Self.reader("fine\n"), now: start.addingTimeInterval(90))
        #expect(mirrored(w, "F-1.zip") != nil)
    }

    /// The engine's tick opens nothing itself: the archive leaves the mirror and waits for the sweep that does.
    @Test func aSweepThatMayNotWaitLeavesArchivesOut() throws {
        let w = try W()
        try drop(w, "bundle.zip", try Self.zip(Self.body))
        try drop(w, "notes.txt", Data(Self.body.utf8))
        try store(w)
        let now = Store.now()
        for _ in 0..<2 {
            let swept = w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: now, archives: .later)
            #expect(swept.waiting == ["F-1.zip"])
            #expect(mirrored(w, "F-1.zip") == nil)
            #expect(text(w, "F-2.txt")?.contains(Self.value) == false)
        }
        #expect(sweep(w, Self.reader(Self.body)).withheld == ["F-1.zip"])
        let after = w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: now, archives: .later)
        #expect(after.waiting.isEmpty && mirrored(w, "F-1.zip") == nil)
        // So does a file too large to read on the engine's own turn.
        try drop(w, "big.txt", Data((String(repeating: "line of a log\n", count: 90_000) + Self.value).utf8))
        let big = w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: now, archives: .later)
        #expect(big.waiting == ["F-3.txt"] && mirrored(w, "F-3.txt") == nil)
        sweep(w, Self.reader(Self.body))
        #expect(text(w, "F-3.txt")?.hasSuffix("log\n[redacted PAY_TOKEN]") == true)
    }

    /// Before the secrets are loaded nothing is mirrored anew, and what does not belong still goes.
    @Test func aSweepBeforeTheSecretsAreLoadedStillRemoves() throws {
        let dir = try tempDir(), home = dir.appending(path: "db")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let path = home.appending(path: "brahma.db").path
        let w = try W(store: try Store(path: path, migrations: .apply))
        try drop(w, "a.txt", Data("a\n".utf8)); try drop(w, "b.txt", Data("b\n".utf8))
        try store(w)
        let fresh = try Store(path: path, migrations: .apply)
        #expect(!fresh.redactor.hasLoaded)
        try FileManager.default.removeItem(at: w.mirror.appending(path: "F-2.txt"))
        try Data("planted".utf8).write(to: w.mirror.appending(path: "F-9.txt"))
        fresh.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: Store.now())
        #expect(mirrored(w, "F-9.txt") == nil && mirrored(w, "F-2.txt") == nil && mirrored(w, "F-1.txt") != nil)
        #expect(sweep(w).repaired == ["F-2.txt"])
    }

    /// Compressed data the engine can't open, and a binary that holds the value, stay out whole.
    @Test func whatCannotBeCutIsLeftOut() throws {
        let w = try W()
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0xFF]); png.append(Data(repeating: 0xC3, count: 2000))
        let clean = png
        png.append(Data(Self.value.utf8))
        try drop(w, "shot.png", png); try drop(w, "clean.png", clean)
        try store(w)
        sweep(w)
        #expect(mirrored(w, "F-1.png") == nil && mirrored(w, "F-2.png") == clean)
        #expect(try lines(w, "F-1 is not mirrored into").count == 1)
    }

    // MARK: Stopped part-way

    /// A reader that fails with an error of its own, after looking at what an engine that died there would leave.
    final class Failing: ArchiveReader, @unchecked Sendable {
        struct Failed: Error {}
        let look: () throws -> Void
        private(set) var calls = 0
        init(_ look: @escaping () throws -> Void = {}) { self.look = look }
        func members(of data: Data, wanted: @Sendable (String) -> Bool, limits: ArchiveLimits) throws -> [(name: String, data: Data)] {
            calls += 1
            try look()
            throw Failed()
        }
    }

    /// A sweep that stops while it opens an archive, or between two files, leaves nothing unchecked behind, and the next one does
    /// all of it again.
    @Test func aSweepStoppedPartWayIsDoneAgain() throws {
        struct Stopped: Error {}
        let w = try W()
        try drop(w, "bundle.zip", try Self.zip("fine\n"))
        for n in 1...3 { try drop(w, "n\(n).txt", Data("n\(n)\n\(Self.body)".utf8)) }
        let vault = try #require(try w.contentVaultBytes(1))
        sweep(w)
        try store(w)
        let before = try cursor(w)
        // Stopped after the first file was written.
        w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: Store.now(), archives: .now(Self.reader("fine\n")),
                                   afterWrite: { _ in throw Stopped() })
        #expect(try cursor(w) == before, "nothing is recorded as checked")
        #expect(text(w, "F-2.txt")?.contains(Self.value) == false && text(w, "F-3.txt")?.contains(Self.value) == true)
        // While the archive is open the text files are done, the archive is not there to be read, and nothing is recorded: what an
        // engine that dies here leaves.
        let failing = Failing { () throws -> Void in
            let recorded = try cursor(w)
            #expect(mirrored(w, "F-1.zip") == nil && recorded == before)
            for n in 2...4 { #expect(text(w, "F-\(n).txt")?.contains(Self.value) == false, "F-\(n)") }
        }
        let rows = try (1...4).map { try row(w, $0) }
        sweep(w, failing)
        #expect(failing.calls == 1 && mirrored(w, "F-1.zip") == nil)
        try w.store.writer.write { db in
            for r in rows { try db.execute(sql: "UPDATE resource SET mirrorPath = ?, mirrorSha256 = ? WHERE id = ?", arguments: [r.mirrorPath, r.mirrorSha256, r.id]) }
            try Store.setMemoryCursorPosition(db: db, companyId: w.company.id, source: Store.resourceMirrorCursor, before)
        }
        // Then one that runs to its end.
        sweep(w, Self.reader("fine\n"))
        #expect(mirrored(w, "F-1.zip") == vault)
        for n in 2...4 {
            #expect(text(w, "F-\(n).txt") == "n\(n - 1)\ntop\nkey [redacted PAY_TOKEN] end\ntwo [redacted PAY_TOKEN]\nlast\n")
            #expect(try row(w, n).mirrorSha256 == SHA256.hex(try #require(mirrored(w, "F-\(n).txt"))))
        }
        #expect(sweep(w, Self.reader("fine\n")) == ResourceMirrorResult())
    }

    func cursor(_ w: W) throws -> String {
        try w.store.writer.read { try Store.memoryCursorPosition(db: $0, companyId: w.company.id, source: Store.resourceMirrorCursor) }
    }

    // MARK: Values that did not load

    @Test func nothingUncheckedIsMirroredWhileAValueIsMissing() throws {
        let w = try W(), start = Store.now()
        try drop(w, "notes.txt", Data(Self.body.utf8))
        try store(w)
        try w.store.redactor.install(loaded: [:], failed: ["PAY_TOKEN"], version: "partial")
        sweep(w, Self.reader(""), now: start)
        #expect(mirrored(w, "F-1.txt") == nil)
        #expect(try lines(w, "a stored secret could not be read").count == 1)
        w.store.redactor.update([("PAY_TOKEN", Self.value)], version: "full")
        sweep(w, Self.reader(""), now: start)
        #expect(text(w, "F-1.txt")?.contains("[redacted PAY_TOKEN] end") == true)
    }

    /// One secret can't be read while a new one loads: the version is still the last complete load's, yet a file that passed under
    /// it may hold the new one. Nothing stays mirrored until all are read, and no file is read meanwhile.
    @Test func aPartialLoadMakesEveryFileDue() throws {
        let w = try W()
        try drop(w, "notes.txt", Data(Self.body.utf8)); try drop(w, "b.txt", Data("b\n".utf8))
        try store(w, "another-value-0123", name: "OLD")
        sweep(w); #expect(sweep(w) == ResourceMirrorResult())
        #expect(text(w, "F-1.txt") == Self.body)
        let version = w.store.redactor.version
        try w.store.redactor.install(loaded: ["\(w.company.id):PAY_TOKEN": .init(name: "PAY_TOKEN", updatedAt: Store.now(), value: Self.value)],
                                     failed: ["OLD"], version: nil)
        #expect(w.store.redactor.version == version)
        sweep(w)
        #expect(mirrored(w, "F-1.txt") == nil && mirrored(w, "F-2.txt") == nil)
        let said = try lines(w, "a stored secret could not be read")
        #expect(said.count == 1, "\(said)")
        // Steady while it lasts, however late: the vault is not read (a file gone from it is not noticed).
        for minutes in [0.0, 5, 600] {
            #expect(w.store.syncResourceMirror(companyId: w.company.id, contentVault: ContentVault(paths: BrahmaPaths(home: w.drops, workspaces: w.drops)),
                                               now: Store.now().addingTimeInterval(minutes * 60)) == ResourceMirrorResult())
        }
        #expect(try lines(w, "Could not mirror").isEmpty)
        w.store.redactor.update([("OLD", "another-value-0123"), ("PAY_TOKEN", Self.value)], version: "both")
        sweep(w)
        #expect(text(w, "F-1.txt")?.contains("[redacted PAY_TOKEN] end") == true && text(w, "F-2.txt") == "b\n")
    }

    // MARK: The engine's turn

    /// An archive that passed and then went missing, or was changed, is put back on the engine's own turn: its vault copy is known
    /// to be clean. One too large for that waits, and is said to wait, so its sweep starts.
    @Test func anArchiveThatPassedIsPutBackAtOnce() throws {
        let w = try W()
        try drop(w, "bundle.zip", try Self.zip("fine\n"))
        let vault = try #require(try w.contentVaultBytes(1)), file = w.mirror.appending(path: "F-1.zip")
        try store(w)
        sweep(w, Self.reader("fine\n")); sweep(w, Self.reader("fine\n"))
        for changed in [nil, Data("evil".utf8)] {
            try FileManager.default.removeItem(at: file)
            if let changed { try changed.write(to: file) }
            let swept = w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: Store.now(), archives: .later)
            #expect(swept.repaired == ["F-1.zip"] && swept.withheld.isEmpty, "\(swept)")
            #expect(mirrored(w, "F-1.zip") == vault)
        }
        try drop(w, "big.txt", Data(String(repeating: "line of a log\n", count: 90_000).utf8))
        sweep(w, Self.reader("fine\n"))
        try FileManager.default.removeItem(at: w.mirror.appending(path: "F-2.txt"))
        let swept = w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: Store.now(), archives: .later)
        #expect(swept.waiting.contains("F-2.txt") && swept.withheld.isEmpty, "\(swept)")
        sweep(w, Self.reader("fine\n"))
        #expect(mirrored(w, "F-2.txt") != nil)
        #expect(try lines(w, "waits for its scan").isEmpty)
    }

    /// The engine's turn reads a bounded number of bytes; the rest waits, and settles without leaving the mirror again.
    @Test func theEnginesTurnReadsABoundedNumberOfBytes() throws {
        let w = try W(), each = 900_000
        for n in 1...8 { try drop(w, "t\(n).txt", Data("\(n)\n".utf8) + Data(String(repeating: "abcdefgh\n", count: each / 9).utf8)) }
        try store(w)
        func later() -> ResourceMirrorResult {
            w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: Store.now(), archives: .later)
        }
        let first = later()
        let there = (1...8).filter { mirrored(w, "F-\($0).txt") != nil }.count
        #expect(there * each <= 4 << 20 && there > 0 && first.waiting.count == 8 - there, "\(there) \(first.waiting)")
        sweep(w, Self.reader(""))
        #expect((1...8).allSatisfy { mirrored(w, "F-\($0).txt") != nil })
        var settled = false
        for _ in 0..<3 where !settled {
            let next = later()
            #expect((1...8).allSatisfy { mirrored(w, "F-\($0).txt") != nil }, "a checked file stays")
            if next == ResourceMirrorResult() { settled = true } else { sweep(w, Self.reader("")) }
        }
        #expect(settled)
    }

    /// A binary is searched for values only: the secret patterns cost a hundred times as much, and nothing here uses them.
    @Test func aBinaryIsSearchedForValuesOnly() throws {
        let w = try W()
        try store(w)
        var bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0xFF])
        bytes.append(Data((0..<(4 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 7) }))
        try drop(w, "a.png", bytes)
        let r = try row(w, 1)
        let known = EncodedForms.expand(w.store.redactor.knownValues)
        var failure: (any Error)?
        // This thread's CPU time, the least of three runs each: a loaded machine slows a run, it never speeds one up.
        func least(_ body: () throws -> Void) -> Double {
            (0..<3).map { _ in GateLinearityTests.cpu { do { try body() } catch { failure = error } } }.min()!
        }
        let full = least { _ = try ArchiveMemberScan.scanBytes(bytes, expanded: known, chunk: ContentScan.chunkBytes) }
        let mine = least { _ = try w.store.mirrorCopy(r, bytes, archives: .later, contentVault: w.contentVault) }
        print("binary mirror scan: \(mine) s, with the patterns \(full) s")
        #expect(failure == nil && mine * 2 < full, "\(mine) s against \(full) s")
    }

    /// Any error of the reader's keeps that archive out, to be tried again, and the ones after it are checked.
    @Test func anErrorOfTheReadersKeepsOneArchiveOut() throws {
        final class FailsOnce: ArchiveReader, @unchecked Sendable {
            var failed = false
            let then: StubArchiveReader
            init(_ then: StubArchiveReader) { self.then = then }
            func members(of data: Data, wanted: @Sendable (String) -> Bool, limits: ArchiveLimits) throws -> [(name: String, data: Data)] {
                guard failed else { failed = true; throw CocoaError(.fileWriteOutOfSpace) }
                return try then.members(of: data, wanted: wanted, limits: limits)
            }
        }
        let w = try W(), start = Store.now()
        for n in 1...3 { try drop(w, "b\(n).zip", try Self.zip("fine\n")) }
        try store(w)
        sweep(w, FailsOnce(Self.reader("fine\n")), now: start)
        #expect((1...3).filter { mirrored(w, "F-\($0).zip") != nil } == [2, 3])
        #expect(try lines(w, "F-1 is not mirrored into").count == 1)
        sweep(w, Self.reader("fine\n"), now: start.addingTimeInterval(90))
        #expect(mirrored(w, "F-1.zip") != nil)
    }

    /// A row that a rescope, a taint or a removal reached while the sweep ran is not written into the mirror: not when it
    /// came before the write, nor while the file was written.
    @Test func aRowChangedDuringTheSweepIsNotWritten() throws {
        let w = try W()
        for n in 1...3 { try drop(w, "s\(n).txt", Data("s\(n)\n".utf8)) }
        for n in 1...3 { try FileManager.default.removeItem(at: w.mirror.appending(path: "F-\(n).txt")) }
        let rows = try (1...3).map { try row(w, $0) }
        let swept = w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: Store.now(), afterWrite: { name in
            try w.store.writer.write { db in
                if name == "F-1.txt" { try db.execute(sql: "UPDATE resource SET tainted = 1 WHERE id = ?", arguments: [rows[1].id]) }
                if name == "F-3.txt" { try db.execute(sql: "UPDATE resource SET removedAt = ? WHERE id = ?", arguments: [Store.now(), rows[2].id]) }
            }
        })
        #expect(mirrored(w, "F-1.txt") != nil && mirrored(w, "F-2.txt") == nil && mirrored(w, "F-3.txt") == nil)
        #expect(swept.repaired == ["F-1.txt"], "\(swept)")
        #expect(try row(w, 2).mirrorPath == nil && row(w, 3).mirrorPath == nil && row(w, 1).mirrorPath != nil)
        #expect(sweep(w) == ResourceMirrorResult())
    }

    /// Three companies, each with a file too large for the engine's turn whose mirror copy is gone.
    func waitingCompanies(_ w: World) throws -> [Company] {
        let companies = try ["Acme", "Beta", "Gamma"].map { try w.company($0) }
        let drops = try tempDir(), file = drops.appending(path: "big.txt")
        try Data(String(repeating: "line of a log\n", count: 90_000).utf8).write(to: file)
        for c in companies {
            let plan = try ResourceIntake.inspect(urls: [file], knownValues: [], agentAreas: .none)
            _ = try w.store.addResources(companyId: c.id, plan: plan, drop: ResourceDrop(trust: .vouched), contentVault: ContentVault(paths: w.paths),
                                         secretVault: MemoryVault(), knownValues: [], paths: w.paths, now: w.clock.now, owner: .test)
            try FileManager.default.removeItem(at: bigMirror(c))
        }
        return companies
    }

    func bigMirror(_ c: Company) -> URL { URL(fileURLWithPath: c.workspacePath).appending(path: ".brahma/resources/company/F-1.txt") }

    /// A row that a taint reached after its file was written, while the sweep went on, is not recorded as mirrored, and the
    /// next sweep takes the file out.
    @Test func aRowChangedAfterItsWriteIsNotRecorded() throws {
        let w = try W()
        for n in 1...2 { try drop(w, "s\(n).txt", Data("s\(n)\n".utf8)) }
        try FileManager.default.removeItem(at: w.mirror.appending(path: "F-1.txt"))
        let first = try row(w, 1)
        w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: Store.now(), beforeHash: { name in
            guard name == "F-2.txt" else { return }
            try w.store.writer.write { db in try db.execute(sql: "UPDATE resource SET tainted = 1 WHERE id = ?", arguments: [first.id]) }
        })
        #expect(try row(w, 1).mirrorPath == nil && row(w, 1).mirrorSha256 == nil)
        #expect(try row(w, 2).mirrorPath != nil)
        sweep(w)
        #expect(mirrored(w, "F-1.txt") == nil && mirrored(w, "F-2.txt") != nil)
    }

    /// A temporary file of a mirrored name (the scan's write in progress) is never taken for a stray: not by the turn's sweep
    /// while the scan runs, nor by another sweep while it is young. A stray of no mirrored name still goes, but not while the
    /// scan runs.
    @Test func aWriteInProgressIsNotAStray() throws {
        let w = try W()
        try drop(w, "a.txt", Data("a\n".utf8))
        let temp = ".F-1.txt.tmp-\(UUID().uuidString)", stray = "F-9.txt"
        for name in [temp, stray] { try Data("partial".utf8).write(to: w.mirror.appending(path: name)) }
        let held = w.store.syncResourceMirror(companyId: w.company.id, contentVault: w.contentVault, now: Store.now(), archives: .held)
        #expect(held.removed.isEmpty && held.unsafe.isEmpty, "\(held)")
        #expect(mirrored(w, temp) != nil && mirrored(w, stray) != nil)
        let swept = sweep(w)
        #expect(swept.removed == [stray] && mirrored(w, temp) != nil && mirrored(w, "F-1.txt") == Data("a\n".utf8), "\(swept)")
        #expect(try lines(w, "tmp-").isEmpty)
    }

    /// Every company whose files wait is swept after the same turn: the turn's refresh sweeps no mirror while the scan runs, it
    /// queues the company for the scan.
    @Test func everyCompanysWaitingFilesAreSwept() async throws {
        let w = try World()
        let companies = try waitingCompanies(w)
        await w.orchestrator.tick()
        try await w.orchestrator.waitUntilIdle(timeout: .seconds(300))
        for c in companies { #expect(FileManager.default.fileExists(atPath: bigMirror(c).path), "\(c.name)") }
        let (task, queue) = await (w.orchestrator.mirrorTask, w.orchestrator.mirrorQueue)
        #expect(task == nil && queue.isEmpty)
    }

    /// The engine's shutdown cancels the scan and waits for it: the company it is at is swept, the ones queued after it are not.
    @Test func theShutdownWaitsForTheMirrorScan() async throws {
        let w = try World()
        let entered = Gate()
        await w.orchestrator.setMirrorScanWillSweep { _ in
            guard !entered.opened else { return }
            entered.open()
            let cancelled = Gate()
            await withTaskCancellationHandler { await cancelled.wait() } onCancel: { cancelled.open() }
        }
        let companies = try waitingCompanies(w)
        await w.orchestrator.tick()
        #expect(await entered.wait(upTo: .seconds(120)), "the scan is at its first company")
        #expect(await w.orchestrator.mirrorQueue == companies.dropFirst().map(\.id))
        let left = await w.orchestrator.shutdown(bound: .seconds(300))
        #expect(left.isEmpty, "\(left)")
        let (task, queue) = await (w.orchestrator.mirrorTask, w.orchestrator.mirrorQueue)
        #expect(task == nil && queue.isEmpty)
        #expect(companies.map { FileManager.default.fileExists(atPath: bigMirror($0).path) } == [true, false, false])
    }

    /// While the scan runs, the engine's turn still takes out of a company's mirror what a new secret makes due: it reads and
    /// writes nothing, and the company is queued for the scan.
    @Test func theTurnTakesOutWhatIsDueWhileTheScanRuns() async throws {
        let w = try World()
        let c = try w.company("Acme")
        let drops = try tempDir(), file = drops.appending(path: "notes.txt")
        try Data(Self.body.utf8).write(to: file)
        let plan = try ResourceIntake.inspect(urls: [file], knownValues: [], agentAreas: .none)
        _ = try w.store.addResources(companyId: c.id, plan: plan, drop: ResourceDrop(trust: .vouched), contentVault: ContentVault(paths: w.paths),
                                     secretVault: MemoryVault(), knownValues: [], paths: w.paths, now: w.clock.now, owner: .test)
        let mirror = URL(fileURLWithPath: c.workspacePath).appending(path: ".brahma/resources/company/F-1.txt")
        #expect(FileManager.default.contents(atPath: mirror.path) == Data(Self.body.utf8))
        // A secret stored after the file was mirrored, while the scan of another company runs.
        w.store.redactor.update([("PAY_TOKEN", Self.value)], version: "with-pay-token")
        // A scan that runs until the test ends it: it waits on a stream, not a clock (unit tier: no sleeps).
        let (running, end) = AsyncStream<Void>.makeStream()
        let scan = Task<Void, Never> { for await _ in running {} }
        defer { end.finish(); scan.cancel() }
        await w.orchestrator.setMirrorTask(scan)
        await w.orchestrator.tick()
        #expect(!FileManager.default.fileExists(atPath: mirror.path), "the raw value is not left for agents to read")
        #expect(await w.orchestrator.mirrorQueue == [c.id])
        await w.orchestrator.setMirrorTask(nil)
    }
}

extension Orchestrator {
    func setMirrorScanWillSweep(_ hook: @escaping @Sendable (String) async -> Void) { mirrorScanWillSweep = hook }
    /// Stands in for a scan that runs; nil ends it (and its queue).
    func setMirrorTask(_ task: Task<Void, Never>?) {
        mirrorTask = task
        if task == nil { mirrorQueue = [] }
    }
}

private extension ResourceStoreTests.W {
    /// The vault copy of F-`number`.
    func contentVaultBytes(_ number: Int) throws -> Data? {
        guard let r = try store.writer.read({ try Resource.fetchOne($0, sql: "SELECT * FROM resource WHERE companyId = ? AND number = ?", arguments: [company.id, number]) }),
              let path = r.vaultPath, let sha = r.sha256 else { return nil }
        return try store.readResourceBytes(r, contentVault: contentVault, now: Store.now(), expected: (path, sha))
    }
}
