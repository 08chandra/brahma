import Foundation
import GRDB

/// The per-launch sandbox gate's parts (Task 3): the canary to run, the runner and CLI it checks, and how it reads the machine.
public struct SandboxCanaryGate: Sendable {
    public var canary: any SandboxCanaryRunning
    public var runner: any TurnRunning
    public var claudePath: String
    /// Awake seconds before a key whose canary did not pass is tried again.
    public var retryAfter: TimeInterval
    public var fingerprint: @Sendable (String) throws -> CLIFingerprint
    public var osVersion: @Sendable () -> String
    /// The fingerprint is a `stat`, cached this many awake seconds (the probe file's digest too).
    public var fingerprintCacheSeconds: Double = 5
    /// The probe set's digest (`CanaryProbeSet.keyDigest`: the built-in templates, the generator, the canary profile's shape, the
    /// owner's optional probe file and the organization's settings for claude): part of every canary key, so a change of any needs a
    /// new pass.
    public var probesDigest: @Sendable (BrahmaPaths) -> String = { SandboxCanary.keyDigest(paths: $0, baseline: nil) }
    /// The macOS build (`kern.osversion`, S7c addendum §5): part of every canary key.
    public var macOSBuild: @Sendable () -> String = { MacOSBuild.current() }
    /// Awake seconds between two watches of the canary keys (S7c addendum §6): a changed key is verified before an agent asks.
    public var canaryWatchSeconds: Double = 60

    public init(canary: any SandboxCanaryRunning, runner: any TurnRunning, claudePath: String, retryAfter: TimeInterval = 600,
                fingerprint: @escaping @Sendable (String) throws -> CLIFingerprint = { try CLIFingerprint.of(claudePath: $0) },
                osVersion: @escaping @Sendable () -> String = { ProcessInfo.processInfo.operatingSystemVersionString }) {
        self.canary = canary; self.runner = runner; self.claudePath = claudePath; self.retryAfter = retryAfter
        self.fingerprint = fingerprint; self.osVersion = osVersion
    }
}

extension SandboxCanary {
    /// The canary on the owner's Mac, as the engine, `brahma canary run` and `brahma doctor` make it: with the Store's sandbox and
    /// baseline, and the Store's redactor, without which none of them could say what the CLI wrote.
    package static func owners(store: Store, paths: BrahmaPaths, environment: SandboxEnvironment? = nil, sandbox: (any SandboxedRunner)? = nil,
                               hookExecutable: String, holdClaudeUpdates: @escaping @Sendable () -> Bool) -> SandboxCanary {
        SandboxCanary(environment: environment ?? SandboxEnvironment.engine(paths: paths),
                      sandbox: sandbox ?? Orchestrator.ownerSandboxRunner(store: store, paths: paths), hookExecutable: hookExecutable,
                      baseline: Orchestrator.ownerSandboxBaseline(store: store, paths: paths), cleanup: .live,
                      holdClaudeUpdates: holdClaudeUpdates, redact: { store.redactedForDisplay($0, cutAtStart: $1) })
    }
}

/// The settings a waiting agent's canary key came from, as far as they can change while it waits: when its next turn would have
/// others, it goes back to its gate, which asks for the key of the present ones (`Orchestrator.waitSettingsChanged`). The key
/// itself says which claude, probe set and macOS it is for. Not in here: what the agent does next (a review instead of its item, a
/// plan first), and whether a provider can be used (its key, its caps, the probe of a model).
struct CanaryWaitSettings: Sendable {
    struct Turn: Equatable, Sendable {
        var role: String, actingRole: String?, model: String
        /// The mode a turn runs in decides on sub-agents, which are a shape of their own.
        var usageMode: UsageMode
        /// Whether the turn is the subscription's or goes through the gateway.
        var billing: BillingMode, onItsKey: Bool, routes: [ModelRoute]
        /// What opens a host in a closed company: the live grants of the agent, and the extensions. In an open one none changes the shape.
        var grants: [String] = [], extensions: [CompanyExtension] = [], bindings: [ExtensionBinding] = []
    }
    var company: Company
    var turn: Turn

    func isSame(as other: Self) -> Bool { Store.sameSandbox(company, other.company) && turn == other.turn }
}

/// A sandboxed turn that did not start because no canary passed for its key: nothing ran, the agent is ready again.
struct SandboxNotVerified: Error, CustomStringConvertible {
    var key: SandboxCanaryKey
    var description: String { "sandbox not verified" }
}

extension Orchestrator {
    /// Whether the running CLI build passed Task 10's `V-1` hook gate. Without a canary gate (no CLI to fingerprint) or a
    /// fingerprint, it has not (fail closed: fan-out turns are pre-tainted).
    func postToolGateVerified() -> Bool {
        guard let gate = sandboxCanary, let fp = try? cliFingerprint(gate: gate) else { return false }
        return (try? store.hookGatePassed(TaintPolicy.postToolGate, fingerprint: fp.key)) ?? false
    }

    static func canaryTaskName(_ key: SandboxCanaryKey) -> String { canaryTaskPrefix + key.text }

