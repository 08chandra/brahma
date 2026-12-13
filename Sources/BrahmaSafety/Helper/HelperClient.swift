import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// How a helper call reaches a helper: the live Seatbelt child (`SeatbeltHelperTransport`), or the in-process op code (tests,
/// `InProcessHelperTransport`). A transport runs one call in a call dir the client made, under the policy the client
/// decided, and hands back the op's result and listed files (unverified; the client verifies them), or a `HelperError`.
public protocol HelperTransport: Sendable {
    /// The verified helper's own directory, resolved (the policy's `helperDir`, M10).
    var helperDirectory: URL { get }
    /// The baseline the policy is decided and checked against.
    func policyBaseline() -> SandboxBaseline
    /// Whether calls can run at all (a verified binary, Seatbelt present).
    func available() -> Decision<Void>
    /// The git the engine resolved at its start (`ToolPaths.git`), or nil. The client puts it into a worktree op's request
    /// (S8 fix round 1, M5): no op's args name a git.
    var engineGit: String? { get }
    /// Runs one call. `git` is the engine's git for a worktree op (already checked by the client), nil for every other op;
    /// it travels in the request envelope (`HelperRequest.git`).
    func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                            limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R>
    /// Plan S Task S10: `call` on the current thread (`HelperClient.runBlocking`), never the cooperative pool. A transport
    /// without one (a test fake) is `.unavailable`.
    func callBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy,
                                                                    callDir: URL, limits: HelperLimits.Op) throws(HelperError) -> HelperTransportReply<R>
    /// Plan S combine (should-fix 6): true when `HelperClient.run` should hold its slot on a dedicated thread and call
    /// `callBlocking(…, cancel:)` there: a slot is then taken and given back without the cooperative pool, so synchronous
    /// callers parked in `HelperPool.acquireBlocking` on pool threads can never starve the slot's release. Default false
    /// (a test transport with only an async `call`).
    var callsOffPool: Bool { get }
    /// `callBlocking` that stops when `cancel` is set (the awaiting task was cancelled). Default: `callBlocking`.
    func callBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy,
                                                                    callDir: URL, limits: HelperLimits.Op,
                                                                    cancel: GroupRun.CancelFlag) throws(HelperError) -> HelperTransportReply<R>
    /// Plan S Task S9b: the port of the egress proxy whose allow-list is `allow` (an `httpsProbe` call's one host), the one the
    /// call's profile lets out. A transport with no proxies is `.unavailable`.
    func egressProxyPort(for allow: [String]) throws(HelperError) -> UInt16
}

extension HelperTransport {
    public func callBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy,
                                                                           callDir: URL, limits: HelperLimits.Op) throws(HelperError) -> HelperTransportReply<R> {
        throw .unavailable("this helper transport has no blocking call")
    }
    public var callsOffPool: Bool { false }
    public func callBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy,
                                                                           callDir: URL, limits: HelperLimits.Op,
                                                                           cancel: GroupRun.CancelFlag) throws(HelperError) -> HelperTransportReply<R> {
        try callBlocking(op, args: args, git: git, policy: policy, callDir: callDir, limits: limits)
    }
}

extension HelperTransport {
    public func egressProxyPort(for allow: [String]) throws(HelperError) -> UInt16 {
        throw .unavailable("this helper transport has no egress proxy")
    }
}

extension HelperTransport {
    public func available() -> Decision<Void> { .allow((), because: "always") }
    public var engineGit: String? { nil }
}

/// A transport for a helper that failed `HelperBinary.verify` (or a platform with no Seatbelt): every call is
/// `.unavailable(why)`, before anything is made or started.
public struct UnavailableHelperTransport: HelperTransport {
    public let reason: String
    public init(reason: String) { self.reason = reason }
    public var helperDirectory: URL { URL(fileURLWithPath: "/nonexistent-brahma-helper", isDirectory: false) }
    public func policyBaseline() -> SandboxBaseline {
        SandboxBaseline(userHome: URL(fileURLWithPath: "/"), protected: [], darwinUserTemp: nil, darwinUserCache: nil, problem: reason)
    }
    public func available() -> Decision<Void> { .deny(reason) }
    public func call<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, policy: ValidatedPolicy, callDir: URL,
                                                                   limits: HelperLimits.Op) async throws(HelperError) -> HelperTransportReply<R> {
        throw .unavailable(reason)
    }
}

