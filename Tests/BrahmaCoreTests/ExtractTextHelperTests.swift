import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan S Task S12: Office text is extracted in the helper (`extractText`): the central directory checked, one `unzip -p`, the
/// members checked against the directory, the tag strip, and capped text back. The engine never inflates a member itself.
/// These run the op's real code in process (`WorktreeTestHelper`'s transport, the real `/usr/bin/unzip`).
@Suite(.scratch, .serialized) struct ExtractTextHelperTests {
    static func zip(_ build: (inout ZipBuilder) -> Void) throws -> Data {
        var z = ZipBuilder()
        build(&z)
        let url = try tempDir().appending(path: "a-\(UUID().uuidString).zip")
        try z.write(to: url)
        return try Data(contentsOf: url)
    }

    static func reader(_ helper: HelperClient? = WorktreeTestHelper.client(WorktreeTestHelper.transport(workspaces: { [:] }))) throws -> SandboxedUnzipReader {
        let dir = try tempDir()
        return SandboxedUnzipReader(runner: UnavailableSandboxRunner(), scratch: {
            let d = dir.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])   // exec-bit fixture: a private dir, as Vault.makeTempDir
            return d
        }, helper: helper)
    }

    static let docx: @Sendable () throws -> Data = {
        try zip {
            $0.add("[Content_Types].xml", "<Types/>")
            $0.add("word/document.xml", "<?xml version=\"1.0\"?><w:document><w:body><w:p><w:r><w:t>Hello docx</w:t></w:r></w:p>"
                + "<w:p><w:r><w:t xml:space=\"preserve\">Second &amp; </w:t></w:r><w:r><w:t>para</w:t></w:r></w:p></w:body></w:document>")
        }
    }

    @Test func officeTextThroughHelper() throws {
        let r = try Self.reader()
        #expect(try TextExtract.extract(kind: .document, ext: "docx", data: try Self.docx(), archives: r) == "Hello docx\nSecond & para")
        let pptx = try Self.zip {
            $0.add("ppt/slides/slide2.xml", "<p:sld><a:p><a:r><a:t>Second slide</a:t></a:r></a:p></p:sld>")
            $0.add("ppt/slides/slide1.xml", "<p:sld><a:p><a:r><a:t>First slide</a:t></a:r></a:p></p:sld>")
        }
        #expect(try TextExtract.extract(kind: .document, ext: "pptx", data: pptx, archives: r) == "Slide 1\nFirst slide\n\nSlide 2\nSecond slide")
        let xlsx = try Self.zip {
            $0.add("xl/worksheets/sheet1.xml", "<worksheet><row><c><v>1</v></c><c><v>2</v></c></row></worksheet>")
            $0.add("xl/sharedStrings.xml", "<sst><si><t>Name</t></si></sst>")
        }
        #expect(try TextExtract.extract(kind: .spreadsheet, ext: "xlsx", data: xlsx, archives: r) == "Name\n\nSheet 1\n1\t2\t")   // each cell ends in a tab, as before S12
        // Not UTF-8: decoded with U+FFFD, never refused.
        let odd = try Self.zip { $0.entries.append(ZipBuilder.Entry(name: "word/document.xml", data: Data([0x3C, 0x77, 0x3A, 0x70, 0x3E, 0xFF, 0xFE, 0x41, 0x3C, 0x2F, 0x77, 0x3A, 0x70, 0x3E]))) }
        #expect(try TextExtract.extract(kind: .document, ext: "docx", data: odd, archives: r) == "\u{FFFD}\u{FFFD}A")
    }

    @Test func refusalsKeepC2aTexts() throws {
        let r = try Self.reader()
        let bomb = try Self.zip { $0.add("word/document.xml", String(repeating: "a", count: 2000), declaredSize: 2000 * 150 + 100_000) }
        #expect(throws: ArchiveReadError.refused("this archive expands too much to preview safely")) {
            try TextExtract.extract(kind: .document, ext: "docx", data: bomb, archives: r)
        }
        let links = try Self.zip { $0.add("word/document.xml", "x", symlink: true) }
        #expect(throws: ArchiveReadError.refused("this archive contains unsafe paths")) {
            try TextExtract.extract(kind: .document, ext: "docx", data: links, archives: r)
        }
        #expect(throws: ArchiveReadError.refused("this archive can't be read")) {
            try TextExtract.extract(kind: .document, ext: "docx", data: Data("PK not a zip".utf8), archives: r)
        }
    }

    /// The helper unavailable: metadata only (as C2a's no-unzip path), never an error and never the engine unzipping.
    @Test func failingTransportGivesMetadataOnly() throws {
        let data = try Self.docx()
        let text = try TextExtract.extract(kind: .document, ext: "docx", data: data, archives: try Self.reader(.unavailable("test: no helper")))
        #expect(text == TextExtract.metadata(kind: .document, bytes: data.count))
        #expect(try TextExtract.extract(kind: .document, ext: "docx", data: data, archives: UnavailableArchiveReader())
            == TextExtract.metadata(kind: .document, bytes: data.count))
    }

    /// Text over 64 KiB comes back as the out file `text`, whole.
    @Test func huge2MiBTextGoesViaFile() throws {
        let line = String(repeating: "x", count: 1023)
        let body = (0..<2048).map { _ in "<w:p><w:t>\(line)</w:t></w:p>" }.joined()
        let docx = try Self.zip { $0.add("word/document.xml", "<w:document><w:body>\(body)</w:body></w:document>") }
        let text = try TextExtract.extract(kind: .document, ext: "docx", data: docx, archives: try Self.reader())
        #expect(text.utf8.count == 2048 * 1024 - 1 && text.hasPrefix(line + "\n"))
        // The op itself: out file, not inline.
        let call = try tempDir().appending(path: "call", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: call.appending(path: "out"), withIntermediateDirectories: true)
        let held = try tempDir().appending(path: "held.docx")
        try docx.write(to: held)
        let (result, files) = ExtractTextOp.run(ExtractTextArgs(held: SandboxPath.resolve(held.path), kind: "document", ext: "docx"),
                                                callDir: SandboxPath.resolve(call.path))
        guard case .ok(let r) = result else { Issue.record("\(result)"); return }
        #expect(r.text == nil && r.textFile?.name == ExtractTextOp.textName && files.count == 1 && !r.truncated)
    }

    /// A member claiming 200 MiB+ is refused from the central directory inside the helper; nothing is inflated, so the
    /// process grows by far less than 20 MB.
    @Test func bombRefusedInsideHelper() throws {
        let bomb = try Self.zip { $0.add("word/document.xml", String(repeating: "a", count: 4096), declaredSize: ArchiveCaps.maxUncompressed + 1) }
        let before = Self.residentBytes()
        #expect(throws: ArchiveReadError.refused("this archive expands too much to preview safely")) {
            try TextExtract.extract(kind: .document, ext: "docx", data: bomb, archives: try Self.reader())
        }
        #expect(Self.residentBytes() - before < 20 << 20)
        // The op refuses an unzip that is not the system one, and an extension with no Office text.
        let call = try tempDir()
        let (other, _) = ExtractTextOp.run(ExtractTextArgs(held: "/etc/hosts", kind: "document", ext: "docx", unzip: "/tmp/unzip"), callDir: call.path)
        guard case .refused(let a) = other else { Issue.record("not refused"); return }
        #expect(a.code == HelperRefusal.badRequest)
        let (txt, _) = ExtractTextOp.run(ExtractTextArgs(held: "/etc/hosts", kind: "text", ext: "txt"), callDir: call.path)
        guard case .refused(let b) = txt else { Issue.record("not refused"); return }
        #expect(b.code == HelperRefusal.badRequest)
    }

    // MARK: S12 review minors

    /// The op on `zip` as `ext`, in process (the held copy written under a fresh tempDir).
    static func op(_ zip: Data, ext: String = "docx") throws -> (HelperResult<ExtractTextResult>, [HelperOutFile]) {
        let call = try tempDir().appending(path: "call", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: call.appending(path: "out"), withIntermediateDirectories: true)
        let held = try tempDir().appending(path: "held.\(ext)")
        try zip.write(to: held)
        return ExtractTextOp.run(ExtractTextArgs(held: SandboxPath.resolve(held.path), kind: "document", ext: ext), callDir: SandboxPath.resolve(call.path))
    }

    /// A real deflated zip made by `/usr/bin/zip` from `files` (name → bytes), in their order.
    static func realZip(_ files: [(String, Data)]) throws -> Data {
        let dir = try tempDir().appending(path: "src-\(UUID().uuidString)", directoryHint: .isDirectory)
        for (name, data) in files {
            let url = dir.appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = dir
        p.arguments = ["-q", "-X", "-9", "out.zip"] + files.map(\.0)
        try p.run()
        TestReap.wait(p, limit: TestReap.runLimit)
        return try Data(contentsOf: dir.appending(path: "out.zip"))
    }

    /// (4) A directory that understates a member: unzip's output passes the declared size, and the op refuses (the stream is
    /// cut at the directory's sizes); the engine gets C2a's text, never the member.
    @Test func lyingDirectoryIsCut() throws {
        let lying = try Self.zip { $0.add("word/document.xml", "<w:p><w:t>" + String(repeating: "y", count: 8000) + "</w:t></w:p>", declaredSize: 100) }
        let (result, files) = try Self.op(lying)
        guard case .refused(let r) = result else { Issue.record("not refused: \(result)"); return }
        #expect([ExtractTextOp.expands, ExtractTextOp.unreadable].contains(r.code), "\(r)")
        #expect(files.isEmpty)
    }

    /// S10 fix round 2 (minors): a run of invalid UTF-8 between tags decodes to three bytes per input byte (U+FFFD); a run
    /// decodes only as many input bytes as the output has room for, and the text returned is cut to exactly the limit (at a
    /// character's start). A run of entities (`&amp;` shrinks) cut at the limit is still marked cut.
    @Test func invalidBytesNeverExpandPastTheLimit() {
        let limit = 1000
        var xml = Array("<a>".utf8) + [UInt8](repeating: 0xFF, count: 1_000_000) + Array("</a>".utf8)
        let cut = xml.withUnsafeBufferPointer { OfficeText.strip($0, lineBreaks: [], tabs: [], limit: limit) }
        #expect(cut.cut)
        #expect(cut.text.utf8.count <= limit, "\(cut.text.utf8.count) bytes kept for a limit of \(limit)")
        #expect(cut.text.utf8.count > limit - 3 && cut.text.unicodeScalars.allSatisfy { $0 == "\u{FFFD}" })
        xml = Array("<a>".utf8) + Array(String(repeating: "&amp;", count: 2000).utf8) + Array("</a>".utf8)
        let entities = xml.withUnsafeBufferPointer { OfficeText.strip($0, lineBreaks: [], tabs: [], limit: limit) }
        #expect(entities.cut, "a run cut at the limit is marked cut, whatever it decoded to")
        #expect(entities.text.utf8.count <= limit)
    }

    /// The unlimited strip (`stripTags`, `limit: .max`, the secret gate's archive scan) never overflows its run cap.
    @Test func unlimitedStripKeepsEveryRun() {
        #expect(OfficeText.stripTags("<a>hello</a><b>world</b>", lineBreaks: ["a"], tabs: []) == "hello\nworld")
    }

    /// (4) A member whose bytes are not the directory's CRC-32: refused (`archiveUnreadable`).
    @Test func crcMismatchRefused() throws {
        var zip = try Self.zip { $0.add("word/document.xml", "<w:p><w:t>checked</w:t></w:p>") }
        // The CRC field of the local header (offset 14) and of the central header (offset 16), both flipped.
        func flip(_ signature: [UInt8], _ offset: Int) {
            guard let at = zip.firstRange(of: Data(signature))?.lowerBound else { Issue.record("no header"); return }
            zip[at + offset] ^= 0xFF
        }
        flip([0x50, 0x4b, 0x03, 0x04], 14)
        flip([0x50, 0x4b, 0x01, 0x02], 16)
        let (result, _) = try Self.op(zip)
        guard case .refused(let r) = result else { Issue.record("not refused: \(result)"); return }
        #expect(r.code == ExtractTextOp.unreadable, "\(r)")
        #expect(throws: ArchiveReadError.refused("this archive can't be read")) {
            try TextExtract.extract(kind: .document, ext: "docx", data: zip, archives: try Self.reader())
        }
    }

    /// (4)+(5) Text over 8 MiB: cut there (`truncated`), and the engine's text says so at its end.
    @Test func truncatedTextIsMarked() throws {
        let line = String(repeating: "z", count: 1023)
        let body = (0..<(9 << 10)).map { _ in "<w:p><w:t>\(line)</w:t></w:p>" }.joined()
        let docx = try Self.zip { $0.add("word/document.xml", "<w:document><w:body>\(body)</w:body></w:document>") }
        let (result, _) = try Self.op(docx)
        guard case .ok(let r) = result else { Issue.record("\(result)"); return }
        #expect(r.truncated && r.textFile != nil)
        let text = try TextExtract.extract(kind: .document, ext: "docx", data: docx, archives: try Self.reader())
        #expect(text.hasSuffix("\n" + ExtractTextOp.cutMarker), "\(text.suffix(80))")
        #expect(text.utf8.count <= ExtractTextOp.maxTextBytes + ExtractTextOp.cutMarker.utf8.count + 1)
        #expect(ExtractTextOp.cutMarker == "(extracted text cut at 8 MiB)")
    }

    /// (6) Inline text is judged by its JSON-escaped size: 40 KiB of control characters (6 bytes each escaped) travels as the
    /// out file; 40 KiB of plain text stays inline.
    @Test func controlHeavyTextGoesViaFile() throws {
        let controls = String(repeating: "\u{1}", count: 40 << 10)
        let (heavy, _) = try Self.op(try Self.zip { $0.add("word/document.xml", "<w:p><w:t>\(controls)</w:t></w:p>") })
        guard case .ok(let h) = heavy else { Issue.record("\(heavy)"); return }
        #expect(h.text == nil && h.textFile != nil)
        let (plain, _) = try Self.op(try Self.zip { $0.add("word/document.xml", "<w:p><w:t>\(String(repeating: "p", count: 40 << 10))</w:t></w:p>") })
        guard case .ok(let q) = plain else { Issue.record("\(plain)"); return }
        #expect(q.text?.utf8.count == 40 << 10 && q.textFile == nil)
        #expect(ExtractTextOp.jsonEscapedBytes("a\u{1}\"/\\é") == 1 + 6 + 2 + 2 + 2 + 2)
    }

    /// (2) A deflated docx near the ratio cap whose one member is 30 MiB of text: the helper streams it (one member buffered,
    /// the strip stopped at 8 MiB) and grows by far less than the member's size several times over.
    /// Measured in a process of its own: here the suites beside it would count too, and what they freed could hide a growth.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/zip"), "no /usr/bin/zip"))
    func nearRatioCapDocxStaysUnderMemoryBound() async throws {
        let paragraph = "<w:p><w:t>" + String(repeating: "a", count: 1000) + "</w:t></w:p>"
        var xml = Data("<w:document><w:body>".utf8)
        let one = Data(paragraph.utf8)
        while xml.count < 30 << 20 { xml.append(one) }
        xml.append(Data("</w:body></w:document>".utf8))
        // Incompressible padding brings the ratio under the cap (100): about 86.
        var pad = Data(count: 330 << 10)
        pad.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let docx = try Self.realZip([("word/document.xml", xml), ("word/media/pad.bin", pad)])
        let probe = try tempDir().appending(path: "probe.docx")
        try docx.write(to: probe)
        let stats = try ArchiveRatio.stats(url: probe)
        #expect(stats.ratio > 50 && stats.ratio < Double(ArchiveCaps.maxRatio), "ratio \(stats.ratio)")
        let held = try tempDir().appending(path: "held.docx"), call = try tempDir().appending(path: "call", directoryHint: .isDirectory)
        try docx.write(to: held)
        try FileManager.default.createDirectory(at: call.appending(path: "out"), withIntermediateDirectories: true)
        await #expect(processExitsWith: .success) { [held = SandboxPath.resolve(held.path) as String, call = SandboxPath.resolve(call.path) as String] in
            let peak = ExtractTextHelperTests.PeakResident(), before = ExtractTextHelperTests.residentBytes()
            peak.start()
            let (result, _) = ExtractTextOp.run(ExtractTextArgs(held: held, kind: "document", ext: "docx"), callDir: call)
            peak.stop()
            guard case .ok(let r) = result else { Issue.record("\(result)"); return }
            #expect(r.truncated)
            let grown = peak.max - before
            #expect(before > 0 && grown < 80 << 20, "the op grew by \(grown >> 20) MiB for a 30 MiB member")
        }
    }

    /// About 5 MB of deflated docx (words of random letters), and its XML's size (S12b: `HelperBenchTests` too).
    static func fiveMBDocx() throws -> (docx: Data, xmlBytes: Int) {
        // Words of random letters: about 5 MB deflated.
        var rng = SystemRandomNumberGenerator()
        var words: [String] = []
        for _ in 0..<12 {
            words.append("<w:p>" + (0..<200).map { _ in
                "<w:r><w:t>" + String((0..<8).map { _ in Character(UnicodeScalar(UInt8.random(in: 97...122, using: &rng))) }) + " </w:t></w:r>"
            }.joined() + "</w:p>")
        }
        var doc = Data("<w:document><w:body>".utf8)
        var n = 0
        while doc.count < 9 << 20 {
            var line = Data((0..<4096).map { _ in UInt8.random(in: 97...122, using: &rng) })
            line.insert(contentsOf: Data("<w:p><w:t>".utf8), at: 0)
            line.append(Data("</w:t></w:p>".utf8))
            doc.append(line)
            doc.append(Data(words[n % words.count].utf8))
            n += 1
        }
        doc.append(Data("</w:body></w:document>".utf8))
        return (try Self.realZip([("word/document.xml", doc)]), doc.count)
    }

    /// (3) The 5 MB docx bench (BRAHMA_BENCH): the op, in process, well inside its 25 s and within 2 s.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BRAHMA_BENCH"] == "1" && FileManager.default.isExecutableFile(atPath: "/usr/bin/zip"),
                   "BRAHMA_BENCH=1 only, with /usr/bin/zip"))
    func fiveMBDocxBench() throws {
        let (docx, xml) = try Self.fiveMBDocx()
        let start = AwakeTime.uptime()
        let (result, _) = try Self.op(docx)
        let seconds = AwakeTime.uptime() - start
        guard case .ok = result else { Issue.record("\(result)"); return }
        print("| extractText \(docx.count >> 10) KiB docx (\(xml >> 20) MiB of XML) | ≤ 2000 ms | \(String(format: "%.0f", seconds * 1000)) ms |")
        #expect(seconds <= 2, "a \(docx.count >> 20) MB docx took \(seconds) s")
    }

    /// The peak resident size while it runs (sampled every 2 ms on its own thread).
    final class PeakResident: @unchecked Sendable {
        private let lock = NSLock()
        private var peak = 0
        private var running = false
        private var thread: Thread?
        var max: Int { lock.withLock { peak } }
        func start() {
            lock.withLock { running = true; peak = ExtractTextHelperTests.residentBytes() }
            let t = Thread { [self] in
                while lock.withLock({ running }) {
                    let now = ExtractTextHelperTests.residentBytes()
                    lock.withLock { peak = Swift.max(peak, now) }
                    Thread.sleep(forTimeInterval: 0.002)
                }
            }
            thread = t
            t.start()
        }
        func stop() {
            let now = ExtractTextHelperTests.residentBytes()
            lock.withLock { running = false; peak = Swift.max(peak, now) }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    static func residentBytes() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.resident_size) : 0
    }
}
