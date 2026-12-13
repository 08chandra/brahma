import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// What `stageCopy` copies (Plan S Task S11): one file, a folder (a site with `index.html`), a glTF file with the bare-name
/// siblings it names, or a preview's OpenAPI file.
public enum StageMode: String, Codable, Sendable, CaseIterable {
    case file, folder, gltf, openapi
}

/// `stageCopy`'s args (Plan S Task S11, spec §6.4.4). `source` is the resolved absolute path the engine checked (a file, a
/// folder, or for `gltf` the .gltf file, whose folder is the call's target); `ext` the source's lowercased extension (empty
/// for a folder or an OpenAPI file); `entry` the out name the engine chose for a single file (`artifact.<ext>` for a
/// tainted publisher, else the cleaned source name; ignored for a folder, whose entry is `index.html`); `remainingQuota`
/// what the company's artifacts may still take, in bytes. The engine picks every name and number; the helper picks none.
public struct StageCopyArgs: Codable, Sendable, Equatable {
    public let source: String
    public let mode: StageMode
    public let ext: String
    public let entry: String
    public let remainingQuota: Int64

    public init(source: String, mode: StageMode, ext: String, entry: String, remainingQuota: Int64) {
        self.source = source; self.mode = mode; self.ext = ext; self.entry = entry; self.remainingQuota = remainingQuota
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["source", "mode", "ext", "entry", "remainingQuota"], type: "stageCopy request")
        source = try HelperStrict.string(c, "source", max: HelperLimits.pathBytes)
        mode = try c.decode(StageMode.self, forKey: HelperKey("mode"))
        ext = try HelperStrict.string(c, "ext", max: 32)
        entry = try HelperStrict.string(c, "entry", max: HelperLimits.pathBytes)
        remainingQuota = try c.decode(Int64.self, forKey: HelperKey("remainingQuota"))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(source, forKey: HelperKey("source")); try c.encode(mode, forKey: HelperKey("mode"))
        try c.encode(ext, forKey: HelperKey("ext")); try c.encode(entry, forKey: HelperKey("entry"))
        try c.encode(remainingQuota, forKey: HelperKey("remainingQuota"))
    }
}

/// Advisory notes of the helper's parsers (spec §6.4.4: hints, never authorization): the glTF siblings it copied. (Fix round
/// 1: the zip-ratio verdict is gone; the engine runs the check on its own staged copy, `Store.zipContainerPasses`.)
public struct StageHints: Codable, Sendable, Equatable {
    public let gltfSiblings: [String]

    public init(gltfSiblings: [String]) { self.gltfSiblings = gltfSiblings }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["gltfSiblings"], type: "stageCopy hints")
        gltfSiblings = try c.decode([String].self, forKey: HelperKey("gltfSiblings"))
        guard gltfSiblings.count <= ArtifactPolicy.maxFiles, gltfSiblings.allSatisfy({ $0.utf8.count <= 255 }) else {
            throw HelperStrict.corrupt(decoder, "too many or too long glTF sibling names")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(gltfSiblings, forKey: HelperKey("gltfSiblings"))
    }
}

/// `stageCopy`'s result: the kind (`ArtifactKind`'s raw value; `text` for an OpenAPI copy) and the entry file's out name.
/// The copied files are the response's listed out files (names relative to `out/`, a folder's with their sub-folders).
public struct StageCopyResult: Codable, Sendable, Equatable {
    public let kind: String
    public let entry: String
    public let hints: StageHints

    public init(kind: String, entry: String, hints: StageHints) { self.kind = kind; self.entry = entry; self.hints = hints }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["kind", "entry", "hints"], type: "stageCopy result")
        kind = try HelperStrict.string(c, "kind", max: 32)
        entry = try HelperStrict.string(c, "entry", max: HelperLimits.pathBytes)
        hints = try c.decode(StageHints.self, forKey: HelperKey("hints"))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(kind, forKey: HelperKey("kind")); try c.encode(entry, forKey: HelperKey("entry"))
        try c.encode(hints, forKey: HelperKey("hints"))
    }
}

