import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Why `SafeFS` refused an agent-named path. Every case is a refusal, never a retry.
public enum SafeFSError: Error, Equatable, Sendable {
    /// A component is empty, `.`/`..`, or holds NUL, a control, bidi or zero-width character.
    case badPath
    /// The final entry is not a regular file (a directory, a device, a pipe).
    case notRegular
    /// A link on the way or at the end: a symbolic link, or a file with another hard link.
    case linked
    /// The file sits on another device than the workspace.
    case crossDevice
    /// The file is larger than the cap the caller gave.
    case tooLarge(Int)
    /// A place agents may not share from (`home`, `checks`, team notes, an unlisted `.brahma` child) or not this user's file.
    case notAllowed
    /// Another agent's lab or notes file (its handle, ASCII-sanitized).
    case privateTo(String)
    /// A path outside `.brahma/` named through `open(workspacePath:)`: tracked files go through git.
    case notInPlace
    /// `createExclusive` found the name taken (by anything: a file, a link, a directory).
    case exists
    /// Anything else (does not exist, cannot be opened or read, cannot be created), with the reason.
    case io(String)
}

/// Where an opened file was found, decided by inode.
public enum SafeFSPlace: Equatable, Sendable {
    case worktree(key: String)
    case ownLab
    case ownNotes
    /// `"artifacts"`, `"progress"`, `"handoffs"` or `"resources/company"`.
    case brahmaChild(String)
}

/// One opened file: its bytes come from the descriptor that was checked, never from its path again.
public final class SafeFile: @unchecked Sendable {
    public let size: Int
    public let place: SafeFSPlace
    /// The owner's execute bit (for the git mode of a worktree file: `100755`, else `100644`).
    public let executable: Bool
    /// The modification time `fstat` reported on the opened descriptor (Plan C Task C5b: a changes view's last edit).
    public let modifiedAt: Date
    private let fd: Int32

    fileprivate init(fd: Int32, size: Int, place: SafeFSPlace, executable: Bool, modifiedAt: Date) {
        self.fd = fd; self.size = size; self.place = place; self.executable = executable; self.modifiedAt = modifiedAt
    }
    deinit { close(fd) }

    /// The first `size` bytes (as checked when opened), 64 KiB at a time, from the held descriptor (`pread`); a file that shrank
    /// since gives what is left. Nothing is held in memory beyond one chunk.
    public func forEachChunk(_ body: (UnsafeRawBufferPointer) throws -> Void) throws {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var offset = 0
        while offset < size {
            let want = min(buffer.count, size - offset), at = off_t(offset)
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, want, at) }
            if n < 0 { if errno == EINTR { continue }; throw SafeFSError.io("cannot be read (\(String(cString: strerror(errno))))") }
            if n == 0 { break }
            try buffer.withUnsafeBytes { try body(UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
            offset += n
        }
    }

    /// The first `size` bytes (as checked when opened).
    public func readAll() throws -> Data {
        var out = Data(capacity: size)
        try forEachChunk { out.append(contentsOf: $0) }
        return out
    }

    public func sha256() throws -> String { SHA256.hex(try readAll()) }

    /// Writes the bytes to `toFD` (which the caller owns and closes), one chunk at a time.
    public func copy(toFD: Int32) throws {
        try forEachChunk { raw in
            var offset = 0
            while offset < raw.count {
                let n = Foundation.write(toFD, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 { if errno == EINTR { continue }; throw SafeFSError.io("cannot be copied (\(String(cString: strerror(errno))))") }
                offset += n
            }
        }
    }
}

/// The one way the engine opens a file an AGENT named: a path under `.brahma/` (a share, a hand-off, a lab file) or in an
/// item worktree. The walk is 3a's `EngineFiles` (`OpenDirectory.child`: `openat(O_DIRECTORY | O_NOFOLLOW)` one component
/// at a time, never through a link; `openEntry` for the file). On top of it `SafeFS` classifies by inode, never by string:
/// the opened directory is compared by `(st_dev, st_ino)` to the descriptors held since `init` for `.brahma`, its allowlisted
/// children, `labs`, `notes`, `home` and the caller's own lab, so a case or normalization variant of a name lands exactly
/// where its inode does. The final descriptor must be a regular file with one link on the workspace's device, this user's,
/// within the caller's size cap. An `UnsafeEngineFile` on the way is a refusal (`SafeFSError`), never a retry.
public final class SafeFS: @unchecked Sendable {
    public static let brahmaAllowlist = ["artifacts", "progress", "handoffs", "resources/company"]

