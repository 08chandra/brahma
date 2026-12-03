import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Plan X1 Rulings X1-40, X1-41 and X1-42: a Workspace or Full gateway turn's Bash prefix (`ShellPrefix.gatewayScript`, Ruling
// 64(1)) lives in `<realpath(owner home)>/Library/Caches/dev.brahma.engine/gateway-prefix/<agentId>-<turnId>.sh`, written fresh
// for every turn (0555, `O_EXCL|O_NOFOLLOW` relative to the verified area's descriptor: never over an existing file or through
// a link) and removed at turn end.
//
// Why there (X1-42): the area must lie under no sandbox `allowWrite`. The workspace is reachable (X1-40); `/tmp` is shared and
// world-writable (X1-41); the Darwin user temp dir is a sandbox `allowWrite` (`toolchainTempWrite`), where a turn could
// pre-create the area or reach it through another case spelling on a case-insensitive volume (X1-42). `~/Library/Caches` is in
// no Brahma allowance: the owner's home is a denied read root of every sandboxed turn (`SandboxScope.forTurn`, `deniedRoots`),
// the sandbox allowWrite is only the turn's own places, the Darwin temp dir and its Claude temp dir (`ClaudeSettingsCompiler`),
// and the toolchain home reads are `Library/Developer`, `Library/org.swift.swiftpm` and `.npm` (`SeatbeltProfile`). On top of
// that, `Library/Caches/dev.brahma.engine` is a `ProtectedPaths` entry: denyRead, denyWrite and the Read/Edit/Write rules on
// every sandboxed turn, and the Read/Edit denies of every Workspace turn. The data home is not used because its default path
// holds a space, which Claude Code splits `CLAUDE_CODE_SHELL_PREFIX` at. A home path with whitespace refuses every
// Workspace/Full gateway turn (`doctorProblem` says why); there is never a fallback to a writable place.
//
// Create once, verify every turn (X1-42): `establish` (engine start, Task 14) makes the two engine directories 0700 and records
// the area's device and inode. Before every write or removal, `verify` walks each component below the home with `lstat` (a
// directory, never a link, owned by this uid; the two engine directories mode 0700), opens the area `O_NOFOLLOW|O_DIRECTORY`,
// and requires the same device and inode, mode 0700, this uid, and a stored name (`fcntl(F_GETPATH)`) equal to the expected
// path exactly, case included. Any mismatch refuses the turn and the caller's `alert` is raised (`EngineAlerts.gatewayPrefixReason`).
// The script holds no value from the owner or the turn: the owner's proxy values arrive as `BRAHMA_BASE_*` variables and the
// token only in the environment.
//
// Nothing here fails open (`GatewayFailOpenLintTests`): no `try?`, no `?? true` / `?? false`, no empty `catch`.

public enum GatewayShellPrefix {
    /// The engine's cache directory under the owner's home, a `ProtectedPaths` entry (denied to every turn).
    public static let engineCacheRelative = "Library/Caches/dev.brahma.engine"
    /// The area's directory name under it; `ClaudeGatewayCompile.isGatewayShellPrefix` requires it.
    public static let areaName = "gateway-prefix"
    /// The reason keying the engine alert of a failed per-turn verification.
    public static let alertReason = EngineAlerts.gatewayPrefixReason

    public typealias Refusal = GatewayConfigDir.Refusal

    /// The area as established at engine start: its path and the device and inode it had then (`establish`).
    public struct Established: Equatable, Sendable {
        public var area: URL
        public var device: UInt64
        public var inode: UInt64
        public init(area: URL, device: UInt64, inode: UInt64) { self.area = area; self.device = device; self.inode = inode }
    }

