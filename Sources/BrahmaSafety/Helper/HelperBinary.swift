import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The `brahma-helper` binary the engine runs (Plan S Task S8, spec §6.4.2): the sibling of the engine's own executable
/// (`mcpExecutable`), built and signed next to it (`scripts/make-app.sh`: `Contents/Helpers/brahma-helper`).
public enum HelperBinary {
    public static let name = "brahma-helper"
    /// How long `--protocol` may take.
    static let protocolTimeout: Duration = .seconds(10)

    /// `url` checked as the helper the engine may run, at engine start. It must be:
    /// - an absolute path to a regular file, not a link (judged with `lstat`, then again where it resolves);
    /// - owned by this user or root, not group- or world-writable, in a directory owned by this user or root that is not
    ///   group- or world-writable either (a writable directory could swap the file);
    /// - outside every `forbiddenRoots` entry (company workspaces, the data home), all compared resolved;
    /// - a program that answers `--protocol` with `HelperProtocol.version`.
    /// `.allow` carries the resolved path. Any failure is `.deny(why)`: every helper call is then `.unavailable` and the
    /// doctor's `helper` item fails (not an engine hold: only helper-backed features stop).
    public static func verify(_ url: URL, forbiddenRoots: [URL]) -> Decision<URL> {
        let given = url.path
        guard given.hasPrefix("/"), !SandboxPath.isUnsafe(given) else { return .deny("\(given) is not an absolute path to the helper") }
        var st = stat()
        guard lstat(given, &st) == 0 else { return .deny("\(given) does not exist (\(String(cString: strerror(errno))))") }
        guard st.st_mode & S_IFMT != S_IFLNK else { return .deny("\(given) is a symbolic link") }
        let resolved = SandboxPath.resolve(given)
        let dir = URL(fileURLWithPath: resolved).deletingLastPathComponent().path
        if let problem = ownerAndModeProblem(resolved, regular: true) ?? ownerAndModeProblem(dir, regular: false) { return .deny(problem) }
        for root in forbiddenRoots.map({ SandboxPath.resolve($0.path) }) where SandboxPath.isInside(resolved, root) {
            return .deny("\(resolved) is inside \(root), a company workspace or data home")
        }
        let answer: Spawn.Output
        do {
            answer = try Spawn.run(resolved, ["--protocol"], cwd: URL(fileURLWithPath: "/"), env: ["PATH": "/usr/bin:/bin", "LC_ALL": "C"],
                                   timeout: protocolTimeout, outputCap: 64)
        } catch {
            return .deny("\(resolved) could not be run: \(error)")
        }
        let said = String(decoding: answer.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard answer.status == 0, !answer.timedOut, said == "\(HelperProtocol.version)" else {
            return .deny("\(resolved) does not answer --protocol with \(HelperProtocol.version) (status \(answer.status), said \(HelperStrict.oneLine(said, max: 40)))")
        }
        return .allow(URL(fileURLWithPath: resolved, isDirectory: false), because: "a regular file of yours, not writable by others, outside every workspace and data home, protocol \(HelperProtocol.version)")
    }

    /// `verify` of the helper beside `executable` (the engine's `mcpExecutable`); a relative executable has no sibling.
    public static func verifySibling(of executable: String, forbiddenRoots: [URL]) -> Decision<URL> {
        guard executable.hasPrefix("/") else { return .deny("the engine's executable (\(executable)) is not an absolute path, so its helper cannot be found") }
        return verify(URL(fileURLWithPath: executable).deletingLastPathComponent().appending(path: name), forbiddenRoots: forbiddenRoots)
    }

    /// Why `path` (resolved) fails the owner and mode rule, or nil.
    private static func ownerAndModeProblem(_ path: String, regular: Bool) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return "\(path) cannot be inspected" }
        let kind = st.st_mode & S_IFMT
        if regular, kind != S_IFREG { return "\(path) is not a regular file" }
        if !regular, kind != S_IFDIR { return "\(path) is not a directory" }
        guard st.st_uid == getuid() || st.st_uid == 0 else { return "\(path) is owned by another user (uid \(st.st_uid))" }
        guard st.st_mode & (S_IWGRP | S_IWOTH) == 0 else { return "\(path) is writable by its group or by everyone" }
        return nil
    }
}
