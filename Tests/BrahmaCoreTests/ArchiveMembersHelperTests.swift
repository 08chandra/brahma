import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S12b: the secret scan's archive members are read in the helper (`extractText` with `members`): the central
/// directory checked, one `unzip -p`, each member streamed into an out file and checked against the directory's size and
/// CRC-32 there, then checked again in the engine. These run the op's real code in process (`WorktreeTestHelper`'s
/// transport, the real `/usr/bin/unzip`); the engine never runs unzip itself.
@Suite(.scratch, .serialized) struct ArchiveMembersHelperTests {
    /// The requests a transport saw, as the helper reads them.
    final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [(op: HelperOp, bytes: Data)] = []
        var all: [(op: HelperOp, bytes: Data)] { lock.withLock { seen } }
        func add(_ op: HelperOp, _ bytes: Data) { lock.withLock { seen.append((op, bytes)) } }
        /// The `extractText` args of every request seen.
        func extractArgs() throws -> [ExtractTextArgs] {
            try all.filter { $0.op == .extractText }.map { try JSONDecoder().decode(HelperRequest<ExtractTextArgs>.self, from: $0.bytes).args }
        }
    }

    static func transport(_ requests: Requests? = nil) -> InProcessHelperTransport {
        var t = WorktreeTestHelper.transport(workspaces: { [:] })
        if let requests { t.onRequest = { requests.add($0, $1) } }
        return t
    }

    static func reader(_ transport: InProcessHelperTransport = ArchiveMembersHelperTests.transport()) throws -> SandboxedUnzipReader {
        try ExtractTextHelperTests.reader(WorktreeTestHelper.client(transport))
    }

    /// A transport whose every call (async or blocking) fails with `error`.
    struct ErrorTransport: HelperTransport {
        let inner: InProcessHelperTransport
        let error: HelperError
        var helperDirectory: URL { inner.helperDirectory }
        func policyBaseline() -> SandboxBaseline { inner.policyBaseline() }
        func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                                limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> { throw error }
        func callBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                                        limits: HelperLimits.Op) throws(HelperError) -> HelperTransportReply<R> { throw error }
    }

    static func text(_ members: [(name: String, data: Data)]) -> [String] { members.map { "\($0.name)=\(String(decoding: $0.data, as: UTF8.self))" } }

    /// The members come back from the helper by name, in archive order, `[` taken literally; the request names exactly the
    /// plain file entries wanted, with the read's byte cap; `wanted` narrows it; a flagged directory with data (ruling 30) is a
    /// file and comes back; a real directory entry does not.
    @Test func membersReadInTheHelper() throws {
        let requests = Requests()
        let reader = try Self.reader(Self.transport(requests))
        let zip = try SecretGateTests.zip { z in z.add("a.txt", "alpha"); z.add("b/[c].txt", "bravo charlie") }
        #expect(Self.text(try reader.members(of: zip, wanted: { _ in true }, limits: .standard)) == ["a.txt=alpha", "b/[c].txt=bravo charlie"])
        let args = try #require(try requests.extractArgs().first)
        #expect(args.members == ["a.txt", "b/[c].txt"] && args.maxBytes == ArchiveLimits.standard.bytes && args.unzip == "/usr/bin/unzip")
        #expect(args.held.hasSuffix("/archive.zip"))
        #expect(Self.text(try reader.members(of: zip, wanted: { $0 == "b/[c].txt" }, limits: .standard)) == ["b/[c].txt=bravo charlie"])
        #expect(try requests.extractArgs().last?.members == ["b/[c].txt"])
        // Nothing wanted: no call.
        let calls = requests.all.count
        #expect(try reader.members(of: zip, wanted: { _ in false }, limits: .standard).isEmpty)
        #expect(requests.all.count == calls)
        // Ruling 30: an entry flagged as a directory that holds data is a file; a `/`-named empty entry is not.
        let flagged = try SecretGateTests.zip { z in z.add("dir/", "", mode: 0o040755); z.add("secret.txt", "placeholder", mode: 0o040755) }
        #expect(Self.text(try reader.members(of: flagged, wanted: { _ in true }, limits: .standard)) == ["secret.txt=placeholder"])
    }

    /// Real deflated members (`/usr/bin/zip -9`) through the helper, each whole.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/zip"), "no /usr/bin/zip"))
    func deflatedMembersWhole() throws {
        let line = "line of a deflated member\n"
        let zip = try ExtractTextHelperTests.realZip((0..<5).map { ("m\($0).txt", Data(String(repeating: line, count: 400).utf8)) })
        let members = try Self.reader().members(of: zip, wanted: { _ in true }, limits: .standard)
        #expect(members.map(\.name) == (0..<5).map { "m\($0).txt" })
        #expect(members.allSatisfy { $0.data == Data(String(repeating: line, count: 400).utf8) })
    }

    /// The engine trusts nothing the helper says: a reply naming other members, an out file whose bytes are not the ones
    /// listed, or one more file than members: unreadable, never a member.
    @Test func forgedRepliesRefused() throws {
        let zip = try SecretGateTests.zip { z in z.add("a.txt", "alpha"); z.add("b.txt", "bravo") }
        func forged(_ forge: @escaping @Sendable (Data, URL) -> Data) throws -> SandboxedUnzipReader {
            var t = Self.transport()
            t.forge = { op, response, callDir in op == .extractText ? forge(response, callDir) : response }
            return try Self.reader(t)
        }
        @Sendable func swapped(_ response: Data, _ a: String, _ b: String) -> Data {
            Data(String(decoding: response, as: UTF8.self).replacingOccurrences(of: a, with: b).utf8)
        }
        let renamed = try forged { response, _ in swapped(response, "\"a.txt\"", "\"z.txt\"") }
        #expect(throws: ArchiveReadError.unreadable) { try renamed.members(of: zip, wanted: { _ in true }, limits: .standard) }
        let reordered = try forged { response, _ in swapped(swapped(swapped(response, "\"a.txt\"", "\"@\""), "\"b.txt\"", "\"a.txt\""), "\"@\"", "\"b.txt\"") }
        #expect(throws: ArchiveReadError.unreadable) { try reordered.members(of: zip, wanted: { _ in true }, limits: .standard) }
        // The first member's bytes rewritten after the helper listed them (same length): the listed SHA-256 no longer holds.
        let rewritten = try forged { response, callDir in
            try? Data("ALPHA".utf8).write(to: callDir.appending(path: "out/m0"))
            return response
        }
        #expect(throws: ArchiveReadError.unreadable) { try rewritten.members(of: zip, wanted: { _ in true }, limits: .standard) }
        // The helper's own check: bytes whose CRC-32 is not the directory's.
        var crc = zip
        guard let at = crc.firstRange(of: Data([0x50, 0x4b, 0x01, 0x02]))?.lowerBound,
              let local = crc.firstRange(of: Data([0x50, 0x4b, 0x03, 0x04]))?.lowerBound else { Issue.record("no headers"); return }
        crc[at + 16] ^= 0xFF; crc[local + 14] ^= 0xFF
        #expect(throws: ArchiveReadError.unreadable) { try Self.reader().members(of: crc, wanted: { _ in true }, limits: .standard) }
    }

    /// C2a's secret-scan texts: an archive that expands too much or names unsafe paths (refused before the helper runs), a
    /// member that can't be decoded, a helper that could not run (none, unavailable, busy) or ran out of time.
    @Test func refusalsKeepC2aTexts() throws {
        let requests = Requests()
        let reader = try Self.reader(Self.transport(requests))
        let bomb = try SecretGateTests.zip { $0.add("a.txt", String(repeating: "a", count: 2000), declaredSize: 2000 * 150 + 100_000) }
        #expect(throws: ArchiveReadError.refused("this archive expands too much to preview safely")) {
            try reader.members(of: bomb, wanted: { _ in true }, limits: .standard)
        }
        let small = try SecretGateTests.zip { $0.add("a.txt", String(repeating: "a", count: 2000)) }
        #expect(throws: ArchiveReadError.refused("this archive expands too much to preview safely")) {
            try reader.members(of: small, wanted: { _ in true }, limits: ArchiveLimits(bytes: 1000, ratio: ArchiveLimits.maxRatio))
        }
        let links = try SecretGateTests.zip { $0.add("a.txt", "x", symlink: true) }
        #expect(throws: ArchiveReadError.refused("this archive contains unsafe paths")) {
            try reader.members(of: links, wanted: { _ in true }, limits: .standard)
        }
        #expect(requests.all.isEmpty, "nothing was refused by the helper that the directory already refuses")
        let corrupt = try SecretGateTests.zip { $0.add("doc.txt", "this is not a deflate stream at all", method: 8) }
        #expect(throws: ArchiveReadError.refused("this archive can't be read")) {
            try reader.members(of: corrupt, wanted: { _ in true }, limits: .standard)
        }
        let couldNotRun = ArchiveReadError.refused("the archive reader could not run, so this archive can't be scanned for secrets")
        #expect(throws: couldNotRun) { try ExtractTextHelperTests.reader(nil).members(of: small, wanted: { _ in true }, limits: .standard) }
        #expect(throws: couldNotRun) {
            try ExtractTextHelperTests.reader(.unavailable("test: no helper")).members(of: small, wanted: { _ in true }, limits: .standard)
        }
        for (error, expected) in [(HelperError.busy, couldNotRun),
                                  (.timedOut, ArchiveReadError.refused("this archive took too long to scan for secrets")),
                                  (.failed("test"), ArchiveReadError.refused("this archive can't be read"))] {
            let failing = ErrorTransport(inner: Self.transport(), error: error)
            #expect(throws: expected, "\(error)") {
                try ExtractTextHelperTests.reader(WorktreeTestHelper.client(failing)).members(of: small, wanted: { _ in true }, limits: .standard)
            }
        }
    }

    /// The op itself on a members request: out files `m<n>` (0600), listed with their sizes and SHA-256s, in archive order;
    /// a total over `maxBytes`, a directory that understates a member (unzip's output passes it), a bad request.
    @Test func opWritesMembersAsOutFiles() throws {
        let zip = try SecretGateTests.zip { z in z.add("a.txt", "alpha"); z.add("empty.txt", ""); z.add("b.txt", "bravo") }
        let (result, files) = try Self.op(zip, members: ["b.txt", "a.txt", "empty.txt"], maxBytes: 1000)
        guard case .ok(let r) = result else { Issue.record("\(result)"); return }
        #expect(r.members == ["a.txt", "empty.txt", "b.txt"] && r.text == nil && r.textFile == nil)
        #expect(files.map(\.name) == ["m0", "m1", "m2"] && files.map(\.size) == [5, 0, 5])
        #expect(files[0].sha256 == SHA256.hex(Data("alpha".utf8)))
        let (over, _) = try Self.op(zip, members: ["a.txt", "b.txt"], maxBytes: 9)
        guard case .refused(let o) = over else { Issue.record("not refused: \(over)"); return }
        #expect(o.code == ExtractTextOp.expands)
        let lying = try SecretGateTests.zip { $0.add("a.txt", String(repeating: "y", count: 8000), declaredSize: 100) }
        let (cut, cutFiles) = try Self.op(lying, members: ["a.txt"], maxBytes: 1 << 20)
        guard case .refused(let c) = cut else { Issue.record("not refused: \(cut)"); return }
        #expect([ExtractTextOp.expands, ExtractTextOp.unreadable].contains(c.code), "\(c)")
        #expect(cutFiles.isEmpty)
        // A members request is strict: names and the cap together, within their bounds.
        for json in [#"{"held":"/a","kind":"archive","ext":"zip","unzip":"/usr/bin/unzip","members":["a"]}"#,
                     #"{"held":"/a","kind":"archive","ext":"zip","unzip":"/usr/bin/unzip","members":[],"maxBytes":1}"#,
                     #"{"held":"/a","kind":"archive","ext":"zip","unzip":"/usr/bin/unzip","members":["a"],"maxBytes":-1}"#] {
            #expect(throws: DecodingError.self, "\(json)") { try JSONDecoder().decode(ExtractTextArgs.self, from: Data(json.utf8)) }
        }
        let text = ExtractTextArgs(held: "/a", kind: "document", ext: "docx")
        #expect(!String(decoding: try JSONEncoder().encode(text), as: UTF8.self).contains("members"), "a text request is unchanged on the wire")
    }

    /// The op run in process on `data` held in a temp file, as a members read.
    static func op(_ data: Data, members: [String], maxBytes: Int) throws -> (HelperResult<ExtractTextResult>, [HelperOutFile]) {
        let call = try tempDir().appending(path: "call", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: call.appending(path: "out"), withIntermediateDirectories: true)
        let held = try tempDir().appending(path: "held.zip")
        try data.write(to: held)
        return ExtractTextOp.run(ExtractTextArgs(held: SandboxPath.resolve(held.path), kind: "archive", ext: "zip", members: members, maxBytes: maxBytes),
                                 callDir: SandboxPath.resolve(call.path))
    }
}