/// An engine place of a helper call (Ruling S7-R2, S7 fix re-review m2): made only from the engine's records (the
/// repository's git common dir, `GitWorkspace.helperCommonDir` in BrahmaCore), never agent-named. `package`: nothing outside
/// this package makes one.
public struct HelperEnginePlace: Hashable, Sendable {
    public let place: Place
    package init(place: Place) { self.place = place }
}

/// What a caller names for a helper call: the subjects' places (`targets`, checked against `reach`), the engine's own
/// places (the git common dir), and the reach `HelperReach.of` built for the subject set (nil for an engine or external set,
/// which reaches its purpose's places only). Ruling S8-R1 (S8 fix round 2): a reach carries the set it was built for and no
/// constructor of one is public, so the factory refuses a reach built for any other set than the call's `principals`. The call dir and the helper dir are never a caller's: the client makes
/// them (M10, Ruling S7-R4).
public struct HelperTargets: Sendable {
    public let targets: [Place]
    public let engine: [HelperEnginePlace]
    public let reach: Reach?

    public init(targets: [Place] = [], engine: [HelperEnginePlace] = [], reach: Reach? = nil) {
        self.targets = targets; self.engine = engine; self.reach = reach
    }
}

/// The engine's gate before a helper call (spec §6.4.5 step 1): during the owner's emergency stop only the owner-requested
/// read-only ops run (`readOnlyDuringStop`); a stop that cannot be read refuses every op (fail closed).
public enum HelperGate {
    public static let readOnlyDuringStop: Set<HelperOp> = [.worktreeDiff, .worktreeStatus, .extractText]

    public static func decide(_ op: HelperOp, stopped: Result<Bool, any Error>) -> Decision<Void> {
        switch stopped {
        case .failure(let error): return .deny("the emergency stop could not be read (\(error))")
        case .success(false): return .allow((), because: "no emergency stop")
        case .success(true):
            return readOnlyDuringStop.contains(op) ? .allow((), because: "a read-only op during the stop")
                : .deny("the engine is in emergency stop")
        }
    }
}

/// Runs helper calls (Plan S Task S8, spec §6.4.5): every helper-assigned operation goes through `run`, with no in-process
/// fallback. One call:
/// 1. the gate (the emergency stop), the transport's availability (a verified binary, Seatbelt), for a worktree op the
///    engine's own git (the transport's `engineGit`, one of `ToolPaths.gitCandidates`, put into the request here: M5), then
///    a slot from the pool (`.busy` past its wait), and then the gate and the availability again (I2: a stop set while the
///    call waited for its slot refuses it, and its slot goes back);
/// 2. the subjects arrive resolved (`PrincipalSet`, by the caller, once) with their places (`HelperTargets`);
/// 3. the call dir `<home>/run/helper/<uuid>/{home,tmp,out}`, 0700, made by `EngineFiles` descriptors and verified as a
///    `Place` under the engine's own call-dir root; the helper dir is the verified helper's (M10);
/// 4. the policy from `SandboxPolicyFactory.decide(.helper(op), …)`: a refusal ends the call (`.refused`, code `policy`);
/// 5. the transport runs it (spawn, I/O, timeouts, the straggler sweep) and decodes the response strictly;
/// 6. every listed `out/` file is checked through `EngineFiles` (regular, one link, size and SHA-256 as listed);
/// 7. the call dir goes when the reply is finished (or released); on any failure at once (a quarantined one at the next start).
/// No error ever becomes a value.
public final class HelperClient: Sendable {
    /// Where call dirs live, under the data home.
    public static let callDirRelative = "run/helper"
    /// A call dir whose run could not be accounted for is renamed with this prefix: never read, removed at the next start.
    public static let quarantinePrefix = "q-"
    /// An earlier engine's call dirs older than this go at start (spec §6.4.5 step 10).
    public static let staleAfter: TimeInterval = 3600

