import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// `EngineNameLandingTests`, with a git that fails or hangs (`CheckPinTests.standIn`; process tier).
@Suite(.scratch, .processTier) struct EngineNameLandingProcessTests {
    enum Shell: String, CaseIterable, Sendable { case zsh, bash }

    /// `text` as a paste gives it to `shell`: on its input, in the main checkout, with nothing of the user's own set-up. `brahma` there is a
    /// stand-in that asks this test, and the test makes the adopt in the store while the shell waits. Returns the exit status, the
    /// arguments of each adopt that was asked for, and all output.
    func paste(_ text: String, into shell: Shell = .zsh, _ m: MergeFixture, env: [String: String] = [:]) throws -> (status: Int32, adopts: [[String]], output: String) {
        let dir = try tempDir(), fm = FileManager.default
        func at(_ name: String) -> URL { dir.appending(path: name) }
        let bin = try FakeTools.bin(["brahma": """
            for word in "$@"; do printf '%s\\n' "$word"; done > "$PASTE_DIR/asking"
            mv "$PASTE_DIR/asking" "$PASTE_DIR/ask"
            while [ ! -e "$PASTE_DIR/answer" ]; do sleep 0.05; done
            read status < "$PASTE_DIR/answer"; rm "$PASTE_DIR/answer"
            exit "$status"
            """])
        try Data((text + "\n").utf8).write(to: at("text"))
        fm.createFile(atPath: at("output").path, contents: nil)
        let p = Process(), output = try FileHandle(forWritingTo: at("output"))
        p.executableURL = URL(fileURLWithPath: "/bin/\(shell.rawValue)")
        p.arguments = shell == .zsh ? ["-f", "-s"] : ["--noprofile", "--norc", "-s"]
        p.currentDirectoryURL = m.root
        var e = ProcessInfo.processInfo.environment
        for name in ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY"] { e[name] = nil }
        e.merge(["HOME": dir.path, "ZDOTDIR": dir.path, "PASTE_DIR": dir.path, "PATH": "\(bin.path):\(CheckPinTests.path)",
                 "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CEILING_DIRECTORIES": Scratch.gitCeilings, "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "t@example.com",
                 "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "t@example.com"]) { $1 }
        p.environment = e.merging(env) { $1 }
        p.standardInput = try FileHandle(forReadingFrom: at("text"))
        p.standardOutput = output; p.standardError = output
        try p.run()
        var adopts: [[String]] = []
        let end = Date().addingTimeInterval(120)
        while p.isRunning {
            if let asked = fm.contents(atPath: at("ask").path) {
                try fm.removeItem(at: at("ask"))
                let words = String(decoding: asked, as: UTF8.self).split(separator: "\n").map(String.init)
                adopts.append(words)
                var status = "1"
                do {
                    try #require(words.count == 4 && Array(words.prefix(3)) == ["merge", "adopt-main", m.company.slug], "\(words)")
                    try m.store.adoptMain(companyId: m.company.id, commit: words[3], now: m.now, owner: .test)
                    status = "0"
                } catch { output.write(Data("adopt: \(error)\n".utf8)) }
                try Data("\(status)\n".utf8).write(to: at("answer"), options: .atomic)
            }
            if Date() > end { p.terminate(); Issue.record("the shell did not end") }
            usleep(10_000)
        }
        TestReap.wait(p, limit: TestReap.runLimit)
        return (p.terminationStatus, adopts, String(decoding: fm.contents(atPath: at("output").path) ?? Data(), as: UTF8.self))
    }

    /// The lines an alert ends with, as they would be marked and pasted.
    func lines(_ alert: String) -> [String] {
        alert.split(separator: "\n").map(String.init).filter { $0.hasPrefix("git ") || $0.hasPrefix("brahma ") || $0.hasPrefix("GIT_INDEX_FILE=") }
    }

    /// The alert about `main` at `old`.
    func alert(_ m: MergeFixture, _ old: String) throws -> String {
        m.store.alertMainTracksEngineNames(try m.ws.engineNames(trackedBy: old), commit: old, company: m.company, now: m.now)
        return try #require(try EngineNameLandingTests().alerts(m).first { $0.contains("main at \(old.prefix(7)) has ") })
    }

    /// Its lines pasted. None may fail, and no hook may run. Returns them.
    @discardableResult
    func paste(_ m: MergeFixture, _ old: String) throws -> [String] {
        let lines = try lines(alert(m, old))
        // Hooks that would run as the owner in any git of the shell's that does not switch them off. Not in the repository's config: with
        // that one the engine runs no git there.
        let ran = try tempDir().appending(path: "ran")
        let hooks = try FakeTools.bin(Dictionary(uniqueKeysWithValues: ["post-checkout", "pre-commit", "prepare-commit-msg", "commit-msg", "post-commit",
                                                                        "post-index-change", "reference-transaction"].map { ($0, "echo \($0) >> '\(ran.path)'") }))
        let done = try paste(lines.joined(separator: "\n"), m, env: ["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.hooksPath", "GIT_CONFIG_VALUE_0": hooks.path])
        #expect(done.status == 0 && done.adopts.count == 1, "\(done)")
        #expect(!FileManager.default.fileExists(atPath: ran.path), "a hook ran")
        return lines
    }

    /// The lines as they stand in the alert, in order, and the planted files are gone after them. `path`: what `main` tracks.
    @Test(arguments: [".brahma/hooks/pre-commit", ".BRAHMA/hooks/post-checkout", ".bra\u{200C}hma/hooks/post-checkout"])
    func theAlertsLinesTakeItOut(_ path: String) throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let old = try t.landedByAnOlderEngine(m, path: path), name = try #require(path.split(separator: "/").first.map(String.init))
        let file = m.root.appending(path: path), word = name == ".brahma" || name == ".BRAHMA" ? name : "'\(name)'"
        let git = "git -c core.hooksPath=/dev/null", lines = try paste(m, old)
        #expect(lines == ["\(git) switch -C brahma-take-out main &&", "\(git) rm -r --cached --ignore-unmatch -- \(word) &&",
                          "\(git) commit -m \"Take \(word == name ? name : Store.flat(name)) out\" &&",
                          "brahma merge adopt-main \(m.company.slug) brahma-take-out", "\(git) switch main"])
        #expect(try t.main(m) != old && f.git(["rev-parse", "main"]) == f.git(["rev-parse", "HEAD"]))
        if path.hasSuffix("pre-commit") {
            #expect(try String(contentsOf: file, encoding: .utf8) == CompanyHooks.preCommit)
        } else {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        let left = try m.ws.engineNames(trackedBy: t.main(m))
        #expect(try left.isEmpty && !m.ws.isDirty(in: m.root))
    }

