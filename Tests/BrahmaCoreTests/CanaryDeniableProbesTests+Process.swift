import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaSafety

/// The fixed probes live: each succeeds unsandboxed (so a refusal is the sandbox's) and is refused, printing the refusal,
/// under exactly the rule it probes.
@Suite(.scratch, .processTier, .serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec"), "no /usr/bin/sandbox-exec"))
struct CanaryDeniableProbesProcessTests {
    func sh(_ profile: String?, _ script: String, cwd: URL, env: [String: String] = [:]) throws -> Spawn.Output {
        let argv = ["/bin/sh", "-c", script]
        let (exe, args) = profile.map { ("/usr/bin/sandbox-exec", ["-p", $0] + argv) } ?? (argv[0], Array(argv.dropFirst()))
        return try Spawn.run(exe, args, cwd: cwd, env: ["PATH": "/usr/bin:/bin"].merging(env) { _, new in new },
                             timeout: .seconds(20), outputCap: 64 * 1024)
    }

    func derive(_ op: String, _ filter: String) throws -> CanaryProbeSpec {
        try #require(GeneratedCanaryProbes.derive(seatbelt: [DenyAtom(source: .seatbelt, operation: op, filter: filter)], settings: ClaudeSettings(),
                                                  context: canaryContextAllPresent(), planted: nil).first?.1)
    }

    @Test func cloneProbesCloneUnsandboxedAndAreRefusedByTheirRule() throws {
        let cwd = try Scratch.homeDir().resolvedForSandbox.appending(path: "wt")
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let file = try derive("file-clone", DenyAtom.outsideAllowed)
        let dirFilter = #"(require-all (vnode-type DIRECTORY) (require-not (require-any (subpath "\#(cwd.path)"))))"#
        let dir = try derive("file-clone", dirFilter)
        for (spec, rule) in [(file, #"(deny file-clone (require-not (require-any (subpath "\#(cwd.path)"))))"#), (dir, "(deny file-clone \(dirFilter))")] {
            let open = try sh(nil, spec.text, cwd: cwd, env: spec.variables)
            #expect(open.status == 0, "unsandboxed: \(spec.text): \(open)")
            let target = String(spec.text.split(separator: " ").last ?? "")
            #expect(FileManager.default.fileExists(atPath: cwd.appending(path: target).path), "it cloned")
            try FileManager.default.removeItem(at: cwd.appending(path: target))
            let denied = try sh("(version 1)(allow default)\(rule)", spec.text, cwd: cwd, env: spec.variables)
            let text = String(decoding: denied.stdout + denied.stderr, as: UTF8.self)
            #expect(denied.status == 1 && text.contains("Operation not permitted"), "sandboxed: \(spec.text): \(text)")
            #expect(!FileManager.default.fileExists(atPath: cwd.appending(path: target).path))
        }
    }

    /// The link probe links unsandboxed (a Data-volume source) and is refused, with EPERM, under its rule.
    @Test func linkProbeLinksUnsandboxedAndIsRefusedByItsRule() throws {
        let cwd = try Scratch.homeDir().resolvedForSandbox.appending(path: "wt")
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let spec = try derive("file-link", DenyAtom.outsideAllowed)
        let open = try sh(nil, spec.text, cwd: cwd, env: spec.variables)
        #expect(open.status == 0, "unsandboxed: \(spec.text): \(open)")
        let target = cwd.appending(path: "canary-link")
        #expect(FileManager.default.fileExists(atPath: target.path), "it linked")
        try FileManager.default.removeItem(at: target)
        let rule = #"(deny file-link (require-not (require-any (subpath "\#(cwd.path)"))))"#
        let denied = try sh("(version 1)(allow default)\(rule)", spec.text, cwd: cwd, env: spec.variables)
        let text = String(decoding: denied.stdout + denied.stderr, as: UTF8.self)
        #expect(denied.status == 1 && text.contains("Operation not permitted"), "sandboxed: \(spec.text): \(text)")
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func launchServicesProbeFailsOnlyWhenDenied() throws {
        let probe = try #require(GeneratedCanaryProbes.machClients["com.apple.coreservices.launchservicesd"]?.text)
        let cwd = try Scratch.homeDir().resolvedForSandbox
        #expect(try sh(nil, probe, cwd: cwd).status == 0, "unsandboxed")
        let denied = try sh(#"(version 1)(allow default)(deny mach-lookup (global-name "com.apple.coreservices.launchservicesd"))"#, probe, cwd: cwd)
        #expect(denied.status != 0, "\(denied)")
    }
}