    let transport: any HelperTransport
    let home: URL
    let pool: HelperPool
    let gate: @Sendable (HelperOp) -> Decision<Void>
    let limits: @Sendable (HelperOp) -> HelperLimits.Op
    let log: @Sendable (String) -> Void
    /// The gits a request may carry (Ruling S5-3: exactly `ToolPaths.gitCandidates`; tests inject theirs).
    let gitCandidates: @Sendable () -> Set<String>

    public convenience init(transport: any HelperTransport, home: URL, pool: HelperPool, gate: @escaping @Sendable (HelperOp) -> Decision<Void>) {
        self.init(transport: transport, home: home, pool: pool, gate: gate, limits: { HelperLimits.forOp($0) }, log: { _ in })
    }

    init(transport: any HelperTransport, home: URL, pool: HelperPool, gate: @escaping @Sendable (HelperOp) -> Decision<Void>,
         limits: @escaping @Sendable (HelperOp) -> HelperLimits.Op, log: @escaping @Sendable (String) -> Void,
         gitCandidates: @escaping @Sendable () -> Set<String> = { ToolPaths.gitCandidates }) {
        self.transport = transport; self.home = home; self.pool = pool; self.gate = gate; self.limits = limits; self.log = log
        self.gitCandidates = gitCandidates
    }

    /// The engine's client: the live Seatbelt transport over `binary` when it verified (`HelperBinary.verify`), else one that
    /// refuses every call `.unavailable(why)`.
    public static func live(binary: Decision<URL>, tools: ToolPaths?, home: URL, baseline: @escaping @Sendable () -> SandboxBaseline,
                            groups: ChildGroups?, pool: HelperPool = HelperPool(), proxies: EgressProxyPool = EgressProxyPool(),
                            gate: @escaping @Sendable (HelperOp) -> Decision<Void>,
                            log: @escaping @Sendable (String) -> Void = { _ in }) -> HelperClient {
        let transport: any HelperTransport
        switch binary {
        case .allow(let url, _):
            transport = SeatbeltHelperTransport(executable: url, tools: tools, baseline: baseline, groups: groups, proxies: proxies, log: log)
        case .deny(let why): transport = UnavailableHelperTransport(reason: why)
        }
        return HelperClient(transport: transport, home: home, pool: pool, gate: gate, limits: { HelperLimits.forOp($0) }, log: log)
    }

    /// A client whose every call is `.unavailable(reason)`, before anything is made or started (a dependency the engine did
    /// not configure: fail closed).
    public static func unavailable(_ reason: String) -> HelperClient {
        HelperClient(transport: UnavailableHelperTransport(reason: reason), home: URL(fileURLWithPath: "/nonexistent-brahma-helper-home"),
                     pool: HelperPool(), gate: { _ in .allow((), because: "the transport refuses every call") })
    }

    /// Whether calls can run (the doctor; the gate's emergency stop aside).
    public var availability: Decision<Void> { transport.available() }

    /// Plan S Task S9b: the port of the egress proxy for exactly `host`, which an `httpsProbe` call's args name
    /// (`HTTPSProbeArgs.proxyPort`) and its profile lets out.
    public func egressProxyPort(for host: String) throws(HelperError) -> UInt16 { try transport.egressProxyPort(for: [host]) }