    enum Root: CaseIterable, Sendable { case main, featureTracksIt, featureWithout, detachedWithout }

    /// Wherever the root stands, the lines take the folder out of `main` and nothing else: work that landed later stays in it,
    /// the owner's feature stays out of it.
    @Test(arguments: Root.allCases) func theAlertsLinesKeepLandedWork(_ root: Root) throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let base = try t.main(m), bad = try t.landedByAnOlderEngine(m)
        try f.write("landed.txt", "landed later")
        try f.git(["add", "landed.txt"])
        try f.git(["commit", "--quiet", "-m", "landed later"])
        let old = try t.main(m)
        try m.store.recordMainCommit(companyId: m.company.id, commit: old)
        if root != .main {
            try f.git(["switch", "--quiet", "-c", "feature", root == .featureTracksIt ? bad : base])
            try f.write("mine.txt", "the owner's")
            try f.git(["add", "mine.txt"])
            try f.git(["commit", "--quiet", "-m", "the owner's feature"])
            if root == .detachedWithout { try f.git(["switch", "--quiet", "--detach"]) }
        }
        try paste(m, old)
        let now = try t.main(m), left = try m.ws.engineNames(trackedBy: now)
        #expect(try f.git(["ls-tree", "--name-only", now]) == f.git(["ls-tree", "--name-only", old]).replacingOccurrences(of: ".brahma\n", with: ""))
        #expect(try left.isEmpty && m.ws.isAncestor(old, of: now) && t.company(m).mainCommit == now)
        #expect(try f.git(["ls-tree", "--name-only", now, "landed.txt", "mine.txt"]) == "landed.txt")
        #expect(try root == .main || f.git(["ls-tree", "--name-only", "feature", "mine.txt"]) == "mine.txt")
        #expect(!FileManager.default.fileExists(atPath: m.root.appending(path: ".brahma/hooks/post-checkout").path))
    }

    /// The guard's restore took the names out of the index before the owner pastes the lines.
    @Test func theAlertsLinesWorkAfterARestore() throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let old = try t.landedByAnOlderEngine(m)
        try f.git(["commit", "--quiet", "--allow-empty", "-m", "foreign"])
        guard case .restored = try MainGuardTests().check(m) else { Issue.record("not restored"); return }
        #expect(try f.git(["ls-files", "--", ".brahma"]).isEmpty && t.isPlanted(.forced, m), "the fixture holds")
        try paste(m, old)
        let left = try m.ws.engineNames(trackedBy: t.main(m))
        #expect(try left.isEmpty && !t.isPlanted(.forced, m))
    }

    enum Again: CaseIterable, Sendable { case workLanded, anEditInTheWay, theCommitFailed }

    /// The lines pasted a second time: after work landed in between, also where an edit of the owner's keeps git from switching,
    /// and after a first time that did not get through. The branch of the first paste never takes `main` back.
    @Test(arguments: Again.allCases, Shell.allCases) func theAlertsLinesPastedAgain(_ again: Again, _ shell: Shell) async throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let base = try t.main(m)
        try t.landedByAnOlderEngine(m)
        try f.write("landed.txt", "landed\n")
        try f.git(["add", "landed.txt"]); try f.git(["commit", "--quiet", "-m", "landed"])
        let old = try t.main(m)
        try m.store.recordMainCommit(companyId: m.company.id, commit: old)
        let text = try lines(alert(m, old)).joined(separator: "\n")
        let first = try paste(text, into: shell, m, env: again == .theCommitFailed ? ["GIT_AUTHOR_DATE": "no date"] : [:])
        if again == .theCommitFailed {
            #expect(try first.adopts.isEmpty && t.main(m) == old && f.git(["symbolic-ref", "--short", "HEAD"]) == "main", "\(first)")
            let second = try paste(text, into: shell, m), now = try t.main(m)
            #expect(try second.status == 0 && second.adopts.count == 1 && m.ws.isAncestor(old, of: now) && m.ws.engineNames(trackedBy: now).isEmpty, "\(second)")
            return
        }
        #expect(first.status == 0 && first.adopts.count == 1, "\(first)")
        _ = try await m.approved()
        try await m.cycle()
        let before = try t.main(m)
        #expect(try !f.git(["ls-tree", "--name-only", before, "src/work.txt"]).isEmpty, "the fixture holds: work landed in between")
        if again == .anEditInTheWay {
            try f.git(["switch", "--quiet", "-c", "feature", base])
            try f.write("landed.txt", "own\n")
            try f.git(["add", "landed.txt"]); try f.git(["commit", "--quiet", "-m", "own"])
            try f.write("landed.txt", "edited by the owner\n")
        }
        let second = try paste(text, into: shell, m)
        #expect(second.adopts.isEmpty, "\(second)")
        #expect(try t.main(m) == before && t.company(m).mainCommit == before)
        #expect(try f.git(["symbolic-ref", "--short", "HEAD"]) == (again == .anEditInTheWay ? "feature" : "main"))
        if again == .anEditInTheWay { #expect(try String(contentsOf: m.root.appending(path: "landed.txt"), encoding: .utf8) == "edited by the owner\n") }
    }

    /// With landing by pull requests the local lines would make the next fetch find a rewritten `main`: the owner is sent to the remote.
    @Test func inPRModeTheAlertNamesTheRemote() throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), old = try t.landedByAnOlderEngine(m)
        var company = m.company
        company.landing = .pr
        m.store.alertMainTracksEngineNames([".brahma"], commit: old, company: company, now: m.now)
        let alert = try #require(try t.alerts(m).first)
        #expect(lines(alert).isEmpty && !alert.contains("adopt-main"), "\(alert)")
        #expect(alert.contains("on a branch from the remote's main run git rm -r --cached --ignore-unmatch -- .brahma, commit that") && alert.contains("follows by itself"))
    }

    /// git that fails or hangs over the recorded head says nothing about it: nothing is adopted, and the next adopt finds the file.
    @Test(arguments: CheckPinTests.Fault.allCases, [false, true])
    func anAdoptWaitsForTheRecordedHead(_ fault: CheckPinTests.Fault, another: Bool) throws {
        let m = try MergeFixture(), t = EngineNameLandingTests(), f = GitFixture(existing: m.root)
        let clean = try t.main(m), old = try t.landedByAnOlderEngine(m), target = another ? clean : nil
        try f.git(["rm", "-r", "--quiet", "--cached", "--", ".brahma"])
        try f.git(["commit", "--quiet", "-m", "mend on main"])
        let head = try t.main(m), seen = try tempDir().appending(path: "seen").path
        let act = fault == .hang ? "exec /bin/sleep 600" : "echo 'fatal: stand-in' >&2; exit 128"
        let dir = try CheckPinTests.standIn(cases: "*\"\(old)\"*) echo x >> '\(seen)'; \(act);;")
        #expect(throws: (any Error).self) {
            try CheckPinTests().with(git: dir, m) { try m.store.adoptMain(companyId: m.company.id, commit: target, now: m.now, owner: .test) }
        }
        #expect(FileManager.default.fileExists(atPath: seen), "the fixture holds: git was asked")
        #expect(try t.company(m).mainCommit == old && t.main(m) == head && t.isPlanted(.forced, m))
        try m.store.adoptMain(companyId: m.company.id, commit: target, now: m.now, owner: .test)
        #expect(try !t.isPlanted(.forced, m))
    }

    /// git that fails or hangs over a candidate says nothing about it: its request goes back uncounted, as often as it happens,
    /// and the owner is told at the third. `after`: how many listings of the candidate go well first (the queue's own, then the
    /// two of the landing). In a process of its own: the queue's git runs on other threads.
    @Test(.tags(.process), arguments: CheckPinTests.Fault.allCases, 0...2)
    func aGitThatFailsIsNotTheItemsFault(_ fault: CheckPinTests.Fault, after: Int) async throws {
        await #expect(processExitsWith: .success) { [fault = fault.rawValue as String, after = after as Int] in
            let scope = ScratchScope()
            try await ScratchScope.$current.withValue(scope) {
                try await Self.faultyListing(try #require(CheckPinTests.Fault(rawValue: fault)), after: after)
            }
            await scope.runEndings()
            scope.finish()
        }
    }

    static func faultyListing(_ fault: CheckPinTests.Fault, after: Int) async throws {
        let m = try MergeFixture(), t = EngineNameLandingTests()
        let i = try await m.approved()
        let base = try t.main(m), claimed = try t.company(m), queue = t.queue(m)
        let act = fault == .hang ? "exec /bin/sleep 600" : "echo 'fatal: stand-in' >&2; exit 128"
        let seen = try tempDir().appending(path: "seen").path
        let dir = try CheckPinTests.standIn(cases: "*\" ls-tree -z --name-only --full-tree \(base) \"*) ;; *\" ls-tree -z --name-only --full-tree \"*) "
            + "echo x >> '\(seen)'; if [ \"$(/usr/bin/wc -l < '\(seen)')\" -gt \(after) ]; then \(act); fi;;")
        m.store.gitTimeout.seconds = CheckPinTests.bound
        _ = try ToolPaths.install(forbiddenRoots: [], path: "\(dir):\(CheckPinTests.path)").get()
        for n in 1...MergeQueue.maxAttempts {
            try Data().write(to: URL(fileURLWithPath: seen))
            let out = try #require(await queue.runNextBatch(company: claimed))
            let r = try t.request(m, i)
            #expect(try String(contentsOfFile: seen, encoding: .utf8).count == 2 * (after + 1), "the batch got as far as that listing")
            #expect(try t.main(m) == base)
            #expect(out.requeued == [r.id] && out.bounced.isEmpty && out.failed.isEmpty && r.requeues == 0, "batch \(n): \(out)")
        }
        #expect(try t.alerts(m).filter { $0.contains("merges into main are held") }.count == 1)
        m.store.gitTimeout.seconds = GitCommand.timeout
        _ = try ToolPaths.install(forbiddenRoots: [], path: CheckPinTests.path).get()
        let out = try #require(await queue.runNextBatch(company: claimed))
        #expect(try out.merged == [t.request(m, i).id], "\(out)")
    }
}
