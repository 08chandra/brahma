import Foundation

/// `extractText`'s args (Plan S Task S12, spec §6.4.4): the held copy of an Office file the engine wrote (an absolute path,
/// the call's one target, read-only), its extension (`docx`, `xlsx`, `pptx`) and the unzip to run (`/usr/bin/unzip` only).
/// `kind` is the artifact kind the engine sniffed (carried for the record; the extension decides the members).
/// Plan S Task S12b: with `members` (the plain names wanted, at most `ExtractTextOp.maxMembers`) and `maxBytes` (their total
/// declared size at most), the op hands back those members' bytes as out files instead of text (the secret scan's read);
/// `ext` is then any archive's.
public struct ExtractTextArgs: Codable, Sendable, Equatable {
    public let held: String
    public let kind: String
    public let ext: String
    public let unzip: String
    public let members: [String]?
    public let maxBytes: Int?

    public init(held: String, kind: String, ext: String, unzip: String = ExtractTextOp.unzip, members: [String]? = nil, maxBytes: Int? = nil) {
        self.held = held; self.kind = kind; self.ext = ext; self.unzip = unzip; self.members = members; self.maxBytes = maxBytes
    }

    static let textKeys: Set<String> = ["held", "kind", "ext", "unzip"]
    static let memberKeys: Set<String> = textKeys.union(["members", "maxBytes"])

    public init(from decoder: any Decoder) throws {
        let probe = try decoder.container(keyedBy: HelperKey.self)
        let reading = probe.contains(HelperKey("members"))
        let c = try HelperStrict.container(decoder, keys: reading ? Self.memberKeys : Self.textKeys, type: "extractText request")
        held = try HelperStrict.string(c, "held", max: HelperLimits.pathBytes)
        kind = try HelperStrict.string(c, "kind", max: 32)
        ext = try HelperStrict.string(c, "ext", max: 16)
        unzip = try HelperStrict.string(c, "unzip", max: HelperLimits.pathBytes)
        guard reading else { members = nil; maxBytes = nil; return }
        let names = try c.decode([String].self, forKey: HelperKey("members"))
        let bytes = try c.decode(Int.self, forKey: HelperKey("maxBytes"))
        guard !names.isEmpty, names.count <= ExtractTextOp.maxMembers, names.allSatisfy({ !$0.isEmpty && $0.utf8.count <= ExtractTextOp.maxNameBytes }),
              (0...ArchiveCaps.maxUncompressed).contains(bytes) else {
            throw HelperStrict.corrupt(decoder, "an extractText members request names 1 to \(ExtractTextOp.maxMembers) members of at most "
                                       + "\(ExtractTextOp.maxNameBytes) bytes each, and at most \(ArchiveCaps.maxUncompressed) bytes")
        }
        members = names; maxBytes = bytes
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(held, forKey: HelperKey("held")); try c.encode(kind, forKey: HelperKey("kind"))
        try c.encode(ext, forKey: HelperKey("ext")); try c.encode(unzip, forKey: HelperKey("unzip"))
        if let members, let maxBytes {
            try c.encode(members, forKey: HelperKey("members")); try c.encode(maxBytes, forKey: HelperKey("maxBytes"))
        }
    }
}

/// `extractText`'s result: the text inline when it is at most `ExtractTextOp.inlineBytes`, else the out file `textFile`
/// (UTF-8); `truncated` when it was cut at `ExtractTextOp.maxTextBytes`. Plan S Task S12b: a members read has neither text
/// nor `textFile`, and `members` names the members read, in archive order, the n-th as the out file `m<n>`.
public struct ExtractTextResult: Codable, Sendable, Equatable {
    public let text: String?
    public let textFile: HelperOutFile?
    public let truncated: Bool
    public let members: [String]?

    public init(text: String?, textFile: HelperOutFile?, truncated: Bool, members: [String]? = nil) {
        self.text = text; self.textFile = textFile; self.truncated = truncated; self.members = members
    }

