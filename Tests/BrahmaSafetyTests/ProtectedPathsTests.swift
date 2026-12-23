import Testing
import Foundation
@testable import BrahmaSafety

/// The files of the owner's home whose content runs by itself: at the next shell (the service asks the login shell for its PATH
/// with `-ilc` at every start, outside every sandbox), at the next login, at the owner's next git command. And the places of the
/// system that are denied with them.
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

    /// The places outside the home, written out here in both spellings: denied whatever the home is.
    static let system = ["/private/var/db/mds/messages", "/var/db/mds/messages"]

    @Test(arguments: system) func systemPlaceIsProtected(path: String) throws {
        let w = try tempDir().resolvedForSandbox
        for home in ["/Users/o", "/Users/p"].map({ URL(fileURLWithPath: $0, isDirectory: false) }) {
            #expect(ProtectedPaths.defaults(userHome: home).filter { $0.path == path }.count == 1)
            let baseline = SandboxBaseline(userHome: home, protected: ProtectedPaths.defaults(userHome: home), darwinUserTemp: nil, darwinUserCache: nil)
            func lines(_ readable: [String]) throws -> [Substring] {
                let policy = SandboxPolicy(writable: [w], readable: readable.map { URL(fileURLWithPath: $0) }, network: .none, toolchain: false)
                return SeatbeltProfile.render(try SandboxPolicyCheck.validate(policy, baseline: baseline), baseline: baseline, proxyPort: nil).split(separator: "\n")
            }
            // Beside a readable neighbour too: the denies come after what the policy may read.
            for readable in [[], ["/private/var/db/timezone"]] {
                let text = try lines(readable)
                for rule in ["(deny file-read* file-read-data ", "(deny file-clone "] {
                    let at = try #require(text.firstIndex { $0.hasPrefix(rule) && $0.contains("(subpath \"\(path)\")") }, "\(rule)\(path)")
                    #expect(!text[at...].contains { $0.hasPrefix("(allow file-read") }, "\(rule)\(path)")
                }
            }
            // No policy may name it, a place inside it or one that holds it, by any spelling.
            for bad in [path, path + "/x", "/private/var/db/mds", "/private/var/db", "/private/var", "/System/Volumes/Data" + path] {
                #expect(throws: SandboxError.self, "\(bad)") { try lines([bad]) }
            }
        }
    }

    #if os(macOS)
    /// What one program does under the profile of a policy that writes `work` and reads nothing of the home `userHome`.
    static func run(_ program: [String], userHome: URL, work: URL) throws -> Spawn.Output {
        let baseline = SandboxBaseline(userHome: userHome, protected: ProtectedPaths.defaults(userHome: userHome), darwinUserTemp: nil, darwinUserCache: nil)
        let policy = SandboxPolicy(writable: [work], readable: [], network: .none, toolchain: false)
        let profile = SeatbeltProfile.render(try SandboxPolicyCheck.validate(policy, baseline: baseline), baseline: baseline, proxyPort: nil)
        return try Spawn.run("/usr/bin/sandbox-exec", ["-p", profile] + program, cwd: work,
                             env: ["PATH": "/usr/bin:/bin", "HOME": userHome.path, "TERM": "dumb"], timeout: .seconds(30), outputCap: 1 << 16)
    }

    /// Under the real sandbox the system's place does not open by any spelling, the Data volume's and a link's among them; the
    /// folder it lies in and a neighbour do.
    @Test(.enabled(if: SandboxPath.kind(system[0]) == .directory, "this Mac has no such folder"))
    func systemPlaceIsOutOfReach() throws {
        let top = try tempDir().resolvedForSandbox
        let home = top.appending(path: "home", directoryHint: .isDirectory), work = top.appending(path: "work", directoryHint: .isDirectory)
        for dir in [home, work] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try #require(ProtectedPaths.defaults(userHome: home).contains { $0.path == Self.system[0] }, "nothing is opened without the rule")
        let link = work.appending(path: "link"), above = work.appending(path: "above")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: Self.system[0])
        try FileManager.default.createSymbolicLink(atPath: above.path, withDestinationPath: "/private/var/db/mds")
        func open(_ path: String) throws -> Spawn.Output { try Self.run(["/bin/sh", "-c", ": < \"$1\"", "sh", path], userHome: home, work: work) }
        for path in Self.system + Self.system.map({ $0.uppercased() }) + ["/System/Volumes/Data" + Self.system[0], link.path, above.path + "/messages"] {
            let out = try open(path)
            #expect(out.status != 0 && String(decoding: out.stderr, as: UTF8.self).contains("Operation not permitted"),
                    "\(path): \(out.status) \(String(decoding: out.stderr, as: UTF8.self))")
        }
        for path in ["/private/var/db/mds", "/var/db/timezone", above.path] {
            let out = try open(path)
            #expect(out.status == 0, "\(path): \(String(decoding: out.stderr, as: UTF8.self))")
        }
    }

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
        func run(_ userHome: URL, _ program: [String]) throws -> Spawn.Output { try Self.run(program, userHome: userHome, work: work) }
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
