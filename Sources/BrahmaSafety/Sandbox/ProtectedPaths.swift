import Foundation

/// Places that are denied by name: those under the owner's home, and those of the system (`system`). What a company on Sandboxed
/// runs neither reads nor writes them; on Workspace only Claude's file tools are kept from them: an agent's Bash is not
/// sandboxed there and can change them.
public enum ProtectedPaths {
    static let credentials = [
        ".ssh", ".aws", ".config/gh", ".gnupg", ".netrc", ".docker", ".kube", ".claude", ".claude.json", ".npmrc", ".pypirc",
        ".git-credentials", ".gitconfig", ".cargo/credentials", ".cargo/credentials.toml", ".m2", ".gem", ".zsh_history",
        ".bash_history", ".zshrc",
    ]
    /// What runs by itself, outside every sandbox, once a line is written into it. The engine asks the owner's login shell for
    /// its `PATH` (`-ilc`), and that shell runs its startup files, the logout ones too; launchd starts what `LaunchAgents` holds
    /// at login; git runs the programs `.config/git/config` names (hooks, a credential helper), as `.gitconfig`'s.
    /// Not named, because a turn's tools are read from them and an entry denies reading too: `.local/bin` and the other
    /// directories on the owner's `PATH`.
    static let startup = [
        ".zshenv", ".zprofile", ".zlogin", ".zlogout", ".profile", ".bash_profile", ".bash_login", ".bashrc", ".bash_logout",
        ".cshrc", ".tcshrc", ".login", ".logout", ".config/fish", "Library/LaunchAgents", ".config/git",
    ]
    static let library = [
        "Library/Keychains", "Library/Cookies", "Library/Safari", "Library/Messages", "Library/Mail", "Library/Containers",
        "Library/Group Containers",
        // Plan X1 Ruling X1-42: the engine's cache directory, which holds the Workspace/Full gateway turns' shell prefixes
        // (`GatewayShellPrefix`): no turn reads or writes it.
        engineCacheRelative,
    ]
    /// The engine's cache directory under the owner's home (`GatewayShellPrefix.engineCacheRelative`, Plan X1 Ruling X1-42).
    public static let engineCacheRelative = "Library/Caches/dev.brahma.engine"
    static let applicationSupport = ["Google/Chrome", "BraveSoftware", "Firefox", "Microsoft Edge", "Arc", "Claude", "Slack",
                                     "1Password", "Code"]

    /// Places outside the home, the same for every owner. Both spellings of each: the kernel judges the one without a link, and
    /// Claude's file tools are given either.
    static let system = ["/private/var/db/mds/messages", "/var/db/mds/messages"]

    public static func defaults(userHome: URL) -> [URL] {
        (credentials + startup + library + applicationSupport.map { "Library/Application Support/\($0)" })
            .map { userHome.appending(path: $0) }
            + system.map { URL(fileURLWithPath: $0, isDirectory: false) }
    }
}