    public init(from decoder: any Decoder) throws {
        let probe = try decoder.container(keyedBy: HelperKey.self)
        let read = probe.contains(HelperKey("members"))
        let c = try HelperStrict.container(decoder, keys: read ? ["text", "textFile", "truncated", "members"] : ["text", "textFile", "truncated"],
                                           type: "extractText result")
        text = try c.decodeNil(forKey: HelperKey("text")) ? nil : HelperStrict.string(c, "text", max: ExtractTextOp.inlineBytes)
        textFile = try c.decodeNil(forKey: HelperKey("textFile")) ? nil : c.decode(HelperOutFile.self, forKey: HelperKey("textFile"))
        truncated = try c.decode(Bool.self, forKey: HelperKey("truncated"))
        if read {
            let names = try c.decode([String].self, forKey: HelperKey("members"))
            guard text == nil, textFile == nil, !truncated, names.count <= ExtractTextOp.maxMembers,
                  names.allSatisfy({ !$0.isEmpty && $0.utf8.count <= ExtractTextOp.maxNameBytes }) else {
                throw HelperStrict.corrupt(decoder, "a members read has no text and at most \(ExtractTextOp.maxMembers) member names")
            }
            members = names
        } else {
            members = nil
            guard (text == nil) != (textFile == nil) else { throw HelperStrict.corrupt(decoder, "exactly one of text and textFile") }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        if let text { try c.encode(text, forKey: HelperKey("text")) } else { try c.encodeNil(forKey: HelperKey("text")) }
        if let textFile { try c.encode(textFile, forKey: HelperKey("textFile")) } else { try c.encodeNil(forKey: HelperKey("textFile")) }
        try c.encode(truncated, forKey: HelperKey("truncated"))
        if let members { try c.encode(members, forKey: HelperKey("members")) }
    }
}

/// The `extractText` op (Plan S Task S12, spec §6.4.1/§6.4.4): what C2b's `SandboxedUnzipReader` and `TextExtract` did in the
/// engine, now inside the helper, so the engine only ever receives capped text.
/// 1. The held copy: a regular file at its place (no link), at most `maxHeldBytes`, mapped (never copied whole).
/// 2. The central directory (`ArchiveRatio.stats`, nothing inflated): over `ArchiveCaps`, a symlink entry or an unsafe name
///    refuses (`archiveExpands`, `archiveUnsafe`); records that do not agree refuse (`archiveUnreadable`).
/// 3. The members the extension wants (docx `word/document.xml`; xlsx `xl/sharedStrings.xml` and `xl/worksheets/sheet<n>.xml`;
///    pptx `ppt/slides/slide<n>.xml`), plain names only, at most `maxMembers`, each declared within `maxMemberBytes`.
/// 4. One `/usr/bin/unzip -p` (each `[` as `[[]`), its output streamed (S12 review minor 2): cut at the declared sizes, one
///    member buffered at a time, its CRC-32 checked against the directory and its text stripped as it completes; the stream
///    stops once the text passes `maxTextBytes` (`truncated`). Peak memory: one member (≤ `maxMemberBytes`) and the text.
/// 5. The text, inline when its JSON-escaped size is at most `inlineBytes`, else the out file `text`.
public enum ExtractTextOp {
    public static let unzip = "/usr/bin/unzip"
    /// Text whose JSON-escaped size is up to this many bytes travels in the response; longer text as the out file `text`.
    public static let inlineBytes = 64 << 10
    public static let maxTextBytes = 8 << 20
    /// What the engine appends to text cut at `maxTextBytes` (S12 review minor 5).
    public static let cutMarker = "(extracted text cut at 8 MiB)"
    public static let maxHeldBytes = 200 << 20
    public static let maxMembers = 200
    /// A member name's longest (`OfficeText.isPlain`); the engine also keeps one request's names within `maxNameTotal`.
    public static let maxNameBytes = 512
    public static let maxNameTotal = 40 << 10
    /// One member's declared size at most (S12 review minor 2: one member is buffered at a time).
    public static let maxMemberBytes = 32 << 20
    public static let timeout: Duration = .seconds(25)
    public static let textName = "text"

