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
    func modelProbeTick(now: Date, held: Bool) {
        guard let gate = modelProbe, !engineStoppedNow, !held else { return }
        guard !healthTasks.keys.contains(where: { $0.hasPrefix(Self.modelProbeTaskPrefix) }) else { return }
        let request: ModelProbeRequest
        do {
            guard let claimed = try store.claimNextQueuedProbe() else { return }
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
        let smoke = ProbeSmoke.Inputs(gateway: gate.gateway, runner: gate.runner, baseURL: gate.baseURL, claudeProxy: gate.claudeProxy,
                                      enginePaths: paths, environment: sandboxEnvironment, hookExecutable: mcpExecutable,
                                      fixture: gate.smokeFixture, clock: gate.clock, timeout: gate.thresholds.smokeTimeout)
        log("model probe \(plan.provider.id)/\(plan.request.model) started for company \(plan.companyId)")
        healthTasks[name] = Task.detached { [self] in  // scope-escape: the probe sends provider requests and runs claude off the tick, like the canary
            var steps = await probe.runGatewaySteps(provider: plan.provider, model: plan.request.model, companyId: plan.companyId)
            if !Task.isCancelled, steps.count == 3, steps.allSatisfy(\.passed) {
                steps.append(await ProbeSmoke.run(provider: plan.provider, model: plan.request.model, companyId: plan.companyId, inputs: smoke,
                                                  log: { [self] in self.log($0) }))
            }
            if Task.isCancelled { await modelProbeStopped(plan) } else { await modelProbeFinished(plan, steps: steps) }
        }
    }

    static func modelProbeTaskName(_ requestId: String) -> String { modelProbeTaskPrefix + requestId }

    /// The owner's stop: every running probe is cancelled (its request goes back to the queue, `modelProbeStopped`).
    func cancelModelProbes() {
        for (name, task) in healthTasks where name.hasPrefix(Self.modelProbeTaskPrefix) { task.cancel() }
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
    @discardableResult
    func queueModelProbeIfNeeded(provider: Provider, model: String, companyId: String, requestedBy: String, now: Date) throws -> String? {
        if try modelProbeRecord(provider: provider, model: model, now: now) != nil { return nil }
        return try store.queueProbe(provider: provider.id, model: model, requestedBy: requestedBy, companyId: companyId, now: now)
    }

    /// Cut short by the owner's stop: the request goes back to the queue and runs again after the resume.
    func modelProbeStopped(_ plan: ModelProbePlan) {
        healthTasks[Self.modelProbeTaskName(plan.request.id)] = nil
        attempt { try store.requeueProbe(id: plan.request.id) }
        log("model probe \(plan.provider.id)/\(plan.request.model) cut short by the owner's stop; it runs again after the resume")
    }

    /// The record is saved under the version key, the request finished, and the owner told the level with each step's mark
    /// (`model <p/m>: <level> (streaming ✓, context 64k ✓, tools 19/20 ✓, smoke ✓)`).
    func modelProbeFinished(_ plan: ModelProbePlan, steps: [ProbeStepResult]) {
        healthTasks[Self.modelProbeTaskName(plan.request.id)] = nil
        let now = clock()
        let level = ModelProbe.level(of: steps)
        let summary = ModelProbe.summary(steps)
        let record = ModelProbeRecord(provider: plan.provider.id, model: plan.request.model, adapterVersion: plan.adapterVersion,
                                      cliVersion: plan.cliVersion, level: level, steps: steps, declaredContext: nil, probedAt: now)
        attempt { try store.saveProbe(record) }
        attempt { try store.finishProbeRequest(id: plan.request.id, status: .done) }
        let title = "model \(plan.provider.id)/\(plan.request.model): \(level.rawValue)"
        attempt { try store.notifyOwner(companyId: plan.companyId, title: title, body: "\(title) (\(summary))", now: now) }
        log("model probe \(plan.provider.id)/\(plan.request.model): \(level.rawValue) (\(summary))")
    }
}