    /// The canary shape string of a turn (`TurnShape.key`): `CanaryShape.key`, with `+gateway` on a gateway turn.
    nonisolated static func canaryShapeKey(_ settings: ClaudeSettings, launch: String?, auth: AuthRoute) -> String {
        CanaryShape.key(settings, launch: launch) + (auth == .gateway ? "+gateway" : "")
    }

    /// The running CLI's fingerprint (a `stat`, cached for 5 s of awake time).
    func cliFingerprint(gate: SandboxCanaryGate) throws -> CLIFingerprint {
        let now = AwakeTime.uptime()
        if let cached = fingerprintCache, now - cached.at < gate.fingerprintCacheSeconds { return cached.value }
        let fp = try gate.fingerprint(gate.claudePath)
        fingerprintCache = (fp, now)
        return fp
    }

    /// The canary key of a sandboxed turn of this shape: the CLI build and the probe set's digest
    /// (`CanaryProbes.keyFingerprint`, both cached for 5 s of awake time), the shape, this macOS and its build (S7c). A refused
    /// owner probe file has a digest no canary row ever carries, so the turn stays blocked (fail closed); a missing one is
    /// "none" (B13). The CLI build alone is remembered per key (`canaryCliKeys`): what a pass records as tested. On a Mac a
    /// macOS build that could not be read throws (`MacOSBuild.requireKnown`, S7c fix round 1, M3): the gate refuses the turn.
    func canaryKey(gate: SandboxCanaryGate, shape: String) throws -> SandboxCanaryKey {
        let build = gate.macOSBuild()
        try MacOSBuild.requireKnown(build)
        let fp = try cliFingerprint(gate: gate)
        let now = AwakeTime.uptime()
        let digest: String
        if let cached = probesDigestCache, now - cached.at < gate.fingerprintCacheSeconds {
            digest = cached.value
        } else {
            digest = gate.probesDigest(paths)
            probesDigestCache = (digest, now)
        }
        let key = SandboxCanaryKey(fingerprint: CanaryProbes.keyFingerprint(cli: fp.key, probes: digest), shape: shape,
                                   osVersion: gate.osVersion(), macOSBuild: build, cliVersion: (try? store.latestProbe())?.cliVersion)
        canaryCliKeys[key.text] = fp.key
        return key
    }

    /// Before a sandboxed turn launches (before anything of it is consumed or created): its key must have passed the canary.
    /// Otherwise the agent waits (`canaryWaiting`, filtered out before `Scheduler.select`), a canary run is scheduled for the
    /// key with `settings`, the wait is logged once per key, and `SandboxNotVerified` is thrown. A CLI that cannot be
    /// fingerprinted fails the turn (`SandboxRefusal`), never launches it. `launch`: the turn's fan-out shape (Task 14u,
    /// `CanaryShape.launch`), which has a key of its own. `auth`: a gateway turn's shape is its own key too (`+gateway`, Plan X1
    /// Task 14, spec §8.1.2). `builtFrom`: what the turn's sandbox was built from (`waitSettings`, read before it was).
    nonisolated func requireSandboxVerified(gate: SandboxCanaryGate, settings: ClaudeSettings, agent: Agent, company: Company,
                                            launch: String? = nil, auth: AuthRoute = .subscription,
                                            builtFrom: CanaryWaitSettings? = nil) async throws {
        let key: SandboxCanaryKey
        do { key = try await canaryKey(gate: gate, shape: Self.canaryShapeKey(settings, launch: launch, auth: auth)) } catch {
            throw SandboxRefusal(reason: "\(error)")
        }
        if try store.sandboxVerified(key) { return }
        await waitForCanary(key, settings: settings, agent: agent, company: company, builtFrom: builtFrom)
        throw SandboxNotVerified(key: key)
    }

    /// The wait is logged once per key in the engine log (B14: the owner sees nothing unless the canary fails).
    private func waitForCanary(_ key: SandboxCanaryKey, settings: ClaudeSettings, agent: Agent, company: Company, builtFrom: CanaryWaitSettings?) {
        canaryWaiting[agent.id] = key
        attempt { canaryWaitSettings[agent.id] = try builtFrom ?? waitSettings(agent: agent, company: company) }
        canaryReturning[agent.id] = nil
        if canarySettings[key.text] == nil { canarySettings[key.text] = settings }
        if canaryLogged.insert(key.text).inserted {
            log("sandbox not verified (claude \(key.cliVersion ?? "?"), new settings shape, probe set or macOS update); checking")
        }
        scheduleCanary(key)
    }

    /// The agent's turn starts: it needs no key any more.
    func canaryGatePassed(agentId: String) { canaryReturning[agentId] = nil }

