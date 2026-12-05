import Foundation
#if canImport(IOKit)
import IOKit
#endif

/// The engine's model gateway once a host started it (Plan X1 Task 14; the plan's `EngineService` start step, here `brahma run`
/// and the app's `EngineHost`): the gateway, the loopback port it serves on, and the pool of egress proxies a gateway turn's own
/// `claude` reaches the web through (Ruling 64(2)). The host builds the gateway after the doctor passed (`makeGateway`, the
/// `EngineServiceDeps` dependency), starts it (open reservations a dead gateway left are charged first, `GatewayMeter.recover`)
/// and hands this to the orchestrator, which registers the gateway and its token registry with the owner's stop.
public struct EngineGateway: Sendable {
    public let gateway: ModelGateway
    public let port: UInt16
    public let proxies: EgressProxyPool

    public var registry: TurnTokenRegistry { gateway.registry }
    /// `http://127.0.0.1:<port>/t/` (`GatewayRoutes.prefix`).
    public var baseURL: String { "http://127.0.0.1:\(port)\(GatewayRoutes.prefix)" }

    init(gateway: ModelGateway, port: UInt16, proxies: EgressProxyPool) {
        self.gateway = gateway; self.port = port; self.proxies = proxies
    }

    /// Starts `gateway` and returns it running. A gateway that cannot recover its meter or bind its port throws (the host then
    /// runs without one: every gateway turn is refused, `the model gateway is not running`).
    public static func start(_ gateway: ModelGateway, proxies: EgressProxyPool = EgressProxyPool()) throws -> EngineGateway {
        EngineGateway(gateway: gateway, port: try gateway.start(), proxies: proxies)
    }

    /// The production gateway (the `makeGateway` dependency): providers from the store, the store-backed test-key flag (never a
    /// constant), engine alerts for refused provider records, the meter with the owner's prices on the owner's calendar, and
    /// the egress upstream (pinned provider hosts only). `log` gets the gateway's and the meter's lines.
    public static func makeGateway(store: Store, vault: any SecretVault,
                                   log: @escaping @Sendable (String) -> Void = EngineGateway.stderrLog) throws -> ModelGateway {
        let meter = GatewayMeter(store: store, prices: { EngineGateway.prices(store: store, log: log) }, clock: { Store.now() }, log: log)
        return ModelGateway(registry: TurnTokenRegistry(), providers: { try store.provider(id: $0) },
                            isTestSecret: { try store.isTestSecret(companyId: $0, name: $1) },
                            alert: ModelGateway.engineAlerts(store: store, log: log), upstream: EgressUpstreamTransport(),
                            vault: vault.nonInteractive(), meter: meter, log: log)
    }

    /// The price book with the owner's rows; rows that cannot be read leave only the pinned rows (each refusal a log line).
    static func prices(store: Store, log: @Sendable (String) -> Void) -> PriceBook {
        do { return PriceBook(owner: try store.priceRows()) } catch {
            log("gateway: the owner's model prices could not be read (\(error)); only the pinned prices apply")
            return PriceBook(owner: [])
        }
    }

    public static let stderrLog: @Sendable (String) -> Void = { line in
        FileHandle.standardError.write(Data("brahma: \(TerminalText.sanitize(line))\n".utf8))
    }

    /// `http://127.0.0.1:<port>` of the egress proxy allowing exactly `domains` (deny-all when empty; vendor roots always
    /// refused), started on first use and kept for the engine's life.
    public func claudeProxy(for domains: [String]) throws -> String {
        "http://127.0.0.1:\(try proxies.proxyNow(for: domains).port)"
    }

    /// Task 13's probe seam for this gateway: the smoke turn runs on `runner` through this gateway's port, its claude proxy from
    /// the same pool.
    public func probeGate(runner: any TurnRunning, claudePath: String) -> ModelProbeGate {
        let pool = proxies
        return ModelProbeGate(gateway: gateway, runner: runner, claudePath: claudePath, baseURL: baseURL,
                              claudeProxy: { domains in "http://127.0.0.1:\(try pool.proxyNow(for: domains).port)" })
    }

    /// Stops serving (open connections cut, every token revoked) and every claude proxy.
    public func stop() async {
        gateway.stop()
        await proxies.stopAll()
    }
}

/// The Workspace/Full gateway turns' shell-prefix area (Rulings X1-40/41/42) as this engine holds it: established once at engine
/// start, before any turn; verified on every write and removal. A failed establish or a later failed verification is never
/// retried by the engine: Workspace and Full gateway turns are refused until the next engine start (`problem` says why, for
/// the doctor, Task 17). Thread-safe; nothing here fails open.
public final class GatewayPrefixArea: @unchecked Sendable {
    private enum State {
        case unset
        case established(GatewayShellPrefix.Established)
        /// Refused for good; the area as it was established, when it was (so a turn's prefix can still be removed safely).
        case failed(String, GatewayShellPrefix.Established?)
    }

