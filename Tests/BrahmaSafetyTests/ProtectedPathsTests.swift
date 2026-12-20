import Testing
import Foundation
@testable import BrahmaSafety

/// The files of the owner's home whose content runs by itself: at the next shell (the service asks the login shell for its PATH
/// with `-ilc` at every start, outside every sandbox), at the next login, at the owner's next git command.
@Suite(.scratch) struct ProtectedPathsTests {
    /// Each name, written out here: a name dropped from the list fails its own case.
    static let startup = [
        ".zshenv", ".zprofile", ".zshrc", ".zlogin", ".zlogout",
        ".profile", ".bash_profile", ".bash_login", ".bashrc", ".bash_logout",
        ".cshrc", ".tcshrc", ".login", ".logout", ".config/fish",
        "Library/LaunchAgents", ".config/git",
    ]

    @Test(arguments: startup) func startupFileIsProtected(name: String) throws {
        let home = URL(fileURLWithPath: "/Users/o", isDirectory: false)
        #expect(ProtectedPaths.defaults(userHome: home).filter { $0.path == "/Users/o/\(name)" }.count == 1)
        // The kernel's profile denies reading and cloning it by name, whatever else the policy reads.
        let baseline = SandboxBaseline(userHome: home, protected: ProtectedPaths.defaults(userHome: home), darwinUserTemp: nil, darwinUserCache: nil)
        let w = try tempDir().resolvedForSandbox
        let policy = SandboxPolicy(writable: [w], readable: [], network: .none, toolchain: false)
        let lines = SeatbeltProfile.render(try SandboxPolicyCheck.validate(policy, baseline: baseline), baseline: baseline, proxyPort: nil)
            .split(separator: "\n")
        for rule in ["(deny file-read* file-read-data ", "(deny file-clone "] {
            #expect(lines.contains { $0.hasPrefix(rule) && $0.contains("(subpath \"/Users/o/\(name)\")") }, "\(rule)\(name)")
        }
        // No policy may name it, a place inside it or one that holds it.
        for path in ["/Users/o/\(name)", "/Users/o/\(name)/x"] {
            #expect(throws: SandboxError.self) {
                try SandboxPolicyCheck.validate(SandboxPolicy(writable: [w], readable: [URL(fileURLWithPath: path)], network: .none, toolchain: false),
                                                baseline: baseline)
            }
        }
    }

    #if os(macOS)
    /// Under the real sandbox with the real home's `HOME` (a run has its own): no startup file is seen, read or written, and the
    /// login shells the list could disturb start, run their command and say nothing about a file that is not there.
    @Test func startupFilesAreOutOfReachAndShellsStillStart() throws {
        let top = try tempDir().resolvedForSandbox
        let home = top.appending(path: "home", directoryHint: .isDirectory), work = top.appending(path: "work", directoryHint: .isDirectory)
        let bare = top.appending(path: "bare", directoryHint: .isDirectory)
        for dir in [home, work, bare] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        for name in Self.startup {
            let file = home.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("echo ran\n".utf8).write(to: file)
        }
        func run(_ userHome: URL, _ program: [String]) throws -> Spawn.Output {
            let baseline = SandboxBaseline(userHome: userHome, protected: ProtectedPaths.defaults(userHome: userHome), darwinUserTemp: nil, darwinUserCache: nil)
            let policy = SandboxPolicy(writable: [work], readable: [], network: .none, toolchain: false)
            let profile = SeatbeltProfile.render(try SandboxPolicyCheck.validate(policy, baseline: baseline), baseline: baseline, proxyPort: nil)
            return try Spawn.run("/usr/bin/sandbox-exec", ["-p", profile] + program, cwd: work,
                                 env: ["PATH": "/usr/bin:/bin", "HOME": userHome.path, "TERM": "dumb"], timeout: .seconds(30), outputCap: 1 << 16)
        }
        for name in Self.startup {
            let script = "test -e \"$HOME/$1\" && echo seen; cat \"$HOME/$1\"; echo x >> \"$HOME/$1\"; true"
            let out = try run(home, ["/bin/sh", "-c", script, "sh", name])
            #expect(out.status == 0 && out.stdout.isEmpty, "\(name): \(String(decoding: out.stdout, as: UTF8.self))")
            #expect(try Data(contentsOf: home.appending(path: name)) == Data("echo ran\n".utf8), "\(name) changed")
        }
        for (shell, flags) in [("/bin/bash", "-lc"), ("/bin/zsh", "-lc"), ("/bin/zsh", "-ilc"), ("/bin/sh", "-lc")] {
            let full = try run(home, [shell, flags, "echo ok"]), empty = try run(bare, [shell, flags, "echo ok"])
            #expect(full.status == 0 && full.stdout == Data("ok\n".utf8), "\(shell) \(flags)")
            #expect(empty.status == 0 && empty.stdout == Data("ok\n".utf8) && empty.stderr.isEmpty,
                    "\(shell) \(flags): \(String(decoding: empty.stderr, as: UTF8.self))")
        }
    }
    #endif
}
