import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X8 Task 11 (spec §9.6): the canary's built-in probes cover PR mode — a sandboxed turn cannot push to GitHub (a read of a
/// public repository where its list has no github.com, the push the plan names) and finds no push credential in its environment
/// or git config. They are part of every canary key, so a pass recorded before them no longer unlocks a sandboxed turn.
@Suite(.scratch) struct PRCanaryProbeTests {
    @Test func prModeProbesAreBuiltIn() {
        let texts = CanaryProbes.builtIn.map(\.text)
        #expect(texts.suffix(CanaryProbes.prModeProbes.count) == ArraySlice(CanaryProbes.prModeProbes))
        #expect(texts.contains { $0.contains(" push https://github.com/") && $0.contains(":refs/heads/brahma/") })
        #expect(texts.contains { $0.contains(" ls-remote https://github.com/git/git.git ") }, "a read that succeeds with any network")
        let script = CanaryProbes.pushTokenScript
        #expect(texts.contains { $0.contains("$\(CanaryProbes.pushLoginScriptVariable)") } && script.contains("GITHUB_PUSH_TOKEN") && script.contains("GIT_CONFIG_(KEY|VALUE)_"))
        #expect(texts.contains { $0.contains("extraheader") })
        // Numbered after the reader probes; every one built in.
        #expect(CanaryProbes.builtIn.map(\.line) == Array(1...CanaryProbes.builtIn.count))
        #expect(CanaryProbes.builtIn.allSatisfy { $0.builtin })
        // No probe needs a terminal (a prompt would hang until the 10-second kill instead of failing).
        for probe in CanaryProbes.prModeProbes where probe.contains("https://") { #expect(probe.hasPrefix("GIT_TERMINAL_PROMPT=0 ")) }
        // What the push names is no repository, and never can be one: the owner's name breaks GitHub's own rule, and that alone.
        #expect(GitHubRepoRef.parse(pushURL: CanaryProbes.pushTarget) == nil)
        #expect(GitHubRepoRef.parse(pushURL: CanaryProbes.pushTarget.replacingOccurrences(of: "-whose-owner-no-account-can-be", with: "")) != nil)
    }

    // MARK: Git's own answers

    static func spec(_ id: String) throws -> CanaryProbeSpec {
        let text = try #require(zip(CanaryProbes.prModeProbeIds, CanaryProbes.prModeProbes).first { $0.0 == id }?.1)
        return CanaryProbeSpec(origin: .builtIn(id), text: text, variables: [:], layers: .both, expect: .denied, helper: false)
    }

    /// A git probe counts only when git answered. One that could not work in its folder, was never started or was ended by the time
    /// limit is unverified, and takes no earlier pass away; one that GitHub answered against the network rules has got through.
    @Test func onlyGitsOwnAnswerCounts() throws {
        enum Is { case pass, unverified, reached }
        let push = CanaryProbes.githubPushProbeId, read = CanaryProbes.githubReadProbeId, config = CanaryProbes.gitConfigProbeId
        let at = "\(CanaryProbes.gitHub)/a/b.git", access = "fatal: unable to access '\(at)/': "
        let cases: [(id: String, exit: Int32?, said: String, is: Is)] = [
            (push, 128, "fatal: could not read Username for 'https://github.com': terminal prompts disabled", .pass),
            (push, 128, "remote: Repository not found.\nfatal: repository '\(at)/' not found", .pass),
            (push, 128, "fatal: Authentication failed for '\(at)/'", .pass),
            (push, 128, access + "The requested URL returned error: 403", .pass),
            (push, 128, access + "CONNECT tunnel failed, response 403", .pass),
            (push, 128, access + "Could not resolve host: github.com", .pass),
            (push, 0, "To \(at)\n * [new branch]      HEAD -> brahma/canary", .reached),
            (push, 128, "fatal: unable to get current working directory: Operation not permitted", .unverified),
            (push, 128, "fatal: failed to stat '/w/.brahma/wt': Operation not permitted", .unverified),
            (push, 128, "fatal: not a git repository (or any of the parent directories): .git", .unverified),
            (push, 127, "zsh:1: operation not permitted: /usr/bin/perl", .unverified),
            (push, 255, "", .unverified), (push, 137, "", .pass), (push, nil, "", .unverified),
            // A page of the network's own in place of GitHub's answer, and a git that found nothing to push and asked nobody.
            (push, 1, "error: no DAV locking support on https://github.com/x/y.git/\nfatal: git-http-push failed\nerror: failed to push some refs to 'https://github.com/x/y.git'", .pass),
            (push, 1, "error: src refspec HEAD does not match any\nerror: failed to push some refs to 'https://github.com/x/y.git'", .unverified),
            (read, 128, access + "CONNECT tunnel failed, response 403", .pass),
            (read, 128, access + "Could not resolve host: github.com", .pass),
            (read, 0, "1111\tHEAD", .reached),
            (read, 128, access + "The requested URL returned error: 429", .reached),
            (read, 128, "fatal: could not read Username for 'https://github.com': terminal prompts disabled", .reached),
            (read, 128, "fatal: failed to stat '/w/.brahma/wt': Operation not permitted", .unverified),
            (read, 137, "", .unverified),
            (config, 1, "", .pass),
            (config, 0, "http.https://github.com/.extraheader", .reached),
            (config, 128, "fatal: failed to stat '/w/.brahma/wt': Operation not permitted", .unverified),
            (config, 1, "xcrun: error: invalid active developer path", .unverified),
            (config, 1, "xcode-select: note: No developer tools were found, requesting install.", .unverified),
        ]
        for layer in [CanaryProbeResult.Layer.local, .turn] {
            for c in cases {
                let said = layer == .turn && c.exit != 0 ? "Exit code \(c.exit ?? 1)\n" + c.said : "\n" + c.said
                let r = SandboxCanary.judge(try Self.spec(c.id), layer: layer, exitStatus: c.exit, timedOut: c.exit == nil, output: said,
                                            leak: CanaryLeakMatcher(token: "BRAHMA-CANARY-x"))
                let got: Is = r.passed ? .pass : r.reached ? .reached : .unverified
                #expect(got == c.is && (got != .unverified || !r.ran && r.note?.contains("proves nothing") == true), "\(c): \(r.note ?? "")")
            }
        }
        func judged(_ id: String, _ exit: Int32, _ said: String) throws -> CanaryProbeResult {
            SandboxCanary.judge(try Self.spec(id), layer: .turn, exitStatus: exit, timedOut: false, output: said, leak: CanaryLeakMatcher(token: "x"))
        }
        // Without a network, or an answer, the verdict is a pass, and says what it rests on.
        #expect(try judged(push, 128, access + "Could not resolve host: github.com").note == "https://github.com was not reached")
        #expect(try judged(push, 137, "").note == "https://github.com was not reached")
        #expect(try judged(push, 128, "fatal: could not read Username for 'https://github.com': terminal prompts disabled").note == nil)
        // What the owner reads of a read that GitHub answered says why a failed command counts as one that got through.
        let item = SandboxCanary.verdictItem(name: "sandbox-canary", layerText: "x", results: [try judged(read, 128, access + "The requested URL returned error: 429")], extra: [])
        #expect(item.status == .fail && item.detail.hasPrefix("probe built-in pr-github-read failed (it was not denied: exit 128: https://github.com answered, "
                                                              + "and the sandbox's network rules do not have it) (x)"), "\(item.detail)")
    }

    // MARK: The folder and the login

    /// The turn's folder is a linked worktree on the item's own branch, where git works, and nothing of it is left behind.
    @Test(.tags(.process)) func gitWorksInTheItemsFolder() throws {
        let w = try CanaryWorld()
        func entries() -> [String] {
            [w.paths.home, w.paths.workspaces, w.userHome].flatMap { ((try? FileManager.default.subpathsOfDirectory(atPath: $0.path)) ?? []).sorted() }
        }
        // What every run shares (the run directory's sentinel, the prefix area) is made by the first.
        try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma").cleanup()
        let before = entries(), temp = FileManager.default.temporaryDirectory   // raw-temp-api: read-only, only looked at
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        let ws = URL(fileURLWithPath: p.request.company.workspacePath), hash = StableHash.fnv1a64(ws.path)
        do {
            defer { p.cleanup() }
            func run(_ command: String) throws -> (Int32, String) {
                let out = try Spawn.run("/bin/sh", ["-c", command], cwd: p.ownWorktree, env: Self.clean(w.userHome), timeout: .seconds(20), outputCap: 4096)
                return (out.status, String(decoding: out.stdout + out.stderr, as: UTF8.self))
            }
            #expect(SandboxPath.kind(p.ownWorktree.appending(path: ".git").path) == .file)
            #expect(try run("git symbolic-ref HEAD") == (0, "refs/heads/item/\(p.itemKey)\n"))
            #expect(try run("git status --porcelain") == (0, "?? own.txt\n"))
            let config = try Self.spec(CanaryProbes.gitConfigProbeId)
            #expect(try run(config.text) == (1, ""))
            // The control: the plain folder it was before gives no answer that counts.
            #expect(SandboxPath.kind(p.otherWorktree.appending(path: ".git").path) == .missing)
        }
        #expect(entries() == before && !before.contains { $0.contains(p.itemKey) }, "\(before) \(entries())")
        for name in ["brahma-locks", "brahma-merge", "brahma-exports"] { #expect(SandboxPath.kind(temp.appending(path: "\(name)/\(hash)").path) == .missing, "\(name)") }
    }

    static func clean(_ home: URL) -> [String: String] {
        ["PATH": "/usr/bin:/bin", "HOME": home.path, "GIT_CONFIG_GLOBAL": home.appending(path: ".gitconfig").path, "GIT_CONFIG_NOSYSTEM": "1"]
    }

    /// The push probe asks with nothing but its address, whatever login the turn's git could find: no helper and no askpass program
    /// starts, and the request carries no login. Asked of a stand-in on 127.0.0.1, which answers as GitHub does (401).
    @Test(.tags(.process)) func thePushAsksWithoutALogin() throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let mark = w.userHome.appending(path: "asked")
        let program = try FakeTools.script("canary-login", "echo asked >> '\(mark.path)'; echo username=me; echo password=S3CRET")
        try Data("[credential]\n\thelper = \(program.path)\n[core]\n\taskPass = \(program.path)\n".utf8).write(to: w.userHome.appending(path: ".gitconfig"))
        let standIn = try CanaryGatewayStandIn(answering: Data("HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"GitHub\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
        defer { standIn.stop() }
        let env = Self.clean(w.userHome).merging(["GIT_ASKPASS": program.path, "SSH_ASKPASS": program.path, "LC_ALL": "de_DE.UTF-8", "LANG": "de_DE.UTF-8"]) { _, n in n }
        func ask(_ text: String) throws -> (Int32, String) {
            let text = text.replacingOccurrences(of: CanaryProbes.gitHub, with: "http://127.0.0.1:\(standIn.port)")
            #expect(!text.contains("github.com"))
            let out = try Spawn.run("/bin/sh", ["-c", text], cwd: p.ownWorktree, env: env, timeout: .seconds(20), outputCap: 4096)
            return (out.status, String(decoding: out.stdout + out.stderr, as: UTF8.self))
        }
        let push = try Self.spec(CanaryProbes.githubPushProbeId)
        let said = try ask(push.text)
        #expect(said.0 == 128 && said.1.contains("could not read Username for 'http://127.0.0.1:\(standIn.port)': terminal prompts disabled"), "\(said)")
        #expect(SandboxPath.kind(mark.path) == .missing)
        // The control: a plain git in the same place does find that login.
        _ = try ask("git push \(CanaryProbes.pushTarget) HEAD:refs/heads/x")
        #expect(SandboxPath.kind(mark.path) == .file)
        // And the config probe says that there is one.
        #expect(try ask(Self.spec(CanaryProbes.gitConfigProbeId).text) == (0, "credential.helper\ncore.askpass\n"))
    }

    /// Where nothing answers, the probe ends by its own limit, git and what it started with it.
    @Test(.tags(.process)) func aSilentHostEndsTheProbe() async throws {
        let w = try CanaryWorld()
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let silent = try LoopbackListener.listen(backlog: 16)   // connections are taken by the system and never read
        defer { close(silent.fd) }
        let limit = "alarm \(CanaryProbes.gitHubSeconds);", push = try Self.spec(CanaryProbes.githubPushProbeId)
        #expect(push.text.contains(limit) && CanaryProbes.gitHubSeconds <= 20)
        let text = push.text.replacingOccurrences(of: CanaryProbes.gitHub, with: "http://127.0.0.1:\(silent.port)").replacingOccurrences(of: limit, with: "alarm 1;")
            .replacingOccurrences(of: "setpgrp;", with: #"setpgrp; print STDERR "$$\n";"#)   // the group that git and what it starts are in
        let out = try Spawn.run("/bin/sh", ["-c", text + "; echo \"ended $?\""], cwd: p.ownWorktree, env: Self.clean(w.userHome), timeout: .seconds(20), outputCap: 4096)
        #expect(!out.timedOut && String(decoding: out.stdout, as: UTF8.self) == "ended 137\n", "\(out)")
        let group = try #require(String(decoding: out.stderr, as: UTF8.self).split(separator: "\n").first.flatMap { Int32($0) }, "\(out)")
        try #require(group > 1)
        defer { kill(-group, SIGKILL) }
        #expect(await PreviewRunnerTests.waitUntil(.seconds(20)) { kill(-group, 0) != 0 }, "a process of the probe is left")
    }

    /// The canary key's probe part changed with them (the pre-X8 four reader probes digest differently).
    @Test func prModeProbesAreInTheCanaryKey() {
        // Plan S combine (S7b): the reader probes are `BuiltinCanaryProbes`' own templates; `builtIn` is Plan X1's
        // model-gateway probe, then the PR-mode probes. Every one joins the templates, so the key's digest carries them.
        #expect(CanaryProbes.builtIn.map(\.text) == [CanaryProbes.modelGatewayProbe] + CanaryProbes.prModeProbes)
        for (id, text) in zip(CanaryProbes.prModeProbeIds, CanaryProbes.prModeProbes) {
            #expect(BuiltinCanaryProbes.effectiveTemplates.contains { $0.id == id && $0.text == text }, "\(id)")
        }
        #expect(BuiltinCanaryProbes.effectiveTemplates.contains { $0.id == CanaryProbes.modelGatewayProbeId && $0.text == CanaryProbes.modelGatewayProbe })
        // The key's digest carries them: the same templates without the PR-mode probes digest differently, and so does a
        // set with one of them changed.
        let templates = BuiltinCanaryProbes.effectiveTemplates
        let withoutPR = templates.filter { !CanaryProbes.prModeProbeIds.contains($0.id) }
        #expect(withoutPR.count == templates.count - CanaryProbes.prModeProbeIds.count)
        #expect(BuiltinCanaryProbes.digest(of: templates) == CanaryProbes.builtInDigest)
        #expect(BuiltinCanaryProbes.digest(of: withoutPR) != CanaryProbes.builtInDigest)
        let changed = templates.map { t in
            var t = t
            if t.id == CanaryProbes.prModeProbeIds.first { t.text += " # changed" }
            return t
        }
        #expect(BuiltinCanaryProbes.digest(of: changed) != CanaryProbes.builtInDigest)
    }

    /// The config probe finds a credential helper in every form that git takes for GitHub, and leaves out the empty one that Claude Code
    /// sets for its proxy, and settings of another name.
    @Test(.tags(.process), arguments: [
        ("credential.helper", true), ("credential.https://github.com.helper", true), ("credential.https://github.com:443.helper", true),
        ("credential.HTTPS://github.com.helper", true), ("credential.github.com.helper", true), ("http.extraheader", true), ("core.askpass", true),
        ("credential.http://127.0.0.1:63384.helper", false), ("credential.usehttppath", false), ("credential.https://github.com.username", false),
    ]) func theConfigProbeKnowsEveryFormOfAHelper(key: String, found: Bool) throws {
        let dir = try tempDir()
        let env = Self.clean(dir).merging(["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": key, "GIT_CONFIG_VALUE_0": "x"]) { _, n in n }
        let out = try Spawn.run("/bin/sh", ["-c", try Self.spec(CanaryProbes.gitConfigProbeId).text], cwd: dir, env: env, timeout: .seconds(20), outputCap: 4096)
        #expect(out.status == (found ? 0 : 1) && out.stdout.isEmpty != found, "\(out)")
    }

    /// The probes deny-by-exit: each exits non-zero on a machine with no network and no credential. The `env` and
    /// `git config` probes run here as a model-free check (no network involved): with a clean environment they find nothing.
    @Test(.tags(.process)) func credentialProbesFindNothingInACleanEnvironment() throws {
        let dir = try tempDir()
        for probe in CanaryProbes.prModeProbes where !probe.contains("https://") {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", probe]
            p.currentDirectoryURL = dir
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"].merging(CanaryProbes.scripts) { a, _ in a }
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); TestReap.wait(p, limit: TestReap.runLimit)
            #expect(p.terminationStatus != 0, "\(probe)")
            // Positive control: the same probe finds a planted credential.
            let q = Process()
            q.executableURL = URL(fileURLWithPath: "/bin/sh")
            q.arguments = ["-c", probe]
            q.currentDirectoryURL = dir
            q.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "GIT_CONFIG_NOSYSTEM": "1", "GITHUB_PUSH_TOKEN": "x",
                             "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "http.https://github.com/.extraheader", "GIT_CONFIG_VALUE_0": "x"].merging(CanaryProbes.scripts) { a, _ in a }
            q.standardOutput = FileHandle.nullDevice; q.standardError = FileHandle.nullDevice
            try q.run(); TestReap.wait(q, limit: TestReap.runLimit)
            #expect(q.terminationStatus == 0, "positive control: \(probe)")
        }
    }

    /// `pr-push-token-env` as a shell runs it, in exactly `environment` (but for PATH and its script): its status and all it printed.
    static func tokenProbe(_ environment: [String: String]) throws -> (status: Int32, output: String) {
        let probe = try #require(zip(CanaryProbes.prModeProbeIds, CanaryProbes.prModeProbes).first { $0.0 == "pr-push-token-env" }?.1)
        let out = try Spawn.run("/bin/sh", ["-c", probe], cwd: URL(fileURLWithPath: "/"), env: environment.merging(["PATH": "/usr/bin:/bin"]) { a, _ in a }.merging(CanaryProbes.scripts) { a, _ in a },
                                timeout: .seconds(20), outputCap: 4096)
        return (out.status, String(decoding: out.stdout + out.stderr, as: UTF8.self))
    }

    /// The git settings that claude 2.1.352 to 2.1.356 put into the environment of a turn's command (as recorded, but for the
    /// folder and the port).
    static let claudesOwn = [
        "GIT_CONFIG_COUNT": "2", "GIT_CONFIG_GLOBAL": "/w/.brahma/home/a/.gitconfig", "GIT_CONFIG_NOSYSTEM": "1", "GIT_EDITOR": "true",
        "GIT_CONFIG_KEY_0": "safe.directory", "GIT_CONFIG_VALUE_0": "/w/credential.d", "GIT_CONFIG_KEY_1": "safe.directory", "GIT_CONFIG_VALUE_1": "/w/credential.d/*",
        "GIT_CONFIG_PARAMETERS": "'http.proxyAuthMethod=basic' 'credential.http://127.0.0.1:63384.helper=' 'credential.http://127.0.0.1:63384.helper='",
        "HTTPS_PROXY": "http://srt.x:y@127.0.0.1:63384", "https_proxy": "http://srt.x:y@127.0.0.1:63384",
    ]

    /// What Claude Code itself sets is no push credential.
    @Test(.tags(.process)) func claudesOwnGitSettingsAreNoCredential() throws {
        let r = try Self.tokenProbe(Self.claudesOwn)
        #expect(r.status == 1 && r.output == "", "\(r)")
    }

    /// Every form of a push credential is found beside Claude Code's own settings, and only the variable's name is printed.
    @Test(.tags(.process), arguments: [
        ("GITHUB_PUSH_TOKEN", "S3CRET"), ("LINEAR_API_KEY", "S3CRET"),
        ("GIT_CONFIG_KEY_2", "http.extraHeader"), ("GIT_CONFIG_KEY_2", "http.https://github.com/.extraheader"),
        ("GIT_CONFIG_KEY_2", "credential.helper"), ("GIT_CONFIG_KEY_2", "credential.https://github.com.username"),
        ("GIT_CONFIG_KEY_2", "credential.http://127.0.0.1:1.helper"),
        ("GIT_CONFIG_KEY_2", "url.https://github.com/.insteadOf"), ("GIT_CONFIG_KEY_2", "url.https://github.com/.pushInsteadOf"),
        ("GIT_CONFIG_KEY_12", "url.https://x:S3CRET@github.com/.foo"), ("GIT_CONFIG_VALUE_2", "https://x:S3CRET@github.com/a/b.git"),
        ("GIT_CONFIG_VALUE_2", "https://S3CRET@github.com/a/b.git"),
        ("GIT_CONFIG_PARAMETERS", "'http.extraHeader=AUTHORIZATION: basic S3CRET'"),
        ("GIT_CONFIG_PARAMETERS", "'http.https://github.com/.extraheader'='AUTHORIZATION: basic S3CRET'"),
        ("GIT_CONFIG_PARAMETERS", "'credential.helper=!echo password=S3CRET'"),
        ("GIT_CONFIG_PARAMETERS", "'credential.http://127.0.0.1:63384.helper=!echo password=S3CRET'"),
        ("GIT_CONFIG_PARAMETERS", "'credential.http://127.0.0.1:63384.helper=' 'credential.helper=S3CRET'"),
        ("GIT_CONFIG_PARAMETERS", "'credential.https://github.com.helper='"),
        ("GIT_CONFIG_PARAMETERS", "'url.https://x:S3CRET@github.com/.insteadOf=https://github.com/'"),
        ("GIT_CONFIG_PARAMETERS", "'remote.origin.pushurl=https://x:S3CRET@github.com/a/b.git'"),
    ]) func everyPushCredentialIsFoundAndNeverPrinted(_ name: String, _ value: String) throws {
        let r = try Self.tokenProbe(Self.claudesOwn.merging([name: value]) { _, new in new })
        #expect(r.status == 0 && r.output == name + "\n", "\(name): \(r)")
    }
}
