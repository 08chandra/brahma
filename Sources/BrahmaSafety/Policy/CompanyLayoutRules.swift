import Foundation

/// The company-workspace names the sandbox rules are built from, shared by the engine's turn scopes (`SandboxScope` in
/// BrahmaCore) and the kernel's helper reach (`HelperReach`), so the two can never drift (Plan S Task S8 fix round 2: the
/// reach builder moved into the kernel, Ruling S8-R1).
public enum CompanyLayoutRules {
    /// Engine-only `.brahma` places (3a, L, 4a), write-denied on every turn even before they exist. `preview` is Plan L's
    /// (`EngineLayout.previewDir`; its runs are data-home exports, its logs are written by the engine only).
    public static let engineOnlyDotBrahma = ["trash", "cache", "resources", "checks", "wt-check", "handoffs", "releases", "artifacts",
                                             "wt/.preview", "wt/.release", "wt/.merge", "ext", "ext-review", "ext-try", "hooks", "bin",
                                             "kb", "preview"]

    /// Common-git-dir internals no turn writes (3a "GitCommand hardening I2": config or attributes flipped between the
    /// engine's scan and its run), listed even before they exist.
    public static let gitInternals = ["config", "config.worktree", "hooks", "info", "objects/info", "packed-refs", "HEAD", "ORIG_HEAD",
                                      "FETCH_HEAD", "MERGE_HEAD", "index", "commondir", "gitdir", "shallow", "modules", "logs/HEAD",
                                      "refs/heads/main", "logs/refs/heads/main", "refs/tags", "refs/remotes", "refs/notes",
                                      "refs/replace", "refs/stash", "refs/original", "refs/bisect", "refs/prefetch", "logs/refs/stash"]

    /// An agent handle is one safe path component: 3a's handle alphabet (`Store.hire`).
    package static func isSafeHandle(_ handle: String) -> Bool {
        handle.range(of: "^[a-z0-9][a-z0-9_-]{0,31}$", options: .regularExpression) != nil
    }

    /// An item key is one safe path component.
    package static func isSafeItemKey(_ key: String) -> Bool {
        key.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$", options: .regularExpression) != nil
    }
}