    public func run<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, principals: PrincipalSet, places: HelperTargets,
                                                                  network: NetworkScope) async throws(HelperError) -> HelperReply<R> {
        let git = try preflight(op)
        if transport.callsOffPool {
            return try await runOffPool(op, args: args, principals: principals, places: places, network: network, git: git)
        }
        try await pool.acquire()
        let (dir, policy) = try prepare(op, principals: principals, places: places, network: network, git: git)
        let reply: HelperTransportReply<R>
        do throws(HelperError) {
            reply = try await transport.call(op, args: args, git: git, policy: policy, callDir: dir.url, limits: limits(op))
        } catch {
            pool.release()
            dir.remove(log: log)
            throw error
        }
        pool.release()
        return try complete(op, reply, dir: dir)
    }

    /// `run` for a synchronous caller (Plan S Task S10, Ruling S10-R1 requested: the ref resolution, the changes snapshot and
    /// `GitWorkspace.isDirty` are synchronous call chains). The whole call runs on this thread (`HelperPool.acquireBlocking`,
    /// `HelperTransport.callBlocking`): it never waits on the cooperative pool, so callers on that pool cannot starve it.
    public func runBlocking<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, principals: PrincipalSet, places: HelperTargets,
                                                                          network: NetworkScope) throws(HelperError) -> HelperReply<R> {
        let git = try preflight(op)
        return try holdingSlot(op, args: args, principals: principals, places: places, network: network, git: git,
                               waiter: nil, cancel: GroupRun.CancelFlag())
    }

    /// Plan S combine (should-fix 6): `run` over a transport that `callsOffPool`. The slot is waited for, held and given back
    /// on a thread of its own, never the cooperative pool: a release never waits for a pool thread, so synchronous callers
    /// parked in `acquireBlocking` on every pool thread cannot stall it (before, the release ran in the awaiting task, which
    /// needed a pool thread to resume: 30 s of `.busy` under such a load). Cancelling the task takes the waiter out of line
    /// or stops the running call.
    private func runOffPool<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, principals: PrincipalSet, places: HelperTargets,
                                                                          network: NetworkScope, git: String?) async throws(HelperError) -> HelperReply<R> {
        let cancel = GroupRun.CancelFlag()
        let waiter = HelperPool.Waiter()
        // Plan S final minors (12): at most `HelperPool.threadLimit` such threads at once; past it, `.busy` now.
        guard pool.enterThread() else { throw .busy }
        let outcome: Result<HelperReply<R>, HelperError> = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<HelperReply<R>, HelperError>, Never>) in
                let thread = Thread { [self] in
                    let result: Result<HelperReply<R>, HelperError>
                    do throws(HelperError) {
                        result = .success(try holdingSlot(op, args: args, principals: principals, places: places, network: network,
                                                          git: git, waiter: waiter, cancel: cancel))
                    } catch {
                        result = .failure(error)
                    }
                    pool.exitThread()
                    continuation.resume(returning: result)
                }
                thread.name = "brahma-helper-slot"
                thread.start()
            }
        } onCancel: {
            cancel.set()
            waiter.cancel()
        }
        return try outcome.get()
    }

    /// One call on this thread, start to end: a slot (`acquireBlocking`), the call, the slot given back here.
    private func holdingSlot<A: Codable & Sendable, R: Codable & Sendable>(_ op: HelperOp, args: A, principals: PrincipalSet, places: HelperTargets,
                                                                           network: NetworkScope, git: String?, waiter: HelperPool.Waiter?,
                                                                           cancel: GroupRun.CancelFlag) throws(HelperError) -> HelperReply<R> {
        try pool.acquireBlocking(waiter)
        let (dir, policy) = try prepare(op, principals: principals, places: places, network: network, git: git)
        let reply: HelperTransportReply<R>
        do throws(HelperError) {
            reply = try transport.callBlocking(op, args: args, git: git, policy: policy, callDir: dir.url, limits: limits(op), cancel: cancel)
        } catch {
            pool.release()
            dir.remove(log: log)
            throw error
        }
        pool.release()
        return try complete(op, reply, dir: dir)
    }

    /// Before a slot: the gate, the transport, and the engine's git for a worktree op (nil for every other).
    private func preflight(_ op: HelperOp) throws(HelperError) -> String? {
        if case .deny(let why) = gate(op) { throw .unavailable(why) }
        if case .deny(let why) = transport.available() { throw .unavailable(why) }
        // M5: the git is structural. A worktree op carries the engine's own (`ToolPaths.git`, a candidate, Ruling S5-3) in its
        // request envelope, whatever its args; every other op carries none.
        guard HelperOp.worktreeOps.contains(op) else { return nil }
        guard let engineGit = transport.engineGit else {
            throw .refused(HelperRefusal(code: HelperRefusal.badGit, detail: "the engine has no resolved git for a \(op.rawValue) call"))
        }
        if case .deny(let why) = HelperServer.acceptGit(engineGit, candidates: gitCandidates()) {
            throw .refused(HelperRefusal(code: HelperRefusal.badGit, detail: why))
        }
        return engineGit
    }

    /// With a slot held: the checks again, the call dir and the decided policy. Releases the slot when it throws.
    private func prepare(_ op: HelperOp, principals: PrincipalSet, places: HelperTargets, network: NetworkScope,
                         git: String?) throws(HelperError) -> (CallDir, ValidatedPolicy) {
        // I2: the wait for a slot can be long (`HelperPool.maxWait`); the owner's stop may have come meanwhile, after its kill
        // pass. Checked again now, so a write op that queued before the stop never starts after it.
        if case .deny(let why) = gate(op) { pool.release(); throw .unavailable(why) }
        if case .deny(let why) = transport.available() { pool.release(); throw .unavailable(why) }
        let dir: CallDir
        do throws(HelperError) {
            dir = try CallDir.make(home: home)
        } catch {
            pool.release()
            throw error
        }
        do throws(HelperError) {
            let helperDir: Place
            do { helperDir = try Place.verify(transport.helperDirectory, kind: .directory, under: transport.helperDirectory) } catch {
                throw HelperError.unavailable("the helper's directory is not a real directory: \(error)")
            }
            // S10: a worktree op's helper starts the engine's git, the one program its policy lets it start (resolved here).
            var tools: [Place] = []
            if let git {
                do { tools = [try Place.resolved(URL(fileURLWithPath: git, isDirectory: false), kind: .file)] } catch {
                    throw HelperError.unavailable("the engine's git is not a real file: \(error)")
                }
            }
            let decided = SandboxPolicyFactory.decide(.helper(op), principals: principals,
                                                      places: .helper(op: op, targets: places.targets, call: dir.place, helperDir: helperDir,
                                                                      engine: places.engine.map(\.place), tools: tools),
                                                      network: network, baseline: transport.policyBaseline(), reach: places.reach)
            switch decided {
            case .sandboxed(let v): return (dir, v)
            case .refused(let why): throw HelperError.refused(HelperRefusal(code: HelperRefusal.policy, detail: why))
            case .fullOptOut: throw HelperError.failed("a helper call was decided Full")   // the factory never does (spec §6.4.4)
            }
        } catch {
            pool.release()
            dir.remove(log: log)
            throw error
        }
    }

    /// After the call (slot given back): step 9, the listed files checked now (the tree is quiescent: the sweep was clean).
    private func complete<R: Codable & Sendable>(_ op: HelperOp, _ reply: HelperTransportReply<R>, dir: CallDir) throws(HelperError) -> HelperReply<R> {
        let single = op != .stageCopy
        for file in reply.files {
            // S11: a staged copy may be hundreds of MB, so it is checked here by its shape on the opened descriptor (a valid
            // name, regular, one link, the listed size); its SHA-256 is checked as the caller streams it out (`copy`).
            let verdict = op == .stageCopy ? dir.checkShape(file, limit: limits(op).fileSize) : dir.check(file, singleName: single, limit: limits(op).fileSize)
            if case .deny(let why) = verdict {
                dir.remove(log: log)
                throw .failed("the helper's out file \(HelperStrict.oneLine(file.name, max: 120)) \(why)")
            }
        }
        return HelperReply(result: reply.result, files: reply.files, dir: dir, singleName: single, log: log)
    }

    /// Start-up (spec §6.4.5 step 10): removes, by descriptor, every quarantined call dir and every other one older than
    /// `staleAfter`. Returns what could not be done (the root not a real directory, a dir that would not go).
    public static func removeStaleCallDirs(home: URL, now: Date = .now) -> [String] {
        let rootPath = SandboxPath.resolve(home.path) + "/" + callDirRelative
        switch SandboxPath.kind(rootPath) {
        case .missing: return []
        case .directory: break
        default: return ["\(rootPath) is not a real directory; its call dirs were left"]
        }
        let names: [String]
        do { names = try SandboxPath.entries(rootPath) } catch { return ["\(rootPath) cannot be listed: \(error)"] }
        var problems: [String] = []
        let resolvedHome = URL(fileURLWithPath: SandboxPath.resolve(home.path), isDirectory: false)
        for name in names where !name.hasPrefix(".") {
            let quarantined = PathBytes.hasPrefix(name, quarantinePrefix)
            if !quarantined {
                var st = stat()
                guard lstat(rootPath + "/" + name, &st) == 0 else { continue }
                #if canImport(Darwin)
                let modified = TimeInterval(st.st_mtimespec.tv_sec)
                #else
                let modified = TimeInterval(st.st_mtim.tv_sec)
                #endif
                guard now.timeIntervalSince1970 - modified > staleAfter else { continue }
            }
            do {
                if case .failed(let why) = try EngineFiles.clear(workspace: resolvedHome, dir: callDirRelative, name: name) {
                    problems.append("\(rootPath)/\(name): \(why)")
                }
            } catch {
                problems.append("\(rootPath)/\(name): \(error)")
            }
        }
        return problems
    }
}

