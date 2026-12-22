import Testing
import Foundation
import BrahmaService

/// Plan R Task 1 (SVC-1): the CLI's output, frozen before any move. Plan R moves the code behind every command (and SVC-7
/// renames `RunCommand.swift`) without changing a byte a user sees, so the built `brahma`'s output is compared byte for byte
/// with `Fixtures/cli-golden/`, captured on the code before the first move:
/// - `help.txt`: the rendered `--help` of the root and of every command and subcommand (the tree as
///   `--experimental-dump-help` lists it, hidden ones included), at a pinned width;
/// - `state.txt`: on a fixture data home in the test's scratch (owner key in the file store, company Acme with no agents,
///   no claude, and fake `git`/`unzip`/`tar` as the only tools on `PATH`, so no machine tool's path or version shows):
///   `company create`, `status`, `doctor`, `stop`, `status`, `resume`, `inbox list`, `items list`, each with its exit status,
///   stdout and stderr.
/// Scrubbed before comparing (and only these): the scratch directory (`<ROOT>`), the fake tools' directory (`<TOOLS>`), the
/// build products directory (`<PRODUCTS>`), each in both its `/private` and its short spelling; UUIDs (`<UUID>`); the
/// wall-clock time a stop is shown with (`since <TIME>`); and the path in the doctor's `helper` line (`<HELPER PATH>`), which
/// is wherever the build put the helper. The line's status word and protocol number stay pinned. Never the
/// default data home: every run sets `BRAHMA_HOME` and `BRAHMA_WORKSPACES`.
/// Regenerate (only with a ruling that the output may change): `BRAHMA_REGEN_GOLDEN=1 swift test --filter CLIOutputFreezeTests`.
@Suite(.scratch, .processTier, .serialized) struct CLIOutputFreezeTests {
    /// Plan R Task 17: moved with this suite from BrahmaCoreTests (`Tests/BrahmaCLITests/Fixtures/cli-golden/`).
    static let goldenDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/cli-golden")
    static let width = "80"

    struct Run { let status: Int32; let stdout: String; let stderr: String }