    /// The settings the next turn of `agent` has now (`CanaryWaitSettings`).
    func waitSettings(agent: Agent, company: Company) throws -> CanaryWaitSettings {
        let subscription = subscriptionOpen(companyId: company.id) && !Store.heldUnattended(company, ownerAway: recordedOwnerAway == true)
        var turn = CanaryWaitSettings.Turn(role: agent.role, actingRole: agent.actingRole, model: agent.model, usageMode: company.usageMode,
                                           billing: company.billingMode, onItsKey: company.billingMode == .fallback && !subscription,
                                           routes: try store.routes(companyId: company.id))
        if company.networkClosed {
            turn.grants = try store.activeGrants(agent: agent, itemId: try store.lease(agentId: agent.id)?.itemId)
                .filter { $0.kind == .networkDomain || $0.kind == .extension }.map(\.ref)
            turn.extensions = try store.installedExtensions(companyId: company.id)
            turn.bindings = try store.extensionBindings(companyId: company.id)
        }
        return CanaryWaitSettings(company: company, turn: turn)
    }

    /// Whether the agent waits with other settings than its next turn would have, or has no next turn (it was let go). An agent that
    /// waits on the build waits with none: its key does not come from its company's settings (`buildWaitOver`).
    private func waitSettingsChanged(agentId: String) -> Bool {
        do {
            guard let agent = try store.agent(id: agentId), agent.state != .killed, let company = try store.company(id: agent.companyId) else { return true }
            guard buildWaiting[agentId] == nil else { return false }
            let now = try waitSettings(agent: agent, company: company)
            return canaryWaitSettings[agentId]?.isSame(as: now) != true
        } catch {
            log("sandbox canary watch: \(error)")
            return false
        }
    }

    /// Whether the engine asks by itself for the check the next turn of `agentId` needs, whatever settings that turn has now: it waited for
    /// the check of a standard turn (`SandboxCanary.shapes`), and nothing gives its turns another shape than their company's. A granted
    /// host in a closed company does, or a provider's key.
    private func needsTheStandardTurn(_ agentId: String, _ key: SandboxCanaryKey) throws -> Bool {
        guard let was = canaryWaitSettings[agentId], canarySpecShapes[Self.specShapeCacheKey(.init(company: was.company))] == key.shape,
              let agent = try store.agent(id: agentId), let company = try store.company(id: agent.companyId),
              company.permissionProfile == .sandboxed else { return false }
        var turn = was.turn
        turn.grants = []; turn.extensions = []; turn.bindings = []
        return try waitSettings(agent: agent, company: company).turn == turn
    }

    /// Whether the agent comes to its gate with nobody doing anything for it: it has work, and waits at most for a slot or for a time to
    /// pass.
    private func comesToItsGate(_ agentId: String) throws -> Bool {
        guard let agent = try store.agent(id: agentId), !agent.paused, let company = try store.company(id: agent.companyId),
              company.status == .running, turnProfile(agent: agent, company: company) == .sandboxed else { return false }
        switch (agent.state, agent.blocker) {
        case (.ready, _), (.running, _), (.blocked, .usageLimit?), (.blocked, .turnBudget?), (.blocked, .retry?): return true
        default: return false
        }
    }

    /// The agent goes back to its gate (`canaryReturning`), where it asks for the key it needs now.
    private func sendToItsGate(_ agentId: String, from key: SandboxCanaryKey) {
        canaryReturning[agentId] = false
        attempt { canaryReturning[agentId] = try needsTheStandardTurn(agentId, key) }
    }

    /// An engine that starts does not know who asked for the checks that failed under the one before. When one of them is not that of a
    /// standard turn, which it asks for itself, every agent with work may need it, until it has been at its gate.
    private func expectAgentsAtTheirGate() async {
        guard sandboxCanary != nil else { return }
        do {
            let failed = try await store.writer.read { try Store.canaryFailures($0) ?? [] }.map(\.shape)
            guard !failed.isEmpty else { return }
            var standard = Set<String>()
            for entry in SandboxCanary.shapes(of: try store.companies()) {
                if let shape = await canarySpecShape(entry.spec) { standard.insert(shape) }
            }
            guard !standard.isSuperset(of: failed) else { return }
            for agent in try store.agents(states: [.ready, .running, .blocked]) where try comesToItsGate(agent.id) { canaryReturning[agent.id] = false }
        } catch {
            log("sandbox canary watch: \(error)")
        }
    }

    // MARK: Automatic runs (Plan S Task S7c, addendum §6, B14)

    static let canaryWatchTask = "sandbox-canary-watch"

    /// At engine start (after `sweepStale`): a canary for every distinct shape of the running sandboxed companies' standard work
    /// turns (`SandboxCanary.shapes(of:)`, the set `brahma canary run` uses), or the default shape when there is none; only
    /// keys not yet verified. Nothing starts under the owner's stop.
    func canaryPrewarm() async {
        canaryWatchedAt = AwakeTime.uptime()
        // The status shows a verdict from the start: the last one the Store remembers, until a run of this engine gives its own.
        attempt { if let last = try store.lastCanaryVerdict() { gauges.seed(canary: last) } }
        await expectAgentsAtTheirGate()
        await refreshCanaryWants()
    }

