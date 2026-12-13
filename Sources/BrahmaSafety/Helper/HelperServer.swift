import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The helper's side of the protocol (Plan S Task S8, spec §6.4.3): `brahma-helper <op>` runs `main`, which sets its own
/// rlimits from `HelperLimits` before it reads anything, reads its request (at most 64 KiB) from stdin, answers it with
/// `handle` and writes exactly one response to stdout, then exits 0. `brahma-helper --protocol` prints the protocol version.
/// Nothing agent-derived is on argv: only the op's name. `handle` is also what the in-process test transport calls.
public enum HelperServer {
    /// The whole `brahma-helper` program.
    public static func main() -> Never {
        let argv = CommandLine.arguments
        if argv.count == 2, argv[1] == "--protocol" {
            emit(Data("\(HelperProtocol.version)\n".utf8))
            exit(0)
        }
        let name = argv.count == 2 ? argv[1] : ""
        // The limits come first, before a byte of the request is read: the op's own, or selftest's (the smallest) for a name
        // that is no op (it is refused below anyway).
        if let problem = setLimits(HelperLimits.forOp(HelperOp(rawValue: name) ?? .selftest)) {
            emit(respond(HelperResult<HelperOpaque>.refused(HelperRefusal(code: HelperRefusal.limits, detail: problem))))
            exit(0)
        }
        let input = readInput(max: HelperLimits.requestBytes + 1)
        guard let cwd = workingDirectory() else {
            emit(refusal(HelperRefusal.badPath, "the helper's working directory cannot be read"))
            exit(0)
        }
        emit(handle(input, op: name, callDir: cwd))
        exit(0)
    }

    /// The response to `input`, a request for the op named `op` (argv). `callDir`, when given, is the helper's own working
    /// directory: the request's call dir must be exactly it. Every failure is a refusal response, never a crash or silence.
    public static func handle(_ input: Data, op name: String, callDir expected: String? = nil) -> Data {
        handle(input, op: name, callDir: expected, loopback: LoopbackHTTP.send)
    }

