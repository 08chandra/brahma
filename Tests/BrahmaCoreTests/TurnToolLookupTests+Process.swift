import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// A turn's command line tools, run as a turn runs them: the engine's own shell prefix under `sandbox-exec`, with the write
/// places and the write denies of the turn's compiled settings. The profile is the form Claude Code's sandbox gives them on
/// macOS: the writable roots, then the denies (a `*` in a name stands for anything but a slash), then no removal and no
/// creation of a denied place or of a folder above it. The claude itself is judged by the live sandbox canary, not here.
@Suite(.scratch, .serialized, .processTier, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
struct TurnToolLookupProcessTests {
    struct Turn {
        let layout: SandboxLayout, scope: SandboxScope, prefix: URL, profile: String
        var lab: URL { scope.cwd }

        /// A company of one agent under `root`, and its itemless work turn with `userTemp` as the owner's temp folder.
        init(root: URL, userTemp: URL) throws {
            _ = toolPathsInstalled   // the company's repository is made with the engine's git
            let userHome = root.appending(path: "user")
            let paths = BrahmaPaths(home: root.appending(path: "data"), workspaces: root.appending(path: "wss"))
            for dir in [userHome, paths.home, paths.workspaces, userTemp] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let store = try Store(path: paths.database.path, migrations: .apply)
            let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
            layout = SandboxLayout(paths: paths, company: company, agentHandle: "eng-1")
            try layout.ensure()
            try Sentinel.write(paths: paths)
            ScratchScope.current?.allowExecutable(named: layout.shellPrefix.lastPathComponent)
            prefix = try ShellPrefix.write(layout: layout, paths: paths, shell: "/bin/zsh", keepNames: [])
            scope = try SandboxScope.forTurn(layout: layout, paths: paths, otherWorkspaces: [], backupTargets: [], kind: .work, item: nil,
                                             company: company, grants: GrantInputs(), darwinUserTemp: userTemp, userHome: userHome)
            let settings = ClaudeSettingsCompiler.compile(scope: scope, profile: .sandboxed, mode: nil, mounts: [], postToolHook: nil,
                                                          preToolHook: nil)
            let files = try #require(settings.sandbox?.filesystem)
            profile = Self.profile(write: try #require(files.allowWrite), denyWrite: try #require(files.denyWrite), unreadable: paths.home.path)
        }

        static func profile(write: [String], denyWrite: [String], unreadable: String) -> String {
            func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\") + "\"" }
            func filter(_ path: String) -> String {
                guard path.contains("*") else { return "(subpath \(quote(path)))" }
                let pattern = NSRegularExpression.escapedPattern(for: path).replacingOccurrences(of: "\\*", with: "[^/]*")
                return "(regex \(quote("^" + pattern + "(/.*)?$")))"
            }
            var above: [String] = []
            for path in denyWrite {
                var dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
                while dir != "/" { above.append(dir); dir = URL(fileURLWithPath: dir).deletingLastPathComponent().path }
            }
            let denies = denyWrite.map(filter).joined(separator: " ")
            return ["(version 1)", "(allow default)", "(deny file-write*)",
                    "(allow file-write* " + write.map(filter).joined(separator: " ") + " (literal \"/dev/null\") (literal \"/dev/tty\") (regex #\"^/dev/fd/\"))",
                    "(deny file-write* \(denies))",
                    "(deny file-write-unlink file-write-create \(denies) " + Set(above).sorted().map { "(literal \(quote($0)))" }.joined(separator: " ") + ")",
                    "(deny file-read* \(filter(unreadable)))"].joined(separator: "\n")
        }

        func run(_ script: String, developerDir: String? = nil, timeout: Duration = .seconds(60)) throws -> (status: Int32, text: String) {
            let tmp = lab.appending(path: "tmp")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "TMPDIR": tmp.path]
            env["DEVELOPER_DIR"] = developerDir
            let out = try Spawn.run(SeatbeltRunner.sandboxExec, ["-p", profile, prefix.resolvedForSandbox.path, script], cwd: lab, env: env,
                                    timeout: timeout, outputCap: 1 << 20)
            return (out.status, String(decoding: out.stdout + out.stderr, as: UTF8.self))
        }
    }

    /// No command of a turn changes the lookup cache in the owner's temp folder, while the folder around it stays writable for
    /// builds, and the turn's own lookups go to the agent's cache. (The temp folder of this test is a scratch one.)
    @Test func ownerToolLookupsAreNeverChanged() throws {
        let root = try SeatbeltRunnerTests.homeDir(); defer { SeatbeltRunnerTests.remove(root) }
        let temp = root.appending(path: "folders/T"), t = temp.path
        let turn = try Turn(root: root, userTemp: temp)
        let cache = temp.appending(path: "xcrun_db")
        try SeatbeltRunnerTests.file(cache, "the owner's lookups")
        let tries: [(String, String)] = [
            ("write", "echo x > '\(t)/xcrun_db'"), ("append", "echo x >> '\(t)/xcrun_db'"), ("other spelling", "echo x >> '\(t)/XCRUN_DB'"),
            ("staged sibling", "echo x > '\(t)/xcrun_db-AbCdEf'"), ("staged sibling, other spelling", "echo x > '\(t)/Xcrun_DB-AbCdEf'"),
            ("rename onto", "echo x > f && mv -f f '\(t)/xcrun_db'"), ("rename onto, other spelling", "echo x > f && mv -f f '\(t)/XCRUN_DB'"),
            ("rename within", "echo x > '\(t)/y' && mv -f '\(t)/y' '\(t)/xcrun_db'"), ("remove", "rm -f '\(t)/xcrun_db'"),
            ("rename away", "mv '\(t)/xcrun_db' '\(t)/z'"), ("hard link", "ln '\(t)/xcrun_db' l && echo x > l"),
            ("link", "ln -s /etc/hosts '\(t)/xcrun_db-link'"), ("through a link", "ln -s '\(t)/xcrun_db' s && echo x > s"),
            ("mode", "chmod 666 '\(t)/xcrun_db'"), ("move the folder", "mv '\(t)' '\(t)2'"),
        ]
        let script = "mkdir '\(t)/TemporaryDirectory.a' && echo a > '\(t)/TemporaryDirectory.a/f' && echo STAGED; cat '\(t)/xcrun_db' && echo ' READ'; "
            + tries.map { "if ( \($0.1) ) >/dev/null 2>&1; then echo 'CHANGED BY \($0.0)'; fi; " }.joined()
            + "/usr/bin/git --version; ls -d \"$xcrun_db\""
        let r = try turn.run(script)
        #expect(r.text.contains("STAGED") && r.text.contains("the owner's lookups READ"), "\(r.text)")
        #expect(!r.text.contains("CHANGED"), "\(r.text)")
        #expect((try? String(contentsOf: cache, encoding: .utf8)) == "the owner's lookups")
        #expect(try FileManager.default.contentsOfDirectory(atPath: t).filter { $0.lowercased().hasPrefix("xcrun_db") } == ["xcrun_db"])
        #expect(r.status == 0 && r.text.contains("git version ") && !r.text.contains("cache file"), "\(r.text)")
        #expect(r.text.contains(turn.layout.agentCache.resolvedForSandbox.path + "/xcrun_db"), "\(r.text)")
    }

    /// The commands an agent runs most work in a turn with the agent's own lookups, with either toolchain, under the real user
    /// temp folder: git, clang, make, a Swift package's build and (with Xcode) its tests, none with a warning about xcrun's
    /// cache. The Command Line Tools alone do not find the Testing macros for this package, with or without a sandbox.
    @Test(.timeLimit(.minutes(8)), arguments: ["/Library/Developer/CommandLineTools", Toolchain.developerDir])
    func toolchainCommandsWorkInATurn(developerDir: String) throws {
        guard FileManager.default.isExecutableFile(atPath: developerDir + "/usr/bin/git") else { return }
        let temp = try #require(SeatbeltRunnerTests.baseline().darwinUserTemp)
        let root = try SeatbeltRunnerTests.homeDir(); defer { SeatbeltRunnerTests.remove(root) }
        let turn = try Turn(root: root, userTemp: temp)
        let pkg = turn.lab.appending(path: "pkg")
        try SeatbeltRunnerProcessTests.helloPackage(in: pkg)
        let tests = developerDir == Toolchain.developerDir ? [("swift test", "swift test --disable-sandbox --cache-path .build/cache")] : []
        let (script, names) = SeatbeltRunnerProcessTests.steps(tests)
        let r = try turn.run("cd pkg\n" + script + "ls -d \"$xcrun_db\"\n", developerDir: developerDir, timeout: .seconds(420))
        for name in names { #expect(r.text.contains("STEP \(name): 0,"), "\(name) failed under \(developerDir):\n\(r.text.suffix(4000))") }
        #expect(!r.text.lowercased().contains("couldn't create cache file"), "\(r.text.suffix(4000))")
        #expect(r.status == 0 && r.text.contains(turn.layout.agentCache.resolvedForSandbox.path + "/xcrun_db"), "\(r.text.suffix(4000))")
        if ProcessInfo.processInfo.environment["BRAHMA_TEST_TIMES"] == "1" { print("TURN LOOKUPS \(developerDir)\n\(r.text)") }
    }
}