/// One call's directory: `<home>/run/helper/<uuid>`, its `Place`, and how it goes.
struct CallDir: Sendable {
    let home: URL
    let name: String
    let url: URL
    let place: Place

    /// Makes `<home>/run/helper/<uuid>/{home,tmp,out}`, each 0700, through `EngineFiles` descriptors (never through a link),
    /// and verifies it as a directory `Place` under the engine's own call-dir root.
    static func make(home: URL) throws(HelperError) -> CallDir {
        let resolvedHome = URL(fileURLWithPath: SandboxPath.resolve(home.path), isDirectory: false)
        let name = UUID().uuidString.lowercased()
        let relative = HelperClient.callDirRelative + "/" + name
        do {
            try EngineFiles.directory(workspace: resolvedHome, HelperClient.callDirRelative, mode: 0o700)
            try EngineFiles.directory(workspace: resolvedHome, relative, mode: 0o700)
            for sub in ["home", "tmp", "out"] { try EngineFiles.directory(workspace: resolvedHome, relative + "/" + sub, mode: 0o700) }
        } catch {
            throw .failed("the call dir could not be made: \(error)")
        }
        let root = resolvedHome.appending(path: HelperClient.callDirRelative)
        let url = root.appending(path: name)
        do {
            return CallDir(home: resolvedHome, name: name, url: url, place: try Place.verify(url, kind: .directory, under: root))
        } catch {
            let made = CallDir(home: resolvedHome, name: name, url: url, place: Place(resolvedPath: url.path, kind: .directory))
            made.remove(log: { _ in })
            throw .failed("the call dir is not the engine's own: \(error)")
        }
    }

