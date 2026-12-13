import Foundation

/// The hold on claude updates (Plan S Task S7c, addendum §7, B17). With the owner's `holdClaudeUpdates` on, every `claude` the
/// engine starts carries `DISABLE_AUTOUPDATER=1` in its process environment (never the settings `env` block, so the settings
/// shape and the canary key do not move with the toggle): the CLI's own docs say it disables automatic background updates
/// while a manual `claude update` still works (architect's call: not `DISABLE_UPDATES`, which also blocks the manual one).
/// `ChildEnvironment` admits the variable only from the compiler (`engineClaudeVars`) or the caller (`holdClaudeUpdates:`),
/// never from the owner's environment. Residual: the owner's own interactive `claude` still updates the shared install; the
/// hold only stops Brahma's processes from being the updater. With the hold on, no turn of any profile runs on a CLI build
/// (`cliKey`) without a canary pass (`Orchestrator.requireBuildTested`).
public enum ClaudeBuildHold {
    public static let variable = "DISABLE_AUTOUPDATER"
    /// The doctor item (B16).
    public static let itemName = "claude-build"
    /// How much of a `cliKey` the item shows.
    public static let keyPrefixLength = 12

    /// `claude-build`: `tested <version> (<cliKey prefix>), installed <version> (<cliKey prefix>); updates held|allowed`. Passes
    /// when the installed build is the tested one (the same `cliKey`, not only the same version); warns otherwise, while the
    /// automatic canary verifies the installed build. `tested`: the newest `sandboxCanary` row (`Store.testedClaude`), nil
    /// when no canary ever passed; `installed`: the CLI the engine runs, nil when it cannot be fingerprinted.
    public static func doctorItem(tested: (cliKey: String, cliVersion: String?)?, installed: (cliKey: String, cliVersion: String?)?,
                                  held: Bool) -> DoctorItem {
        func build(_ b: (cliKey: String, cliVersion: String?)) -> String {
            "\(b.cliVersion ?? "?") (\(b.cliKey.prefix(keyPrefixLength)))"
        }
        let testedText = tested.map { "tested \(build($0))" } ?? "tested: none"
        let installedText = installed.map { "installed \(build($0))" } ?? "installed: unknown"
        var detail = "\(testedText), \(installedText); updates \(held ? "held" : "allowed")"
        if let tested, let installed, tested.cliKey == installed.cliKey {
            return DoctorItem(name: itemName, status: .pass, detail: detail)
        }
        if installed != nil { detail += "; waiting for the automatic canary" }
        return DoctorItem(name: itemName, status: .warn, detail: detail)
    }
}