    #if DEBUG
    /// Tests only (debug builds): called with the index of each intermediate component right after it is opened.
    public var testHookAfterComponent: ((Int) -> Void)?
    #endif

    let workspace: URL
    let ownHandle: String?
    private let root: EngineFiles.OpenDirectory
    private let brahma: EngineFiles.OpenDirectory
    private let device: dev_t
    private typealias Identity = (dev: dev_t, ino: ino_t)
    private let brahmaId: Identity
    /// The allowlisted children that exist, `resources`, `labs`, `notes`, `notes/agents`, `home` and the own lab (`ownLab`),
    /// by identity; the directories themselves stay open in `held` so these inodes remain the ones compared against.
    private let children: [String: Identity]
    private let held: [EngineFiles.OpenDirectory]

    /// Opens and holds the workspace, `.brahma`, each allowlisted child that exists, `labs`, `home`, `notes`, and the caller's
    /// own lab (`ownHandle`; nil for a caller with no lab, for whom every lab is private).
    public init(workspace: URL, ownHandle: String?) throws {
        self.workspace = workspace
        self.ownHandle = ownHandle
        var ids: [String: Identity] = [:]
        var open: [EngineFiles.OpenDirectory] = []
        do {
            root = try EngineFiles.openWalked(workspace: workspace, "")
            brahma = try EngineFiles.openWalked(workspace: workspace, ".brahma")
            var st = stat()
            guard fstat(root.fd, &st) == 0 else { throw SafeFSError.io("\(workspace.path) cannot be inspected") }
            device = st.st_dev
            brahmaId = try brahma.identity()
            func hold(_ parent: EngineFiles.OpenDirectory, _ name: String, as key: String) throws -> EngineFiles.OpenDirectory? {
                guard parent.kind(of: name) == .directory else { return nil }
                let dir = try parent.child(name)
                ids[key] = try dir.identity()
                open.append(dir)
                return dir
            }
            for name in ["artifacts", "progress", "handoffs", "home"] { _ = try hold(brahma, name, as: name) }
            if let resources = try hold(brahma, "resources", as: "resources") { _ = try hold(resources, "company", as: "resources/company") }
            if let notes = try hold(brahma, "notes", as: "notes") { _ = try hold(notes, "agents", as: "notes/agents") }
            if let labs = try hold(brahma, "labs", as: "labs"), let ownHandle, Self.isComponent(ownHandle) {
                _ = try hold(labs, ownHandle, as: "ownLab")
            }
        } catch let e as UnsafeEngineFile {
            throw Self.map(e)
        }
        children = ids
        held = open
    }

    private var ownLab: Identity? { children["ownLab"] }

    // MARK: Opening

    /// A file under `.brahma/` by its workspace-relative path. Any other path is `.notInPlace` (callers use git for tracked
    /// files). The place says where its inode put it; `home`, `checks`, team notes and unlisted children are `.notAllowed`.
    public func open(workspacePath: String, maxBytes: Int) throws -> SafeFile {
        let parts = try Self.components(workspacePath)
        return try walk(from: root, parts, state: .root, maxBytes: maxBytes)
    }

    /// A file in the item worktree `<ws>/.brahma/wt/<KEY>/` by its worktree-relative path.
    public func open(_ relativePath: String, inWorktree key: String, maxBytes: Int) throws -> SafeFile {
        try open(relativePath, in: try worktreeDirectory(key: key), key: key, maxBytes: maxBytes)
    }

    /// The real directory `.brahma/wt/<KEY>`, opened by the walk (`O_NOFOLLOW` at `wt` and at the key) and held by the caller
    /// for as long as one operation needs the same directory for every step (`SafeGit.worktreeDiff`: git is anchored to it,
    /// and the files are read from it).
    public func worktreeDirectory(key: String) throws -> EngineFiles.OpenDirectory {
        // 3a's item-key alphabet (`GitWorkspace.validKey`, `SandboxScope.forTurn`).
        guard key.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$", options: .regularExpression) != nil else { throw SafeFSError.badPath }
        do { return try brahma.child("wt").child(key) } catch let e as UnsafeEngineFile { throw Self.map(e) }
    }

    /// A file in the held worktree directory `tree` (from `worktreeDirectory(key:)`) by its worktree-relative path.
    public func open(_ relativePath: String, in tree: EngineFiles.OpenDirectory, key: String, maxBytes: Int) throws -> SafeFile {
        let parts = try Self.components(relativePath)
        do { return try walk(from: tree, parts, state: .place(.worktree(key: key)), maxBytes: maxBytes) }
        catch let e as UnsafeEngineFile { throw Self.map(e) }
    }