    /// Each tick: every `canaryWatchSeconds` awake seconds the keys are computed again in the background (the fingerprint is a
    /// cached `stat`, the probe set's digest cached too), and a changed key is scheduled before any agent asks for it. One
    /// watch at a time; the runs stay one at a time with today's back-off. Nothing until the engine's start ran the prewarm
    /// (S7c fix round 1, M6): an engine (or a test) that never started never sees a canary it did not ask for.
    func canaryWatch() {
        guard let gate = sandboxCanary, let watchedAt = canaryWatchedAt, healthTasks[Self.canaryWatchTask] == nil else { return }
        let now = AwakeTime.uptime()
        guard now - watchedAt >= gate.canaryWatchSeconds else { return }
        canaryWatchedAt = now
        healthTasks[Self.canaryWatchTask] = Task.detached { [self] in
            await refreshCanaryWants()
            await canaryWatchDone()
        }
    }

    private func canaryWatchDone() { healthTasks[Self.canaryWatchTask] = nil }

    /// The keys the engine wants verified now (`canaryWanted`, replacing the last set: a key no longer current falls away),
    /// each with the standard work turn its run is built for; those without a pass are scheduled unless the owner's stop holds
    /// (then the tick schedules them after the resume).
    func refreshCanaryWants() async {
        guard let gate = sandboxCanary else { return }
        // S7c fix round 2 (m4): every refresh counts, also one that could not compute a key; its problem is kept for the
        // concierge's reason.
        canaryWatchProblem = nil
        defer { canaryWatches += 1 }
        let companies: [Company]
        do { companies = try store.companies() } catch {
            log("sandbox canary watch: \(error)")
            canaryWatchProblem = "\(error)"
            return
        }
        var wanted: [String: SandboxCanaryKey] = [:]
        var current: SandboxCanaryKey?, allComputed = true
        let entries = SandboxCanary.shapes(of: companies)
        for entry in entries {
            guard let shape = await canarySpecShape(entry.spec) else { allComputed = false; continue }
            let key: SandboxCanaryKey
            do { key = try canaryKey(gate: gate, shape: shape) } catch {
                // No CLI to fingerprint: nothing can be verified (a sandboxed turn fails the same way at its gate).
                log("sandbox canary watch: \(error)")
                canaryWatchProblem = "\(error)"
                return
            }
            current = key
            let verified: Bool
            do { verified = try store.sandboxVerified(key) } catch {
                log("sandbox canary watch: \(error)")
                verified = false
            }
            settleStaleSpec(entry.spec, key: key, verified: verified)
            guard !verified else { continue }
            wanted[key.text] = key
            canarySpecs[key.text] = entry.spec
        }
        // A run that passed while a shape was compiling (the one suspension above) is not wanted again.
        for (text, key) in wanted {
            let passed: Bool
            do { passed = try store.sandboxVerified(key) } catch { passed = false }
            if passed { wanted[text] = nil }
        }
        canaryWanted = wanted
        // Who waits for a key of another CLI build, probe set or macOS than now (an agent, a model probe), or with other settings than
        // its next turn would have, goes back to its gate, which asks for the current one: the old key would hold it until it passes.
        let now = current
        func outdated(_ key: SandboxCanaryKey) -> Bool {
            guard let now else { return false }
            return key.fingerprint != now.fingerprint || key.osVersion != now.osVersion || key.macOSBuild != now.macOSBuild
        }
        let returning = canaryWaiting.filter { outdated($0.value) || waitSettingsChanged(agentId: $0.key) }
        attempt { canaryReturning = try canaryReturning.filter { try tasks[$0.key] != nil || (!$0.value && comesToItsGate($0.key)) } }
        for (id, key) in returning { sendToItsGate(id, from: key) }
        canaryWaiting = canaryWaiting.filter { returning[$0.key] == nil }
        if let key = modelProbeCanaryWait, outdated(key) { modelProbeCanaryWait = nil }
        // Their old settings go with them: a run of the same key for anybody else is built from what that one asks for.
        let still = Set(canaryWaiting.values.map(\.text)).union([modelProbeCanaryWait?.text].compactMap { $0 })
        for key in returning.values where !still.contains(key.text) { canarySettings[key.text] = nil }
        let live = Set(canaryWaiting.values.map(\.text)).union(wanted.keys)
        canarySpecs = canarySpecs.filter { live.contains($0.key) }
        // A stale-shape record (I-new) of a spec no turn uses any more is dropped. The standard turn stays while the hold is on
        // (or cannot be read): the build gate (`requireBuildTested`) asks for its key even when no company's turn has it.
        let used = Set(entries.map { Self.specShapeCacheKey($0.spec) })
        let standardAsked = store.holdClaudeUpdatesForSpawn()
        canaryStaleSpecKeys = canaryStaleSpecKeys.filter { used.contains($0.key) || ($0.key == Self.specShapeCacheKey(.standard) && standardAsked) }
        pruneCanaryFailures()
        // The look at the failures the Store remembers, also those of an earlier engine: one of another CLI build, probe set or macOS
        // than now, and from the second look on one no agent and no company asks for, is asked for no longer (it stands all the same while
        // an agent is on its way to its gate); a key `brahma canary run` passed is settled with no agent waiting for it.
        if now != nil { settleCanaryFailures(look: allComputed) { canaryWatches > 0 || outdated($0) } }
        let stopped: Bool
        do { stopped = try store.engineStopped() != nil } catch { stopped = true }
        guard !stopped, !engineStoppedNow else { return }
        for key in wanted.values.sorted(by: { $0.text < $1.text }) { scheduleCanary(key) }
    }