    /// The owner's home as the filesystem resolves it (the owner's choice, outside every sandbox).
    static func resolvedHome(_ userHome: URL?) throws(Refusal) -> URL {
        guard let userHome else { throw Refusal(reason: "no owner home for the gateway shell prefix area") }
        guard userHome.path.hasPrefix("/"), !SandboxPath.isUnsafe(userHome.path) else {
            throw Refusal(reason: "the owner home \(userHome.path.prefix(120)) is not a plain absolute path")
        }
        guard let real = realpath(userHome.path, nil) else { throw Refusal(reason: "the owner home cannot be resolved (errno \(errno))") }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    /// `<realpath(userHome)>/Library/Caches/dev.brahma.engine/gateway-prefix`. Refused: no home, one that cannot be resolved,
    /// an unsafe character, or whitespace anywhere in the result (Claude Code splits the variable at it; `doctorProblem`).
    public static func area(userHome: URL?) throws(Refusal) -> URL {
        let home = try resolvedHome(userHome)
        let area = home.appending(path: "\(engineCacheRelative)/\(areaName)", directoryHint: .isDirectory)
        guard !SandboxPath.isUnsafe(area.path) else { throw Refusal(reason: "the gateway shell prefix area \(area.path.prefix(120)) holds an unsafe character") }
        guard !area.path.contains(where: \.isWhitespace) else {
            throw Refusal(reason: "the gateway shell prefix area \(area.path) holds whitespace, which Claude Code splits CLAUDE_CODE_SHELL_PREFIX at; "
                          + "Workspace and Full gateway turns are refused until the owner's home path has none")
        }
        return area
    }

    /// For the doctor (Task 17): nil when Workspace and Full gateway turns can have a shell prefix on this machine, else why
    /// they are refused.
    public static func doctorProblem(userHome: URL?) -> String? {
        do {
            _ = try area(userHome: userHome)
            return nil
        } catch {
            return "Workspace and Full gateway turns have no shell prefix area: \(error.reason)"
        }
    }

    /// The turn's prefix file name: `<agentId>-<turnId>.sh` (both one safe path component).
    static func fileName(agentId: String, turnId: String) throws(Refusal) -> String {
        guard TaintFlag.isSafeId(agentId), TaintFlag.isSafeId(turnId) else {
            throw Refusal(reason: "agent or turn id is not one path component")
        }
        return "\(agentId)-\(turnId).sh"
    }

    /// Engine start (Task 14): the area as a 0700 directory of this user under `~/Library/Caches` (the two engine directories
    /// are made when missing, `mkdir` EEXIST re-checked; `Library` and `Caches` are made only when missing, as the user's own
    /// directories), verified as every turn verifies it, with its device and inode recorded for those verifications.
    public static func establish(userHome: URL?) throws(Refusal) -> Established {
        let area = try area(userHome: userHome)
        let home = try resolvedHome(userHome)
        var current = home
        for (part, engineOwned) in components() {
            current = current.appending(path: part, directoryHint: .isDirectory)
            var st = stat()
            if lstat(current.path, &st) != 0 {
                guard errno == ENOENT else { throw Refusal(reason: "cannot examine \(current.path) (errno \(errno))") }
                guard mkdir(current.path, 0o700) == 0 || errno == EEXIST else {
                    throw Refusal(reason: "cannot make \(current.path) (errno \(errno))")
                }
            }
            try requireOwn(current, mode0700: engineOwned)
        }
        let fd = try openArea(area)
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw Refusal(reason: "cannot examine \(area.path) (errno \(errno))") }
        let established = Established(area: area, device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino))
        try verify(established, fd: fd, st: st, storedName: Self.storedName)
        return established
    }

    /// The components below the home, and whether the engine owns them (mode 0700 required).
    static func components() -> [(String, Bool)] {
        let cache = engineCacheRelative.split(separator: "/").map(String.init)   // Library, Caches, dev.brahma.engine
        return cache.dropLast().map { ($0, false) } + [(cache[cache.count - 1], true), (areaName, true)]
    }

    /// Every turn (X1-42): the area is the one established. Throws `Refusal` (and raises `alert`) on any mismatch.
    public static func verify(_ e: Established, alert: ((String) -> Void)? = nil) throws(Refusal) {
        do {
            let fd = try verifiedDescriptor(e, storedName: Self.storedName)
            close(fd)
        } catch {
            alert?("The gateway shell prefix area \(e.area.path) failed its check: \(error.reason). The turn was refused. "
                   + "Something changed the engine's cache directory; check it.")
            throw error
        }
    }

    /// Writes the turn's prefix fresh (for Task 14's launcher, which sets `TurnRequest.shellPrefix` to it) after verifying the
    /// area, relative to the verified descriptor; returns its path. Refused: any verification failure (`alert` raised), an id
    /// that is not one path component, or a file (or link) already there for this turn (never written over).
    public static func write(_ e: Established, agentId: String, turnId: String, shell: String,
                             alert: ((String) -> Void)? = nil) throws(Refusal) -> URL {
        let name = try fileName(agentId: agentId, turnId: turnId)
        let text: String
        do {
            text = try ShellPrefix.gatewayScript(shell: shell)
        } catch {
            throw Refusal(reason: "the gateway shell prefix cannot be built: \(error)")
        }
        let dir: Int32
        do {
            dir = try verifiedDescriptor(e, storedName: Self.storedName)
        } catch {
            alert?("The gateway shell prefix area \(e.area.path) failed its check: \(error.reason). The turn was refused. "
                   + "Something changed the engine's cache directory; check it.")
            throw error
        }
        defer { close(dir) }
        let url = e.area.appending(path: name)
        let fd = openat(dir, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Refusal(reason: "cannot create \(url.path) (errno \(errno))") }
        let bytes = Array(text.utf8)
        var written = 0
        while written < bytes.count {
            let n = bytes[written...].withUnsafeBytes { Foundation.write(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            written += n
        }
        let finished = written == bytes.count && fchmod(fd, 0o555) == 0 && fsync(fd) == 0
        close(fd)
        guard finished else {
            unlinkat(dir, name, 0)
            throw Refusal(reason: "cannot write \(url.path)")
        }
        return url
    }

    /// Removes the turn's prefix at turn end (Task 14's launcher calls it, whatever the turn's outcome), relative to the
    /// verified descriptor. A file already gone is not an error; returns whether one was removed.
    @discardableResult
    public static func remove(_ e: Established, agentId: String, turnId: String, alert: ((String) -> Void)? = nil) throws(Refusal) -> Bool {
        let name = try fileName(agentId: agentId, turnId: turnId)
        let dir: Int32
        do {
            dir = try verifiedDescriptor(e, storedName: Self.storedName)
        } catch {
            alert?("The gateway shell prefix area \(e.area.path) failed its check: \(error.reason). Its prefix for this turn was not removed.")
            throw error
        }
        defer { close(dir) }
        if unlinkat(dir, name, 0) == 0 { return true }
        guard errno == ENOENT else { throw Refusal(reason: "cannot remove \(e.area.appending(path: name).path) (errno \(errno))") }
        return false
    }

    // MARK: Verification

    /// The area's descriptor after the whole check: every component below the home, then the directory itself against what
    /// was established. `storedName` is the name the kernel holds for the open directory (`F_GETPATH`; a test seam).
    static func verifiedDescriptor(_ e: Established, storedName: (Int32) throws(Refusal) -> String) throws(Refusal) -> Int32 {
        let base = e.area.path.count > 1 && e.area.path.hasSuffix("/") ? String(e.area.path.dropLast()) : e.area.path
        let depth = components().count
        var parts = base.split(separator: "/").map(String.init)
        guard parts.count > depth else { throw Refusal(reason: "\(base) is not a gateway shell prefix area") }
        let below = Array(parts.suffix(depth))
        parts.removeLast(depth)
        var current = URL(fileURLWithPath: "/" + parts.joined(separator: "/"), isDirectory: true)
        for (part, (expected, engineOwned)) in zip(below, components()) {
            guard part == expected else { throw Refusal(reason: "\(base) is not a gateway shell prefix area") }
            current = current.appending(path: part, directoryHint: .isDirectory)
            try requireOwn(current, mode0700: engineOwned)
        }
        let fd = try openArea(e.area)
        var st = stat()
        guard fstat(fd, &st) == 0 else { close(fd); throw Refusal(reason: "cannot examine \(e.area.path) (errno \(errno))") }
        do {
            try verify(e, fd: fd, st: st, storedName: storedName)
        } catch {
            close(fd)
            throw error
        }
        return fd
    }

    /// The open area against what was established: device and inode, this uid, mode 0700, and its stored name exactly.
    static func verify(_ e: Established, fd: Int32, st: stat, storedName: (Int32) throws(Refusal) -> String) throws(Refusal) {
        guard st.st_mode & S_IFMT == S_IFDIR else { throw Refusal(reason: "\(e.area.path) is not a directory") }
        guard st.st_uid == geteuid() else { throw Refusal(reason: "\(e.area.path) is not owned by the engine's user") }
        guard st.st_mode & 0o7777 == 0o700 else {
            throw Refusal(reason: "\(e.area.path) has mode \(String(st.st_mode & 0o7777, radix: 8)), not 0700")
        }
        guard UInt64(bitPattern: Int64(st.st_dev)) == e.device, UInt64(st.st_ino) == e.inode else {
            throw Refusal(reason: "\(e.area.path) is not the directory established at engine start (device or inode changed)")
        }
        let name = try storedName(fd)
        let expected = e.area.path.count > 1 && e.area.path.hasSuffix("/") ? String(e.area.path.dropLast()) : e.area.path
        guard name == expected else {
            throw Refusal(reason: "\(expected) is stored as \(name): not the established area (a different spelling or place)")
        }
    }

    /// `open(O_RDONLY|O_NOFOLLOW|O_DIRECTORY)`: the area itself, never through a link at it.
    static func openArea(_ area: URL) throws(Refusal) -> Int32 {
        let fd = open(area.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Refusal(reason: "cannot open \(area.path) as a directory (errno \(errno))") }
        return fd
    }

    /// The name the kernel holds for the open directory, as the filesystem spells it.
    static func storedName(_ fd: Int32) throws(Refusal) -> String {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { throw Refusal(reason: "cannot read the area's stored name (errno \(errno))") }
        return String(cString: buffer)
        #else
        var buffer = [CChar](repeating: 0, count: 4096)
        let n = readlink("/proc/self/fd/\(fd)", &buffer, buffer.count - 1)
        guard n > 0 else { throw Refusal(reason: "cannot read the area's stored name (errno \(errno))") }
        return String(cString: buffer)
        #endif
    }

    /// `lstat(url)`: a directory (never a link) owned by this uid; `mode0700` requires mode exactly 0700 too.
    static func requireOwn(_ url: URL, mode0700: Bool) throws(Refusal) {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw Refusal(reason: "cannot examine \(url.path) (errno \(errno))") }
        try GatewayConfigDir.requireOwnDirectory(st, url)
        guard !mode0700 || st.st_mode & 0o7777 == 0o700 else {
            throw Refusal(reason: "\(url.path) has mode \(String(st.st_mode & 0o7777, radix: 8)), not 0700")
        }
    }
}
