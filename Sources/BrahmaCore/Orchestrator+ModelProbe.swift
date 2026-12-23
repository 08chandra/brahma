import Foundation

/// Plan X1 Task 13: what the engine's capability probe runs with (the probe's seam, as `SandboxCanaryGate` is the canary's): the
/// gateway whose serve path the probe requests take, the runner the agentic smoke turn runs on, where the gateway serves and how
/// the smoke turn's claude proxy is found, the CLI to fingerprint (the record's `claude` version key) and the awake clock the
/// step timeouts count on. Nil on the orchestrator: no probing (no gateway).
public struct ModelProbeGate: Sendable {
    public var gateway: ModelGateway
    public var runner: any TurnRunning
    public var claudePath: String
    /// `http://127.0.0.1:<port>/t/`: the gateway's base URL for the smoke turn.
    public var baseURL: String
    /// The claude proxy URL for a turn's web domains (`EgressProxyPool.proxy(for:)`).
    public var claudeProxy: @Sendable ([String]) throws -> String
    public var clock: any AwakeClock
    public var fingerprint: @Sendable (String) throws -> CLIFingerprint
    public var thresholds: ProbeThresholds
    /// The smoke's `notes.txt` fixture directory; nil: the built-in notes.
    public var smokeFixture: URL?

    public init(gateway: ModelGateway, runner: any TurnRunning, claudePath: String, baseURL: String,
                claudeProxy: @escaping @Sendable ([String]) throws -> String, clock: any AwakeClock = SystemAwakeClock(),
                fingerprint: @escaping @Sendable (String) throws -> CLIFingerprint = { try CLIFingerprint.of(claudePath: $0) },
                thresholds: ProbeThresholds = ModelProbe.thresholds, smokeFixture: URL? = nil) {
        self.gateway = gateway; self.runner = runner; self.claudePath = claudePath; self.baseURL = baseURL; self.claudeProxy = claudeProxy
        self.clock = clock; self.fingerprint = fingerprint; self.thresholds = thresholds; self.smokeFixture = smokeFixture
    }
}

/// What one probe run settled before it started: the request, its provider, the company whose key and caps it uses, and the
/// record's version key.
struct ModelProbePlan: Sendable {
    var request: ModelProbeRequest
    var provider: Provider
    var companyId: String
    var adapterVersion: String
    var cliVersion: String
}

extension Orchestrator {
    static let modelProbeTaskPrefix = "model-probe:"

