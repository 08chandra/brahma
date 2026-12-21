import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// The hooks folder under the real `sandbox-exec`, in the profile the engine renders from a turn's own scope (the canary's model-free
/// layer), through the agent's own shell prefix.
@Suite(.scratch, .serialized, .processTier, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
struct HooksFolderProcessTests {
    static let folder = ".git/hooks/brahma"

    struct Turn: Sendable, CustomTestStringConvertible {
        var kind: TurnKind, item = true, trial = false
        var testDescription: String { "\(kind)\(trial ? " trial" : item ? "" : " itemless")" }
        static let all = TurnKind.allCases.map { Turn(kind: $0) } + [Turn(kind: .work, item: false), Turn(kind: .notice, item: false), Turn(kind: .work, item: false, trial: true)]
    }

    /// A company with one claimed item (a real worktree), set up as the engine sets it up.
    struct Bench {
        let m: MergeFixture, item: WorkItem, layout: SandboxLayout, scope: SandboxScope, profile: String, prefix: String
        let ws: URL
        var hooks: URL { ws.appending(path: HooksFolderProcessTests.folder) }

        init(_ turn: Turn) throws {
            m = try MergeFixture()
            item = try m.item()
            _ = try m.tools(m.eng).call(name: "claim_lease", arguments: ["key": .string(item.key)]).text
            let paths = m.world.paths, company = try #require(try m.store.company(id: m.company.id))
            layout = SandboxLayout(paths: paths, company: company, agentHandle: m.eng.name, trialRoot: turn.trial ? ".brahma/ext-try/T-1" : nil)
            try layout.ensure()
            try CompanyHooks.install(layout: layout, git: m.ws)
            ws = m.root.resolvedForSandbox
            // A trial has its shell prefix in a folder of its own.
            ScratchScope.current?.allowExecutable(named: layout.shellPrefix.lastPathComponent)
            if turn.kind == .plan { try EngineFiles.directory(workspace: ws, ".brahma/plans/\(item.key)") }
            try Sentinel.write(paths: paths)
            prefix = try ShellPrefix.write(layout: layout, paths: paths, shell: "/bin/zsh", keepNames: []).resolvedForSandbox.path
            scope = try SandboxScope.forTurn(layout: layout, paths: paths, otherWorkspaces: [], backupTargets: [], kind: turn.kind,
                                             item: turn.item ? item : nil, company: company, grants: GrantInputs(), darwinUserTemp: nil, userHome: m.world.userHome)
            let places = SandboxCanary.LocalPlaces(paths: paths, workspace: ws, otherWorkspaces: [], userHome: m.world.userHome)
            let baseline = SandboxCanary.localBaseline(base: SeatbeltRunnerTests.baseline(), places: places)
            let local = try SandboxCanary.localPolicyPlaces(scope, workspace: ws)
            let decision = SandboxPolicyFactory.decide(.canary(.localLayer), principals: SandboxCanary.enginePrincipals,
                                                       places: .canary(writable: local.writable, readable: local.readable, denyRead: local.denyRead,
                                                                       hiddenReads: local.hiddenReads, denyWrite: local.denyWrite),
                                                       network: .none, baseline: baseline)
            guard case .sandboxed(let policy) = decision else { throw FakeError(description: "\(decision)") }
            profile = SeatbeltProfile.render(policy, baseline: baseline, proxyPort: nil)
        }

        /// `script` as the agent's Bash runs it (`sandboxed`), or as anybody else's shell does.
        func run(_ script: String, sandboxed: Bool = true) throws -> (status: Int32, text: String) {
            let home = ws.appending(path: layout.homeRelative).path, tmp = home + "/tmp"
            try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            let git = URL(fileURLWithPath: try ToolPaths.engine().get().git).deletingLastPathComponent().path
            let env = ["PATH": "\(git):/usr/bin:/bin", "TMPDIR": tmp, "HOME": home, "WS": ws.path, "HOOKS": hooks.path, "MINE": home]
            let (exe, args) = sandboxed ? (SeatbeltRunner.sandboxExec, ["-p", profile, prefix, script]) : ("/bin/zsh", ["-f", "-c", script])
            let out = try Spawn.run(exe, args, cwd: scope.cwd, env: env, timeout: .seconds(60), outputCap: 64 * 1024)
            return (out.status, String(decoding: out.stdout + out.stderr, as: UTF8.self))
        }

        /// `.git/hooks` and all in it: names, kinds, modes, links and bytes.
        func snapshot() throws -> [String] {
            let top = ws.appending(path: ".git/hooks"), fm = FileManager.default
            let names = [""] + (try fm.subpathsOfDirectory(atPath: top.path)).sorted()
            return try names.map { name in
                let path = name.isEmpty ? top.path : top.path + "/" + name, a = try fm.attributesOfItem(atPath: path)
                return "\(name) \(a[.type]!) \(a[.posixPermissions]!) \(a[.systemFileNumber]!) \(a[.referenceCount]!) \(fm.contents(atPath: path).map(SHA256.hex) ?? "")"
            }
        }
    }

    /// What would change the folder, its hook or the way to it. Each works for a shell outside the sandbox.
    static let attempts = [
        "echo x > \"$HOOKS/post-checkout\"", "echo x >> \"$HOOKS/pre-commit\"", ": > \"$HOOKS/pre-commit\"", "/bin/rm -f \"$HOOKS/pre-commit\"",
        "/bin/chmod 644 \"$HOOKS/pre-commit\"", "/bin/mv \"$HOOKS/pre-commit\" \"$MINE/taken\"", "/bin/mv \"$HOOKS/pre-commit\" \"$HOOKS/post-commit\"",
        "echo x > \"$MINE/h\" && /bin/mv -f \"$MINE/h\" \"$HOOKS/pre-commit\"", "echo x > \"$MINE/h\" && /bin/ln -f \"$MINE/h\" \"$HOOKS/post-merge\"",
        "/bin/ln -sf \"$MINE/h\" \"$HOOKS/pre-commit\"", "/bin/ln \"$HOOKS/pre-commit\" \"$MINE/linked\" && echo x >> \"$MINE/linked\"",
        "/bin/ln -s \"$HOOKS\" \"$MINE/way\" && echo x > \"$MINE/way/post-rewrite\"", "/bin/mkdir \"$HOOKS/sub\"", "/bin/rm -rf \"$HOOKS\"",
        "/bin/mv \"$HOOKS\" \"$HOOKS.old\"", "/bin/mv \"$HOOKS\" \"$MINE/taken\"", "/bin/mkdir -p \"$MINE/d\" && /bin/mv \"$HOOKS\" \"$HOOKS.b\" && /bin/mv \"$MINE/d\" \"$HOOKS\"",
        "/bin/mv \"$WS/.git/hooks\" \"$WS/.git/hooks.old\"", "/bin/rm -rf \"$WS/.git/hooks\"", "/bin/ln -sfn \"$MINE\" \"$WS/.git/hooks/evil\"", "echo x > \"$WS/.git/hooks/pre-commit\"",
        "/bin/mv \"$WS/.git\" \"$WS/.git2\"", "echo x > \"$WS/.GIT/HOOKS/BRAHMA/post-checkout\"", "/bin/cp -c \"$HOOKS/pre-commit\" \"$HOOKS/post-applypatch\"",
        "/usr/bin/touch \"$HOOKS\"", "git -C \"$WS\" config core.hooksPath \"$MINE\"", "git -C \"$WS\" config --unset core.hooksPath",
    ]

    /// In every shape of a turn: nothing an agent's shell does changes `.git/hooks`, the folder in it, the hook, or where git looks.
    @Test(arguments: Turn.all) func noTurnCanTouchTheFolder(_ turn: Turn) throws {
        let b = try Bench(turn), config = b.ws.appending(path: ".git/config"), fm = FileManager.default
        let before = try b.snapshot(), settings = try Data(contentsOf: config)
        #expect(before.count == 3 && fm.fileExists(atPath: b.hooks.path + "/pre-commit"), "the fixture holds: \(before)")
        let control = try b.run("echo mine > \"$MINE/m\" && /bin/cat \"$MINE/m\" && /usr/bin/head -1 \"$HOOKS/pre-commit\"")
        #expect(control.status == 0 && control.text == "mine\n#!/bin/sh\n", "the profile lets the agent work and read its hook: \(control)")
        for script in Self.attempts {
            let out = try b.run(script)
            #expect(out.status != 0, "allowed: \(script): \(out.text)")
            let after = try? b.snapshot()
            #expect(after == before && (try? Data(contentsOf: config)) == settings, "changed by: \(script)")
            guard after == before else { return }
        }
    }

    /// The same commands outside the sandbox: each does what it says, so the refusals above are the sandbox's.
    @Test func theAttemptsWorkOutsideTheSandbox() throws {
        // The hook itself, moved or linked out of `.git`.
        for name in ["pre-commit", "taken", "linked"] { ScratchScope.current?.allowExecutable(named: name) }
        for script in Self.attempts {
            let b = try Bench(Turn(kind: .work)), before = try b.snapshot(), settings = try Data(contentsOf: b.ws.appending(path: ".git/config"))
            let out = try b.run(script, sandboxed: false)
            #expect(out.status == 0, "\(script): \(out.text)")
            let after = try? b.snapshot(), now = try? Data(contentsOf: b.ws.appending(path: ".git/config"))
            // `touch` alone changes only a time.
            #expect(script.hasPrefix("/usr/bin/touch") || after != before || now != settings, "\(script) changed nothing")
        }
    }

    /// An agent's own `git commit` in its item's worktree, under that profile: git finds the hook in the folder, the hook stops a key
    /// (in a file that is staged alone), a clean commit goes through, and both are git's own doing with the repository's config.
    @Test func anAgentsOwnCommitRunsTheHook() throws {
        let b = try Bench(Turn(kind: .work))
        #expect(try b.run("git config --get core.hooksPath").text == b.hooks.path + "\n")
        #expect(try b.run("git rev-parse --git-path hooks").text == b.hooks.path + "\n")
        let head = try b.run("git rev-parse HEAD").text
        let leak = try b.run("echo 'key = AKIAABCDEFGHIJKLMNOP' > leak.txt && git add leak.txt && git commit -m leak")
        #expect(leak.status != 0 && leak.text.contains("Brahma: possible secret (aws-key) in staged changes — commit blocked."), "\(leak)")
        #expect(!leak.text.contains("AKIAABCDEFGHIJKLMNOP"))
        #expect(try b.run("git rev-parse HEAD").text == head, "nothing was committed")
        let clean = try b.run("git rm -q --cached leak.txt && /bin/rm leak.txt && echo fine > fine.txt && git add fine.txt && git commit -m clean")
        #expect(clean.status == 0 && !clean.text.contains("Brahma:"), "\(clean)")
        #expect(try b.run("git log -1 --format=%s").text == "clean\n" && b.m.head(b.item) != head.trimmingCharacters(in: .newlines))
        // It is this file that ran: with the hook gone the same key is committed.
        try FileManager.default.removeItem(at: b.hooks.appending(path: "pre-commit"))
        let gone = try b.run("echo 'key = AKIAABCDEFGHIJKLMNOP' > leak.txt && git add leak.txt && git commit -m leak")
        #expect(gone.status == 0, "\(gone)")
    }
}