    /// `handle`, with `loopbackHTTP`'s sender and `httpsProbe`'s curl runner given (the in-process test transport answers
    /// from a script; the helper sends and runs curl), and `stageCopy`'s progress seam (tests only; nil in the helper).
    static func handle(_ input: Data, op name: String, callDir expected: String?,
                       loopback: (LoopbackRequest, UInt16) -> LoopbackResponse,
                       curl: HTTPSProbeOp.Runner = HTTPSProbeOp.live, stageProgress: StageCopyOp.Progress? = nil) -> Data {
        guard input.count <= HelperLimits.requestBytes else {
            return refusal(HelperRefusal.tooLarge, "the request is over \(HelperLimits.requestBytes) bytes")
        }
        guard let op = HelperOp(rawValue: name) else { return refusal(HelperRefusal.badRequest, "argv names no op") }
        let envelope: HelperRequest<HelperOpaque>
        do { envelope = try JSONDecoder().decode(HelperRequest<HelperOpaque>.self, from: input) } catch {
            return refusal(HelperRefusal.badRequest, HelperStrict.oneLine("\(error)"))
        }
        guard envelope.v == HelperProtocol.version else {
            return refusal(HelperRefusal.badVersion, "the engine speaks protocol \(envelope.v), the helper \(HelperProtocol.version)")
        }
        guard envelope.op == op else { return refusal(HelperRefusal.badRequest, "the request is for \(envelope.op.rawValue), argv for \(op.rawValue)") }
        // M5: a worktree op runs the engine's git, named in the envelope (re-checked with `acceptGit` by the op, S10/S10b);
        // no other op names one.
        switch (HelperOp.worktreeOps.contains(op), envelope.git) {
        case (true, nil): return refusal(HelperRefusal.badGit, "a \(op.rawValue) request names no git")
        case (false, _?): return refusal(HelperRefusal.badRequest, "a \(op.rawValue) request names a git it does not run")
        case (true, _?), (false, nil): break
        }
        switch path(envelope.callDir, callDir: nil) {
        case .deny(let why): return refusal(HelperRefusal.badPath, "the call dir: \(why)")
        case .allow(let dir, _):
            if let expected, dir != expected { return refusal(HelperRefusal.badPath, "the call dir is not the helper's working directory") }
        }
        switch op {
        case .selftest:
            let request: HelperRequest<SelftestArgs>
            do { request = try JSONDecoder().decode(HelperRequest<SelftestArgs>.self, from: input) } catch {
                return refusal(HelperRefusal.badRequest, HelperStrict.oneLine("\(error)"))
            }
            return respond(SelftestOp.run(request.args, callDir: request.callDir))
        case .loopbackHTTP:
            let request: HelperRequest<LoopbackHTTPArgs>
            do { request = try JSONDecoder().decode(HelperRequest<LoopbackHTTPArgs>.self, from: input) } catch {
                return refusal(HelperRefusal.badRequest, HelperStrict.oneLine("\(error)"))
            }
            return respond(LoopbackHTTPOp.run(request.args, send: loopback))
        case .httpsProbe:
            let request: HelperRequest<HTTPSProbeArgs>
            do { request = try JSONDecoder().decode(HelperRequest<HTTPSProbeArgs>.self, from: input) } catch {
                return refusal(HelperRefusal.badRequest, HelperStrict.oneLine("\(error)"))
            }
            let (result, files) = HTTPSProbeOp.run(request.args, callDir: request.callDir, runner: curl)
            return respond(result, files: files)
        case .worktreeDiff:
            let request: HelperRequest<WorktreeDiffArgs>
            do { request = try JSONDecoder().decode(HelperRequest<WorktreeDiffArgs>.self, from: input) } catch {
                return refusal(HelperRefusal.badRequest, HelperStrict.oneLine("\(error)"))
            }
            guard let named = request.git else { return refusal(HelperRefusal.badGit, "a worktreeDiff request names no git") }
            guard case .allow(let git, _) = acceptGit(named) else { return refusal(HelperRefusal.badGit, "the request's git is not the engine's") }
            let (result, files) = WorktreeDiffOp.run(request.args, git: git, callDir: request.callDir)
            return respond(result, files: files)
        case .worktreeStatus:
            let request: HelperRequest<WorktreeStatusArgs>
            do { request = try JSONDecoder().decode(HelperRequest<WorktreeStatusArgs>.self, from: input) } catch {
                return refusal(HelperRefusal.badRequest, HelperStrict.oneLine("\(error)"))
            }
            guard let named = request.git else { return refusal(HelperRefusal.badGit, "a worktreeStatus request names no git") }
            guard case .allow(let git, _) = acceptGit(named) else { return refusal(HelperRefusal.badGit, "the request's git is not the engine's") }
            let (result, files) = WorktreeStatusOp.run(request.args, git: git, callDir: request.callDir)
            return respond(result, files: files)
        case .extractText:
            let request: HelperRequest<ExtractTextArgs>
            do { request = try JSONDecoder().decode(HelperRequest<ExtractTextArgs>.self, from: input) } catch {
                return refusal(HelperRefusal.badRequest, HelperStrict.oneLine("\(error)"))
            }
            let (result, files) = ExtractTextOp.run(request.args, callDir: request.callDir)
            return respond(result, files: files)
        case .worktreeCommit:
            let request: HelperRequest<WorktreeCommitArgs>
            do { request = try JSONDecoder().decode(HelperRequest<WorktreeCommitArgs>.self, from: input) } catch {
                return refusal(HelperRefusal.badRequest, HelperStrict.oneLine("\(error)"))
            }
            guard let named = request.git else { return refusal(HelperRefusal.badGit, "a worktreeCommit request names no git") }
            guard case .allow(let git, _) = acceptGit(named) else { return refusal(HelperRefusal.badGit, "the request's git is not the engine's") }
            let (result, files) = WorktreeCommitOp.run(request.args, git: git, callDir: request.callDir)
            return respond(result, files: files)
        case .stageCopy:
            let request: HelperRequest<StageCopyArgs>
            do { request = try JSONDecoder().decode(HelperRequest<StageCopyArgs>.self, from: input) } catch {
                return refusal(HelperRefusal.badRequest, HelperStrict.oneLine("\(error)"))
            }
            let (result, files) = StageCopyOp.run(request.args, callDir: request.callDir, progress: stageProgress)
            return respond(result, files: files)
        }
    }