    static func run(_ args: [String], env: [String: String]) throws -> Run {
        let url = brahmaExecutableURL()
        try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
        let p = Process()
        p.executableURL = url
        p.arguments = args
        // SVC-7 review fix 5: no command here reaches launchd (`UnmanagedLauncher.noLaunchd`).
        var environment = env
        environment[UnmanagedLauncher.environmentSwitch] = "1"
        precondition(ownHomeProblem(environment) == nil, "built by cliEnvironment(home:): \(ownHomeProblem(environment) ?? "")")
        // Final review F1: nor does a service started here run the owner's own login shell.
        environment[LoginPath.environmentKey] = "none"
        p.environment = environment
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        // Drain stderr alongside stdout so neither pipe can fill and stall the child.
        nonisolated(unsafe) var errData = Data()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); drained.signal() }  // scope-escape: reads a pipe, makes no scratch dirs
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        TestReap.wait(p, limit: TestReap.runLimit)
        return Run(status: p.terminationStatus, stdout: String(decoding: outData, as: UTF8.self), stderr: String(decoding: errData, as: UTF8.self))
    }

    /// One command's transcript: the command line, its status, its stdout and its stderr.
    static func transcript(_ args: [String], _ r: Run) -> String {
        "$ brahma \(args.joined(separator: " "))\n[status \(r.status)]\n[stdout]\n\(r.stdout)[stderr]\n\(r.stderr)[end]\n\n"
    }

    /// `path` as given, resolved, and with or without `/private` (`/tmp` and `/var` are links into it, and Foundation drops the
    /// prefix when it resolves one).
    static func spellings(_ path: String) -> [String] {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return [path, resolved].flatMap { [$0, $0.hasPrefix("/private/") ? String($0.dropFirst(8)) : "/private" + $0] }
    }

    static func scrub(_ text: String, roots: [String], tools: [String] = []) -> String {
        var s = text
        var tokens: [(String, String)] = []
        for p in spellings(brahmaExecutableURL().deletingLastPathComponent().path) { tokens.append((p, "<PRODUCTS>")) }
        for t in tools { for p in spellings(t) { tokens.append((p, "<TOOLS>")) } }
        for r in roots { for p in spellings(r) { tokens.append((p, "<ROOT>")) } }
        // Longest first, so a path inside another is replaced as part of it.
        for (path, token) in tokens.sorted(by: { $0.0.count > $1.0.count }) { s = s.replacingOccurrences(of: path, with: token) }
        for (pattern, template) in [
            (#"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#, "<UUID>"),
            (#"since \d{1,2}:\d{2}(?: ?[AP]M)?"#, "since <TIME>"),
        ] {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        // The doctor's `helper` line: each path on it (already a `<PRODUCTS>` path, or any other) becomes `<HELPER PATH>`;
        // the status word, the protocol number and the rest of the text stay.
        return s.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            guard line.range(of: #"^[A-Z]{4}  helper  "#, options: .regularExpression) != nil else { return String(line) }
            return line.replacingOccurrences(of: #"(?<![^\s])(?:<[A-Z]+>|/)[^\s;()]*"#, with: "<HELPER PATH>", options: .regularExpression)
        }.joined(separator: "\n")
    }

    static func check(_ name: String, _ now: String) throws {
        let url = goldenDir.appending(path: name)
        if ProcessInfo.processInfo.environment["BRAHMA_REGEN_GOLDEN"] == "1" {
            try FileManager.default.createDirectory(at: goldenDir, withIntermediateDirectories: true)
            try Data(now.utf8).write(to: url)
            return
        }
        let golden = try String(contentsOf: url, encoding: .utf8)
        guard golden != now else { return }
        let a = golden.components(separatedBy: "\n"), b = now.components(separatedBy: "\n")
        let first = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(a.count, b.count)
        let at = { (lines: [String]) in first < lines.count ? lines[first] : "<end>" }
        Issue.record("""
            \(name) differs from the frozen CLI output at line \(first + 1):
              golden: \(at(a))
              now:    \(at(b))
            (\(a.count) golden lines, \(b.count) now)
            """)
    }

    /// Every command path in the tree `--experimental-dump-help` prints (root first, depth first, in declaration order).
    static func commandPaths(_ dump: Data) throws -> [[String]] {
        struct Node: Decodable { let commandName: String; let subcommands: [Node]? }
        struct Dump: Decodable { let command: Node }
        var out: [[String]] = []
        func walk(_ n: Node, _ path: [String]) {
            out.append(path)
            for s in n.subcommands ?? [] { walk(s, path + [s.commandName]) }
        }
        walk(try JSONDecoder().decode(Dump.self, from: dump).command, [])
        return out
    }

    @Test func helpIsUnchanged() throws {
        let root = try tempDir()
        let env = cliEnvironment(home: root).merging(["COLUMNS": Self.width]) { $1 }
        let dump = try Self.run(["--experimental-dump-help"], env: env)
        try #require(dump.status == 0, "\(dump.stderr)")
        let paths = try Self.commandPaths(Data(dump.stdout.utf8))
        #expect(paths.count > 100 && paths.contains(["run"]) && paths.contains(["items", "list"]), "\(paths.count) commands")
        var text = ""
        for path in paths {
            let args = path + ["--help"]
            text += Self.transcript(args, try Self.run(args, env: env))
        }
        try Self.check("help.txt", Self.scrub(text, roots: [root.path]))
    }

    @Test func stateCommandsAreUnchanged() throws {
        let owner = try OwnerTestHome()
        var env = cliEnvironment(home: owner.url)
        env["COLUMNS"] = Self.width
        // No claude: the doctor's probes report it missing and start nothing. The only tools on PATH are fakes, so the doctor's
        // tools line names no machine path or version.
        env["BRAHMA_CLAUDE"] = owner.url.appending(path: "no-claude").path
        // `git` answers its version with a fixed one and hands every other call to the system git (`company create` makes a
        // real repository).
        let git = "if [ \"$1\" = --version ]; then echo 'git version 2.50.0'; else exec /usr/bin/git \"$@\"; fi"
        let tools = try Scratch.homeDir().appending(path: "bin")   // not the user temp folder: no tool is taken from there
        for (name, body) in ["git": git, "unzip": "exit 0", "tar": "exit 0"] { try FakeTools.install(at: tools.appending(path: name), body) }
        env["PATH"] = tools.path
        #expect(env["BRAHMA_HOME"]?.hasPrefix(owner.url.path) == true && env["BRAHMA_WORKSPACES"]?.hasPrefix(owner.url.path) == true)
        var text = ""
        for args in [["company", "create", "Acme", "--goal", "g", "--agents", "0"], ["status"], ["doctor"], ["stop", "--note", "drill"],
                     ["status"], ["resume"], ["inbox", "list", "acme"], ["items", "list", "acme"]] {
            text += Self.transcript(args, try Self.run(args, env: env))
        }
        try Self.check("state.txt", Self.scrub(text, roots: [owner.url.path], tools: [tools.path]))
    }

    @Test func scrubsOnlyWhatItNames() {
        let products = brahmaExecutableURL().deletingLastPathComponent().path
        let s = Self.scrub("""
            /tmp/r/home /private/tmp/r/ws /tmp/t/git 3E32780A-F75B-496F-B8E2-04407531FFE2 since 16:32 · git /usr/bin/git 2.54.0 · 12:00 stays
            FAIL  helper  brahma-helper \(products)/brahma-helper overlaps a protected path
            PASS  helper  brahma-helper /opt/elsewhere/brahma-helper (protocol 7)
            PASS  tools  ok /usr/bin/true
            """, roots: ["/tmp/r"], tools: ["/private/tmp/t"])
        #expect(s == """
            <ROOT>/home <ROOT>/ws <TOOLS>/git <UUID> since <TIME> · git /usr/bin/git 2.54.0 · 12:00 stays
            FAIL  helper  brahma-helper <HELPER PATH> overlaps a protected path
            PASS  helper  brahma-helper <HELPER PATH> (protocol 7)
            PASS  tools  ok /usr/bin/true
            """)
    }
}