/// The `stageCopy` op (Plan S Task S11, spec §6.4.4): 4a's `publishArtifact` copy rules, and the preview's OpenAPI copy, inside
/// the helper, so the engine never opens an agent's file for its bytes. It writes the copy under `out/` and lists every file
/// (size, SHA-256); the engine re-checks the quiescent copy (`Store.recheckStaged`) before anything is recorded.
/// - The source is opened without following any link on its way (`O_NOFOLLOW_ANY`: the engine resolved it, so a link there
///   now was swapped in) and never blocks (`O_NONBLOCK`: a FIFO is refused by its type). Every file must be regular, have one
///   link and be this user's (`EngineFiles.copyProblem`).
/// - A file: the quota first (its size against `remainingQuota`), then its extension (a playlist, an unknown kind), the
///   per-kind cap (`ArtifactPolicy`), a .gltf over `maxGLTFJSONBytes`; counted while copied (past its cap the copy stops);
///   its first bytes must match its extension (`ArtifactSniffer`) and a zip container's central directory must pass
///   `ArchiveRatio` (no inflating).
/// - A folder: `index.html` at its top; at most `HelperLimits.StageCopy.maxEntries` entries, `maxDepth` deep; no link
///   anywhere; `.git` and `.DS_Store` left out; every file regular, not a playlist or an executable type, under its own cap
///   and the folder's (`ArtifactPolicy.maxFiles`, `maxFolderBytes`) and the quota; its content checked when its kind is known.
/// - A glTF file: as a file, then the bare-name siblings its `buffers[].uri` and `images[].uri` name (`data:` URIs stay), from
///   its own folder, each as a folder member.
/// - An OpenAPI file: regular, one link, at most `HelperLimits.StageCopy.openapiBytes`, copied as bytes.
public enum StageCopyOp {
    /// The refusal codes (`HelperRefusal.known`); the engine maps each to 4a's text (`ArtifactMessages`).
    public static let notRegular = "artifactNotRegular"
    public static let missing = "artifactMissing"
    public static let unsupported = "artifactUnsupported"
    public static let playlist = "artifactPlaylist"
    public static let fileCap = "artifactFileCap"
    public static let videoCap = "artifactVideoCap"
    public static let folderCap = "artifactFolderCap"
    public static let needsIndex = "artifactNeedsIndex"
    public static let folderSymlink = "artifactFolderSymlink"
    public static let archive = "artifactArchive"
    public static let largeGLTF = "artifactLargeGLTF"
    public static let gltfResource = "artifactGLTFResource"
    public static let gltfMissing = "artifactGLTFMissing"
    public static let mismatch = "artifactMismatch"
    public static let quota = "artifactQuota"
    public static let moved = "artifactMoved"
    public static let unreadable = "artifactUnreadable"
    public static let notStored = "artifactNotStored"
    public static let openapiTooLarge = "openapiTooLarge"

    public static let codes: Set<String> = [notRegular, missing, unsupported, playlist, fileCap, videoCap, folderCap, needsIndex,
                                            folderSymlink, archive, largeGLTF, gltfResource, gltfMissing, mismatch, quota, moved,
                                            unreadable, notStored, openapiTooLarge]

    /// Bytes an artifact archive may claim uncompressed (zip containers: xlsx, docx, pptx, key, pages, numbers, usdz).
    public static let archiveUncompressed: Int64 = 2 << 30
    /// The most of a .gltf read to find its siblings (the app's in-process glTF cap, `RendererCaps`).
    public static let maxGLTFJSONBytes = 20_971_520

    /// Sees the bytes counted so far after each chunk copied (the in-process test transport's seam; nil in the helper).
    public typealias Progress = @Sendable (Int64) -> Void

    struct Refusal: Error { let code: String; let detail: String }

    static func run(_ args: StageCopyArgs, callDir: String, progress: Progress? = nil) -> (HelperResult<StageCopyResult>, [HelperOutFile]) {
        do {
            return try stage(args, callDir: callDir, progress: progress)
        } catch let r as Refusal {
            return WorktreeOpSupport.refused(r.code, r.detail)
        } catch {
            return WorktreeOpSupport.refused(unreadable, HelperStrict.oneLine("\(error)"))
        }
    }