    /// The probe pass (Ruling 15 / 68): right after `canaryTick`, before the candidates are built. Nothing runs while the
    /// engine is stopped or held. At most one probe at a time, as a detached `healthTasks` entry the owner's stop cancels
    /// (`cancelModelProbes`). The oldest queued request is claimed (`queued` → `running`, one transaction); one that cannot run
    /// (no company, an unknown provider, a search-capable model id, no CLI fingerprint) fails at once with the reason.
    /// Ruling 83 (Ruling 23): a probe is a turn's work, so nothing is claimed while the taint holds cannot be read
    /// (`taintUnknown`, fail closed), and a request of a held company (`taintHeld`) stays queued without blocking the others.
    func modelProbeTick(now: Date, held: Bool, taintUnknown: Bool = false, taintHeld: Set<String> = []) {
        guard let gate = modelProbe, !engineStoppedNow, !held, !taintUnknown else { return }
        guard !healthTasks.keys.contains(where: { PathBytes.hasPrefix($0, Self.modelProbeTaskPrefix) }) else { return }
        // Engine start (Ruling 70, Minor 2): a request left `running` by a crash or a kill goes back to the queue, as
        // `Store.requeueOrError` does for a merge smoke; this engine has no probe in flight yet.
        if !modelProbeRecovered {
            modelProbeRecovered = true
            attempt {
                let requeued = try store.requeueRunningProbes()
                if requeued > 0 { log("model probe: \(requeued) request(s) left running by an earlier engine requeued") }
            }
        }
        // A smoke shape waiting for its canary holds every probe (each would reach the same smoke): the canary is asked again
        // (single-flight, with its back-off) and nothing is claimed until it passed.
        if let key = modelProbeCanaryWait {
            let passed: Bool
            do { passed = try store.sandboxVerified(key) } catch {
                log("model probe: the smoke's canary state could not be read: \(error)")
                return
            }
            guard passed else { scheduleCanary(key); return }
            modelProbeCanaryWait = nil
        }
        let request: ModelProbeRequest
        do {
            guard let claimed = try store.claimNextQueuedProbe(skippingCompanies: taintHeld) else { return }
            request = claimed
        } catch {
            log("model probe: cannot read the queue: \(error)")
            return
        }
        let plan: ModelProbePlan
        do {
            plan = try modelProbePlan(request, gate: gate)
        } catch {
            let why = "\(error)"
            log("model probe \(request.provider)/\(request.model) not run: \(why)")
            attempt { try store.finishProbeRequest(id: request.id, status: .failed) }
            if let companyId = request.companyId {
                attempt {
                    try store.notifyOwner(companyId: companyId, title: "model \(request.provider)/\(request.model): not probed", body: why, now: now)
                }
            }
            return
        }
        let name = Self.modelProbeTaskName(request.id)
        let probe = ModelProbe(gateway: gate.gateway, clock: gate.clock, thresholds: gate.thresholds, log: { [self] in self.log($0) })
        let engineStore = self.store, paths = self.paths, environment = sandboxEnvironment, mcp = mcpExecutable
        log("model probe \(plan.provider.id)/\(plan.request.model) started for company \(plan.companyId)")
        healthTasks[name] = Task.detached { [self] in  // scope-escape: the probe sends provider requests and runs claude off the tick, like the canary
            // Step 4 is prepared and gated FIRST (Ruling 71): a shape the canary has not verified requeues the probe before
            // anything is sent, so steps 1–3 are never paid twice. As every sandboxed turn, every engine-store company's
            // workspace and the owner's backup folders are protected (Ruling 70, Important 2; a database error is a local
            // failure, never an unprotected turn), and the shape must have passed the canary (Important 1).
            let others: [URL], backups: [URL]
            do {
                others = try engineStore.companies().map { URL(fileURLWithPath: $0.workspacePath, isDirectory: false) }
                backups = try BackupTargets.requiredProtectedFolders(store: engineStore)
            } catch {
                return await modelProbeFailed(plan, why: "the smoke turn's protected places could not be read: \(error)")
            }
            let inputs = ProbeSmoke.Inputs(gateway: gate.gateway, runner: gate.runner, baseURL: gate.baseURL, claudeProxy: gate.claudeProxy,
                                           enginePaths: paths, environment: environment, hookExecutable: mcp, otherWorkspaces: others,
                                           backupTargets: backups, verified: { [self] in await self.smokeShapeVerified($0) },
                                           fixture: gate.smokeFixture, clock: gate.clock, timeout: gate.thresholds.smokeTimeout)
            let smoke: ProbeSmoke.Prepared
            switch await ProbeSmoke.prepare(provider: plan.provider, model: plan.request.model, companyId: plan.companyId, inputs: inputs,
                                            log: { [self] in self.log($0) }) {
            case .ready(let prepared): smoke = prepared
            case .notVerified: return await modelProbeRequeued(plan, why: "its smoke turn's sandbox shape is not canary-verified yet")
            case .local(let why): return await modelProbeFailed(plan, why: why)
            }
            let end = await Self.probeAndSmoke(probe: probe, smoke: smoke, plan: plan,
                                               taintHold: { [self] in await self.modelProbeTaintHold(companyId: plan.companyId) })
            // The scratch is gone before the request is answered (and before the next probe can start).
            smoke.cleanUp()
            switch end {
            case .stopped: await modelProbeStopped(plan)
            case .finished(let steps): await modelProbeFinished(plan, steps: steps)
            case .failed(let why): await modelProbeFailed(plan, why: why)
            case .requeued(let why): await modelProbeRequeued(plan, why: why)
            }
        }
    }

    /// How a probe run ended, before its scratch is removed and its request answered.
    enum ModelProbeEnd: Sendable {
        case stopped, finished([ProbeStepResult]), failed(String), requeued(String)
    }

    /// Steps 1–3, then (only when all three passed) the prepared smoke turn. `taintHold`: why the probe's company may start no
    /// turn now (Ruling 83's taint holds, read again right before the smoke turn; Ruling 85), or nil.
    nonisolated static func probeAndSmoke(probe: ModelProbe, smoke: ProbeSmoke.Prepared, plan: ModelProbePlan,
                                          taintHold: @Sendable () async -> String? = { nil }) async -> ModelProbeEnd {
        guard !Task.isCancelled else { return .stopped }  // stopped while the smoke was prepared: nothing is sent
        let run = await probe.run(provider: plan.provider, model: plan.request.model, companyId: plan.companyId)
        guard !Task.isCancelled else { return .stopped }
        // A gateway or meter refusal, a transport failure or a timeout says nothing about the model (Ruling 70, Important 4).
        if let why = run.localFailure { return .failed(why) }
        guard run.passed else { return .finished(run.steps) }
        // The shape was gated before steps 1–3, which may have taken minutes: gated again right before the turn runs (a canary
        // pass revoked or a key changed meanwhile holds the smoke, never runs it unverified).
        switch await smoke.inputs.verified(smoke.settings) {
        case .verified: break
        case .pending: return .requeued("its smoke turn's sandbox shape is no longer canary-verified")
        case .unreadable(let why): return .failed("the smoke turn's sandbox check could not be made: \(why)")
        }
        // Ruling 85: the taint holds are re-gated here too: a company held (or holds that cannot be read) since the claim runs
        // no smoke turn; the request goes back to the queue, where the tick's own check keeps it until the hold is cleared.
        if let why = await taintHold() { return .requeued(why) }
        guard !Task.isCancelled else { return .stopped }
        let outcome = await smoke.run()
        guard !Task.isCancelled else { return .stopped }
        switch outcome {
        case .step(let step): return .finished(run.steps + [step])
        case .local(let why): return .failed(why)
        }
    }