    /// The settings shape of the canary turn for `spec` (`SandboxCanary.compiledShape`), compiled once per engine process in a
    /// Blocking body (git, files); nil when it cannot be compiled (logged; the next watch tries again).
    func canarySpecShape(_ spec: SandboxCanary.TurnSpec) async -> String? {
        let cacheKey = Self.specShapeCacheKey(spec)
        if let shape = canarySpecShapes[cacheKey] { return shape }
        let (paths, environment, hook) = (self.paths, sandboxEnvironment, mcpExecutable)
        let compiled: Result<String, any Error> = await blocking.run {
            Result { try SandboxCanary.compiledShape(paths: paths, environment: environment, hookExecutable: hook, spec: spec) }
        }
        switch compiled {
        case .success(let shape):
            canarySpecShapes[cacheKey] = shape
            return shape
        case .failure(let error):
            log("the sandbox canary's turn shape could not be compiled: \(error)")
            canaryWatchProblem = "the sandbox canary's turn could not be compiled (\(error))"
            return nil
        }
    }

    /// S7c fix round 2 (I-new): the stale-shape record of `spec` (`canaryStaleSpecKeys`) lives while the spec's key is the one
    /// whose run verified another shape and has no pass. A new key (a new shape, CLI build, probe set or macOS) or a pass ends
    /// it, and `pruneCanaryFailures` then forgets that key's failure state unless an agent or the engine still asks for it.
    func settleStaleSpec(_ spec: SandboxCanary.TurnSpec, key: SandboxCanaryKey, verified: Bool) {
        let cacheKey = Self.specShapeCacheKey(spec)
        guard let stale = canaryStaleSpecKeys[cacheKey], stale != key || verified else { return }
        canaryStaleSpecKeys[cacheKey] = nil
    }

    /// The `canarySpecShapes` entry of `spec`. `.standard` leaves the network to the canary company's defaults: its own entry
    /// (`shapeKey` would equate it with an explicitly empty network).
    static func specShapeCacheKey(_ spec: SandboxCanary.TurnSpec) -> String {
        spec == .standard ? "standard" : "spec:" + SandboxCanary.TurnSpec.shapeKey(spec)
    }

    // MARK: The hold on claude updates (Plan S Task S7c, addendum §7, B17)

    /// Before a Workspace or Full turn launches (before anything of it is consumed or created), under the owner's hold on claude
    /// updates: the running CLI build (`cliKey`) must have a canary pass (any shape). Otherwise the agent waits through the same
    /// `canaryWaiting` path, the standard-shape canary is scheduled for the build, and `SandboxNotVerified` is thrown. With the
    /// hold off nothing is checked (today's behaviour). Architect's call (addendum §7, controller to confirm): turns never run on
    /// an untested build while updates are held. A CLI that cannot be fingerprinted fails the turn (`SandboxRefusal`). `held`:
    /// the hold as the launch read it once for this turn (S7c fix round 1, M4; a failed read refused the turn before this).
    nonisolated func requireBuildTested(gate: SandboxCanaryGate, agent: Agent, company: Company, held: Bool) async throws {
        guard held else { return }
        let fp: CLIFingerprint
        do { fp = try await cliFingerprint(gate: gate) } catch { throw SandboxRefusal(reason: "\(error)") }
        if store.claudeBuildTested(cliKey: fp.key) { return }
        guard let shape = await canarySpecShape(.standard) else {
            throw SandboxRefusal(reason: "the sandbox canary's turn could not be compiled, so this claude build cannot be verified")
        }
        let key: SandboxCanaryKey
        do { key = try await canaryKey(gate: gate, shape: shape) } catch { throw SandboxRefusal(reason: "\(error)") }
        await settleStaleSpec(.standard, key: key, verified: false)
        await waitForBuild(key, cliKey: fp.key, agent: agent)
        throw SandboxNotVerified(key: key)
    }

    private func waitForBuild(_ key: SandboxCanaryKey, cliKey: String, agent: Agent) {
        canaryWaiting[agent.id] = key
        buildWaiting[agent.id] = cliKey
        canaryReturning[agent.id] = nil
        if canarySettings[key.text] == nil, canarySpecs[key.text] == nil { canarySpecs[key.text] = .standard }
        if canaryLogged.insert("build|" + cliKey).inserted {
            log("claude updates are held and this claude build (\(key.cliVersion ?? "?")) has no canary pass; its turns wait for the canary")
        }
        scheduleCanary(key)
    }