    private static func stage(_ args: StageCopyArgs, callDir: String, progress: Progress?) throws -> (HelperResult<StageCopyResult>, [HelperOutFile]) {
        if case .deny(let why) = HelperServer.path(args.source, callDir: nil) {
            throw Refusal(code: HelperRefusal.badPath, detail: "the source: \(why)")
        }
        guard args.remainingQuota >= 0 else { throw Refusal(code: HelperRefusal.badRequest, detail: "the remaining quota is negative") }
        let ext = args.ext.lowercased()
        let out = open(callDir + "/out", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard out >= 0 else { throw Refusal(code: notStored, detail: "the call's out folder cannot be opened") }
        defer { close(out) }
        var copier = Copier(out: out, quota: args.remainingQuota, progress: progress)
        switch args.mode {
        case .file, .gltf:
            guard isOneName(args.entry), (args.mode == .gltf) == (ext == "gltf") else {
                throw Refusal(code: HelperRefusal.badRequest, detail: "the entry is not one name, or the mode is not the extension's")
            }
            // A file's place is the file alone (the profile lets the helper read it, not its folder): opened by its path,
            // no link anywhere on the way. A glTF's place is its folder (its siblings are read from there).
            if args.mode == .file {
                let fd = try openSourceFile(args.source)
                defer { close(fd) }
                let kind = try copier.file(fd: fd, ext: ext, entry: args.entry)
                return try finish(copier, kind: kind.rawValue, entry: args.entry, siblings: [], callDir: callDir)
            }
            let parent = try openSourceDirectory((args.source as NSString).deletingLastPathComponent)
            defer { close(parent) }
            let fd = try openEntry(parent, (args.source as NSString).lastPathComponent)
            defer { close(fd) }
            try checkOpened(fd: fd, parent: parent, name: (args.source as NSString).lastPathComponent)
            let kind = try copier.file(fd: fd, ext: ext, entry: args.entry)
            let siblings = try copier.gltfSiblings(gltf: args.entry, from: parent)
            return try finish(copier, kind: kind.rawValue, entry: args.entry, siblings: siblings, callDir: callDir)
        case .folder:
            let fd = try openSourceDirectory(args.source)
            defer { close(fd) }
            try copier.folder(fd: fd)
            return try finish(copier, kind: ArtifactKind.html.rawValue, entry: "index.html", siblings: [], callDir: callDir)
        case .openapi:
            guard isOneName(args.entry) else { throw Refusal(code: HelperRefusal.badRequest, detail: "the entry is not one name") }
            let fd = try openSourceFile(args.source)
            defer { close(fd) }
            try copier.openapi(fd: fd, entry: args.entry)
            return try finish(copier, kind: ArtifactKind.text.rawValue, entry: args.entry, siblings: [], callDir: callDir)
        }
    }

    /// The listed files, each hashed from its copy under `out/` (read back by descriptor once the whole copy passed).
    private static func finish(_ copier: Copier, kind: String, entry: String, siblings: [String],
                               callDir: String) throws -> (HelperResult<StageCopyResult>, [HelperOutFile]) {
        var files: [HelperOutFile] = []
        for (name, size) in copier.copied {
            let fd = open(callDir + "/out/" + name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Refusal(code: notStored, detail: "a copy cannot be read back") }
            defer { close(fd) }
            guard let digest = sha256(fd: fd, expected: size) else { throw Refusal(code: notStored, detail: "a copy cannot be read back") }
            files.append(HelperOutFile(name: name, size: Int(size), sha256: digest))
        }
        let result = StageCopyResult(kind: kind, entry: entry, hints: StageHints(gltfSiblings: siblings))
        return (.ok(result), files)
    }

    /// The SHA-256 of the `expected` bytes at `fd`; nil when it holds another number of bytes.
    static func sha256(fd: Int32, expected: Int64) -> String? {
        var hasher = SHA256.Hasher()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var total: Int64 = 0
        while true {
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(total)) }
            if n < 0 { if errno == EINTR { continue }; return nil }
            if n == 0 { break }
            buffer.withUnsafeBytes { hasher.update(UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
            total += Int64(n)
        }
        guard total == expected else { return nil }
        return SHA256.hex(digest: hasher.finalize())
    }

    // MARK: Opening the source

    /// A directory the engine resolved, opened without following a link anywhere on its way.
    static func openSourceDirectory(_ path: String) throws -> Int32 {
        let fd = open(path, O_RDONLY | O_DIRECTORY | noFollowAny | O_CLOEXEC)
        guard fd >= 0 else {
            let err = errno
            if err == ENOENT { throw Refusal(code: missing, detail: "the source is gone") }
            throw Refusal(code: notRegular, detail: "the source's folder is not a real folder at its place")
        }
        #if !canImport(Darwin)
        guard let here = currentPath(fd), here == path else { close(fd); throw Refusal(code: moved, detail: "the source moved") }
        #endif
        return fd
    }

    /// A file the engine resolved, opened by its path without following a link anywhere on its way, never blocking.
    static func openSourceFile(_ path: String) throws -> Int32 {
        // (Darwin refuses O_NOFOLLOW_ANY together with O_NOFOLLOW: EINVAL; the former covers the last component too.)
        let fd = open(path, O_RDONLY | noFollowAny | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let err = errno
            if err == ENOENT { throw Refusal(code: missing, detail: "the source is gone") }
            throw Refusal(code: notRegular, detail: "the source cannot be opened as a file")
        }
        #if !canImport(Darwin)
        guard let here = currentPath(fd), here == path else { close(fd); throw Refusal(code: moved, detail: "the source moved") }
        #endif
        return fd
    }

    /// Plan S combine (lane B's sole-link race, on the helper's copy): the file opened as `name` in `parent` is still the
    /// single link that name holds. A hard link to another file, opened and then unlinked so the count reads 1, is refused:
    /// the name is gone or names another file (`EngineFiles.copyIssue(_:openedAt:name:)`).
    static func checkOpened(fd: Int32, parent: Int32, name: String) throws {
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw Refusal(code: notRegular, detail: "the source cannot be inspected") }
        if let issue = EngineFiles.copyIssue(st, openedAt: parent, name: name) {
            throw Refusal(code: issue.kind == .changedDuringOpen ? moved : notRegular, detail: "the source \(issue.problem)")
        }
    }

