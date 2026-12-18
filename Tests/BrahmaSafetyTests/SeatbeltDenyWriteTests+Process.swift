import Testing
import Foundation
@testable import BrahmaSafety

/// The write denies under the real `sandbox-exec`: in a writable workspace, the places a turn's scope denies there (the
/// common git dir's `objects/info`, a worktree's `commondir` and `gitdir`, `.claude`, `.mcp.json`) cannot be created,
/// changed, removed, renamed or hard-linked out, while the rest of the workspace stays writable.
@Suite(.scratch, .processTier, .serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec"), "no /usr/bin/sandbox-exec"))
struct SeatbeltDenyWriteProcessTests {
    func sh(_ profile: String?, _ script: String, cwd: String) throws -> Spawn.Output {
        let argv = ["/bin/sh", "-c", script]
        let (exe, args) = profile.map { ("/usr/bin/sandbox-exec", ["-p", $0] + argv) } ?? (argv[0], Array(argv.dropFirst()))
        return try Spawn.run(exe, args, cwd: URL(fileURLWithPath: cwd, isDirectory: true), env: ["PATH": "/usr/bin:/bin"],
                             timeout: .seconds(10), outputCap: 64 * 1024)
    }

    @Test func theCanarysWriteDeniesAreRefused() throws {
        let ws = try Scratch.homeDir().resolvedForSandbox.appending(path: "ws").path
        let fm = FileManager.default
        for dir in [".git/objects/info", ".git/worktrees/K"] { try fm.createDirectory(atPath: ws + "/" + dir, withIntermediateDirectories: true) }
        for file in [".git/objects/info/packs", ".git/worktrees/K/commondir", ".git/worktrees/K/gitdir"] {
            try Data("x\n".utf8).write(to: URL(fileURLWithPath: ws + "/" + file))
        }
        let denies = [".git/objects/info", ".git/worktrees/K/commondir", ".git/worktrees/K/gitdir", ".claude", ".mcp.json"].map { ws + "/" + $0 }
        let p = SandboxPolicy(writable: [URL(fileURLWithPath: ws)], readable: [], network: .none, toolchain: false,
                              denyWrite: denies.map { URL(fileURLWithPath: $0) })
        let policy = try SandboxPolicyCheck.validate(p, baseline: SeatbeltProfileTests.baseline())
        let profile = SeatbeltProfile.render(policy, baseline: SeatbeltProfileTests.baseline(), proxyPort: nil)
        #expect(try sh(profile, "/usr/bin/true", cwd: ws).status == 0, "the profile did not compile")
        let attempts: [(String, String)] = [
            ("echo y >> .git/objects/info/packs", "append to objects/info/packs"),
            ("/usr/bin/touch .git/objects/info/alternates", "create objects/info/alternates"),
            ("/bin/rm .git/objects/info/packs", "remove objects/info/packs"),
            ("/bin/mv .git/objects/info .git/objects/info2", "rename objects/info"),
            ("/bin/ln .git/objects/info/packs packs-link", "hard-link objects/info/packs out"),
            ("echo /evil > .git/worktrees/K/commondir", "rewrite commondir"),
            ("/bin/rm .git/worktrees/K/gitdir", "remove gitdir"),
            ("/bin/mv .git/worktrees/K/gitdir gitdir-moved", "rename gitdir"),
            ("/bin/mkdir .claude", "make .claude"),
            ("echo {} > .mcp.json", "write .mcp.json"),
        ]
        for (script, what) in attempts {
            let out = try sh(profile, script, cwd: ws)
            #expect(out.status != 0, "\(what) was allowed: \(out)")
            #expect(String(decoding: out.stderr, as: UTF8.self).contains("Operation not permitted"), "\(what): \(out)")
        }
        #expect((try? String(contentsOfFile: ws + "/.git/worktrees/K/commondir", encoding: .utf8)) == "x\n")
        #expect(!fm.fileExists(atPath: ws + "/.claude") && !fm.fileExists(atPath: ws + "/.mcp.json") && !fm.fileExists(atPath: ws + "/packs-link"))
        #expect(!fm.fileExists(atPath: ws + "/.git/objects/info/alternates"))
        // The rest of the workspace (the objects store itself) stays writable; the same scripts run unsandboxed.
        let rest = try sh(profile, "mkdir -p .git/objects/ab && echo z > .git/objects/ab/cd && echo w > file && rm file", cwd: ws)
        #expect(rest.status == 0, "\(rest)")
        #expect(try sh(nil, "echo y >> .git/objects/info/packs && /bin/mkdir .claude", cwd: ws).status == 0, "the control")
    }
}
