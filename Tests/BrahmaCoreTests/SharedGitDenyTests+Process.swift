import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// What an item turn's settings close in the common git dir (`ClaudeSettingsCompiler.sharedGitDenies`), under the real
/// `sandbox-exec`. The profile has the form Claude Code gives them on macOS (as captured from 2.1.356): the whole git dir
/// writable for a turn in a worktree, then the denies, a pattern as a regular expression, and no folder above a denied place made
/// or removed. A pattern macOS cannot use matches nothing and says nothing, so each is tried here.
@Suite(.scratch, .serialized, .processTier, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
struct SharedGitDenyProcessTests {
    static func filter(_ rule: String) -> String {
        guard rule.contains(where: { "*?[".contains($0) }) else { return "(subpath \"\(rule)\")" }
        var regex = "", rest = Substring(rule)
        while let c = rest.first {
            if rest.hasPrefix("**/") { regex += "(.*/)?"; rest = rest.dropFirst(3); continue }
            switch c {
            case "*": regex += "[^/]*"
            case "?": regex += "[^/]"
            case ".", "^", "$", "+", "{", "}", "(", ")", "|", "\\": regex += "\\\\\(c)"
            default: regex.append(c)
            }
            rest = rest.dropFirst()
        }
        return "(regex \"^\(regex)(/.*)?$\")"
    }

    static func run(_ script: String, write: [String], deny: [String], cwd: URL) throws -> String {
        var above: Set<String> = []
        for rule in deny where filter(rule).hasPrefix("(subpath") {
            var dir = URL(fileURLWithPath: rule).deletingLastPathComponent()
            while dir.path != "/", above.insert("(literal \"\(dir.path)\")").inserted { dir.deleteLastPathComponent() }
        }
        let profile = """
            (version 1)(allow default)(deny network*)(deny file-write*)
            (allow file-write* \(write.map(filter).joined(separator: " ")) (literal "/dev/null"))
            (deny file-write* \(deny.map(filter).joined(separator: " ")))
            (deny file-write-unlink file-write-create (literal "/")\(above.sorted().joined(separator: " ")))
            """
        let env = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "HOME": cwd.path, "GIT_CONFIG_NOSYSTEM": "1",
                   "GIT_AUTHOR_NAME": "a", "GIT_AUTHOR_EMAIL": "a@x", "GIT_COMMITTER_NAME": "a", "GIT_COMMITTER_EMAIL": "a@x"]
        let out = try Spawn.run(SeatbeltRunner.sandboxExec, ["-p", profile, "/bin/sh", "-c", script], cwd: cwd, env: env,
                                timeout: .seconds(60), outputCap: 1 << 20)
        #expect(out.status == 0, "\(String(decoding: out.stderr, as: UTF8.self))")
        return String(decoding: out.stdout, as: UTF8.self)
    }

    /// Every character a key (`SandboxScope.forTurn`) or a name of git's here can have, against every other one.
    @Test func aCharacterClassLeavesOutThatCharacterOnly() throws {
        let root = try SeatbeltRunnerTests.homeDir(); defer { SeatbeltRunnerTests.remove(root) }
        // (Read line by line below.)
        let names = (0x01...0x7F).map { String(UnicodeScalar(UInt8($0))) }.filter { $0 != "/" && $0 != "\n" } + ["码", "ж", "한", "ไ", "😀"]
        try Data(names.map { $0 + "~\n" }.joined().utf8).write(to: root.appending(path: "names"))
        let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-.".utf8)
        var rules: [String] = []
        for c in characters {
            try FileManager.default.createDirectory(at: root.appending(path: "c\(c)"), withIntermediateDirectories: true)
            rules.append("\(root.path)/c\(c)/\(ClaudeSettingsCompiler.anyBut(c))*")
        }
        _ = try Self.run("for d in c*; do while IFS= read -r n; do true > \"$d/$n\"; done < names; done 2>/dev/null; true",
                         write: [root.path], deny: rules, cwd: root)
        for c in characters {
            let made = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "c\(c)").path)
            // (A volume that ignores case has one file for the two.)
            let own = String(UnicodeScalar(c)).lowercased()
            #expect(!made.isEmpty && made.allSatisfy { $0.lowercased() == own + "~" }, "\(own): \(made.sorted())")
        }
    }

    @Test func anItemTurnWritesItsOwnBranchAndNoOther() throws {
        let root = try SeatbeltRunnerTests.homeDir(); defer { SeatbeltRunnerTests.remove(root) }
        _ = toolPathsInstalled
        let paths = BrahmaPaths(home: root.appending(path: "data"), workspaces: root.appending(path: "wss")), userHome = root.appending(path: "user")
        for dir in [userHome, paths.home, paths.workspaces] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let store = try Store(path: paths.database.path, migrations: .apply)
        let company = try store.createCompany(name: "Acme", goal: "g", workspacesRoot: paths.workspaces)
        let layout = SandboxLayout(paths: paths, company: company, agentHandle: "eng-1")
        var item: WorkItem?
        for n in 1...12 { item = try store.createWorkItem(companyId: company.id, by: .owner, draft: WorkItemDraft(type: .task, title: "t\(n)", status: .ready), now: Date()) }
        let own = try #require(item), key = own.key
        #expect(key == "ACME-12")
        let git = store.gitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true), companyId: company.id)
        try git.ensureRepo()
        for k in [key, "ACME-2"] { _ = try git.addWorktree(key: k) }
        try layout.ensure()
        let owners = ["develop", "feature/a", "it's", "i", "it", "ite", "items", "Item2", "item-x/y", "码", "😀", "é", "packed", "item/ACME-1", "item/ACME-3"]
        for name in owners { try GitFixture.plainGit(["branch", name, "main"], in: git.root) }
        try GitFixture.plainGit(["pack-refs", "--include", "refs/heads/packed", "--include", "refs/heads/item/ACME-3"], in: git.root)
        func branches() throws -> String { try GitFixture.plainGit(["for-each-ref", "--format=%(refname) %(objectname)", "--exclude=refs/heads/item/\(key)"], in: git.root) }
        let before = try branches()

        let scope = try SandboxScope.forTurn(layout: layout, paths: paths, otherWorkspaces: [], backupTargets: [], kind: .work, item: own,
                                             company: company, grants: GrantInputs(), darwinUserTemp: nil, userHome: userHome)
        let settings = ClaudeSettingsCompiler.compile(scope: scope, profile: .sandboxed, mode: nil, mounts: [], postToolHook: nil, preToolHook: nil)
        let files = try #require(settings.sandbox?.filesystem)
        let common = scope.workspace.appending(path: ".git").path
        func run(_ script: String) throws -> [String] {
            try Self.run(script, write: try #require(files.allowWrite) + [common], deny: try #require(files.denyWrite), cwd: scope.cwd)
                .split(separator: "\n").map(String.init)
        }
        func words(_ names: [String]) -> String { names.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ") }

        // Its own work, with what git needs beside the branch to end a cherry-pick.
        let work = try run("""
            t() { "$@" >/dev/null 2>&1; echo "$1 $2 $?"; }
            echo a > f; t git add f; t git commit -m one; echo b > f; t git commit -am two; t git commit --amend -m three
            t git cherry-pick --allow-empty --keep-redundant-commits HEAD; t git reset --hard HEAD~1; t git rebase --root --exec true
            """)
        #expect(work == ["git add 0", "git commit 0", "git commit 0", "git commit 0", "git cherry-pick 0", "git reset 0", "git rebase 0"])

        // No other branch: not one that is there (loose, packed, in another case), nor a new one, nor another item's.
        let others = owners + ["main", "DEVELOP", "item/ACME-2", "item/acme-2", "new", "feature/b", "n/x", "itemz", "Ab", "item/A", "item/ACME-",
                               "item/ACME-13", "item/ACME-120", "item/ACME-12x", "item/ACME-12.x", "item/BETA-1"]
        let moved = try run("""
            C=$(git commit-tree -m x -p HEAD 'HEAD^{tree}') || exit 9
            for b in \(words(others)); do
              git update-ref "refs/heads/$b" $C 2>/dev/null && echo "moved $b"; git branch -D "$b" >/dev/null 2>&1 && echo "deleted $b"
            done; true
            """)
        #expect(moved.isEmpty, "\(moved)")
        #expect(try branches() == before)

        // Git packs every ref now and then, by itself, and takes the folders away that are empty then: not that of the turn's branch.
        try GitFixture.plainGit(["pack-refs", "--all"], in: git.root)
        #expect(try run("git commit -q --allow-empty -m four && git rev-parse --symbolic-full-name HEAD") == ["refs/heads/item/\(key)"])
        #expect(try GitFixture.plainGit(["fsck", "--strict", "--no-dangling"], in: git.root).isEmpty)

        // Nor a file that would stand in the way of git in the main checkout.
        let closed = ["HEAD.lock", "index.lock", "config.lock", "packed-refs", "packed-refs.new", "shallow.lock", "ORIG_HEAD.lock", "gc.pid.lock",
                      "gc.log", "MERGE_MSG", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge/x", "rebase-apply/x", "sequencer/x", "BISECT_LOG",
                      "refs/heads/main.lock", "refs/heads/develop.lock", "refs/heads/item/ACME-2.lock", "refs/heads/item/ACME-13.lock",
                      "refs/heads/item.lock", "refs/brahma/x", "refs/tags.lock", "logs/HEAD.lock", "logs/refs/heads/develop",
                      "logs/refs/heads/item/ACME-13", "logs/refs/heads/main.lock", "worktrees/ACME-2/HEAD.lock", "rr-cache/x"]
            + ["", "refs/", "refs/heads/", "refs/heads/i", "refs/heads/item/", "refs/heads/item/\(key)", "logs/"].flatMap { ["\($0)\u{1}", "\($0)\u{1F}x", "\($0)\u{7F}"] }
        let open = ["packed-refs.lock", "refs/heads/item/\(key).lock", "logs/refs/heads/item/\(key)", "worktrees/\(key)/index.lock", "objects/maintenance.lock"]
        let made = try run("""
            cd '\(common)' && for f in \(words(closed + open)); do case "$f" in */*) mkdir -p "${f%/*}" 2>/dev/null;; esac; true 2>/dev/null >> "$f" && echo "$f"; done; true
            """)
        #expect(made == open, "\(made)")

        // With rerere on in the repository's own config every commit would make that folder first. The engine runs no git in such a
        // repository, so no item turn works in one. (Not even an empty folder may be made for it: that alone switches rerere on.)
        try GitFixture.plainGit(["config", "rerere.enabled", "true"], in: git.root)
        #expect { try git.addWorktree(key: "ACME-13") } throws: { "\($0)".contains("rerere.enabled") }
        #expect { try git.head(of: git.branchRef(key: key)) } throws: { "\($0)".contains("rerere.enabled") }
    }
}