    /// `name` in `dir`, not followed and never blocking.
    static func openEntry(_ dir: Int32, _ name: String) throws -> Int32 {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let err = errno
            if err == ENOENT { throw Refusal(code: missing, detail: "the source is gone") }
            throw Refusal(code: notRegular, detail: "the source cannot be opened as a file")
        }
        return fd
    }

    #if canImport(Darwin)
    static let noFollowAny = O_NOFOLLOW_ANY
    #else
    static let noFollowAny = O_NOFOLLOW
    static func currentPath(_ fd: Int32) -> String? {
        do { return try FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/fd/\(fd)") } catch { return nil }
    }
    #endif

    static func isOneName(_ name: String) -> Bool {
        do { return try SafeFS.components(name).count == 1 } catch { return false }
    }

    /// A glTF sibling name: letters, digits, `-`, `_`, `.` and spaces, not starting with a dot, at most 200 bytes.
    public static func isBareSiblingName(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 200, !s.hasPrefix(".") else { return false }
        return s.unicodeScalars.allSatisfy { u in
            (u.isASCII && CharacterSet.alphanumerics.contains(u)) || u == "-" || u == "_" || u == "." || u == " "
        }
    }

    /// The per-file cap of a kind and its refusal code.
    static func fileCap(_ kind: ArtifactKind?) -> (Int64, String) {
        kind == .video ? (Int64(ArtifactPolicy.maxVideoBytes), videoCap) : (Int64(ArtifactPolicy.maxFileBytes), fileCap)
    }

    // MARK: Copying

    /// One call's copy into `out/`: the files copied (relative name, bytes), the folder budget and the quota left.
    struct Copier {
        let out: Int32
        let quota: Int64
        let progress: Progress?
        var copied: [(name: String, size: Int64)] = []
        var files = 0
        var bytes: Int64 = 0
        var visited = 0

        init(out: Int32, quota: Int64, progress: Progress?) { self.out = out; self.quota = quota; self.progress = progress }

        /// The single file at `fd` as `entry` (4a's `copyArtifactFile`): its kind.
        mutating func file(fd: Int32, ext: String, entry: String) throws -> ArtifactKind {
            var st = stat()
            guard fstat(fd, &st) == 0 else { throw Refusal(code: notRegular, detail: "the source cannot be inspected") }
            if st.st_mode & S_IFMT == S_IFREG, Int64(st.st_size) > quota { throw Refusal(code: StageCopyOp.quota, detail: "\(st.st_size)") }
            if ArtifactKind.playlistExtensions.contains(ext) { throw Refusal(code: playlist, detail: ext) }
            guard let kind = ArtifactKind.from(ext: ext) else { throw Refusal(code: unsupported, detail: ext) }
            if EngineFiles.copyProblem(st) != nil { throw Refusal(code: notRegular, detail: "the source is not a single-link regular file") }
            let (cap, capCode) = StageCopyOp.fileCap(kind)
            if Int64(st.st_size) > cap { throw Refusal(code: capCode, detail: "\(st.st_size)") }
            if ext == "gltf", st.st_size > maxGLTFJSONBytes { throw Refusal(code: largeGLTF, detail: "\(st.st_size)") }
            let total = try copyCounting(from: fd, into: out, name: entry, cap: cap, capCode: capCode)
            try checkContent(dir: out, name: entry, kind: kind, ext: ext)
            copied.append((entry, total))
            if ext == "gltf" {
                files = 1
                bytes = total
                if files > ArtifactPolicy.maxFiles || bytes > Int64(ArtifactPolicy.maxFolderBytes) { throw Refusal(code: folderCap, detail: "") }
            }
            if total > quota { throw Refusal(code: StageCopyOp.quota, detail: "\(total)") }
            return kind
        }

        /// A preview's OpenAPI file: regular, one link, at most `HelperLimits.StageCopy.openapiBytes`, copied as bytes.
        mutating func openapi(fd: Int32, entry: String) throws {
            var st = stat()
            guard fstat(fd, &st) == 0, EngineFiles.copyProblem(st) == nil else {
                throw Refusal(code: notRegular, detail: "the OpenAPI file is not a single-link regular file")
            }
            let cap = Int64(HelperLimits.StageCopy.openapiBytes)
            if Int64(st.st_size) > cap { throw Refusal(code: openapiTooLarge, detail: "\(st.st_size)") }
            let total = try copyCounting(from: fd, into: out, name: entry, cap: cap, capCode: openapiTooLarge)
            copied.append((entry, total))
        }

        /// A folder at `fd` (4a's `copyArtifactFolder`).
        mutating func folder(fd: Int32) throws {
            var index = stat()
            guard fstatat(fd, "index.html", &index, AT_SYMLINK_NOFOLLOW) == 0, index.st_mode & S_IFMT == S_IFREG else {
                throw Refusal(code: needsIndex, detail: "")
            }
            try walk(fd, out, prefix: "", depth: 0)
            // What was copied is what counts: `index.html` may have gone between the first look and the walk.
            guard copied.contains(where: { $0.name == "index.html" }) else { throw Refusal(code: needsIndex, detail: "") }
        }

        private mutating func walk(_ src: Int32, _ dst: Int32, prefix: String, depth: Int) throws {
            let maxEntries = HelperLimits.StageCopy.maxEntries
            guard let names = DirectoryListing.names(fd: src, limit: maxEntries - visited + 1) else {
                throw Refusal(code: unreadable, detail: "the folder can't be read")
            }
            for name in names.sorted() {
                visited += 1
                if visited > maxEntries { throw Refusal(code: folderCap, detail: "entries") }
                // APFS folds case: `.GIT` is the same folder as `.git`.
                if name == ".DS_Store" || name.lowercased() == ".git" { continue }
                guard isOneName(name) else { throw Refusal(code: notRegular, detail: "a name in the folder is not valid") }
                var est = stat()
                guard fstatat(src, name, &est, AT_SYMLINK_NOFOLLOW) == 0 else { throw Refusal(code: notRegular, detail: "") }
                switch est.st_mode & S_IFMT {
                case S_IFLNK:
                    throw Refusal(code: folderSymlink, detail: "")
                case S_IFDIR:
                    if depth + 1 > HelperLimits.StageCopy.maxDepth { throw Refusal(code: folderCap, detail: "depth") }
                    let child = openat(src, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { throw Refusal(code: notRegular, detail: "") }
                    defer { close(child) }
                    var cst = stat()
                    guard fstat(child, &cst) == 0, cst.st_dev == est.st_dev, cst.st_ino == est.st_ino else {
                        throw Refusal(code: moved, detail: "")
                    }
                    guard mkdirat(dst, name, 0o700) == 0 else { throw Refusal(code: notStored, detail: "a folder could not be made") }
                    let outChild = openat(dst, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard outChild >= 0 else { throw Refusal(code: notStored, detail: "a folder could not be opened") }
                    defer { close(outChild) }
                    try walk(child, outChild, prefix: prefix + name + "/", depth: depth + 1)
                case S_IFREG:
                    let file = openat(src, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard file >= 0 else { throw Refusal(code: notRegular, detail: "") }
                    defer { close(file) }
                    var fst = stat()
                    guard fstat(file, &fst) == 0, fst.st_dev == est.st_dev, fst.st_ino == est.st_ino else {
                        throw Refusal(code: moved, detail: "")
                    }
                    try checkOpened(fd: file, parent: src, name: name)
                    try member(file: file, st: fst, name: name, shownName: prefix + name, into: dst)
                default:
                    throw Refusal(code: notRegular, detail: "")
                }
            }
        }

        /// A file inside a folder or a glTF set (4a's `copyMember`).
        private mutating func member(file: Int32, st: stat, name: String, shownName: String, into dir: Int32) throws {
            if EngineFiles.copyProblem(st) != nil { throw Refusal(code: notRegular, detail: "") }
            let ext = ArtifactKind.ext(of: name)
            if ArtifactKind.playlistExtensions.contains(ext) { throw Refusal(code: playlist, detail: ext) }
            if ArtifactKind.executableExtensions.contains(ext) { throw Refusal(code: unsupported, detail: ext) }
            let kind = ArtifactKind.from(ext: ext)
            let (cap, capCode) = StageCopyOp.fileCap(kind)
            let size = Int64(st.st_size)
            if size > cap { throw Refusal(code: capCode, detail: "\(size)") }
            files += 1
            if files > ArtifactPolicy.maxFiles || bytes + size > Int64(ArtifactPolicy.maxFolderBytes) { throw Refusal(code: folderCap, detail: "") }
            if bytes + size > quota { throw Refusal(code: StageCopyOp.quota, detail: "\(bytes + size)") }
            let remaining = Int64(ArtifactPolicy.maxFolderBytes) - bytes
            let folderLimited = remaining < cap
            let copiedBytes = try copyCounting(from: file, into: dir, name: name, cap: min(cap, remaining, quota - bytes),
                                               capCode: folderLimited ? folderCap : (quota - bytes < cap ? StageCopyOp.quota : capCode))
            if let kind { try checkContent(dir: dir, name: name, kind: kind, ext: ext) }
            bytes += copiedBytes
            copied.append((shownName, copiedBytes))
        }

        /// The glTF's `buffers[].uri` and `images[].uri`, read from the copy: `data:` URIs stay embedded; anything else must be a
        /// bare file name next to it, opened from its folder without following a link. Returns the siblings copied.
        mutating func gltfSiblings(gltf: String, from parent: Int32) throws -> [String] {
            let copy = openat(out, gltf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard copy >= 0 else { throw Refusal(code: notStored, detail: "the copy cannot be read back") }
            let data = readAll(fd: copy, limit: maxGLTFJSONBytes)
            close(copy)
            guard let data, data.count <= maxGLTFJSONBytes else { throw Refusal(code: largeGLTF, detail: "") }
            // JSON that does not parse names no siblings: the .gltf alone is staged (the app's bounded loader refuses it).
            let parsed: Any?
            do { parsed = try JSONSerialization.jsonObject(with: data) } catch { parsed = nil }
            guard let json = parsed as? [String: Any] else { return [] }
            var uris: [String] = []
            for key in ["buffers", "images"] {
                for entry in json[key] as? [[String: Any]] ?? [] { if let uri = entry["uri"] as? String { uris.append(uri) } }
            }
            var seen: Set<String> = [gltf]
            var siblings: [String] = []
            for uri in uris {
                if uri.lowercased().hasPrefix("data:") { continue }
                guard isBareSiblingName(uri) else { throw Refusal(code: gltfResource, detail: uri) }
                guard seen.insert(uri).inserted else { continue }
                let file = openat(parent, uri, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                if file < 0 {
                    if errno == ENOENT { throw Refusal(code: gltfMissing, detail: uri) }
                    throw Refusal(code: notRegular, detail: "")
                }
                defer { close(file) }
                var st = stat()
                guard fstat(file, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw Refusal(code: notRegular, detail: "") }
                try StageCopyOp.checkOpened(fd: file, parent: parent, name: uri)
                try member(file: file, st: st, name: uri, shownName: uri, into: out)
                siblings.append(uri)
            }
            return siblings
        }

        /// Copies from `fd` (read with `pread` from offset 0) into a new `name` in `dir` (created `O_EXCL | O_NOFOLLOW`),
        /// counting while it copies: past `cap` it stops and refuses with `capCode`.
        func copyCounting(from fd: Int32, into dir: Int32, name: String, cap: Int64, capCode: String) throws -> Int64 {
            let target = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard target >= 0 else { throw Refusal(code: notStored, detail: "the copy could not be made") }
            defer { close(target) }
            var buffer = [UInt8](repeating: 0, count: 1 << 20)
            var total: Int64 = 0
            while true {
                let want = Int(min(Int64(buffer.count), max(cap - total, 0) + 1))
                let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, want, off_t(total)) }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw Refusal(code: unreadable, detail: "the file can't be read")
                }
                if n == 0 { break }
                total += Int64(n)
                if total > cap { throw Refusal(code: capCode, detail: "\(total)") }
                let failed = buffer.withUnsafeBytes { Spawn.writeAll(target, UnsafeRawBufferPointer(rebasing: $0[0..<n])) } != 0
                if failed { throw Refusal(code: notStored, detail: "the copy could not be written") }
                progress?(total)
            }
            return total
        }

        /// The copy's first bytes must match its extension; a zip container's central directory must not claim more than
        /// `ArchiveCaps.maxRatio` times its size or more than `archiveUncompressed`, too many entries, a link or an unsafe name.
        mutating func checkContent(dir: Int32, name: String, kind: ArtifactKind, ext: String) throws {
            let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Refusal(code: notStored, detail: "the copy cannot be read back") }
            defer { close(fd) }
            var head = [UInt8](repeating: 0, count: ArtifactSniffer.headBytes)
            let n = head.withUnsafeMutableBytes { pread(fd, $0.baseAddress, ArtifactSniffer.headBytes, 0) }
            guard n >= 0 else { throw Refusal(code: notStored, detail: "the copy cannot be read back") }
            guard ArtifactSniffer.matches(kind: kind, ext: ext, head: Data(head.prefix(n))) else { throw Refusal(code: mismatch, detail: ext) }
            guard ArtifactKind.isZipContainer(ext: ext) else { return }
            let read: ArchiveStats?
            do { read = try ArchiveRatio.stats(fd: fd) } catch { read = nil }
            guard let stats = read, stats.ratio <= Double(ArchiveCaps.maxRatio),
                  stats.uncompressedBytes <= archiveUncompressed, stats.entries <= ArchiveCaps.maxEntries,
                  !stats.hasSymlink, !stats.hasUnsafeName else {
                throw Refusal(code: archive, detail: "")
            }
        }

        /// At most `limit + 1` bytes from offset 0 of `fd`; nil when a read fails.
        func readAll(fd: Int32, limit: Int) -> Data? {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            while data.count <= limit {
                let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(data.count)) }
                if n < 0 { if errno == EINTR { continue }; return nil }
                if n == 0 { break }
                data.append(contentsOf: buffer[0..<n])
            }
            return data
        }
    }
}