    /// Removes the call dir by descriptor (`EngineFiles.clear`); a problem is logged.
    func remove(log: @Sendable (String) -> Void) {
        do {
            if case .failed(let why) = try EngineFiles.clear(workspace: home, dir: HelperClient.callDirRelative, name: name) {
                log("the helper call dir \(url.path) could not be removed: \(why)")
            }
        } catch {
            log("the helper call dir \(url.path) could not be removed: \(error)")
        }
    }

    /// Where `file` lives under `out/`: its directory (relative to the call dir) and its last name. One name, or (for
    /// `stageCopy`) a relative path of `SafeFS.components` names.
    func location(_ file: HelperOutFile, singleName: Bool) -> Decision<(dir: String, name: String)> {
        let parts: [String]
        do { parts = try SafeFS.components(file.name) } catch { return .deny("is not a valid name") }
        guard let last = parts.last, !singleName || parts.count == 1 else { return .deny("is not one name") }
        return .allow((dir: (["out"] + parts.dropLast()).joined(separator: "/"), name: last), because: "valid names under out/")
    }

    /// `file` read through `EngineFiles` (no link followed, regular, one link, this user's), at most `limit` bytes: its size
    /// and SHA-256 must be the listed ones.
    func read(_ file: HelperOutFile, singleName: Bool, limit: Int64) -> Decision<Data> {
        guard Int64(file.size) <= limit else { return .deny("is larger than the op may write (\(file.size) bytes)") }
        let at: (dir: String, name: String)
        switch location(file, singleName: singleName) {
        case .allow(let found, _): at = found
        case .deny(let why): return .deny(why)
        }
        let data: Data?
        do { data = try EngineFiles.read(workspace: url, dir: at.dir, name: at.name, limit: file.size + 1) } catch {
            return .deny("cannot be read safely: \(error)")
        }
        guard let data else { return .deny("is missing") }
        guard data.count == file.size else { return .deny("is \(data.count) bytes, not the \(file.size) listed") }
        guard SHA256.hex(data) == file.sha256 else { return .deny("does not match its listed SHA-256") }
        return .allow(data, because: "regular, single-link, size and SHA-256 as listed")
    }

