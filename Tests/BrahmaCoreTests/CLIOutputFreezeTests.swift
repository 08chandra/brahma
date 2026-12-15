import Testing
import Foundation

/// Plan R Task 1 (SVC-1): the CLI's output, frozen before any move. Plan R moves the code behind every command (and SVC-7
/// renames `RunCommand.swift`) without changing a byte a user sees, so the built `brahma`'s output is compared byte for byte
/// with `Fixtures/cli-golden/`, captured on the code before the first move:
/// - `help.txt`: the rendered `--help` of the root and of every command and subcommand (the tree as
///   `--experimental-dump-help` lists it, hidden ones included), at a pinned width;
/// - `state.txt`: on a fixture data home in the test's scratch (owner key in the file store, company Acme with no agents,
///   no claude): `company create`, `status`, `doctor`, `stop`, `status`, `resume`, `inbox list`, `items list`, each with its
///   exit status, stdout and stderr.
/// Scrubbed before comparing (and only these): the scratch directory (`<ROOT>`), the build products directory
/// (`<PRODUCTS>`), UUIDs (`<UUID>`), the wall-clock time a stop is shown with (`since <TIME>`), and the path and version of
/// the machine's git (`git <GIT>`). Never the default data home: every run sets `BRAHMA_HOME` and `BRAHMA_WORKSPACES`.
/// Regenerate (only with a ruling that the output may change): `BRAHMA_REGEN_GOLDEN=1 swift test --filter CLIOutputFreezeTests`.
@Suite(.scratch, .processTier, .serialized) struct CLIOutputFreezeTests {
    static let goldenDir = PackageManifest.packageRoot.appending(path: "Tests/BrahmaCoreTests/Fixtures/cli-golden")
    static let width = "80"

    struct Run { let status: Int32; let stdout: String; let stderr: String }

    static func run(_ args: [String], env: [String: String]) throws -> Run {
        let url = brahmaExecutableURL()
        try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
        let p = Process()
        p.executableURL = url
        p.arguments = args
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        // Drain stderr alongside stdout so neither pipe can fill and stall the child.
        nonisolated(unsafe) var errData = Data()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); drained.signal() }  // scope-escape: reads a pipe, makes no scratch dirs
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        p.waitUntilExit()
        return Run(status: p.terminationStatus, stdout: String(decoding: outData, as: UTF8.self), stderr: String(decoding: errData, as: UTF8.self))
    }

    /// One command's transcript: the command line, its status, its stdout and its stderr.
    static func transcript(_ args: [String], _ r: Run) -> String {
        "$ brahma \(args.joined(separator: " "))\n[status \(r.status)]\n[stdout]\n\(r.stdout)[stderr]\n\(r.stderr)[end]\n\n"
    }

    static func scrub(_ text: String, roots: [String]) -> String {
        var s = text
        let products = brahmaExecutableURL().deletingLastPathComponent()
        for p in [products.path, products.resolvingSymlinksInPath().path] { s = s.replacingOccurrences(of: p, with: "<PRODUCTS>") }
        // `/tmp` and `/var` are links into `/private`, and Foundation drops the prefix when it resolves one: both spellings.
        let spellings = Set(roots.flatMap { [$0, $0.hasPrefix("/private/") ? String($0.dropFirst(8)) : "/private" + $0] })
        for r in spellings.sorted(by: { $0.count > $1.count }) { s = s.replacingOccurrences(of: r, with: "<ROOT>") }
        for (pattern, template) in [
            (#"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#, "<UUID>"),
            (#"since \d{1,2}:\d{2}(?: ?[AP]M)?"#, "since <TIME>"),
            (#"git /\S+ \S+"#, "git <GIT>"),
        ] {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s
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
        let env = ["BRAHMA_HOME": root.appending(path: "home").path, "BRAHMA_WORKSPACES": root.appending(path: "ws").path,
                   "PATH": "/usr/bin:/bin", "COLUMNS": Self.width]
        let dump = try Self.run(["--experimental-dump-help"], env: env)
        try #require(dump.status == 0, "\(dump.stderr)")
        let paths = try Self.commandPaths(Data(dump.stdout.utf8))
        #expect(paths.count > 100 && paths.contains(["run"]) && paths.contains(["items", "list"]), "\(paths.count) commands")
        var text = ""
        for path in paths {
            let args = path + ["--help"]
            text += Self.transcript(args, try Self.run(args, env: env))
        }
        try Self.check("help.txt", Self.scrub(text, roots: [root.path, root.resolvingSymlinksInPath().path]))
    }

    @Test func stateCommandsAreUnchanged() throws {
        let owner = try OwnerTestHome()
        var env = cliEnvironment(home: owner.url)
        env["COLUMNS"] = Self.width
        // No claude: the doctor's probes report it missing and start nothing.
        env["BRAHMA_CLAUDE"] = owner.url.appending(path: "no-claude").path
        #expect(env["BRAHMA_HOME"]?.hasPrefix(owner.url.path) == true && env["BRAHMA_WORKSPACES"]?.hasPrefix(owner.url.path) == true)
        var text = ""
        for args in [["company", "create", "Acme", "--goal", "g", "--agents", "0"], ["status"], ["doctor"], ["stop", "--note", "drill"],
                     ["status"], ["resume"], ["inbox", "list", "acme"], ["items", "list", "acme"]] {
            text += Self.transcript(args, try Self.run(args, env: env))
        }
        try Self.check("state.txt", Self.scrub(text, roots: [owner.url.path, owner.url.resolvingSymlinksInPath().path]))
    }

    @Test func scrubsOnlyWhatItNames() {
        let s = Self.scrub("""
            /tmp/r/home /private/tmp/r/ws 3E32780A-F75B-496F-B8E2-04407531FFE2 since 16:32 · git /usr/bin/git 2.54.0 · 12:00 stays
            """, roots: ["/tmp/r"])
        #expect(s == "<ROOT>/home <ROOT>/ws <UUID> since <TIME> · git <GIT> · 12:00 stays")
    }
}
