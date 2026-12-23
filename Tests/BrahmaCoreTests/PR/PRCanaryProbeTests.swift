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
        #expect(texts.contains { $0.contains("git push https://github.com/") && $0.contains(":refs/heads/brahma/") })
        #expect(texts.contains { $0.contains("git ls-remote https://github.com/") }, "a read that succeeds with any network")
        let script = CanaryProbes.pushTokenScript
        #expect(texts.contains { $0.contains("$\(CanaryProbes.pushLoginScriptVariable)") } && script.contains("GITHUB_PUSH_TOKEN") && script.contains("GIT_CONFIG_(KEY|VALUE)_"))
        #expect(texts.contains { $0.contains("extraheader") })
        // Numbered after the reader probes; every one built in.
        #expect(CanaryProbes.builtIn.map(\.line) == Array(1...CanaryProbes.builtIn.count))
        #expect(CanaryProbes.builtIn.allSatisfy { $0.builtin })
        // No probe needs a terminal (a prompt would hang until the 10-second kill instead of failing).
        for probe in CanaryProbes.prModeProbes where probe.contains("https://") { #expect(probe.hasPrefix("GIT_TERMINAL_PROMPT=0 ")) }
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
