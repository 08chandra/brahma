import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Plan X1 Rulings X1-40 and X1-41 (with 67): a Workspace or Full gateway turn's Bash prefix (`ShellPrefix.gatewayScript`,
// Ruling 64(1)) lives in the owner's per-user private temp dir — `confstr(_CS_DARWIN_USER_TEMP_DIR)`, `/var/folders/…/T`,
// user-owned, 0700, never with whitespace — under `brahma-gateway-prefix/`, as `<agentId>-<turnId>.sh`, written fresh for
// every turn (0555, `O_EXCL|O_NOFOLLOW`: never over an existing file or through a link) and removed at turn end. Never the
// workspace (the turn reaches it, X1-40) and never `/tmp` (world-writable and shared: another account could pre-create a dir
// or a link there, X1-41). The data home is not used either: its default path holds a space, which Claude Code splits
// `CLAUDE_CODE_SHELL_PREFIX` at, so one location keeps one set of checks.
//
// Every turn, before the file is written, the temp root and each component below it are checked with `lstat`: a directory,
// not a link, owned by this uid, mode exactly 0700; anything else refuses the turn (nothing is tightened or followed). A path
// holding whitespace refuses. The area sits inside a sandboxed turn's `toolchainTempWrite` (the Darwin user temp dir is in the
// sandbox `allowWrite`), so `SandboxScope.forTurn` puts it in the sandboxed `denyWrite` (load-bearing, Ruling 67) and names it
// as `gatewayPrefixDir`, which the settings compiler carries into `denyRead` and the `Read` rules (`Edit`/`Write` come with the
// `denyWrite` entry). `ClaudeRuntime.compile` pins the turn's prefix to exactly this area and refuses one in a place the turn
// reaches unless such a deny covers it. The script holds no value from the owner or the turn: the owner's proxy values arrive
// as `BRAHMA_BASE_*` variables and the token only in the environment.
//
// Nothing here fails open (`GatewayFailOpenLintTests`): no `try?`, no `?? true` / `?? false`, no empty `catch`.

public enum GatewayShellPrefix {
    /// The area's directory name under the Darwin user temp dir; `ClaudeGatewayCompile.isGatewayShellPrefix` requires it.
    public static let areaName = "brahma-gateway-prefix"

    /// `<darwinUserTemp>/brahma-gateway-prefix`. Refused: no temp dir, a relative one, one holding whitespace (Claude Code
    /// splits the variable at it), or an unsafe character.
    public static func area(darwinUserTemp: URL?) throws(GatewayConfigDir.Refusal) -> URL {
        guard let root = darwinUserTemp else { throw GatewayConfigDir.Refusal(reason: "no per-user temp dir for the gateway shell prefix") }
        let path = root.path
        guard path.hasPrefix("/"), !SandboxPath.isUnsafe(path) else {
            throw GatewayConfigDir.Refusal(reason: "the per-user temp dir \(path.prefix(120)) is not a plain absolute path")
        }
        guard !path.contains(where: \.isWhitespace) else {
            throw GatewayConfigDir.Refusal(reason: "the per-user temp dir \(path) holds whitespace, which Claude Code splits a shell prefix at")
        }
        return root.appending(path: areaName, directoryHint: .isDirectory)
    }

    /// The turn's prefix file name: `<agentId>-<turnId>.sh` (both one safe path component).
    static func fileName(agentId: String, turnId: String) throws(GatewayConfigDir.Refusal) -> String {
        guard TaintFlag.isSafeId(agentId), TaintFlag.isSafeId(turnId) else {
            throw GatewayConfigDir.Refusal(reason: "agent or turn id is not one path component")
        }
        return "\(agentId)-\(turnId).sh"
    }

    /// Writes the turn's prefix fresh (for Task 14's launcher, which sets `TurnRequest.shellPrefix` to it) and returns its
    /// path. Refused: a temp root or area that is a link, not a directory, not this user's or not mode 0700; a path with
    /// whitespace; an id that is not one path component; a file (or link) already there for this turn (never written over).
    public static func write(darwinUserTemp: URL?, agentId: String, turnId: String, shell: String) throws(GatewayConfigDir.Refusal) -> URL {
        let dir = try prepareArea(darwinUserTemp: darwinUserTemp)
        let url = dir.appending(path: try fileName(agentId: agentId, turnId: turnId))
        let text: String
        do {
            text = try ShellPrefix.gatewayScript(shell: shell)
        } catch {
            throw GatewayConfigDir.Refusal(reason: "the gateway shell prefix cannot be built: \(error)")
        }
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw GatewayConfigDir.Refusal(reason: "cannot create \(url.path) (errno \(errno))") }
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
            unlink(url.path)
            throw GatewayConfigDir.Refusal(reason: "cannot write \(url.path)")
        }
        return url
    }

    /// Removes the turn's prefix at turn end (Task 14's launcher calls it, whatever the turn's outcome). A file already gone
    /// is not an error; returns whether one was removed.
    @discardableResult
    public static func remove(darwinUserTemp: URL?, agentId: String, turnId: String) throws(GatewayConfigDir.Refusal) -> Bool {
        let url = try area(darwinUserTemp: darwinUserTemp).appending(path: try fileName(agentId: agentId, turnId: turnId))
        if unlink(url.path) == 0 { return true }
        guard errno == ENOENT else { throw GatewayConfigDir.Refusal(reason: "cannot remove \(url.path) (errno \(errno))") }
        return false
    }

    /// The area, checked this turn: the temp root is this user's own 0700 directory (not a link); the area is made 0700 when
    /// missing (`mkdir`, EEXIST re-checked) and must then be this user's own 0700 directory too. Nothing is followed or
    /// tightened: a wrong owner, mode or kind refuses.
    static func prepareArea(darwinUserTemp: URL?) throws(GatewayConfigDir.Refusal) -> URL {
        let dir = try area(darwinUserTemp: darwinUserTemp)
        let root = dir.deletingLastPathComponent()
        try requirePrivate(root)
        var st = stat()
        if lstat(dir.path, &st) != 0 {
            guard errno == ENOENT else { throw GatewayConfigDir.Refusal(reason: "cannot examine \(dir.path) (errno \(errno))") }
            guard mkdir(dir.path, 0o700) == 0 || errno == EEXIST else {
                throw GatewayConfigDir.Refusal(reason: "cannot make \(dir.path) (errno \(errno))")
            }
        }
        try requirePrivate(dir)
        return dir
    }

    /// `lstat(url)`: a directory (never a link), owned by this uid, mode exactly 0700.
    static func requirePrivate(_ url: URL) throws(GatewayConfigDir.Refusal) {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw GatewayConfigDir.Refusal(reason: "cannot examine \(url.path) (errno \(errno))") }
        try GatewayConfigDir.requireOwnDirectory(st, url)
        guard st.st_mode & 0o7777 == 0o700 else {
            throw GatewayConfigDir.Refusal(reason: "\(url.path) has mode \(String(st.st_mode & 0o7777, radix: 8)), not 0700")
        }
    }
}