    /// Creates `<own lab>/<sub>/<name>` exclusively (never over or through anything there), mode 0444, through `EngineFiles`
    /// (the subdirectory is created when missing, never through a link). Returns the lab-relative path `<sub>/<name>`.
    public func createExclusive(name: String, inOwnLabSubdir sub: String, data: Data) throws -> String {
        guard let ownHandle, ownLab != nil else { throw SafeFSError.notAllowed }
        try Self.checkComponent(name)
        let subParts = try Self.components(sub)
        let dir = ".brahma/labs/\(ownHandle)/\(subParts.joined(separator: "/"))"
        do {
            try EngineFiles.directory(workspace: workspace, dir)
            guard try EngineFiles.create(data, workspace: workspace, dir: dir, name: name, mode: 0o444) else { throw SafeFSError.exists }
        } catch let e as UnsafeEngineFile {
            throw Self.map(e)
        }
        return "\(subParts.joined(separator: "/"))/\(name)"
    }

    // MARK: The walk

    /// Where the walk stands after opening a directory.
    private enum State: Equatable {
        /// The workspace itself: the next component must be `.brahma`'s inode.
        case root
        /// `.brahma`: the next must be an allowlisted child, `resources`, `labs` or `notes`.
        case brahma
        case resources, labs, notes, notesAgents
        /// Inside a place: anything below belongs to it.
        case place(SafeFSPlace)
    }

