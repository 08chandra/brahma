import Foundation

/// The engine-owned git hooks of a company workspace (Task 5a): `.git/hooks/brahma/pre-commit`, named by `core.hooksPath` in the
/// repository config (set through `GitCommand`). Advisory, because `--no-verify` bypasses it; engine git never runs it
/// (`core.hooksPath=/dev/null` on every engine call). Sandboxed agents cannot write `.git/hooks` (it is write-denied on every turn).
public enum CompanyHooks {
    /// Under `.git`, where git checks nothing out and tracks nothing: whatever lands on `main`, none of it can become a hook. Beside
    /// the owner's own hooks in `.git/hooks`, which stay as they are and do not run while this folder is named.
    static let folder = ".git/hooks/brahma"
    /// Where an older engine had it: in the work tree, so a landed `.brahma/hooks/post-checkout` ran as the owner. `install` moves it.
    static let olderFolder = ".brahma/hooks"
    /// A `core.hooksPath` in which git finds no hook: what a workspace has while `folder` cannot be made there.
    static let noHooks = "/dev/null"

    public static let banner = "Brahma: possible secret"

    /// The POSIX `sh` pre-commit script: every added line of the staged diff (marked `>` with `--output-indicator-new`, taken
    /// only inside hunks, so no file header is ever content and no content is ever mistaken for a header; `--text`, no external
    /// diff or textconv driver; a trailing CR dropped) is written once to a temporary file and matched against every `SecretScan` pattern with `grep -E -e`
    /// (the pattern may start with `-`); a match blocks the commit and names the rule, never the match. Deleted test files are
    /// reported, and the commit goes through. A clean commit prints nothing.
    public static let preCommit: String = {
        precondition(SecretScan.patterns.allSatisfy { !$0.ere.contains("'") }, "the EREs are single-quoted in the hook script")
        var lines = [
            "#!/bin/sh",
            "# Brahma pre-commit hook (engine-owned; reinstalled when it differs). Advisory: --no-verify bypasses it.",
            "added=$(mktemp \"${TMPDIR:-/tmp}/brahma-hook.XXXXXX\") || exit 0",
            "trap 'rm -f \"$added\" \"$added.lines\"' EXIT",
            // Added lines carry `>` (never `+`, which a `+++ b/path` header shares with content starting `++ `); only lines
            // inside a hunk count (state resets at each `diff --git`); `--text` scans binary-attributed files; a trailing CR
            // is dropped so a CRLF line matches like an LF one. A diff that fails is reported, never silently clean.
            "if ! git diff --cached -U0 --no-color --no-ext-diff --no-textconv --text --output-indicator-new='>' > \"$added\"; then",
            "  echo \"Brahma: could not read the staged changes; the secret scan did not run.\" >&2",
            "  exit 0",
            "fi",
            "awk '/^diff --git /{h=0; next} /^@@/{h=1; next} h && substr($0, 1, 1) == \">\" {s = substr($0, 2); sub(/\\r$/, \"\", s); print s}' \"$added\" > \"$added.lines\" && mv \"$added.lines\" \"$added\"",
        ]
        for p in SecretScan.patterns {
            lines.append("if grep -E -q -e '\(p.ere)' \"$added\"; then")
            lines.append("  echo \"\(banner) (\(p.label)) in staged changes — commit blocked.\" >&2")
            lines.append("  exit 1")
            lines.append("fi")
        }
        lines += [
            "deleted=$(git diff --cached --name-status --diff-filter=D --no-ext-diff --no-textconv | cut -f2- | grep -E '(^|/)(Tests?|__tests__|spec|specs)/|[._-](test|spec)\\.|Tests?\\.swift$' | tr '\\n' ' ' | sed 's/ $//')",
            "if [ -n \"$deleted\" ]; then",
            "  echo \"Brahma: you deleted test files: $deleted. Your reviewer must approve this explicitly.\" >&2",
            "fi",
            "exit 0",
            "",
        ]
        return lines.joined(separator: "\n")
    }()

    /// Writes the script (0755, through `EngineFiles`, replaced when it differs; a link there is replaced, never followed) and
    /// points `core.hooksPath` at its folder through `GitCommand`; then the script an older engine left in `olderFolder` goes, when
    /// it is still as it was written. All else in that folder stays: nothing runs it any more. Returns whether anything changed.
    /// Blocking (engine git).
    ///
    /// When something else stands in the folder's way (`.git/hooks` is a link, say), it is left alone and this throws, with
    /// `core.hooksPath` at `noHooks`: left at `olderFolder`, git would go on running what is planted there.
    @discardableResult
    public static func install(layout: SandboxLayout, git: GitWorkspace) throws -> Bool {
        let ws = layout.workspace
        // A `.git` that is a file or a link names another repository, whose config and hooks are not this workspace's.
        guard SandboxPath.kind(layout.gitDir.path) == .directory else {
            throw UnsafeEngineFile(path: layout.gitDir.path, problem: "is not a folder", kind: .notRegular)
        }
        var changed: Bool
        do { changed = try writeScript(layout) } catch {
            if try git.hooksPath() != noHooks { try git.setHooksPath(URL(fileURLWithPath: noHooks)) }
            throw error
        }
        if try git.hooksPath() != layout.hooksDir.path {
            try git.setHooksPath(layout.hooksDir)
            changed = true
        }
        // Last, so git has a hook at every moment; looked for every time, so an engine that dies before it leaves nothing for good.
        let older = ws.appending(path: "\(olderFolder)/pre-commit")
        if EngineFiles.readNoFollow(older, under: ws) == Data(preCommit.utf8) {
            bestEffort("removing the hook an older engine wrote") {
                if case .removed = try EngineFiles.removeNoFollow(older, under: ws) { changed = true }
            }
        }
        return changed
    }

    private static func writeScript(_ layout: SandboxLayout) throws -> Bool {
        let ws = layout.workspace, want = Data(preCommit.utf8)
        _ = try EngineFiles.directory(workspace: ws, folder)
        if case .regular = try EngineFiles.entry(workspace: ws, dir: folder, name: "pre-commit"),
           try EngineFiles.read(workspace: ws, dir: folder, name: "pre-commit") == want {
            var st = stat()
            if lstat(layout.hooksDir.appending(path: "pre-commit").path, &st) == 0, st.st_mode & 0o777 == 0o755 { return false }
        }
        _ = try EngineFiles.replace(want, workspace: ws, dir: folder, name: "pre-commit", mode: 0o755)
        return true
    }
}