    private let lock = NSLock()
    private var state = State.unset

    public init() {}

    /// Engine start: makes and records the area under `userHome` (`GatewayShellPrefix.establish`). Once only: a second call
    /// changes nothing. Returns the problem when it could not be established.
    @discardableResult
    public func establish(userHome: URL?) -> String? {
        lock.withLock { () -> String? in
            guard case .unset = state else { return problemLocked }
            do {
                state = .established(try GatewayShellPrefix.establish(userHome: userHome))
            } catch {
                let why: String = GatewayShellPrefix.doctorProblem(userHome: userHome)
                    ?? "Workspace and Full gateway turns have no shell prefix area: \(error)"
                state = .failed(why, nil)
            }
            return problemLocked
        }
    }

    /// Why Workspace and Full gateway turns are refused now, or nil while the area stands.
    public var problem: String? { lock.withLock { problemLocked } }

    private var problemLocked: String? {
        switch state {
        case .unset: "the gateway shell prefix area was not established at engine start"
        case .established: nil
        case .failed(let why, _): why
        }
    }

    /// The area as established, or nil (refused).
    var established: GatewayShellPrefix.Established? {
        lock.withLock {
            if case .established(let e) = state { return e }
            return nil
        }
    }

    /// The turn's prefix, written fresh after the area's check (`GatewayShellPrefix.write`). A failed check marks the area failed
    /// for good (never re-established) and raises `alert`.
    func write(agentId: String, turnId: String, shell: String, alert: @escaping (String) -> Void) throws -> URL {
        guard let e = established else { throw GatewayConfigDir.Refusal(reason: problem ?? "no gateway shell prefix area") }
        do {
            return try GatewayShellPrefix.write(e, agentId: agentId, turnId: turnId, shell: shell, alert: alert)
        } catch {
            fail(after: e, error)
            throw error
        }
    }

    /// Removes the turn's prefix (whatever the outcome); a failed check marks the area failed for good. Once the area is failed,
    /// the file is still removed when the area passes its check again now (`GatewayShellPrefix.remove` verifies it first);
    /// otherwise the refusal is thrown for the caller to log, and nothing is followed or touched.
    func remove(agentId: String, turnId: String, alert: @escaping (String) -> Void) throws {
        let area: GatewayShellPrefix.Established? = lock.withLock {
            switch state {
            case .established(let e): return e
            case .failed(_, let e): return e
            case .unset: return nil
            }
        }
        guard let e = area else { return }
        do {
            try GatewayShellPrefix.remove(e, agentId: agentId, turnId: turnId, alert: alert)
        } catch {
            fail(after: e, error)
            throw error
        }
    }

    /// A refusal from the area's own check (not a file of this turn): the area is no longer trusted.
    private func fail(after e: GatewayShellPrefix.Established, _ error: GatewayConfigDir.Refusal) {
        do {
            try GatewayShellPrefix.verify(e)
        } catch {
            lock.withLock { state = .failed("the gateway shell prefix area failed its check (\(error.reason)); Workspace and Full "
                                            + "gateway turns are refused until the engine restarts", e) }
        }
    }
}

/// Whether the owner is away, for Ruling 7′ (an unattended subscription turn needs the company's opt-in). The signal is the
/// Mac's HID idle time (`IOHIDSystem`'s `HIDIdleTime`: no keyboard, mouse or trackpad input) past `threshold`; an unreadable
/// signal counts as away (fail closed). The library default is `.present` (the behaviour before X1); the hosts pass `.system`.
public struct OwnerPresence: Sendable {
    public var isAway: @Sendable () -> Bool

    public init(isAway: @escaping @Sendable () -> Bool) { self.isAway = isAway }

    /// The owner counts as present (no signal is read).
    public static let present = OwnerPresence { false }

    /// The owner is away after this long with no input.
    public static let idleThreshold: TimeInterval = 30 * 60

    /// HID idle time past `idleThreshold`; unreadable: away.
    public static let system = OwnerPresence {
        guard let idle = hidIdleSeconds() else { return true }
        return idle >= idleThreshold
    }

    /// Seconds since the last keyboard, mouse or trackpad input, or nil when it cannot be read.
    public static func hidIdleSeconds() -> TimeInterval? {
        #if canImport(IOKit)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() else { return nil }
        guard let nanos = (value as? NSNumber)?.uint64Value else { return nil }
        return TimeInterval(nanos) / 1_000_000_000
        #else
        return nil
        #endif
    }
}