    /// Whether a turn waiting on the build (`buildWaiting`) may go back to its gate: the hold is off, the CLI changed (the gate
    /// asks for the new build), or the build has a pass now (any shape, also one `brahma canary run` recorded). A hold that
    /// cannot be read keeps the wait (S7c fix round 1, M2: never "off").
    func buildWaitOver(cliKey: String) -> Bool {
        do {
            guard try store.holdClaudeUpdates() else { return true }
        } catch {
            return false
        }
        // A CLI that changed (or can no longer be fingerprinted) sends the turn back to its gate, which asks again (or refuses).
        let current: String?
        do { current = try sandboxCanary.map { try cliFingerprint(gate: $0).key } } catch { current = nil }
        if current != cliKey { return true }
        return store.claudeBuildTested(cliKey: cliKey)
    }

    /// Each tick, before `Scheduler.select` (I1): drops waits whose agent no longer runs sandboxed, frees the agents of a key in
    /// back-off that passed meanwhile (`brahma canary run` records passes outside the engine: one query per such key), starts
    /// the next due canary, and returns the agents still waiting, which get no slot. Otherwise from memory only.
    /// S7c: the engine's own keys (`canaryWanted`: start and the watch) are scheduled after the agents' ones, and an agent
    /// waiting on the build under the hold (`buildWaiting`) goes back to its gate once `buildWaitOver`.
    func canaryTick(ready: [Agent], companies: [String: Company]) -> Set<String> {
        guard !canaryWaiting.isEmpty || !canaryWanted.isEmpty else { return [] }
        for (id, cliKey) in buildWaiting where buildWaitOver(cliKey: cliKey) { canaryWaiting[id] = nil }
        for a in ready where canaryWaiting[a.id] != nil && buildWaiting[a.id] == nil {
            if let c = companies[a.companyId], turnProfile(agent: a, company: c) != .sandboxed { canaryWaiting[a.id] = nil }
        }
        var freed = false
        for key in Set(canaryWaiting.values).union(canaryWanted.values) where canaryFailedAt[key.text] != nil {
            guard (try? store.sandboxVerified(key)) == true else { continue }
            canaryWaiting = canaryWaiting.filter { $0.value != key }
            canaryWanted[key.text] = nil
            canaryFailedAt[key.text] = nil
            canaryFailures[key.text] = nil
            freed = true
            log("sandbox canary pass found for a waiting key (recorded outside the engine); its agents start")
        }
        pruneCanaryFailures()
        // The pinned alert is answered once no key that agents still wait on is failing (M2).
        if freed { settleCanaryFailures() }
        let asked = Set(canaryWaiting.values)
        for key in asked.sorted(by: { $0.text < $1.text }) { scheduleCanary(key) }
        for key in canaryWanted.values.filter({ !asked.contains($0) }).sorted(by: { $0.text < $1.text }) { scheduleCanary(key) }
        return Set(canaryWaiting.keys)
    }

    /// Forgets the failure state (time and count) of every key no agent waits on and the engine no longer wants (S7c), so a
    /// stale failing key never holds back answering the sandbox-check alert and a key asked for again starts its back-off over.
    /// A key whose run verified another shape keeps it while its stale-shape record lives (S7c fix round 2, I-new): the same
    /// key asked for again after a recompile is still in back-off.
    func pruneCanaryFailures() {
        let live = askedCanaryKeys
        let gone = Set(canaryFailedAt.keys).subtracting(live)
        canaryFailedAt = canaryFailedAt.filter { live.contains($0.key) }
        canaryFailures = canaryFailures.filter { live.contains($0.key) }
        if !gone.isEmpty { settleCanaryFailures { gone.contains($0.text) } }
    }

    /// The keys an agent waits on or the engine wants, a stale-shape record's, and the probe's smoke key (Task 13: it keeps its
    /// back-off too, so its retries stay paced).
    private var askedCanaryKeys: Set<String> {
        Set(canaryWaiting.values.map(\.text)).union(canaryWanted.keys).union(canaryStaleSpecKeys.values.map(\.text))
            .union([modelProbeCanaryWait?.text].compactMap { $0 })
    }

    /// Whether every one of them has a pass, and no agent is on its way to its gate to ask for one; a read that fails says no.
    private func everyAskedKeyVerified() -> Bool {
        guard canaryReturning.isEmpty else { return false }
        let keys = Array(canaryWanted.values) + Array(canaryWaiting.values) + Array(canaryStaleSpecKeys.values) + [modelProbeCanaryWait].compactMap { $0 }
        do { return try keys.allSatisfy { try store.sandboxVerified($0) } } catch {
            log("sandbox canary watch: \(error)")
            return false
        }
    }

    /// The Store's recorded failures, seen by the engine (`Store.settleCanaryFailures`); the alert is answered and the status
    /// follows with them. `unasked`: the keys nobody asks for any more; `look`: the engine just found out all it asks for.
    func settleCanaryFailures(look: Bool = false, unasked: (SandboxCanaryKey) -> Bool = { _ in false }) {
        let now = clock(), asked = askedCanaryKeys, failing = Set(canaryFailedAt.keys), allVerified = everyAskedKeyVerified()
        attempt {
            try store.settleCanaryFailures(asked: asked, failing: failing, allVerified: allVerified, look: look, now: now, unasked: unasked)
        }
        showCanaryVerdict()
    }