    /// The sandbox gate for the smoke turn (Task 3, as `requireSandboxVerified`): whether `settings`' shape passed the canary for
    /// this CLI build, probe file and macOS. When not, the canary is scheduled for that key (with these settings), the key is
    /// held (`modelProbeCanaryWait`: no probe is claimed until it passed) and `.pending` is returned, so the probe is requeued
    /// and runs once the canary passed. A key or database read that fails is `.unreadable` (Ruling 71 N3: the request fails
    /// with the reason). No canary gate (a fake runner, as `performTurn`): nothing to verify.
    func smokeShapeVerified(_ settings: ClaudeSettings) -> ProbeSmoke.Verification {
        guard let gate = sandboxCanary else { return .verified }
        let key: SandboxCanaryKey
        do {
            key = try canaryKey(gate: gate, shape: CanaryShape.key(settings, launch: nil))
            if try store.sandboxVerified(key) { return .verified }
        } catch {
            log("model probe: the smoke turn's canary key could not be read: \(error)")
            return .unreadable("\(error)")
        }
        if canarySettings[key.text] == nil { canarySettings[key.text] = settings }
        modelProbeCanaryWait = key
        scheduleCanary(key)
        return .pending
    }

    /// Ruling 85: why `companyId` may start no turn now under Plan C's taint holds (Ruling 23) — a hold in memory or latched by a
    /// turn end, a recorded one, or holds that cannot be read (fail closed) — or nil.
    func modelProbeTaintHold(companyId: String) -> String? {
        if taintHoldLatch.companies.contains(companyId) || taintHoldMemory.values.contains(where: { $0.hold.companyId == companyId }) {
            return "its company is held for an unrecorded taint"
        }
        do {
            if try store.taintHeldCompanies().contains(companyId) { return "its company is held for an unrecorded taint" }
        } catch {
            return "the taint holds could not be read (\(error))"
        }
        return nil
    }

    static func modelProbeTaskName(_ requestId: String) -> String { modelProbeTaskPrefix + requestId }

    /// The owner's stop: every running probe is cancelled (its request goes back to the queue, `modelProbeStopped`).
    func cancelModelProbes() {
        for (name, task) in healthTasks where PathBytes.hasPrefix(name, Self.modelProbeTaskPrefix) { task.cancel() }
    }

    /// Everything a run needs settled before anything is sent: the company (a probe always names the company whose key and caps
    /// it uses), the provider record, a model id that is not search-capable (Ruling 59), the adapter version and the running
    /// CLI's fingerprint (the record's version key, as the canary's: `cliFingerprint(gate:)` when a canary gate is set).
    func modelProbePlan(_ request: ModelProbeRequest, gate: ModelProbeGate) throws -> ModelProbePlan {
        guard let companyId = request.companyId else { throw WorkError.invalid("a probe names the company whose key and caps it uses") }
        guard let provider = try store.provider(id: request.provider) else { throw WorkError.notFound("no such provider: \(request.provider)") }
        if let why = ModelProbe.refusal(provider: provider, model: request.model) { throw WorkError.invalid(why) }
        guard let adapterVersion = gate.gateway.adapterVersion(provider.adapter) else {
            throw WorkError.invalid("the gateway has no \(provider.adapter) adapter")
        }
        return ModelProbePlan(request: request, provider: provider, companyId: companyId, adapterVersion: adapterVersion,
                              cliVersion: try modelProbeCLIVersion(gate: gate))
    }

    /// The `claude` version key of a probe record: the CLI fingerprint's key (`cliFingerprint(gate:)`, cached, when the canary
    /// gate is set; the probe gate's own read otherwise).
    func modelProbeCLIVersion(gate: ModelProbeGate) throws -> String {
        if let canary = sandboxCanary { return try cliFingerprint(gate: canary).key }
        return try gate.fingerprint(gate.claudePath).key
    }

