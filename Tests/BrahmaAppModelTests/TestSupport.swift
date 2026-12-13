import Foundation
import BrahmaCore
import BrahmaAppModel
@testable import BrahmaSafety
import BrahmaKeychain

/// Any Keychain call in this process crashes instead of prompting the owner (see the BrahmaCoreTests twin).
let keychainTrapArmed: Bool = {
    if ProcessInfo.processInfo.environment["BRAHMA_LIVE_KEYCHAIN"] == "1" { return false }
    KeychainAccessLog.forbid()
    return true
}()

/// Ruling S-c1: the engine's tools refuse (`ToolPathsError.notInstalled`) until the process installed them with the real
/// forbidden roots, as the orchestrator, the CLI's `openStore` and the app do (`installForEngine`). Tests that run engine git or
/// ask for a tool outside an orchestrator get one install, from the process's PATH with no forbidden roots (the test seam: no
/// test puts a tool of a test workspace on the process's own PATH). Armed by every temp dir, like the traps.
let toolPathsInstalled: Bool = {
    // S5 fix 3 (R2): the process slot, even when the first temp dir is asked for inside `ToolPaths.withIsolatedSlot`.
    ToolPaths.installProcessWide(forbiddenRoots: [])
    return true
}()

/// A directory for this test case under the process root (`TestScratch.swift`), removed when the case ends.
func tempDir() throws -> URL {
    _ = keychainTrapArmed
    _ = toolPathsInstalled
    _ = worktreeHelperInstalled
    return try Scratch.dir()
}

func makeHome() throws -> (Store, BrahmaPaths) {
    let home = try tempDir()
    // Beside the data home, not inside it: a workspace inside the data home can never be sandboxed (5-lite).
    let paths = BrahmaPaths(home: home, workspaces: try tempDir().appending(path: "workspaces", directoryHint: .isDirectory))
    try FileManager.default.createDirectory(at: paths.workspaces, withIntermediateDirectories: true)
    return (try Store(path: paths.database.path, migrations: .apply), paths)
}

/// Acme: ceo ready, cto sleeping, eng blocked on the owner. Plus an empty company "Globex".
@discardableResult
func seedAcme(_ s: Store, _ p: BrahmaPaths) throws -> (Company, ceo: Agent, cto: Agent, eng: Agent) {
    var acme = try s.createCompany(name: "Acme", goal: "Build", workspacesRoot: p.workspaces)
    // 3a's app tests run on the Workspace profile (5-lite's sandboxed default has its own tests in BrahmaCoreTests).
    try s.updateSandbox(companyId: acme.id, SandboxPatch(profile: .workspace), userHome: try tempDir())
    acme = try s.company(id: acme.id) ?? acme
    let ceo = try s.hire(companyId: acme.id, name: "ceo", role: "ceo", model: "sonnet")
    let cto = try s.hire(companyId: acme.id, name: "cto", role: "cto", model: "sonnet")
    let eng = try s.hire(companyId: acme.id, name: "eng", role: "engineer", model: "sonnet")
    let ceoReady = try s.transition(agentId: ceo.id, to: .ready)
    let engBlocked = try s.transition(agentId: eng.id, to: .blocked, blocker: .owner(reason: "key"))
    _ = try s.createCompany(name: "Globex", goal: "Other", workspacesRoot: p.workspaces)
    return (acme, ceoReady, cto, engBlocked)
}

extension AppModel {
    /// The test `AppModel`: its secret store is a `MemoryVault` (no test touches the Keychain).
    convenience init(store: Store, paths: BrahmaPaths, clock: @escaping @Sendable () -> Date = { .now }) {
        self.init(store: store, paths: paths, secretVault: MemoryVault(), clock: clock)
        // Plan C: renders read no archive or PDF (nothing is spawned), and navigation state never touches the real defaults.
        refArchives = { _, _, _ in UnavailableArchiveReader() }
        navDefaults = TestDefaults.make("appmodel")
    }
}

/// Polls `cond` every 20 ms. It gives up only when `timeout` has passed AND the condition has had as many looks as that
/// timeout nominally allows (a test starved of its actor under a loaded full suite gets its looks, not just wall time — final
/// wave B5, C6b-3), or at ten times `timeout` whatever happened (a real hang still ends).
struct PollBudget {
    let deadline: SuspendingClock.Instant, hardStop: SuspendingClock.Instant, polls: Int
    var done = 0
    init(_ timeout: Duration) {
        let now = AwakeTime.now
        deadline = now + timeout; hardStop = now + timeout * 10
        polls = max(1, Int(timeout / .milliseconds(20)))
    }
    mutating func more() -> Bool {
        done += 1
        let now = AwakeTime.now
        return now < hardStop && (now < deadline || done < polls)
    }
}

@MainActor
func eventually(timeout: Duration = .seconds(60), _ cond: () throws -> Bool) async throws {
    var budget = PollBudget(timeout)
    while budget.more() {
        if try cond() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    struct Timeout: Error {}
    if try !cond() { throw Timeout() }
}

/// Stub `TurnRunning` for engine tests: either completes every turn at once or hangs until cancelled.
final class StubRunner: TurnRunning, @unchecked Sendable {
    enum Mode { case succeed, hangUntilCancelled }

    private let mode: Mode
    private let childrenNeverExit: Bool
    private let lock = NSLock()
    private var _requestCount = 0

    init(mode: Mode, childrenNeverExit: Bool = false) {
        self.mode = mode
        self.childrenNeverExit = childrenNeverExit
    }

    var requestCount: Int { lock.withLock { _requestCount } }

    /// Nothing of an earlier turn is ever left over here (the protocol's default fails closed).
    func waitForTurnProcesses(agentId: String, records: URL) async throws -> TurnLeftovers { TurnLeftovers() }

    func run(_ request: TurnRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        lock.withLock { _requestCount += 1 }
        let sid = request.agent.sessionId
        let mode = self.mode
        return AsyncThrowingStream { continuation in
            switch mode {
            case .succeed:
                continuation.yield(.initialized(sessionId: sid, model: "stub"))
                continuation.yield(.result(TurnResult(isError: false, subtype: "success", text: "ok", costUSD: 0,
                                                      apiErrorStatus: nil, sessionId: sid)))
                continuation.finish()
            case .hangUntilCancelled:
                break  // yields nothing; the stream ends when the consumer is cancelled
            }
        }
    }

    func waitForChildren() async {
        guard childrenNeverExit else { return }
        await Task.detached { try? await Task.sleep(for: .seconds(60)) }.value  // scope-escape: a sleep, no scratch dirs
    }
}

/// C6 M13 / item 20 (FW-B2): a fresh `UserDefaults` suite for one use (`brahma.tests.<prefix>.<uuid>`), never the standard
/// defaults; every suite made is removed (its domain and its plist in `~/Library/Preferences`) when the test process exits.
enum TestDefaults {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var names: [String] = []
    nonisolated(unsafe) private static var installed = false

    static func make(_ prefix: String) -> UserDefaults {
        let name = "brahma.tests.\(prefix).\(UUID().uuidString)"
        lock.withLock {
            names.append(name)
            if !installed {
                installed = true
                atexit { TestDefaults.removeAll() }
            }
        }
        return UserDefaults(suiteName: name)!
    }

    static func removeAll() {
        let all = lock.withLock { names }
        let prefs = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences")  // raw-temp-api: only the plists of the suites made here are removed
        for name in all {
            UserDefaults().removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: prefs.appending(path: "\(name).plist"))
        }
    }
}