    /// A path a request names, re-validated (spec §6.4.3): an absolute path with no empty, `.` or `..` part and no character
    /// a profile may not carry, as given; or a relative path of `SafeFS.components` names, under `callDir` (nil: relative is
    /// refused). At most `HelperLimits.pathBytes`.
    static func path(_ raw: String, callDir: String?) -> Decision<String> {
        guard !raw.isEmpty, raw.utf8.count <= HelperLimits.pathBytes, !SandboxPath.isUnsafe(raw) else {
            return .deny("\(HelperStrict.oneLine(raw, max: 80)) is empty, too long or holds a character no path may carry")
        }
        if PathBytes.isAbsolute(raw) {
            let parts = PathBytes.components(raw, omittingEmpty: false).dropFirst()
            guard !PathBytes.equal(raw, "/"), parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                return .deny("\(HelperStrict.oneLine(raw, max: 80)) has an empty, . or .. part")
            }
            return .allow(raw, because: "an absolute, clean path")
        }
        guard let callDir else { return .deny("\(HelperStrict.oneLine(raw, max: 80)) is not an absolute path") }
        do {
            let parts = try SafeFS.components(raw)
            return .allow(callDir + "/" + parts.joined(separator: "/"), because: "a relative path of valid names")
        } catch {
            return .deny("\(HelperStrict.oneLine(raw, max: 80)) is not a relative path of valid names")
        }
    }

    /// The git a request names, accepted only when it is one of `candidates` (Ruling S5-3: exactly `ToolPaths.gitCandidates`).
    public static func acceptGit(_ git: String, candidates: Set<String>) -> Decision<String> {
        candidates.contains(git) ? .allow(git, because: "the engine's git") : .deny("\(HelperStrict.oneLine(git, max: 120)) is not the engine's git")
    }

    /// Inside the helper (S10, S10b): `git` re-validated by `ToolPaths.validateEngineGit` (absolute, owner and mode, a safe
    /// directory, not the shim, 2.43 or newer), then accepted only as the one candidate that leaves. S10: validated, not
    /// installed, so an in-process call (tests) never changes the caller's own tools.
    public static func acceptGit(_ git: String) -> Decision<String> {
        acceptGit(git, candidates: ToolPaths.gitCandidates(of: ToolPaths.validateEngineGit(git, forbiddenRoots: [])))
    }

    // MARK: Responses

    static func refusal(_ code: String, _ detail: String) -> Data {
        respond(HelperResult<HelperOpaque>.refused(HelperRefusal(code: code, detail: detail)))
    }

    /// The encoded response; one over `HelperLimits.responseBytes` becomes a `responseTooLarge` refusal.
    static func respond<R: Codable & Sendable>(_ result: HelperResult<R>, files: [HelperOutFile] = []) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(HelperResponse(result: result, files: files))
            if data.count <= HelperLimits.responseBytes { return data }
            return try encoder.encode(HelperResponse<HelperOpaque>(result: .refused(HelperRefusal(code: HelperRefusal.responseTooLarge,
                                                                                                   detail: "\(data.count) bytes"))))
        } catch {
            // The fixed refusal, should encoding itself fail: still exactly one response.
            return Data(#"{"files":[],"result":{"refused":{"code":"badRequest","detail":"the response could not be encoded"}},"v":1}"#.utf8)
        }
    }

    // MARK: The process

    /// Sets the op's rlimits, soft and hard (a hard limit lowered cannot be raised again): `RLIMIT_CPU` (its time plus 5 s),
    /// `RLIMIT_FSIZE`, `RLIMIT_NOFILE` (256), `RLIMIT_CORE` (0). Returns the problem when one cannot be set.
    static func setLimits(_ limits: HelperLimits.Op) -> String? {
        #if canImport(Darwin)
        let names: [(Int32, rlim_t, String)] = [(RLIMIT_CPU, rlim_t(limits.cpuSeconds), "CPU"), (RLIMIT_FSIZE, rlim_t(limits.fileSize), "FSIZE"),
                                                (RLIMIT_NOFILE, rlim_t(HelperLimits.noFile), "NOFILE"), (RLIMIT_CORE, 0, "CORE")]
        #else
        let names: [(Int32, rlim_t, String)] = [(Int32(RLIMIT_CPU.rawValue), rlim_t(limits.cpuSeconds), "CPU"),
                                                (Int32(RLIMIT_FSIZE.rawValue), rlim_t(limits.fileSize), "FSIZE"),
                                                (Int32(RLIMIT_NOFILE.rawValue), rlim_t(HelperLimits.noFile), "NOFILE"),
                                                (Int32(RLIMIT_CORE.rawValue), 0, "CORE")]
        #endif
        for (resource, value, label) in names {
            var current = rlimit()
            guard getrlimit(resourceID(resource), &current) == 0 else { return "RLIMIT_\(label) cannot be read" }
            let target = min(value, current.rlim_max)
            var wanted = rlimit(rlim_cur: target, rlim_max: target)
            guard setrlimit(resourceID(resource), &wanted) == 0 else { return "RLIMIT_\(label) cannot be set" }
        }
        return nil
    }

    #if canImport(Darwin)
    private static func resourceID(_ r: Int32) -> Int32 { r }
    #else
    private static func resourceID(_ r: Int32) -> __rlimit_resource_t { __rlimit_resource_t(UInt32(r)) }
    #endif

    /// Standard input, at most `max` bytes (one past the cap is enough to refuse it).
    static func readInput(max: Int) -> Data {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while out.count < max {
            let n = Foundation.read(0, &buffer, min(buffer.count, max - out.count))
            if n < 0 { if errno == EINTR { continue }; break }
            if n == 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return out
    }

    /// The working directory as the kernel names it (the call dir the engine started the helper in).
    static func workingDirectory() -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        guard getcwd(&buffer, buffer.count) != nil else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func emit(_ data: Data) {
        _ = data.withUnsafeBytes { Spawn.writeAll(1, $0) }
    }
}