    /// The standing record of `model` on `provider` for the current version key, or nil when there is none or it is older
    /// than `ModelProbeRecord.maxAge` (a different `claude` build or adapter version is a different key, so a new record).
    func modelProbeRecord(provider: Provider, model: String, now: Date) throws -> ModelProbeRecord? {
        guard let gate = modelProbe, let adapterVersion = gate.gateway.adapterVersion(provider.adapter) else { return nil }
        let cliVersion = try modelProbeCLIVersion(gate: gate)
        guard let record = try store.probeRecord(provider: provider.id, model: model, adapterVersion: adapterVersion, cliVersion: cliVersion),
              record.isCurrent(now: now) else { return nil }
        return record
    }

    /// Queues a probe of `model` on `provider` for `companyId` unless a current record stands for the version key (Task 14's
    /// first-launch hook; `brahma providers probe` queues unconditionally). Returns the request id when one was queued.
    ///
    /// The re-queue rule (Task 14, from the T13 reviews): never a second request while one is open (`queued` or `running`); after
    /// a `failed` request for the same (provider, model, company) — a local refusal, Ruling 70, saves no record — none until a
    /// back-off has passed: 1 h after the first failure, doubling with each failure in a row, at most 24 h
    /// (`Store.probeBackoff`). The owner's `brahma providers probe` starts the count over. So a launch refused while its model is
    /// unprobed never queues one per attempt.
    @discardableResult
    func queueModelProbeIfNeeded(provider: Provider, model: String, companyId: String, requestedBy: String, now: Date) throws -> String? {
        if try modelProbeRecord(provider: provider, model: model, now: now) != nil { return nil }
        if try store.openProbeRequest(provider: provider.id, model: model, companyId: companyId) != nil { return nil }
        if let until = try store.probeBackoff(provider: provider.id, model: model, companyId: companyId), now < until { return nil }
        return try store.queueProbe(provider: provider.id, model: model, requestedBy: requestedBy, companyId: companyId, now: now)
    }

    /// Cut short by the owner's stop: the request goes back to the queue and runs again after the resume.
    func modelProbeStopped(_ plan: ModelProbePlan) {
        modelProbeRequeued(plan, why: "cut short by the owner's stop; it runs again after the resume")
    }

    /// Back to the queue, nothing recorded.
    func modelProbeRequeued(_ plan: ModelProbePlan, why: String) {
        healthTasks[Self.modelProbeTaskName(plan.request.id)] = nil
        attempt { try store.requeueProbe(id: plan.request.id) }
        log("model probe \(plan.provider.id)/\(plan.request.model) requeued: \(why)")
    }

    /// A failure of the engine's own (Ruling 70, Important 4): the request finishes `failed` with the reason as an owner notice,
    /// and no record is saved, so an earlier verdict stands and a missing one stays missing.
    func modelProbeFailed(_ plan: ModelProbePlan, why: String) {
        healthTasks[Self.modelProbeTaskName(plan.request.id)] = nil
        let now = clock()
        attempt { try store.finishProbeRequest(id: plan.request.id, status: .failed) }
        attempt { try store.notifyOwner(companyId: plan.companyId, title: "model \(plan.provider.id)/\(plan.request.model): not probed", body: why, now: now) }
        log("model probe \(plan.provider.id)/\(plan.request.model) not probed: \(why)")
    }

    /// The record is saved under the version key, the request finished, and the owner told the level with each step's mark
    /// (`model <p/m>: <level> (streaming ✓, context 64k ✓, tools 19/20 ✓, smoke ✓)`). A record that cannot be saved fails the
    /// request instead (never `done` without its record).
    func modelProbeFinished(_ plan: ModelProbePlan, steps: [ProbeStepResult]) {
        healthTasks[Self.modelProbeTaskName(plan.request.id)] = nil
        let now = clock()
        let level = ModelProbe.level(of: steps)
        let summary = ModelProbe.summary(steps)
        let record = ModelProbeRecord(provider: plan.provider.id, model: plan.request.model, adapterVersion: plan.adapterVersion,
                                      cliVersion: plan.cliVersion, level: level, steps: steps, declaredContext: nil, probedAt: now)
        do {
            try store.saveProbe(record)
        } catch {
            modelProbeFailed(plan, why: "the probe record could not be saved: \(error)")
            return
        }
        attempt { try store.finishProbeRequest(id: plan.request.id, status: .done) }
        let title = "model \(plan.provider.id)/\(plan.request.model): \(level.rawValue)"
        attempt { try store.notifyOwner(companyId: plan.companyId, title: title, body: "\(title) (\(summary))", now: now) }
        log("model probe \(plan.provider.id)/\(plan.request.model): \(level.rawValue) (\(summary))")
    }
}
