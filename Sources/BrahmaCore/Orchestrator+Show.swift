import Foundation

extension Orchestrator {
    /// Plan C Task C4c: the owner lane (design §2.3). At most `ConciergeCaps.laneSize` concierge runs at a time, outside every
    /// company's mode concurrency; a run starts only when nothing holds admission (`held`: the owner's stop, an engine hold,
    /// secrets not loaded), the request's company has its five-hour gate open and is not past its weekly reserve, and the Mac has
    /// room (`OwnerLane.tryAdmit`: the safety cap and memory pressure). The stored values are read from the engine's vault before
    /// the run; a vault that can't give them expires the request (fail closed). Under the owner's hold on claude updates it
    /// waits for a tested claude build first (`conciergeBuildGate`, S7c fix round 1, I1).
    func conciergeTick(cfg: SchedulerConfig, decisions: [String: UsageDecision], paceStrict: Set<String>, held: Bool,
                       pressure: MemoryPressure) {
        guard !held, conciergeTasks.count < ownerLane.capacity else { return }
        guard let request = try? store.nextConciergeRequest(), conciergeTasks[request.id] == nil else { return }
        guard let holdClaudeUpdates = conciergeBuildGate(request) else { return }
        let usage: UsageDecision = paceStrict.contains(request.companyId)
            ? .closed(until: clock().addingTimeInterval(Self.usageRetry)) : decisions[request.companyId] ?? .open
        let children = runningCount() + otherChildren + previewChildren + conciergeTasks.count
        guard ownerLane.tryAdmit(request.id, store: store, usage: usage, pressure: pressure, children: children,
                                 safetyCap: cfg.safetyCap) else { return }
        let (store, runner, paths, mcp, env, vault, records, lane, blocking, clock) =
            (self.store, self.runner, self.paths, self.mcpExecutable, self.mcpEnvironment, self.vault, self.turnRecordDirectory,
             self.ownerLane, self.blocking, self.clock)
        conciergeTasks[request.id] = Task.detached { [self] in
            defer { lane.finish(request.id) }
            let known: [(name: String, value: String)]? = await blocking.run {
                try? store.allKnownSecretValues(companyId: request.companyId, vault: vault)
            }
            if let known {
                let outcome = await ConciergeRun.perform(store: store, runner: runner, paths: paths, request: request, mcpExecutable: mcp,
                                                         mcpEnvironment: env, knownValues: known, turnRecordDirectory: records,
                                                         blocking: blocking, clock: clock, holdClaudeUpdates: holdClaudeUpdates)
                if case .expired(let why) = outcome { log("concierge request \(request.number) of \(request.companyId) expired: \(why)") }
            } else {
                attempt {
                    try store.writer.write { db in
                        try Store.expireShowRequest(db: db, request, reason: "the stored secrets could not be read to check the answer",
                                                    now: clock())
                    }
                }
            }
            await conciergeDone(request.id)
        }
    }

    func conciergeDone(_ requestId: String) { conciergeTasks[requestId] = nil }

    /// Plan S Task S7c fix round 1 (I1): under the owner's hold on claude updates the concierge, like an agent's turn
    /// (`requireBuildTested`), never runs on a claude build without a canary pass (any shape). The request stays open until the
    /// build passed: the engine's own canary runs (start and the watch, `canaryWanted`) verify the running build. A hold that
    /// cannot be read, or a CLI that cannot be fingerprinted under the hold, refuses the request (expired, fail closed).
    /// Returns the hold for the run's `claude`; nil when the request does not run now. Without a canary gate (no CLI to
    /// fingerprint) nothing is gated, as for agents' turns.
    ///
    /// The hold is read once here, when the run is admitted, and that value goes to the run (`ConciergeRun.perform`): the
    /// hold applies to runs admitted after it is set, and a run already admitted keeps the value it was admitted with. These
    /// are the semantics of an agent's turn, whose launch reads the hold once (S7c fix round 1, M4).
    ///
    /// When no canary is wanted or asked for the running build during `conciergeBuildCheckWatches` watches in a row (the
    /// standard shape cannot be compiled, or its key cannot be computed), the request expires with the reason the owner sees
    /// (S7c fix round 2, m4), where it would otherwise wait forever.
    func conciergeBuildGate(_ request: ShowRequest) -> Bool? {
        let held: Bool
        do { held = try store.holdClaudeUpdates() } catch {
            refuseConcierge(request, "the owner's hold on claude updates could not be read")
            log("the owner's hold on claude updates could not be read: \(error)")
            return nil
        }
        guard held, let gate = sandboxCanary else { return held }
        let fp: CLIFingerprint
        do { fp = try cliFingerprint(gate: gate) } catch {
            refuseConcierge(request, "claude updates are held and the claude build could not be identified")
            log("concierge: the claude build could not be fingerprinted: \(error)")
            return nil
        }
        guard store.claudeBuildTested(cliKey: fp.key) else {
            if conciergeBuildUnchecked(cliKey: fp.key) {
                let why = canaryWatchProblem.map { Store.flat($0, max: 300) } ?? "no sandbox check could be scheduled for it"
                refuseConcierge(request, "waiting for the sandbox check of the new claude build failed: \(why)")
                return nil
            }
            if canaryLogged.insert("concierge|" + fp.key).inserted {
                log("claude updates are held and this claude build has no canary pass; the concierge waits for the canary")
            }
            return nil
        }
        conciergeUncheckedBuild = nil
        return true
    }

    /// How many watches of the canary keys in a row may pass with no canary wanted or asked for the running build before a
    /// concierge request waiting on it expires (S7c fix round 2, m4): five minutes at the default 60-second watch.
    static let conciergeBuildCheckWatches = 5

    /// Whether no canary for `cliKey` has been wanted (the prewarm and the watch), asked for by an agent, or kept in back-off
    /// after a stale shape for `conciergeBuildCheckWatches` finished watches since that was first seen.
    private func conciergeBuildUnchecked(cliKey: String) -> Bool {
        let keys = Array(canaryWanted.values) + Array(canaryWaiting.values) + Array(canaryStaleSpecKeys.values)
        if keys.contains(where: { canaryCliKeys[$0.text] == cliKey }) {
            conciergeUncheckedBuild = nil
            return false
        }
        guard let seen = conciergeUncheckedBuild, seen.cliKey == cliKey else {
            conciergeUncheckedBuild = (cliKey, canaryWatches)
            return false
        }
        return canaryWatches - seen.since >= Self.conciergeBuildCheckWatches
    }

    private func refuseConcierge(_ request: ShowRequest, _ reason: String) {
        let now = clock()
        attempt { try store.writer.write { db in try Store.expireShowRequest(db: db, request, reason: reason, now: now) } }
        log("concierge request \(request.number) of \(request.companyId) refused: \(reason)")
    }
}