    /// The status shows what the Store remembers, so an engine started now would say the same. Never a pass while a key this
    /// engine asks for is failing (a failure that could not be recorded).
    private func showCanaryVerdict() {
        attempt {
            guard let verdict = try store.lastCanaryVerdict(), !verdict.passed || canaryFailedAt.isEmpty else { return }
            gauges.set(canary: verdict)
        }
    }

    /// Whether `agent` still waits for a canary (the backstop in `launch`): until its key passed, or its company no longer runs
    /// it sandboxed.
    func canaryHeld(_ agent: Agent) -> Bool {
        guard let key = canaryWaiting[agent.id] else { return false }
        if let cliKey = buildWaiting[agent.id] {
            guard buildWaitOver(cliKey: cliKey) else { return true }
            canaryWaiting[agent.id] = nil
            pruneCanaryFailures()
            return false
        }
        let stillSandboxed = (try? store.company(id: agent.companyId)).flatMap { $0 }.map { turnProfile(agent: agent, company: $0) == .sandboxed } ?? false
        if !stillSandboxed || (try? store.sandboxVerified(key)) == true {
            canaryWaiting[agent.id] = nil
            pruneCanaryFailures()
            return false
        }
        return true
    }

    /// One canary run at a time engine-wide (M5), detached; a key that did not pass is retried after `retryAfter`; the other
    /// keys wait for later ticks. Nothing starts while the owner's stop holds (final review M1): the canary runs `claude`;
    /// waiting agents stay waiting and their canary runs after the resume.
    func scheduleCanary(_ key: SandboxCanaryKey) {
        // Not once the shutdown began: a canary is a `claude` turn, and nothing new may start (`TaskRegistry.isShuttingDown`).
        guard let gate = sandboxCanary, !engineStoppedNow, !registry.isShuttingDown else { return }
        guard !healthTasks.keys.contains(where: { PathBytes.hasPrefix($0, Self.canaryTaskPrefix) }) else { return }
        if let failed = canaryFailedAt[key.text],
           AwakeTime.uptime() - failed < Self.canaryRetryDelay(retryAfter: gate.retryAfter, failures: canaryFailures[key.text] ?? 1) { return }
        let paths = self.paths, settings = canarySettings[key.text], spec = canarySpecs[key.text]
        // Plan X1 Task 16: the engine's gateway (its port for the `model-gateway` probe; its claude proxy for a `+gateway` key's turn).
        let gateway = engineGateway.map(CanaryGateway.of)
        healthTasks[Self.canaryTaskName(key)] = Task.detached { [self] in
            // The asking turn's settings when an agent asked; otherwise the standard work turn the engine wants verified (S7c).
            let run: CanaryRun
            if settings == nil, let spec {
                run = await gate.canary.run(paths: paths, claudePath: gate.claudePath, runner: gate.runner, key: key, spec: spec,
                                            gateway: gateway)
            } else {
                run = await gate.canary.run(paths: paths, claudePath: gate.claudePath, runner: gate.runner, key: key, settings: settings,
                                            gateway: gateway)
            }
            // Cut short by the owner's stop (`enforceStop` cancels it): neither a pass nor a failure, it runs again after the resume.
            if Task.isCancelled { await canaryStopped(key) } else { await canaryFinished(key, run: run) }
        }
    }

    func canaryStopped(_ key: SandboxCanaryKey) {
        healthTasks[Self.canaryTaskName(key)] = nil
        log("sandbox canary cut short by the owner's stop; it runs again after the resume")
    }

    /// The owner's stop (final review M1): every running canary is cancelled.
    func cancelCanaries() {
        for (name, task) in healthTasks where PathBytes.hasPrefix(name, Self.canaryTaskPrefix) { task.cancel() }
    }

    static let canaryTaskPrefix = "sandbox-canary:"

    /// The awake time before a key that failed `failures` runs in a row is tried again: `retryAfter`, doubling with each
    /// failure, at most 6 hours (or `retryAfter` itself when that is longer).
    nonisolated static func canaryRetryDelay(retryAfter: TimeInterval, failures: Int) -> TimeInterval {
        let doubled = retryAfter * pow(2, Double(max(0, min(failures - 1, 16))))
        return min(doubled, max(retryAfter, 6 * 3600))
    }

