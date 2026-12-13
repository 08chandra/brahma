import Foundation

/// Plan O spec §6.1.4 check 6 (config injection): the client's working directory and every root it reports must lie outside
/// every company workspace and outside the data home. A client opened inside a workspace may have loaded that workspace's
/// agent-authored `.mcp.json`, `.claude/**` or `CLAUDE.md`. Compared resolved (a link on the way is followed) and as given,
/// as `DataHomeGuard` compares. A folder that merely contains a workspace (the user's home) is allowed.
public enum OwnerClientWorkspaceCheck {
    public static func refusal(path raw: String, companies: [Company], paths: BrahmaPaths) -> String? {
        let path = PathBytes.hasPrefix(raw, "file://") ? (URL(string: raw)?.path ?? raw) : raw
        guard PathBytes.isAbsolute(path) else { return "brahma owner-mcp: refusing a client root that is not an absolute path" }
        let forms = Set([path, SandboxPath.resolve(path)])
        func inside(_ container: String) -> Bool {
            let containers = Set([container, SandboxPath.resolve(container)])
            return forms.contains { p in containers.contains { SandboxPath.isInside(p, $0) } }
        }
        for c in companies where inside(c.workspacePath) {
            return "brahma owner-mcp: refusing to serve a client opened inside a company workspace (\(Store.flat(c.slug, max: 80)))"
        }
        if inside(paths.workspaces.path) {
            return "brahma owner-mcp: refusing to serve a client opened inside the workspaces folder"
        }
        if inside(paths.home.path) {
            return "brahma owner-mcp: refusing to serve a client opened inside the data home"
        }
        return nil
    }
}
