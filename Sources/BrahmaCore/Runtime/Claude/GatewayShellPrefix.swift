import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Plan X1 Ruling X1-40: a Workspace or Full gateway turn's Bash prefix (`ShellPrefix.gatewayScript`, Ruling 64(1)) lives in
// the engine's private run area, never in the workspace: `<realpath(data home)>/run/gateway-prefix/<agentId>-<turnId>.sh`,
// beside the X1-39 config dirs, written fresh for every turn (0555, `O_EXCL`: never over an existing file) and removed at turn
// end. Claude Code splits `CLAUDE_CODE_SHELL_PREFIX` at whitespace (M7), so when the data home's path holds whitespace (the
// default, `~/Library/Application Support/Brahma`) the area is `<engine temp root>/gateway-prefix` instead — the engine's own
// `/private/tmp/b-<uid>` (`SandboxEnvironment.defaultClaudeTmpRoot`), checked to be a real 0700 directory of the engine user.
// Both are denied to every sandboxed turn (protected or denied roots) and named in the gateway turn's Read/Edit/Write deny
// rules (`ClaudeGatewayCompile.settings`). The script holds no value from the owner or the turn: the owner's proxy values
// arrive as `BRAHMA_BASE_*` variables and the token only in the environment.
//
// Nothing here fails open (`GatewayFailOpenLintTests`): no `try?`, no `?? true` / `?? false`, no empty `catch`.

public enum GatewayShellPrefix {
    /// The area's directory name, in either place; `ClaudeGatewayCompile.isGatewayShellPrefix` requires it.
    public static let areaName = "gateway-prefix"

    /// The area: `<resolved data home>/run/gateway-prefix`, or `<tmpRoot>/gateway-prefix` when that path holds whitespace.
    public static func area(paths: BrahmaPaths,
                            tmpRoot: URL = SandboxEnvironment.defaultClaudeTmpRoot) throws(GatewayConfigDir.Refusal) -> URL {
        let home = try GatewayConfigDir.resolvedHome(paths)
        let inHome = home.appending(path: "run/\(areaName)", directoryHint: .isDirectory)
        return inHome.path.contains(where: \.isWhitespace) ? tmpRoot.appending(path: areaName, directoryHint: .isDirectory) : inHome
    }

    /// The turn's prefix file name: `<agentId>-<turnId>.sh` (both one safe path component).
    static func fileName(agentId: String, turnId: String) throws(GatewayConfigDir.Refusal) -> String {
        guard TaintFlag.isSafeId(agentId), TaintFlag.isSafeId(turnId) else {
            throw GatewayConfigDir.Refusal(reason: "agent or turn id is not one path component")
        }
        return "\(agentId)-\(turnId).sh"
    }

    /// Writes the turn's prefix fresh (for Task 14's launcher, which sets `TurnRequest.shellPrefix` to it) and returns its
    /// path. Refused: an area that is a link or not the engine user's directory, a path with whitespace, an id that is not
    /// one path component, or a file already there for this turn (never written over).
    public static func write(paths: BrahmaPaths, agentId: String, turnId: String, shell: String,
                             tmpRoot: URL = SandboxEnvironment.defaultClaudeTmpRoot) throws(GatewayConfigDir.Refusal) -> URL {
        let dir = try prepareArea(paths: paths, tmpRoot: tmpRoot)
        let url = dir.appending(path: try fileName(agentId: agentId, turnId: turnId))
        guard !url.path.contains(where: \.isWhitespace) else {
            throw GatewayConfigDir.Refusal(reason: "\(url.path) holds whitespace, which Claude Code splits a shell prefix at")
        }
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
    public static func remove(paths: BrahmaPaths, agentId: String, turnId: String,
                              tmpRoot: URL = SandboxEnvironment.defaultClaudeTmpRoot) throws(GatewayConfigDir.Refusal) -> Bool {
        let url = try area(paths: paths, tmpRoot: tmpRoot).appending(path: try fileName(agentId: agentId, turnId: turnId))
        if unlink(url.path) == 0 { return true }
        guard errno == ENOENT else { throw GatewayConfigDir.Refusal(reason: "cannot remove \(url.path) (errno \(errno))") }
        return false
    }

    /// The area as a real 0700 directory of the engine user (made when missing), never through a link.
    static func prepareArea(paths: BrahmaPaths, tmpRoot: URL) throws(GatewayConfigDir.Refusal) -> URL {
        let home = try GatewayConfigDir.resolvedHome(paths)
        let dir = try area(paths: paths, tmpRoot: tmpRoot)
        if dir.deletingLastPathComponent().path == tmpRoot.path {
            // The engine's temp root sits in the shared `/private/tmp`: it must be this user's own private directory.
            var st = stat()
            if lstat(tmpRoot.path, &st) != 0 {
                guard errno == ENOENT else { throw GatewayConfigDir.Refusal(reason: "cannot examine \(tmpRoot.path) (errno \(errno))") }
                try GatewayConfigDir.makePrivateDirectory(tmpRoot)
            } else {
                try GatewayConfigDir.requireOwnDirectory(st, tmpRoot)
                try GatewayConfigDir.restrict(tmpRoot, st)
            }
            try GatewayConfigDir.ensurePrivateDirectory(dir, under: tmpRoot)
        } else {
            try GatewayConfigDir.ensurePrivateDirectory(home.appending(path: "run"), under: home)
            try GatewayConfigDir.ensurePrivateDirectory(dir, under: home)
        }
        return dir
    }
}
