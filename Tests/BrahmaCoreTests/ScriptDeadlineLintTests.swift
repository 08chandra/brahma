import Testing
import Foundation

/// Every scripted or documented run is hard-bounded. A plain `timeout N cmd` sends SIGTERM and waits for ever when the command
/// does not exit on it (swift test, with its helper busy, did not: a 13 h and a 2.5 h "timed out" run), so every `timeout` in
/// `scripts/` and in the docs that tell contributors how to build and test carries `-k` (`--kill-after`). And `timeout`, `-k` or not,
/// misses swift test's helper, which runs in a process group of its own, so every script or doc that runs `swift test` runs it
/// through `scripts/deadline.sh`, which ends the whole process tree.
@Suite(.scratch) struct ScriptDeadlineLintTests {
    static let root = EngineGitGuardTests.packageRoot

    /// The docs that give contributors and agents the commands to run.
    static let docs = ["README.md", "site/src/content/docs/internals/contributing.md", "docs/runtimes/pr-mode.md"]

    /// The `timeout` calls in `line` that carry no `-k`/`--kill-after` (each as written from `timeout` on). A call is the word
    /// `timeout` (also `gtimeout` or a path to either; not `.timeout`, `--main-timeout` or `timeout=`) followed by its options
    /// and then a duration (a number or a shell variable, quoted or not); `timeout` followed by anything else (`command -v timeout`, prose) is no call.
    static func unbounded(in line: String) -> [String] {
        let call = try! NSRegularExpression(pattern: #"(?<![\w.$=-])(?:[\w./-]*/)?g?timeout\s+(.*)"#)
        let ns = line as NSString
        var out: [String] = []
        var from = 0
        while from < ns.length, let m = call.firstMatch(in: line, range: NSRange(location: from, length: ns.length - from)) {
            from = m.range(at: 1).location       // past this `timeout` (a path to it is one call, not one per component)
            let tokens = ns.substring(with: m.range(at: 1)).split(whereSeparator: \.isWhitespace).map(String.init)
            var killAfter = false, i = 0, isCall = false
            while i < tokens.count {
                let t = tokens[i]
                if ["-k", "--kill-after"].contains(t) { killAfter = true; i += 2; continue }
                if ["-s", "--signal"].contains(t) { i += 2; continue }
                if t.hasPrefix("--kill-after=") { killAfter = true; i += 1; continue }
                if t.hasPrefix("-") { i += 1; continue }
                isCall = t.range(of: #"^["']?(?:[0-9][0-9.]*[smhd]?["']?$|\$[\w{(])"#, options: .regularExpression) != nil
                break
            }
            if isCall && !killAfter { out.append(ns.substring(from: m.range.location).trimmingCharacters(in: .whitespaces)) }
        }
        return out
    }

    /// The files checked: every file under `scripts/` (recursively) and `docs`, repo-relative.
    static func files() throws -> [(path: String, text: String)] {
        var out: [(String, String)] = []
        let scripts = root.appending(path: "scripts")
        let walker = FileManager.default.enumerator(at: scripts, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = walker?.nextObject() as? URL {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            out.append((String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)), text))
        }
        for doc in docs { out.append((doc, try String(contentsOf: root.appending(path: doc), encoding: .utf8))) }
        return out.sorted { $0.0 < $1.0 }
    }

    @Test func everyTimeoutHasAKillAfter() throws {
        let files = try Self.files()
        #expect(files.contains { $0.path == "scripts/test.sh" } && files.contains { $0.path == "scripts/deadline.sh" })
        var offenders: [String] = []
        for (path, text) in files {
            for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                offenders += Self.unbounded(in: String(line)).map { "\(path):\(n + 1): \($0)" }
            }
        }
        #expect(offenders.isEmpty, Comment(rawValue: "a `timeout` without `-k` (it never ends a command that ignores SIGTERM); write `timeout -k 30 <secs> …`:\n"
            + offenders.joined(separator: "\n")))
    }

    @Test func theMatcherFindsEveryUnboundedCall() {
        #expect(Self.unbounded(in: "timeout 900 swift test --filter X") == ["timeout 900 swift test --filter X"])
        #expect(Self.unbounded(in: "  seed_step seed.log timeout 600 scripts/seed-demo.sh").count == 1, "as an argument")
        #expect(Self.unbounded(in: "x=$(timeout 5m cmd) && /usr/bin/timeout 1.5 y; gtimeout 3 z").count == 3)
        #expect(Self.unbounded(in: "timeout -s KILL 60 cmd; timeout -v 60 cmd; timeout --foreground 9 x").count == 3)
        #expect(Self.unbounded(in: #"timeout "$secs" x; timeout ${T:-5} y; timeout "90" z"#).count == 3)
        #expect(Self.unbounded(in: "DEVELOPER_DIR=x timeout -k 30 900 swift test").isEmpty)
        #expect(Self.unbounded(in: "timeout --kill-after=30 900 x; timeout -v --kill-after 5s 1h y; timeout -s INT -k 10 60 z").isEmpty)
        #expect(Self.unbounded(in: #"command -v timeout >/dev/null || echo "timeout not found on PATH""#).isEmpty)
        #expect(Self.unbounded(in: #"sqlite3 -cmd ".timeout 10000" "$DB"; brahma merge settings c --main-timeout 30"#).isEmpty)
        #expect(Self.unbounded(in: "r = subprocess.run(argv, timeout=120); def line(self, timeout=120):").isEmpty)
    }

    /// `swift test` in a script runs under `scripts/deadline.sh` (the helper's process group is out of `timeout`'s reach).
    @Test func scriptedSwiftTestRunsUnderTheDeadline() throws {
        var offenders: [String] = []
        for (path, text) in try Self.files() where path.hasPrefix("scripts/") {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for (n, line) in lines.enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("#") || code.hasPrefix("echo ") { continue }
                guard code.range(of: #"(?<![\w-])swift\s+test\b"#, options: .regularExpression) != nil else { continue }
                // The command may start on an earlier line ended by `\`.
                var start = n
                while start > 0, lines[start - 1].hasSuffix("\\") { start -= 1 }
                if !lines[start...n].joined(separator: " ").contains("scripts/deadline.sh") { offenders.append("\(path):\(n + 1): \(code)") }
            }
        }
        #expect(offenders.isEmpty, Comment(rawValue: "swift test outside scripts/deadline.sh:\n" + offenders.joined(separator: "\n")))
    }

    /// The `swift test` commands of a doc that are not run through `scripts/deadline.sh`, as "line: text": each line of a fenced
    /// block that runs it (comments aside), and each inline one given options (`swift test` in a sentence is its name).
    static func unboundedDocRuns(in text: String) -> [String] {
        var fenced = false, out: [String] = []
        for (n, line) in text.components(separatedBy: "\n").enumerated() {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle(); continue }
            let code = fenced ? (line.range(of: #"(^|\s)#.*$"#, options: .regularExpression).map { String(line[..<$0.lowerBound]) } ?? line) : line
            let run = fenced ? #"(?<![\w-])swift\s+test\b"# : #"(?<![\w-])swift\s+test\s+-"#
            let bounded = code.replacingOccurrences(of: #"scripts/deadline\.sh [^`]*?-- swift\s+test\b"#, with: "", options: .regularExpression)
            if bounded.range(of: run, options: .regularExpression) != nil { out.append("\(n + 1): \(line)") }
        }
        return out
    }

    /// The commands the docs give run `swift test` under `scripts/deadline.sh` too: `timeout`, with `-k` as well, leaves the helper.
    @Test func documentedSwiftTestRunsUnderTheDeadline() throws {
        let fence = "```\n"
        #expect(Self.unboundedDocRuns(in: fence + "swift test   # all\ntimeout -k 30 9 swift test --filter X\n" + fence).count == 2)
        #expect(Self.unboundedDocRuns(in: "Run `A=1 swift test --filter X`.").count == 1)
        #expect(Self.unboundedDocRuns(in: "A busy `swift test` waits.\n" + fence + "A=1 scripts/deadline.sh 9 -- swift test --filter X # swift test\n" + fence).isEmpty)
        var offenders: [String] = []
        for (path, text) in try Self.files() where Self.docs.contains(path) { offenders += Self.unboundedDocRuns(in: text).map { "\(path):\($0)" } }
        #expect(offenders.isEmpty, Comment(rawValue: "swift test outside scripts/deadline.sh:\n" + offenders.joined(separator: "\n")))
    }
}