/// Plan S Task S12b fix round 1: the members read through the built `brahma-helper` under Seatbelt (not bench-gated): an
/// archive's wanted members come back whole and in archive order, a bomb is refused before anything runs, and the vault's
/// temp area is left empty.
@Suite(.scratch, .serialized, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"),
       .enabled(if: LiveHelperPlace.outsideClaudeTemp, LiveHelperPlace.skip))
struct ArchiveMembersLiveTests {
    @Test func membersReadByTheLiveHelper() throws {
        let home = try Scratch.homeDir().resolvedForSandbox
        let paths = BrahmaPaths(home: home.appending(path: "home"), workspaces: home.appending(path: "ws"))
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let vault = Vault(paths: paths, companyId: "c1", content: ContentVault(paths: paths))
        let reader = SandboxedUnzipReader(runner: UnavailableSandboxRunner(), scratch: { try vault.makeTempDir() },
                                          helper: try HelperLiveTests.live(paths.home))
        let big = String(repeating: "token=abc123 ", count: 20_000)
        let archive = try SecretGateTests.zip {
            $0.add("b/second.txt", big)
            $0.add("a/first.env", "API_KEY=sk-live-0000")
            $0.add("skip.bin", "not wanted")
        }
        let members = try reader.members(of: archive, wanted: { !$0.hasSuffix(".bin") }, limits: .standard)
        #expect(members.map(\.name) == ["b/second.txt", "a/first.env"])
        #expect(String(decoding: members[0].data, as: UTF8.self) == big)
        #expect(String(decoding: members[1].data, as: UTF8.self) == "API_KEY=sk-live-0000")
        // A bomb: refused by the engine's check of the directory, as C2a's "expands" refusal.
        let bomb = try SecretGateTests.zip { $0.add("a.txt", String(repeating: "a", count: 2000), declaredSize: 2000 * 150 + 100_000) }
        #expect(throws: ArchiveReadError.expands) { try reader.members(of: bomb, wanted: { _ in true }, limits: .standard) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.tmpDir.path).isEmpty)
    }
}
