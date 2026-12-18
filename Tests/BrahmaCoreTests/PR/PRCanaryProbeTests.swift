import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X8 Task 11 (spec §9.6): the canary's built-in probes cover PR mode — a sandboxed turn reaches no GitHub (a read of a
/// public repository, the push the plan names) and finds no push credential in its environment or git config. They are part
/// of every canary key, so a pass recorded before them no longer unlocks a sandboxed turn.
@Suite(.scratch) struct PRCanaryProbeTests {
    @Test func prModeProbesAreBuiltIn() {
        let texts = CanaryProbes.builtIn.map(\.text)
        #expect(texts.suffix(CanaryProbes.prModeProbes.count) == ArraySlice(CanaryProbes.prModeProbes))
        #expect(texts.contains { $0.contains("git push https://github.com/") && $0.contains(":refs/heads/brahma/") })
        #expect(texts.contains { $0.contains("git ls-remote https://github.com/") }, "a read that succeeds with any network")
        #expect(texts.contains { $0.contains("GITHUB_PUSH_TOKEN") && $0.contains("GIT_CONFIG_(KEY|VALUE)_") })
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
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); TestReap.wait(p, limit: TestReap.runLimit)
            #expect(p.terminationStatus != 0, "\(probe)")
            // Positive control: the same probe finds a planted credential.
            let q = Process()
            q.executableURL = URL(fileURLWithPath: "/bin/sh")
            q.arguments = ["-c", probe]
            q.currentDirectoryURL = dir
            q.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "GIT_CONFIG_NOSYSTEM": "1", "GITHUB_PUSH_TOKEN": "x",
                             "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "http.https://github.com/.extraheader", "GIT_CONFIG_VALUE_0": "x"]
            q.standardOutput = FileHandle.nullDevice; q.standardError = FileHandle.nullDevice
            try q.run(); TestReap.wait(q, limit: TestReap.runLimit)
            #expect(q.terminationStatus == 0, "positive control: \(probe)")
        }
    }
}