    /// `file` opened through `EngineFiles` (no link followed on the way or at it; regular, one link, this user's), with its
    /// size checked against the listing and `limit`. The caller closes the descriptor.
    func openListed(_ file: HelperOutFile, singleName: Bool, limit: Int64) -> Decision<Int32> {
        guard Int64(file.size) <= limit else { return .deny("is larger than the op may write (\(file.size) bytes)") }
        let at: (dir: String, name: String)
        switch location(file, singleName: singleName) {
        case .allow(let found, _): at = found
        case .deny(let why): return .deny(why)
        }
        let fd: Int32?
        do { fd = try EngineFiles.openFileNoFollow(under: url, at.dir + "/" + at.name, flags: O_RDONLY) } catch {
            return .deny("cannot be opened safely: \(error)")
        }
        guard let fd else { return .deny("is missing") }
        var st = stat()
        guard fstat(fd, &st) == 0, Int64(st.st_size) == Int64(file.size) else {
            close(fd)
            return .deny("is not the \(file.size) bytes listed")
        }
        return .allow(fd, because: "regular, single-link, the listed size")
    }

    func checkShape(_ file: HelperOutFile, limit: Int64) -> Decision<Void> {
        switch openListed(file, singleName: false, limit: limit) {
        case .allow(let fd, _): close(fd); return .allow((), because: "its shape is as listed")
        case .deny(let why): return .deny(why)
        }
    }

    func check(_ file: HelperOutFile, singleName: Bool, limit: Int64) -> Decision<Void> {
        switch read(file, singleName: singleName, limit: limit) {
        case .allow: return .allow((), because: "verified")
        case .deny(let why): return .deny(why)
        }
    }
}

/// A finished helper call: the op's result, the files it listed (verified), and their bytes on demand. The call dir stays
/// until `finish()` (or until the reply is released); reading after that throws.
public final class HelperReply<R: Sendable>: @unchecked Sendable {
    public let result: R
    public let files: [HelperOutFile]
    private let dir: CallDir
    private let singleName: Bool
    private let log: @Sendable (String) -> Void
    private let lock = NSLock()
    private var finished = false

    init(result: R, files: [HelperOutFile], dir: CallDir, singleName: Bool, log: @escaping @Sendable (String) -> Void) {
        self.result = result; self.files = files; self.dir = dir; self.singleName = singleName; self.log = log
    }

    /// The bytes of a listed file, checked again (regular, one link, size and SHA-256 as listed); at most `limit` bytes.
    public func read(_ file: HelperOutFile, limit: Int) throws(HelperError) -> Data {
        // Held for the read, so `finish` cannot remove the dir in the middle of it.
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { throw .failed("the call is finished; its files are gone") }
        guard files.contains(file) else { throw .failed("\(HelperStrict.oneLine(file.name, max: 120)) is not a file of this call") }
        switch dir.read(file, singleName: singleName, limit: Int64(limit)) {
        case .allow(let data, _): return data
        case .deny(let why): throw .failed("the helper's out file \(HelperStrict.oneLine(file.name, max: 120)) \(why)")
        }
    }