    private func walk(from start: EngineFiles.OpenDirectory, _ parts: [String], state: State, maxBytes: Int) throws -> SafeFile {
        var dir = start
        var state = state
        for (index, name) in parts.dropLast().enumerated() {
            let next: EngineFiles.OpenDirectory
            do { next = try dir.child(name) } catch let e as UnsafeEngineFile {
                switch dir.kind(of: name) {
                case .link: throw SafeFSError.linked
                case .other: throw SafeFSError.notRegular
                case .missing, .directory: throw Self.map(e)
                }
            }
            state = try classify(directory: next, name: name, under: state)
            dir = next
            #if DEBUG
            testHookAfterComponent?(index)
            #endif
        }
        let name = parts[parts.count - 1]
        let place: SafeFSPlace
        switch state {
        case .root: throw SafeFSError.notInPlace
        case .brahma, .resources, .labs, .notes: throw SafeFSError.notAllowed
        case .notesAgents:
            guard let ownHandle, name == "\(ownHandle).md" else { throw SafeFSError.privateTo(Self.sanitized(name.hasSuffix(".md") ? String(name.dropLast(3)) : name)) }
            place = .ownNotes
        case .place(let p): place = p
        }
        let opened: (fd: Int32, st: stat)
        do { opened = try dir.openEntry(name) } catch let e as UnsafeEngineFile {
            switch dir.kind(of: name) {
            case .link: throw SafeFSError.linked
            case .directory, .other: throw SafeFSError.notRegular
            case .missing: throw Self.map(e)
            }
        }
        let st = opened.st
        var keep = false
        defer { if !keep { close(opened.fd) } }
        guard st.st_mode & S_IFMT == S_IFREG else { throw SafeFSError.notRegular }
        guard st.st_nlink == 1 else { throw SafeFSError.linked }
        // S15: still the name's only link (`EngineFiles.copyIssue(_:openedAt:name:)`): an agent cannot drop its own link
        // to an owner file between the open and the `fstat`.
        switch EngineFiles.copyIssue(st, openedAt: dir.fd, name: name)?.kind {
        case .multiplyLinked?: throw SafeFSError.linked
        case .changedDuringOpen?: throw SafeFSError.io("\(Self.sanitized(name)) changed while it was opened")
        default: break   // another user's file: the next guard
        }
        guard st.st_dev == device else { throw SafeFSError.crossDevice }
        guard st.st_uid == getuid() else { throw SafeFSError.notAllowed }
        guard st.st_size <= maxBytes else { throw SafeFSError.tooLarge(Int(st.st_size)) }
        keep = true
        #if canImport(Darwin)
        let mtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9)
        #else
        let mtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtim.tv_sec) + TimeInterval(st.st_mtim.tv_nsec) / 1e9)
        #endif
        return SafeFile(fd: opened.fd, size: Int(st.st_size), place: place, executable: st.st_mode & S_IXUSR != 0, modifiedAt: mtime)
    }

    /// The state after entering `directory` (named `name` by the agent) from `state`: by its inode alone.
    private func classify(directory: EngineFiles.OpenDirectory, name: String, under state: State) throws -> State {
        let id = try directory.identity()
        // A place the engine did not hold at open (missing, or not a real directory then) matches nothing: not allowed.
        func same(_ key: String) -> Bool {
            guard let held = children[key] else { return false }
            return held.dev == id.dev && held.ino == id.ino
        }
        switch state {
        case .root:
            guard id.dev == brahmaId.dev, id.ino == brahmaId.ino else { throw SafeFSError.notInPlace }
            return .brahma
        case .brahma:
            for child in ["artifacts", "progress", "handoffs"] where same(child) { return .place(.brahmaChild(child)) }
            if same("resources") { return .resources }
            if same("labs") { return .labs }
            if same("notes") { return .notes }
            throw SafeFSError.notAllowed
        case .resources:
            guard same("resources/company") else { throw SafeFSError.notAllowed }
            return .place(.brahmaChild("resources/company"))
        case .labs:
            guard let ownLab, ownLab.dev == id.dev, ownLab.ino == id.ino else { throw SafeFSError.privateTo(Self.sanitized(name)) }
            return .place(.ownLab)
        case .notes:
            guard same("notes/agents") else { throw SafeFSError.notAllowed }
            return .notesAgents
        case .notesAgents:
            throw SafeFSError.notAllowed
        case .place:
            return state
        }
    }

    // MARK: Names

    /// The components of an agent-named relative path, each checked (`checkComponent`); `.badPath` otherwise.
    public static func components(_ path: String) throws -> [String] {
        guard !path.isEmpty else { throw SafeFSError.badPath }
        // Split on the scalar `/`, not the Character: a combining mark after `/` would otherwise fuse with it into one
        // Character and the path would not split there (S15, `unicodeNamesRoundTripOrBadPath`).
        let parts = path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).map { String(String.UnicodeScalarView($0)) }
        // S15 (`PathFuzzTests.depthAndFanOutAreCapped`): a path deeper than any place holds is refused before the walk.
        guard parts.count <= maxComponents else { throw SafeFSError.badPath }
        for part in parts { try checkComponent(part) }
        return parts
    }

    /// Whether `name` passes `checkComponent`. A handle that does not gets no own lab (its lab is never held: not allowed).
    static func isComponent(_ name: String) -> Bool {
        do {
            try checkComponent(name)
            return true
        } catch {
            return false
        }
    }

    /// The most components an agent-named path may have: a worktree path as deep as the live diff lists
    /// (`WorktreeListing.maxDepth`, 256) under `.brahma/wt/<KEY>` and a few more, so a deep file never fails the diff or
    /// drops out of `SafeGit.blobSizes` (S15 review; `SafeFSTests.componentCapCoversTheListing`).
    public static let maxComponents = 264
    /// The longest component, in UTF-8 bytes (`NAME_MAX`).
    public static let maxComponentBytes = 255

    /// Refuses `..`, `.`, an empty component, one longer than `maxComponentBytes` (S15), NUL, C0 and C1 controls, DEL,
    /// bidi and zero-width characters. Other format characters and the line and paragraph separators are allowed: a file
    /// so named opens (`PathFuzzTests.unicodeNamesRoundTripOrBadPath`) and every place that shows its name flattens it.
    static func checkComponent(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= maxComponentBytes else { throw SafeFSError.badPath }
        for scalar in name.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || (0x7F...0x9F).contains(v) || v == 0x2F { throw SafeFSError.badPath }
            if v == 0x061C || v == 0x200E || v == 0x200F || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
                || (0x200B...0x200D).contains(v) || v == 0x2060 || v == 0xFEFF || v == 0x00AD || v == 0x180E {
                throw SafeFSError.badPath
            }
        }
    }

    /// An entry name as an error may carry it: printable ASCII only, at most 64 characters.
    static func sanitized(_ name: String) -> String {
        String(name.unicodeScalars.prefix(64).map { (0x21...0x7E).contains($0.value) ? Character($0) : "?" })
    }

    /// By the refusal's kind, never its text (S15, spec §6.9 item 4).
    static func map(_ e: UnsafeEngineFile) -> SafeFSError {
        switch e.kind {
        case .link, .multiplyLinked: return .linked
        case .notRegular: return .notRegular
        case .notOwned: return .notAllowed
        case .tooLarge, .changedDuringOpen, .io: return .io(e.description)
        }
    }
}