    /// A pass (every item, for exactly this key: `CanaryRun.passes`) is recorded and frees the agents waiting for it; the
    /// sandbox-check alert is answered only when no other key is failing (M2). Anything else raises the pinned sandbox-check
    /// alert once while it is open, and the key is retried later.
    func canaryFinished(_ key: SandboxCanaryKey, run: CanaryRun) {
        healthTasks[Self.canaryTaskName(key)] = nil
        let now = clock()
        if run.passes(key) {
            canaryFailedAt[key.text] = nil
            canaryFailures[key.text] = nil
            canarySettings[key.text] = nil
            canarySpecs[key.text] = nil
            canaryWanted[key.text] = nil
            canaryStaleSpecKeys = canaryStaleSpecKeys.filter { $0.value != key }
            // The CLI build alone behind the key (S7c): the run's own, else the one the key was computed from. Unknown: a value
            // no fingerprint ever has, so the hold never counts this pass as a tested build.
            let cliKey = run.cliKey ?? canaryCliKeys[key.text] ?? "unavailable"
            // The agents of this key, and those waiting on this build under the hold, start.
            canaryWaiting = canaryWaiting.filter { id, waited in waited != key && buildWaiting[id] != cliKey }
            pruneCanaryFailures()
            // M2: answered only when no key that agents still wait on (or the engine wants) is failing.
            let resolve = canaryFailedAt.isEmpty
            attempt {
                try store.recordCanary(key, cliKey: cliKey, detail: run.detail, now: now, resolveAlert: resolve)
            }
            attempt { try MeasureRecorder.recordCanary(store: store, passed: true, now: now) }   // Plan X6a: measure's counter
            // While another key's failure stands the status goes on saying so.
            settleCanaryFailures()
            log("sandbox canary passed (claude \(key.cliVersion ?? "?"))")
            return
        }
        canaryFailedAt[key.text] = AwakeTime.uptime()
        canaryFailures[key.text, default: 0] += 1
        // The key may never be asked for again as it is (both cases below): after a restart another key's pass ends its failure.
        var unasked = false
        // S7c fix round 1 (M5): an engine-wanted run built from a standard work turn (`canarySpecs`) that verified another shape:
        // the cached compiled shape of that turn is stale. It is forgotten and the key is no longer wanted, so the next watch
        // compiles the shape again and asks for the current key; agents waiting on the build with this key go back to their gate.
        // S7c fix round 2 (I-new): the key's failure state is kept (`canaryStaleSpecKeys`): a recompile to the same shape asks
        // for the same key text, which stays in back-off; a new shape is a new key and runs at once.
        if let verified = run.verified, verified.shape != key.shape, canarySettings[key.text] == nil, let spec = canarySpecs[key.text] {
            unasked = true
            canarySpecShapes[Self.specShapeCacheKey(spec)] = nil
            canaryStaleSpecKeys[Self.specShapeCacheKey(spec)] = key
            canaryWanted[key.text] = nil
            canarySpecs[key.text] = nil
            canaryWaiting = canaryWaiting.filter { id, waited in waited != key || buildWaiting[id] == nil }
            pruneCanaryFailures()
        }
        // The CLI build or macOS (its version or build, S7c) changed under the wait: this key can never be verified again, so
        // its agents go back to the gate, which asks for the current key, and the watch computes the engine's keys again.
        if let verified = run.verified,
           verified.fingerprint != key.fingerprint || verified.osVersion != key.osVersion || verified.macOSBuild != key.macOSBuild {
            unasked = true
            for (id, waited) in canaryWaiting where waited == key { sendToItsGate(id, from: key) }
            canaryWaiting = canaryWaiting.filter { $0.value != key }
            canaryWanted[key.text] = nil
            canarySettings[key.text] = nil
            canarySpecs[key.text] = nil
            canaryStaleSpecKeys = canaryStaleSpecKeys.filter { $0.value != key }
            if modelProbeCanaryWait == key { modelProbeCanaryWait = nil }  // the next probe asks for the current key
            pruneCanaryFailures()
        }
        var bad = run.items.filter { $0.status != .pass }.map { "\($0.name): \($0.detail)" }
        if let verified = run.verified, verified.shape != key.shape {
            bad.append("canary shape differs from the turn's (nothing recorded)")
        } else if run.verified != key, !run.items.isEmpty, !run.items.contains(where: { $0.status == .fail }) {
            bad.append("the check did not verify what was asked (nothing recorded)")
        }
        // Redacted whole, before the alert below cuts it.
        let detail = store.redactedForDisplay(bad.isEmpty ? "the canary reported nothing" : bad.joined(separator: "; ")) ?? CanaryReport.withheld
        log("sandbox canary did not pass: \(detail)")
        // Shown first as it is, in case it cannot be recorded; then as the Store has it.
        gauges.set(canary: .init(passed: false, detail: "the last check failed", at: now))
        // A probe that got through says the sandbox does not hold for the key asked for and for the one the run had.
        let revoking = run.reached ? [key] + (run.tried.map { $0 == key ? [] : [$0] } ?? []) : []
        attempt { try store.recordCanaryFailure(key, detail: detail, unasked: unasked, revoking: revoking, now: now) }
        showCanaryVerdict()
        attempt { try MeasureRecorder.recordCanary(store: store, passed: false, now: now) }
        attempt {
            try store.writer.write { db in
                let open = try Ask.filter(Column("kind") == AskKind.engineAlert && Column("status") == AskStatus.pendingOwner.rawValue
                                          && Column("subjectId") == EngineAlerts.askSubject(reason: EngineAlerts.sandboxCheckReason)).fetchCount(db)
                guard open == 0 else { return }
                try EngineAlerts.raise(store: store, db: db,
                                       text: "Sandbox check failed: \(Store.flat(detail, max: 600)). Agents in sandboxed companies are paused; run brahma doctor.",
                                       now: now, reason: EngineAlerts.sandboxCheckReason, scope: .allCompanies(.sandboxCheck))
            }
        }
    }
}