    /// Plan S Task S11: the listed `file` streamed into a new file `name` (one name) of the directory open at `dirFd` (created
    /// `O_EXCL | O_NOFOLLOW`, mode 0644), its sub-folders (a staged folder's relative name) made on the way without following
    /// a link; checked as it is copied: regular, one link, the listed size, the listed SHA-256 (a mismatch removes nothing
    /// for the caller: it throws, and the caller drops its staging folder). Returns the file's first `head` bytes, for the
    /// caller's own fixed-size checks. `inspect`, when given, sees the finished copy (open for reading, its bytes checked)
    /// before it is kept: false throws, and the caller drops its staging folder (fix round 1: the engine's zip check).
    public func copy(_ file: HelperOutFile, into dirFd: Int32, head: Int = 64,
                     inspect: ((_ copyFd: Int32) -> Bool)? = nil) throws(HelperError) -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { throw .failed("the call is finished; its files are gone") }
        guard files.contains(file) else { throw .failed("\(HelperStrict.oneLine(file.name, max: 120)) is not a file of this call") }
        let shown = HelperStrict.oneLine(file.name, max: 120)
        let fd: Int32
        switch dir.openListed(file, singleName: singleName, limit: .max) {
        case .allow(let opened, _): fd = opened
        case .deny(let why): throw .failed("the helper's out file \(shown) \(why)")
        }
        defer { close(fd) }
        let parts: [String]
        do { parts = try SafeFS.components(file.name) } catch { throw .failed("the helper's out file \(shown) is not a valid name") }
        var parent = dirFd
        var opened: [Int32] = []
        defer { for d in opened { close(d) } }
        for part in parts.dropLast() {
            if mkdirat(parent, part, 0o755) != 0, errno != EEXIST { throw .failed("a folder for \(shown) could not be made") }
            let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw .failed("a folder for \(shown) could not be opened") }
            opened.append(next)
            parent = next
        }
        guard let last = parts.last else { throw .failed("the helper's out file \(shown) is not a valid name") }
        let target = openat(parent, last, (inspect == nil ? O_WRONLY : O_RDWR) | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard target >= 0 else { throw .failed("\(shown) could not be stored") }
        defer { close(target) }
        var hasher = SHA256.Hasher()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var total = 0
        var first = Data()
        while true {
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(total)) }
            if n < 0 { if errno == EINTR { continue }; throw .failed("the helper's out file \(shown) cannot be read") }
            if n == 0 { break }
            total += n
            guard total <= file.size else { throw .failed("the helper's out file \(shown) is longer than listed") }
            buffer.withUnsafeBytes { raw in
                let chunk = UnsafeRawBufferPointer(rebasing: raw[0..<n])
                hasher.update(chunk)
                if first.count < head { first.append(contentsOf: chunk.prefix(head - first.count)) }
            }
            let failed = buffer.withUnsafeBytes { Spawn.writeAll(target, UnsafeRawBufferPointer(rebasing: $0[0..<n])) } != 0
            if failed { throw .failed("\(shown) could not be stored") }
        }
        guard total == file.size else { throw .failed("the helper's out file \(shown) is \(total) bytes, not the \(file.size) listed") }
        guard SHA256.hex(digest: hasher.finalize()) == file.sha256 else {
            throw .failed("the helper's out file \(shown) does not match its listed SHA-256")
        }
        if let inspect, !inspect(target) { throw .failed("\(shown) did not pass the caller's check") }
        return first
    }

    /// Removes the call dir (once).
    public func finish() {
        let first = lock.withLock { () -> Bool in
            defer { finished = true }
            return !finished
        }
        if first { dir.remove(log: log) }
    }

    deinit { finish() }
}

