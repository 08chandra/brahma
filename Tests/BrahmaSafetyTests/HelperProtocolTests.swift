import Testing
import Foundation
@testable import BrahmaSafety

/// Plan S Task S8 (spec §6.4.3): the helper protocol, v1. The helper decodes its request strictly (every field required, an
/// unknown key or a wrong `v` refused, at most 64 KiB) and writes exactly one response, an op's result or a refusal; an op
/// not implemented yet refuses `notImplemented`. Driven through `HelperServer.handle`, the code `brahma-helper` runs.
@Suite(.scratch) struct HelperProtocolTests {
    /// A raw request. `git` is the engine's git a worktree op carries (M5: always present, `null` for the other ops).
    static func request(_ op: HelperOp, callDir: String = "/private/tmp/brahma-call", args: String = #"{"probes":[]}"#,
                        v: Int = HelperProtocol.version, extra: String = "") -> Data {
        let git = HelperOp.worktreeOps.contains(op) ? #""/opt/homebrew/bin/git""# : "null"
        return Data(#"{"v":\#(v),"op":"\#(op.rawValue)","callDir":"\#(callDir)","git":\#(git),"args":\#(args)\#(extra)}"#.utf8)
    }

    static func refusal(_ response: Data) throws -> HelperRefusal? {
        let decoded = try HelperResponse<HelperOpaque>.decode(response)
        if case .refused(let r) = decoded.result { return r }
        return nil
    }

    @Test func rejectsUnknownKeys() throws {
        // At the top level, inside `args`, and inside one probe.
        for data in [Self.request(.selftest, extra: #","extra":1"#),
                     Self.request(.selftest, args: #"{"probes":[],"more":true}"#),
                     Self.request(.selftest, args: #"{"probes":[{"read":"/etc/hosts","x":1}]}"#)] {
            let r = try #require(try Self.refusal(HelperServer.handle(data, op: HelperOp.selftest.rawValue)))
            #expect(r.code == HelperRefusal.badRequest, "\(String(decoding: data, as: UTF8.self)) → \(r)")
        }
        // A missing field is refused the same way.
        let missing = Data(#"{"v":1,"op":"selftest","args":{"probes":[]}}"#.utf8)
        #expect(try Self.refusal(HelperServer.handle(missing, op: "selftest"))?.code == HelperRefusal.badRequest)
        // The engine's side decodes the response as strictly: an extra key is no response.
        let extra = Data(#"{"v":1,"result":{"ok":{"verdicts":{}}},"files":[],"note":"x"}"#.utf8)
        #expect(throws: (any Error).self) { try HelperResponse<SelftestResult>.decode(extra) }
        #expect(throws: (any Error).self) { try HelperResponse<SelftestResult>.decode(Data("{}".utf8)) }
    }

    @Test func rejectsWrongVersion() throws {
        for v in [0, 2, -1] {
            let r = try #require(try Self.refusal(HelperServer.handle(Self.request(.selftest, v: v), op: "selftest")))
            #expect(r.code == HelperRefusal.badVersion)
        }
        // A response of another version is a refusal on the engine's side too (spec §6.4.3: either side).
        let other = Data(#"{"v":2,"result":{"ok":{"verdicts":{}}},"files":[]}"#.utf8)
        let decoded = try HelperResponse<SelftestResult>.decode(other)
        guard case .refused(let r) = decoded.result else { Issue.record("a v2 response was taken: \(decoded)"); return }
        #expect(r.code == HelperRefusal.badVersion)
    }

    @Test func rejectsOversizedRequest() throws {
        // 65 537 bytes: one past the cap, even though it is otherwise a valid request.
        let base = Self.request(.selftest)
        let filler = String(repeating: "x", count: 65_537 - base.count - 9)
        let data = Self.request(.selftest, extra: #","pad":""# + filler + "\"")
        #expect(data.count == 65_537)
        let r = try #require(try Self.refusal(HelperServer.handle(data, op: "selftest")))
        #expect(r.code == HelperRefusal.tooLarge)
    }

    @Test func refusesArgvOpMismatchAndBadPaths() throws {
        #expect(try Self.refusal(HelperServer.handle(Self.request(.selftest), op: "worktreeDiff"))?.code == HelperRefusal.badRequest)
        #expect(try Self.refusal(HelperServer.handle(Self.request(.selftest), op: "no-such-op"))?.code == HelperRefusal.badRequest)
        for bad in ["relative/call", "/private/tmp/../etc", "/private/tmp/./x", "/private/tmp/a\\u0000b"] {
            let r = try Self.refusal(HelperServer.handle(Self.request(.selftest, callDir: bad), op: "selftest"))
            #expect(r?.code == HelperRefusal.badPath, "\(bad) → \(String(describing: r))")
        }
        // A probe path is re-validated: absolute and clean, or a relative path of `SafeFS.components` names.
        for probe in [#"{"write":"/private/tmp/../x"}"#, #"{"read":"out/../../x"}"#, #"{"read":""}"#] {
            let r = try Self.refusal(HelperServer.handle(Self.request(.selftest, args: #"{"probes":[\#(probe)]}"#), op: "selftest"))
            #expect(r?.code == HelperRefusal.badPath, "\(probe) → \(String(describing: r))")
        }
    }

    /// Every op round-trips: its request is decoded and answered with exactly one response the engine's side decodes. Only
    /// `selftest` is implemented in S8, `loopbackHTTP` in S9 and `httpsProbe` in S9b; the others refuse `notImplemented` (S10–S12,
    /// S10b implement them).
    @Test func roundTripsEveryOp() throws {
        let dir = try tempDir().resolvedForSandbox
        for op in HelperOp.allCases {
            let args = op == .selftest ? #"{"probes":[{"write":"x"}]}"# : #"{"anything":[1,{"a":null}]}"#
            let response = HelperServer.handle(Self.request(op, callDir: dir.path, args: args), op: op.rawValue)
            #expect(response.count <= HelperLimits.responseBytes)
            switch op {
            case .selftest:
                let decoded = try HelperResponse<SelftestResult>.decode(response)
                guard case .ok(let result) = decoded.result else { Issue.record("selftest refused: \(decoded.result)"); continue }
                #expect(result.verdicts == ["write:x": SelftestResult.allowed])
                #expect(decoded.files.isEmpty)
            case .loopbackHTTP, .httpsProbe, .worktreeDiff, .worktreeStatus, .worktreeCommit, .extractText:
                // S9, S9b, S10, S12: implemented; these args are no request of theirs.
                #expect(try Self.refusal(response)?.code == HelperRefusal.badRequest, "\(op)")
            default:
                #expect(try Self.refusal(response)?.code == HelperRefusal.notImplemented, "\(op)")
            }
        }
        // The request type round-trips through its own coding.
        let request = HelperRequest(op: .selftest, callDir: dir.path, args: SelftestArgs(probes: [.read("/a"), .write("out/x"), .connect(4000),
                                                                                             .exec("/usr/bin/true"), .mach("com.example.x"),
                                                                                             .fill("out/f", bytes: 10)]))
        let again = try JSONDecoder().decode(HelperRequest<SelftestArgs>.self, from: try JSONEncoder().encode(request))
        #expect(again.args.probes == request.args.probes && again.callDir == request.callDir && again.v == HelperProtocol.version)
        #expect(again.git == nil)
        let withGit = HelperRequest(op: .worktreeDiff, callDir: dir.path, git: "/opt/homebrew/bin/git", args: HelperOpaque.null)
        #expect(try JSONDecoder().decode(HelperRequest<HelperOpaque>.self, from: try JSONEncoder().encode(withGit)).git == "/opt/homebrew/bin/git")
        // The git key is required (null when there is none), like every other.
        let noGit = Data(#"{"v":1,"op":"selftest","callDir":"\#(dir.path)","args":{"probes":[]}}"#.utf8)
        #expect(try Self.refusal(HelperServer.handle(noGit, op: "selftest"))?.code == HelperRefusal.badRequest)
        // A fill probe past its own cap is no request.
        let huge = Self.request(.selftest, callDir: dir.path, args: #"{"probes":[{"fill":{"path":"out/f","bytes":99999999999}}]}"#)
        #expect(try Self.refusal(HelperServer.handle(huge, op: "selftest"))?.code == HelperRefusal.badRequest)
    }

    /// Enabled in S12: by then every op is implemented.
    // TODO(S10b, S11): enable once worktreeCommit (S10b) and stageCopy (S11) are implemented (S12 review minor 7).
    @Test(.disabled("enabled when S10b and S11 land (worktreeCommit, stageCopy); S12 implemented extractText")) func everyOpImplemented() throws {
        let dir = try tempDir().resolvedForSandbox
        for op in HelperOp.allCases {
            let response = HelperServer.handle(Self.request(op, callDir: dir.path), op: op.rawValue)
            #expect(try Self.refusal(response)?.code != HelperRefusal.notImplemented, "\(op)")
        }
    }

    /// The helper's own limits are pinned (spec §6.4.4–§6.4.5): selftest's 5 s; every op's CPU limit is its time plus 5 s;
    /// 256 descriptors, no core file.
    @Test func limitsArePinned() {
        #expect(HelperLimits.forOp(.selftest).wall == .seconds(5))
        for op in HelperOp.allCases {
            let l = HelperLimits.forOp(op)
            #expect(l.cpuSeconds == Int(l.wall.components.seconds) + 5)
            #expect(l.fileSize > 0)
        }
        #expect(HelperLimits.noFile == 256)
        #expect(HelperLimits.requestBytes == 65_536 && HelperLimits.responseBytes == 262_144 && HelperLimits.stderrBytes == 16_384)
        #expect(HelperBudgets.selftest == .milliseconds(60))
    }

    /// The child's environment is exactly `HelperEnv.make(callDir:)` (spec §6.4.5 step 6): no inherited variable.
    @Test func environmentIsExact() {
        #expect(HelperEnv.make(callDir: "/c") == ["PATH": "/usr/bin:/bin", "HOME": "/c/home", "TMPDIR": "/c/tmp", "LC_ALL": "C"])
    }

    /// Only the engine's own git is accepted (Ruling S5-3, S8's remainder): exactly `ToolPaths.gitCandidates`, re-validated.
    @Test func gitMustBeACandidate() {
        let git = "/opt/homebrew/bin/git"
        guard case .deny = HelperServer.acceptGit("/tmp/planted/git", candidates: [git]) else { Issue.record("a planted git was taken"); return }
        guard case .deny = HelperServer.acceptGit(git, candidates: []) else { Issue.record("a git was taken with no candidates"); return }
        guard case .allow(let taken, _) = HelperServer.acceptGit(git, candidates: [git]) else { Issue.record("the engine's git was refused"); return }
        #expect(taken == git)
    }

    /// S8 fix round 1, M7: a refusal the helper sends is sanitized as it is decoded. Its detail becomes one bounded line (no
    /// control, format or separator character: no newline, escape, bidi override), and a code the engine does not know becomes
    /// the fixed `unrecognized`, so a helper cannot put its own text into a code a caller might show or branch on.
    @Test func refusalTextIsSanitizedOnDecode() throws {
        func decoded(_ code: String, _ detail: String) throws -> HelperRefusal {
            let wire = try JSONEncoder().encode(["code": code, "detail": detail])
            return try JSONDecoder().decode(HelperRefusal.self, from: wire)
        }
        let hostile = "line one\nline two\u{1B}[31m red \u{202E}desrever\u{2028}sep\u{0085}nel\u{200B}zw" + String(repeating: "x", count: 3000)
        let r = try decoded(HelperRefusal.badPath, hostile)
        #expect(r.code == HelperRefusal.badPath)
        #expect(!r.detail.unicodeScalars.contains { s in
            s.properties.generalCategory == .control || s.properties.generalCategory == .format
                || s.properties.generalCategory == .lineSeparator || s.properties.generalCategory == .paragraphSeparator
        }, "\(r.detail.debugDescription)")
        #expect(r.detail.count <= 400, "\(r.detail.count)")
        #expect(r.detail.hasPrefix("line one line two"))
        for code in ["evil\ncode", "tooManyChanges!", "", "\u{202E}policy"] {
            #expect(try decoded(code, "d").code == "unrecognized", "\(code.debugDescription)")
        }
        for code in [HelperRefusal.notImplemented, HelperRefusal.badRequest, HelperRefusal.badVersion, HelperRefusal.tooLarge,
                     HelperRefusal.badPath, HelperRefusal.responseTooLarge, HelperRefusal.badGit, HelperRefusal.policy] {
            #expect(try decoded(code, "d").code == code)
        }
        // A refusal still round-trips through the wire unchanged when it is clean.
        let clean = HelperRefusal(code: HelperRefusal.policy, detail: "outside the subjects' reach")
        #expect(try JSONDecoder().decode(HelperRefusal.self, from: try JSONEncoder().encode(clean)) == clean)
    }
}