    /// The refusal codes (`HelperRefusal.known`), each one of C2a's texts in the engine.
    public static let expands = "archiveExpands"
    public static let unsafe = "archiveUnsafe"
    public static let unreadable = "archiveUnreadable"
    public static let tooLong = "archiveTooLong"

    /// How a streamed run ended: its exit status (-1 when it could not be started or was stopped), whether it ran out of
    /// `timeout`, and whether the consumer stopped it.
    public struct StreamOutcome: Sendable {
        public var status: Int32
        public var timedOut: Bool
        public var stopped: Bool
    }

    /// Runs unzip, handing each piece of its standard output to `consume` as it arrives; `consume` returns false to stop the
    /// run (it is then killed). `(program, argv after argv[0], timeout, call dir, consume)`.
    public typealias Streamer = @Sendable (_ program: String, _ arguments: [String], _ timeout: Duration, _ callDir: String,
                                           _ consume: (UnsafeRawBufferPointer) -> Bool) -> StreamOutcome

    static let live: Streamer = { program, arguments, timeout, callDir, consume in
        let failed = StreamOutcome(status: -1, timedOut: false, stopped: false)
        let pipe: (read: Int32, write: Int32)
        do { pipe = try Spawn.pipePair() } catch { return failed }
        let child: Spawn.Child
        do {
            child = try Spawn.start(program, arguments, cwd: URL(fileURLWithPath: callDir, isDirectory: true), env: HelperEnv.make(callDir: callDir),
                                    stdout: .descriptor(pipe.write))
        } catch {
            close(pipe.read); close(pipe.write)
            return failed
        }
        close(pipe.write)
        defer { close(pipe.read) }
        let deadline = AwakeTime.uptime() + Spawn.seconds(timeout)
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var timedOut = false, stopped = false
        reading: while true {
            let left = deadline - AwakeTime.uptime()
            if left <= 0 { timedOut = true; break }
            var pfd = pollfd(fd: pipe.read, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(min(left * 1000, 100)))
            if ready < 0 { if errno == EINTR { continue }; break }
            if ready == 0 { continue }
            let n = buffer.withUnsafeMutableBytes { read(pipe.read, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; break }
            if n == 0 { break reading }
            let more = buffer.withUnsafeBytes { consume(UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
            if !more { stopped = true; break }
        }
        // The end of its output: it has exited or exits now; past the deadline (or stopped), it is killed.
        while !timedOut, !stopped, child.isAlive() {
            if AwakeTime.uptime() >= deadline { timedOut = true; break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        if timedOut || stopped { _ = child.signal(SIGKILL) }
        let raw = child.waitStatus()
        return StreamOutcome(status: timedOut || stopped ? -1 : ProcessGroupChild.exitCode(raw), timedOut: timedOut, stopped: stopped)
    }

    /// The held copy's central directory, read as both modes read it (steps 1–2), or the refusal.
    enum Held {
        case entries([ZipDirectory.Entry])
        case refused(code: String, detail: String)
    }

    static func held(_ path: String) -> Held {
        if case .deny(let why) = HelperServer.path(path, callDir: nil) { return .refused(code: HelperRefusal.badPath, detail: "the held copy: \(why)") }
        guard SandboxPath.resolve(path) == path, SandboxPath.kind(path) == .file else {
            return .refused(code: HelperRefusal.notInPlace, detail: "the held copy is not a regular file at its place")
        }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .refused(code: unreadable, detail: "the held copy cannot be opened") }
        defer { close(fd) }
        let stats: ArchiveStats
        do { stats = try ArchiveRatio.stats(fd: fd) } catch let e as ArchiveError {
            return .refused(code: e == .unsafePaths ? unsafe : e == .expandsTooMuch ? expands : unreadable, detail: e.message)
        } catch {
            return .refused(code: unreadable, detail: "the archive can't be read")
        }
        if let refusal = ArchiveRatio.refusal(stats) {
            return .refused(code: refusal == .unsafePaths ? unsafe : expands, detail: refusal.message)
        }
        var st = stat()
        guard fstat(fd, &st) == 0, Int(st.st_size) <= maxHeldBytes else { return .refused(code: expands, detail: "the held copy is over its cap") }
        guard let data = mapped(fd, size: Int(st.st_size)) else { return .refused(code: unreadable, detail: "the held copy cannot be read") }
        do { return .entries(try ZipDirectory.entries(of: data)) } catch {
            return .refused(code: unreadable, detail: "the archive's directory can't be read")
        }
    }

    static func run(_ args: ExtractTextArgs, callDir: String, streamer: Streamer = live) -> (HelperResult<ExtractTextResult>, [HelperOutFile]) {
        typealias S = WorktreeOpSupport
        guard args.unzip == unzip else { return S.refused(HelperRefusal.badRequest, "the unzip is not \(unzip)") }
        if let names = args.members, let maxBytes = args.maxBytes {
            return readMembers(args.held, names: names, maxBytes: maxBytes, callDir: callDir, streamer: streamer)
        }
        let ext = args.ext.lowercased()
        guard let wanted = OfficeText.wanted(ext: ext) else { return S.refused(HelperRefusal.badRequest, "no text is extracted from .\(HelperStrict.oneLine(ext, max: 16))") }
        // 1–2. The held bytes and the central directory.
        let entries: [ZipDirectory.Entry]
        switch held(args.held) {
        case .refused(let code, let detail): return S.refused(code, detail)
        case .entries(let found): entries = found
        }
        // 3. The members wanted.
        let chosen = Array(entries.filter { !$0.isDirectory && !$0.isSymlink && OfficeText.isPlain($0.name) && wanted($0.name) }.prefix(maxMembers))
        guard !chosen.isEmpty else { return finish("", truncated: false, callDir: callDir) }
        guard chosen.allSatisfy({ $0.uncompressedSize <= maxMemberBytes }) else { return S.refused(expands, "a member expands past the cap") }
        // 4. One unzip run, streamed and checked against the directory member by member.
        var texts: [(name: String, text: String)] = []
        var textBytes = 0
        var member: [UInt8] = []
        var index = 0
        var failure: (code: String, detail: String)?
        var truncated = false
        /// The member at `index` is whole: its CRC-32, then its text. False when the stream should stop.
        func complete() -> Bool {
            let entry = chosen[index]
            guard ZipCRC.of(member) == entry.crc else { failure = (unreadable, "a member's CRC-32 is not the directory's"); return false }
            let (text, cut) = member.withUnsafeBufferPointer { OfficeText.memberText(ext: ext, $0, limit: maxTextBytes - textBytes) }
            texts.append((entry.name, text))
            textBytes += text.utf8.count
            index += 1
            member = []
            if cut || textBytes > maxTextBytes { truncated = true; return false }
            return true
        }
        /// Empty members complete at once; the next one gets its buffer, sized from the directory.
        func advance() -> Bool {
            while index < chosen.count, chosen[index].uncompressedSize == 0 { guard complete() else { return false } }
            if index < chosen.count { member.reserveCapacity(chosen[index].uncompressedSize) }
            return true
        }
        var outcome = StreamOutcome(status: 0, timedOut: false, stopped: true)
        if advance() {
            outcome = streamer(unzip, ["-p", args.held] + chosen.map { OfficeText.literal($0.name) }, timeout, callDir) { chunk in
                var at = 0
                while at < chunk.count {
                    guard index < chosen.count else { failure = (expands, "unzip's output passed the declared sizes"); return false }
                    let take = min(chosen[index].uncompressedSize - member.count, chunk.count - at)
                    member.append(contentsOf: chunk[at..<(at + take)])
                    at += take
                    if member.count == chosen[index].uncompressedSize {
                        guard complete(), advance() else { return false }
                    }
                }
                return true
            }
        }
        if let failure { return S.refused(failure.code, failure.detail) }
        if !truncated {
            if outcome.timedOut { return S.refused(tooLong, "unzip took too long") }
            guard outcome.status == 0, index == chosen.count, member.isEmpty else { return S.refused(unreadable, "unzip did not give the declared members") }
        }
        // 5. The text.
        return finish(OfficeText.assemble(ext: ext, texts: texts), truncated: truncated, callDir: callDir)
    }

    // MARK: Members (Plan S Task S12b)

    /// The members named `names` (and plain), each a file entry by C2b's rule (ruling 30: a directory is a `/`-named entry
    /// holding nothing; a symlink is never one), in archive order, at most `maxMembers`, declared within `maxBytes` together;
    /// one `unzip -p` run, streamed straight into the out files `m<n>` (never a member in memory), each cut at its declared
    /// size, its CRC-32 checked against the directory and its SHA-256 taken as it is written. Refusals as `extractText`'s.
    static func readMembers(_ path: String, names: [String], maxBytes: Int, callDir: String,
                            streamer: Streamer) -> (HelperResult<ExtractTextResult>, [HelperOutFile]) {
        typealias S = WorktreeOpSupport
        let entries: [ZipDirectory.Entry]
        switch held(path) {
        case .refused(let code, let detail): return S.refused(code, detail)
        case .entries(let found): entries = found
        }
        let wanted = Set(names)
        let chosen = Array(entries.filter { entry in
            let directory = PathBytes.hasTrailingSlash(entry.name) && entry.compressedSize == 0 && entry.uncompressedSize == 0
            return !directory && !entry.isSymlink && OfficeText.isPlain(entry.name) && wanted.contains(entry.name)
        }.prefix(maxMembers))
        guard !chosen.isEmpty else { return (.ok(ExtractTextResult(text: nil, textFile: nil, truncated: false, members: [])), []) }
        guard chosen.reduce(0, { $0 + $1.uncompressedSize }) <= maxBytes else { return S.refused(expands, "the members expand past the cap") }
        var files: [HelperOutFile] = []
        var index = 0
        var writer: MemberWriter?
        var failure: (code: String, detail: String)?
        // A CRC-32 that is not the directory's refuses the read, but only once the stream ended: a directory that understates a
        // member shows as output past the declared sizes (`expands`, as the engine's byte cap read it before S12b).
        var badCRC = false
        /// The member at `index` is whole: its size and CRC-32 against the directory, then its out file listed.
        func complete() -> Bool {
            guard let done = writer?.finish() else {
                failure = (unreadable, "a member could not be written")
                return false
            }
            if done.crc != chosen[index].crc { badCRC = true }
            files.append(done.file)
            writer = nil
            index += 1
            return true
        }
        /// The next member's out file opened; empty members complete at once.
        func advance() -> Bool {
            while index < chosen.count {
                guard let next = MemberWriter(name: "m\(index)", callDir: callDir) else {
                    failure = (unreadable, "a member could not be written")
                    return false
                }
                writer = next
                guard chosen[index].uncompressedSize == 0 else { return true }
                guard complete() else { return false }
            }
            return true
        }
        var outcome = StreamOutcome(status: 0, timedOut: false, stopped: true)
        if advance(), index < chosen.count {
            outcome = streamer(unzip, ["-p", path] + chosen.map { OfficeText.literal($0.name) }, timeout, callDir) { chunk in
                var at = 0
                while at < chunk.count {
                    guard index < chosen.count, var current = writer else { failure = (expands, "unzip's output passed the declared sizes"); return false }
                    let take = min(chosen[index].uncompressedSize - current.written, chunk.count - at)
                    guard current.append(UnsafeRawBufferPointer(rebasing: chunk[at..<(at + take)])) else {
                        failure = (unreadable, "a member could not be written")
                        return false
                    }
                    writer = current
                    at += take
                    if current.written == chosen[index].uncompressedSize {
                        guard complete(), advance() else { return false }
                    }
                }
                return true
            }
        }
        writer?.abandon()
        if let failure { return S.refused(failure.code, failure.detail) }
        if outcome.timedOut { return S.refused(tooLong, "unzip took too long") }
        if badCRC { return S.refused(unreadable, "a member's CRC-32 is not the directory's") }
        guard index == chosen.count, outcome.status == 0 else {
            return S.refused(unreadable, "unzip did not give the declared members")
        }
        return (.ok(ExtractTextResult(text: nil, textFile: nil, truncated: false, members: chosen.map(\.name))), files)
    }

    /// One member's out file, written as unzip's output arrives: its CRC-32 and SHA-256 kept as it grows.
    struct MemberWriter {
        let name: String
        let fd: Int32
        var written = 0
        var crc: UInt32 = 0xFFFF_FFFF
        var hasher = SHA256.Hasher()

        init?(name: String, callDir: String) {
            let fd = open("\(callDir)/out/\(name)", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            self.name = name; self.fd = fd
        }

        mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
            guard Spawn.writeAll(fd, bytes) == 0 else { return false }
            for b in bytes { crc = ZipCRC.table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
            hasher.update(bytes)
            written += bytes.count
            return true
        }

        /// Closed; its CRC-32 and the out file.
        mutating func finish() -> (crc: UInt32, file: HelperOutFile) {
            close(fd)
            return (crc ^ 0xFFFF_FFFF, HelperOutFile(name: name, size: written, sha256: SHA256.hex(digest: hasher.finalize())))
        }

        /// Closed unfinished (the call dir goes with the call).
        func abandon() { close(fd) }
    }

    /// The held copy mapped read-only (its pages read as they are touched, never copied whole), or nil.
    static func mapped(_ fd: Int32, size: Int) -> Data? {
        guard size > 0 else { return Data() }
        guard let base = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), base != MAP_FAILED else { return nil }
        return Data(bytesNoCopy: base, count: size, deallocator: .unmap)
    }

    /// The bytes `text` takes as a JSON string's content (S12 review minor 6), as `JSONEncoder` writes it: a control character
    /// as `\u00XX` (6; counted so even where a short escape exists), `"`, `\` and `/` escaped (2), every other byte as is.
    public static func jsonEscapedBytes(_ text: String) -> Int {
        text.utf8.reduce(0) { sum, b in sum + (b < 0x20 ? 6 : (b == 0x22 || b == 0x5C || b == 0x2F) ? 2 : 1) }
    }

    /// The text as the result: inline when its JSON-escaped size is at most `inlineBytes`, else the out file; cut at
    /// `maxTextBytes` (on a character boundary).
    static func finish(_ text: String, truncated: Bool, callDir: String) -> (HelperResult<ExtractTextResult>, [HelperOutFile]) {
        var text = text
        var truncated = truncated
        if text.utf8.count > maxTextBytes {
            var cut = Array(text.utf8.prefix(maxTextBytes))
            while !cut.isEmpty, String(bytes: cut, encoding: .utf8) == nil { cut.removeLast() }
            text = String(decoding: cut, as: UTF8.self)
            truncated = true
        }
        guard jsonEscapedBytes(text) > inlineBytes else { return (.ok(ExtractTextResult(text: text, textFile: nil, truncated: truncated)), []) }
        guard let file = WorktreeOpSupport.outFile(Data(text.utf8), name: textName, callDir: callDir) else {
            return WorktreeOpSupport.refused(unreadable, "the text could not be written")
        }
        return (.ok(ExtractTextResult(text: nil, textFile: file, truncated: truncated)), [file])
    }
}

/// The Office text rules (moved from BrahmaCore's `TextExtract`, Plan S Task S12): which members an extension reads, and the
/// linear tag strip (no XML parser, no entity expansion beyond the five predefined entities, once).
public enum OfficeText {
    /// The members `ext` reads; nil for an extension with no Office text.
    public static func wanted(ext: String) -> (@Sendable (String) -> Bool)? {
        switch ext {
        case "docx": return { PathBytes.equal($0, "word/document.xml") }
        case "xlsx": return { PathBytes.equal($0, "xl/sharedStrings.xml") || isNumbered($0, "xl/worksheets/sheet") }
        case "pptx": return { isNumbered($0, "ppt/slides/slide") }
        default: return nil
        }
    }

    /// The text of `parts` (the members `wanted` chose, in archive order) for `ext`.
    public static func text(ext: String, parts: [(name: String, data: Data)]) -> String {
        assemble(ext: ext, texts: parts.map { part in
            (part.name, [UInt8](part.data).withUnsafeBufferPointer { memberText(ext: ext, $0, limit: .max).text })
        })
    }

    /// One member's text for `ext`, stripped from its bytes; the strip stops once the text passes `limit` bytes (`cut`).
    static func memberText(ext: String, _ bytes: UnsafeBufferPointer<UInt8>, limit: Int) -> (text: String, cut: Bool) {
        switch ext {
        case "docx": return strip(bytes, lineBreaks: ["w:p", "w:br"], tabs: ["w:tab"], limit: limit)
        case "xlsx": return strip(bytes, lineBreaks: ["si", "row"], tabs: ["c"], limit: limit)
        case "pptx": return strip(bytes, lineBreaks: ["a:p"], tabs: [], limit: limit)
        default: return ("", false)
        }
    }

    /// The members' texts (archive order) as `ext`'s text: docx's joined by lines; xlsx's shared strings, then each sheet in
    /// number order under `Sheet <n>`; pptx's slides in number order under `Slide <n>`.
    static func assemble(ext: String, texts: [(name: String, text: String)]) -> String {
        switch ext {
        case "docx":
            return texts.map(\.text).joined(separator: "\n")
        case "xlsx":
            return ordered(texts, prefix: "xl/worksheets/sheet").map { part in
                PathBytes.equal(part.name, "xl/sharedStrings.xml") ? part.text : "Sheet \(number(part.name, "xl/worksheets/sheet") ?? 0)\n" + part.text
            }.joined(separator: "\n\n")
        case "pptx":
            return ordered(texts, prefix: "ppt/slides/slide").map { part in
                "Slide \(number(part.name, "ppt/slides/slide") ?? 0)\n" + part.text
            }.joined(separator: "\n\n")
        default:
            return ""
        }
    }

    /// The text between tags, in one pass: the closing tag of a name in `lineBreaks` (or such an empty element) ends a line,
    /// one in `tabs` adds a tab; every other tag is dropped. `&amp; &lt; &gt; &quot; &apos;` are decoded once; nothing else is
    /// expanded. Trailing line ends are trimmed.
    public static func stripTags(_ xml: String, lineBreaks: Set<String>, tabs: Set<String> = []) -> String {
        Array(xml.utf8).withUnsafeBufferPointer { strip($0, lineBreaks: lineBreaks, tabs: tabs, limit: .max).text }
    }

    /// `stripTags` over UTF-8 bytes (S12 review minor 3: linear, no `Character` walk). Tags and entities are ASCII, so each
    /// run of text between tags is decoded as UTF-8 on its own (an invalid byte as U+FFFD, as decoding the whole member first
    /// did). An unclosed `<` ends the text. Stops once the text passes `limit` bytes (`cut`), the text cut to at most `limit`.
    static func strip(_ b: UnsafeBufferPointer<UInt8>, lineBreaks: Set<String>, tabs: Set<String>, limit: Int) -> (text: String, cut: Bool) {
        let breaks = Set(lineBreaks.map { Array($0.utf8) }), tabNames = Set(tabs.map { Array($0.utf8) })
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0B || c == 0x0C }
        var out = ""
        var i = 0, run = 0
        let n = b.count
        // S10 fix round 2 (minors): a run decodes at most as many input bytes as the output still has room for (plus one, so
        // passing the limit shows): an invalid byte becomes three (U+FFFD), so an uncapped run could grow about 3× past the
        // limit before the check. True when the run was cut there (the text is then cut, whatever it decoded to).
        func appendRun(_ from: Int, _ to: Int) -> Bool {
            // `room` never overflows at an unlimited `limit` (`.max`, `stripTags`): the +1 is added only once it is below the
            // run's length.
            let room = max(0, limit - out.utf8.count)
            let end = to - from > room ? from + room + 1 : to
            out += decodeEntities(UnsafeBufferPointer(rebasing: b[from..<end]))
            return end < to
        }
        // The text cut to at most `limit` bytes, at a character's start (S10 round 2 minors: the bound is exactly the limit).
        func capped() -> String {
            let bytes = Array(out.utf8)
            guard bytes.count > limit else { return out }
            var end = limit
            while end > 0, bytes[end] & 0xC0 == 0x80 { end -= 1 }
            return String(decoding: bytes[..<end], as: UTF8.self)
        }
        while i < n {
            guard b[i] == 0x3C else { i += 1; continue }
            var close = i + 1
            while close < n, b[close] != 0x3E { close += 1 }
            guard close < n else { break }
            if i > run, appendRun(run, i) { return (capped(), true) }
            if out.utf8.count > limit { return (capped(), true) }
            var s = i + 1, e = close
            let closing = s < e && b[s] == 0x2F
            let empty = e > s && b[e - 1] == 0x2F
            if closing { s += 1 }
            if empty { e -= 1 }
            e = max(e, s)
            if closing || empty {
                var end = s
                while end < e, !isSpace(b[end]) { end += 1 }
                let name = Array(b[s..<end])
                if breaks.contains(name) { out += "\n" } else if tabNames.contains(name) { out += "\t" }
            }
            i = close + 1
            run = i
        }
        if i > run, appendRun(run, min(i, n)) { return (capped(), true) }
        if out.utf8.count > limit { return (capped(), true) }
        while out.hasSuffix("\n") { out.removeLast() }
        return (out, false)
    }

    /// The five predefined entities decoded once in a run of text bytes, then the run as UTF-8.
    static func decodeEntities(_ run: UnsafeBufferPointer<UInt8>) -> String {
        guard run.contains(0x26) else { return String(decoding: run, as: UTF8.self) }
        let entities: [([UInt8], UInt8)] = [(Array("&amp;".utf8), 0x26), (Array("&lt;".utf8), 0x3C), (Array("&gt;".utf8), 0x3E),
                                            (Array("&quot;".utf8), 0x22), (Array("&apos;".utf8), 0x27)]
        var bytes: [UInt8] = []
        bytes.reserveCapacity(run.count)
        var i = 0
        while i < run.count {
            if run[i] == 0x26, let hit = entities.first(where: { e in i + e.0.count <= run.count && run[i..<(i + e.0.count)].elementsEqual(e.0) }) {
                bytes.append(hit.1)
                i += hit.0.count
            } else {
                bytes.append(run[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func isNumbered(_ name: String, _ prefix: String) -> Bool { number(name, prefix) != nil }

    /// `<prefix><n>.xml` → n.
    static func number(_ name: String, _ prefix: String) -> Int? {
        guard let digits = PathBytes.dropping(name, prefix: prefix).flatMap({ PathBytes.dropping($0, suffix: ".xml") }) else { return nil }
        guard !digits.isEmpty, digits.count <= 6, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return nil }
        return Int(digits)
    }

    /// Unnumbered parts first (shared strings), then numbered ones in number order.
    static func ordered<T>(_ parts: [(name: String, text: T)], prefix: String) -> [(name: String, text: T)] {
        parts.sorted { (number($0.name, prefix) ?? -1, $0.name) < (number($1.name, prefix) ?? -1, $1.name) }
    }

    /// A member name `unzip` can be asked for literally: `[A-Za-z0-9._/-[]]` only, no empty, `.` or `..` component, not
    /// absolute, no leading `-` (`literal` escapes its `[`).
    static func isPlain(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 512, !PathBytes.isAbsolute(name), !name.hasPrefix("-"),
              name.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x2E, 0x2D, 0x5F, 0x2F, 0x5B, 0x5D].contains($0) })
        else { return false }
        return PathBytes.components(name, omittingEmpty: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// `name` as an `unzip` pattern that matches only itself: each `[` becomes the class `[[]` (a lone `]` is literal).
    static func literal(_ name: String) -> String { name.replacingOccurrences(of: "[", with: "[[]") }
}
