# Plan R — Task 0 inventory and spikes

Ledger, not product docs. Generated on `main` **f1c9b943** (Plan G merged), branch `planR`, 2026-12-13.
Toolchain: Apple Swift **6.4.2** (`swift-driver 1.168.6`), Xcode at `/Applications/Xcode.app`, macOS 27.2.1 (26B131), arm64.

- **Spec:** the plan header points at `/Users/chandra/agent-company/.claude/worktrees/plan-refactor-polish/...` (old worktree).
  The spec exists in this repo: `docs/superpowers/specs/2026-11-21-restructure-service-design.md` (471 lines). Later tasks cite it there.
- **Method notes.** Tables (a), (b), (e) are read from the source by hand with `grep -n`; (c) from `ls`/`wc`; (d) by a
  script (declared top-level type names per directory, comments and string literals stripped, then cross-directory
  identifier references; 0 ambiguous names). The scripts live in the scratchpad, not in the repo; Task 13 re-runs the
  same method.

## Size baseline (f1c9b943)

| Target | Swift files | Lines |
|---|---|---|
| BrahmaCore | 459 | 122,705 |
| BrahmaSafety | 62 | 14,484 |
| BrahmaAppModel | 143 | 24,518 |
| BrahmaApp | 108 | 17,850 |
| brahma (CLI) | 57 | 7,329 |
| BrahmaMapKit | 9 | 2,703 |
| brahma-pdf | 1 | 1,628 |
| BrahmaKeychain | 3 | 566 |
| brahma-helper | 1 | 8 |
| Tests (all) | 560 | — |
| Tests/BrahmaCoreTests | 404 `.swift` (plan said 189) | — |

`Orchestrator.swift` is **2,847** lines; with its 20 `Orchestrator+*.swift` extensions, **6,629** lines (6,715 with
`OrchestratorLock.swift`). The plan's target is ≤ 600 for `Orchestrator.swift` after Task 11.

---

## (a) `schedule(now:)` step list — `Sources/BrahmaCore/Orchestrator.swift:746–1073`

`tick()` (`:736`) wraps `schedule(now: clock())` in `EngineGitGuard.$engine.withValue(engineId)` and logs a thrown error.
The tick is synchronous on the actor (no `await`). **51 steps**, in order. "Spec §6.2" is the participant the spec
assigned; **NEW** marks a step the spec's 20-row table does not have (added by C, X1, X6a, DB-1, S or Ruling 23 after
the spec's base `planC-collab` 91e84e9).

| # | Line | Call | Defined at | Gate as written today | Spec §6.2 participant |
|---|---|---|---|---|---|
| 1 | 748–749 | `store.engineStopped()`, `enforceStop(stopped, now:)` | `Safety/EmergencyStop.swift:87`, `Orchestrator+Stop.swift:14` | — (it is the stop) | 1 `StopStep` |
| 2 | 752 | `reloadSecretsIfDue()` → `secretsPending` | `Orchestrator.swift:1077` | — | 2 `SecretsStep` |
| 3 | 754 | `store.accrueActiveTime(now:)` | `Engine/CompanyClock.swift:78` | — | 3 `HealthStep` |
| 4 | 755 | `healthTick(now:)` | `Orchestrator+Health.swift:66` | — | 3 `HealthStep` |
| 5 | 758 | `held = stopped != nil ‖ engineHold() != nil ‖ secretsHeld ‖ secretsPending` | `Engine/EngineHealth.swift:129` | — | `TickContext.held` |
| 6 | 759–760 | `memory.current`, `logPressure` | `Orchestrator.swift:1145` | — | 3 `HealthStep` (`lastPressure`) |
| 7 | 762–771 | `cfg.planTier`, `cfg.ownerReserve`, **`pacingPreset()` → `cfg.turnCeiling`** (X1 T15), `ownerTimeZone()`, `companies()` | `Orchestrator+Pacing.swift:11` | — | `TickContext` (**NEW fields**: preset, ownerZone) |
| 8 | 775–777 | **`taintHoldTick(now:)`** → `taintHeld`, `taintUnknown` (Ruling 23 / FW-1) | `Orchestrator.swift:2471` | — | **NEW** `TaintHoldStep`; feeds merge, release, admission, dispatch gates |
| 9 | 779 | **`sleepGuard.update(running: awakeWork, …)`** | `Safety/SleepGuard.swift:49` | — | **NEW** (spec put SleepGuard on `TaskRegistry.awakeWork`, not a step) |
| 10 | 780 | `store.usageCalibration()` | — | — | `TickContext` |
| 11 | 782–783 | `releaseOrphanUltraReservations`, `openReservationLE()` | `Modes/UltraReservation.swift:113` | — | 4 `UltraReservationStep` |
| 12 | 787 | `store.reapLeases(now:)` → `reaped` | `Store/Store+Leases.swift:251` | — | 5 `LeaseStep` |
| 13 | 789 | `store.reapKBLeases(now:)` | `Store/Store+Handbook.swift:532` | — | 5 `LeaseStep` |
| 14 | 790 | `leaseMaintenance(…, reaped: stopped == nil ? reaped : [], held:)` | `Orchestrator+Leases.swift:40` | param `held`; reaped emptied under stop | 5 `LeaseStep` |
| 15 | 793 | `store.sweepSecretUses(now:)` | `Store/Store+Secrets.swift:451` | — | 5 `LeaseStep` |
| 16 | 796 | `restoreMarkerTick(companies:)` | `Orchestrator+Restore.swift:18` | `stopped == nil` | 6 `RestoreMarkerStep` |
| 17 | 799 | `store.wakeDueNotices` | `Store/Store+WorkItems.swift:828` | — | 7 `SweepStep` |
| 18 | 802 | `store.sweepReviews` | `Store/Store+Review.swift:80` | — | 7 `SweepStep` |
| 19 | 805 | `store.sweepAsks` | `Store/Store+AskLifecycle.swift:25` | — | 7 `SweepStep` |
| 20 | 808 | **`store.sweepShowRequests(companyId:)`** per company (C4c) | `Show/ShowRequests.swift:248` | — | **NEW**, inside 7 `SweepStep` |
| 21 | 812 | **`idleRitualCompanies(preset, …)`** (X1 T15) | `Orchestrator+Pacing.swift:103` | — | **NEW** context; used by 23 and 29 |
| 22 | 813 | `store.enforceTimeboxes` | `Store/Store+Sprints.swift:269` | — | 7 `SweepStep` |
| 23 | 814 | `store.postStandups(now:, skipping: idleRituals)` | `Store/Store+Sprints.swift:297` | skips idle companies | 7 `SweepStep` |
| 24 | 817–822 | `store.sweepLiveness` every `Liveness.scanInterval` active s | `Store/Store+Liveness.swift:28` | per-company interval | 7 `SweepStep` (`lastLiveness`) |
| 25 | 826–828 | `MemoryIngest.run` per company | `Memory/MemoryIngest.swift:34` | `stopped == nil && !store.secretsHeld` | 8 `KnowledgeStep` |
| 26 | 832 | **`gateTick(companies:, now:)`** (C3b gate requests + share sweep) | `Orchestrator.swift:1097` | internal | **NEW** — sits **between** ingest and the handbook skeleton, so it splits spec row 8 |
| 27 | 834–841 | `store.ensureHandbookSkeleton` once per company per start | `Store/Store+Handbook.swift:553` | — | 8 `KnowledgeStep` (`handbookSkeletons`) |
| 28 | 847–854 | `HandbookRefresh.run` every `AutoPages.interval` | `Handbook/AutoPages.swift:507` | `!HandbookRefresh.isHeld(stopped:, secretsHeld:)` | 8 `KnowledgeStep` (`lastHandbookRefresh`) |
| 29 | 857–859 | `store.scheduleAudit` | `Store/Store+Audit.swift:284` | `c.status == .running && !idleRituals.contains` | 9 `AuditStep` |
| 30 | 862–870 | timed blocker expiry (`usageLimit`/`turnBudget`/`retry`) | inline | — | 10 `BlockerExpiryStep` |
| 31 | 873 | `timersTick(now:, companies:)` | `Orchestrator+Timers.swift:10` | — | 11 `TimerStep` |
| 32 | 876 | `pushTick(now:)` | `Orchestrator+Timers.swift:80` | — | 12 `PushStep` |
| 33 | 879–885 | blocking counts (`blockingCounts`, `pendingReviewCounts`) | inline | — | admission input |
| 34 | 891–994 | usage gate loop: `latestRateLimit`, `dayStartForTick`, **`providerPolicyAllowsSubscription`**, **`readOwnerPresence`**, **`gatewayAgentIds`**, **`billingStep`** (`gatewayOpen`/`capReached`/`policyOff`/`subscription`), **`releaseUsageHolds`**, `blockForUsage`, **`dailyShareStep`**, pace | `Orchestrator+Gateway.swift:49–128`, `+Pacing.swift:19–80` | per company | 13 `UsageStep` (+ **NEW** billing, presence, daily share; produces `decisions`, `paceClosed`, `paceStrict`, **`subscriptionDecisions`**, **`gatewayAgents`**) |
| 35 | 997–1004 | per-agent turn budget | inline | — | 13 `UsageStep` |
| 36 | 1007 | `startChecks(…, held:, pressure:)` | `Orchestrator+Checks.swift:26` | param `held` | 14 `CheckStep` |
| 37 | 1009 | `mainGuardTick(now:, held:, companies:)` | `Orchestrator+Merge.swift:37` | param `held` | 15 `MainGuardStep` |
| 38 | 1012–1013 | `startMerges(…, companies: taintUnknown ? [] : companies − taintHeld)` | `Orchestrator+Merge.swift:11` | param `held` + **taint filter** | 16 `MergeStep` |
| 39 | 1015 | `previewTick(held:)` | `Orchestrator+Preview.swift:13` | param `held` | 17 `PreviewStep` |
| 40 | 1017 | `smokeTick(…, held:)` | `Orchestrator+Release.swift:14` | param `held` | 18 `SmokeStep` |
| 41 | 1019–1020 | `releaseTick(…, companies: taint-filtered)` | `Orchestrator+Release.swift:105` | param `held` + **taint filter** | 19 `ReleaseStep` |
| 42 | 1022 | `infraCooldown` expiry | inline | — | Admission |
| 43 | 1025–1028 | `ready`, `agentsLockedOutByMerges` | inline | — | Admission |
| 44 | 1032 | **`canaryWatch()`** (S7c) | `Orchestrator+Canary.swift:131` | — | 20 `CanaryStep` (**NEW** sub-step) |
| 45 | 1033 | `canaryTick(ready:, companies:)` → `canaryHeldIds` | `Orchestrator+Canary.swift:290` | — | 20 `CanaryStep` |
| 46 | 1035 | **`modelProbeTick(now:, held:, taintUnknown:, taintHeld:)`** (X1 T13) | `Orchestrator+ModelProbe.swift:49` | params | **NEW** `ModelProbeStep` (after canary, before candidates) |
| 47 | 1036–1046 | candidates, `Scheduler.select(…, gatewayAgents:)`, `launch` | `Orchestrator.swift:1157` | `!taintUnknown`, taint, canary, merge holders | Admission |
| 48 | 1050 | **`conciergeTick(cfg:, decisions: subscriptionDecisions, paceStrict:, held:, pressure:)`** (C4c owner lane) | `Orchestrator+Show.swift:10` | params | **NEW** `ConciergeStep` (between admission and dispatch) |
| 49 | 1054–1066 | `dispatchTick(…)` | `Orchestrator+Leases.swift:101` | `!held && !taintUnknown`; free slots ∩ `turnRoom` | Dispatch |
| 50 | 1069–1070 | **`measureTick(…)`** (X6a T5; runs under a stop too) | `Orchestrator+Measure.swift:7` | none (reads only) | **NEW** `MeasureStep` |
| 51 | 1072 | **`store.optimizeIfDue(now:)`** (DB-1) | `Store/Store+Maintenance.swift:33` | — | **NEW** `OptimizeStep` |

**Pinned step-id order for `TickOrderTests.orderIsPinned` (Task 9), regenerated:**
`stop, secrets, health, taintHold, sleepGuard, ultraReservations, leases, restoreMarker, sweeps, memoryIngest, gate,
handbook, audits, blockerExpiry, timers, push, usage, checks, mainGuard, merge, preview, smoke, release, canary,
modelProbe, admission, concierge, dispatch, measure, optimize` — **30 ids** (spec: 22). The spec's `knowledge` must split
into `memoryIngest` and `handbook` around `gate`, or the order changes.

**Recovery order (`start()`, `Orchestrator.swift:397–549`) for `RecoveryOrderTests` (Task 10 Step 3).** Today's literal
order (the plan's list has 12 items; today has 29): `FileLimit.raise`, log tools/helper, first secrets load (Blocking),
`endOrphanConciergeRuns`, `DataHomeGuard.validate`, `SourceTreeGuard.validate` + warnings, `DataHomeGuard.lockDown`,
`HelperClient.removeStaleCallDirs`, (with a canary gate) `SandboxCanary.sweepStale` + `canaryPrewarm()`,
`Sentinel.write`, gateway prefix `establish`, leftovers reap (`TurnRecords.reap`), `clearOwnerPresence`,
`clearModelProbeBlock`, `recordGatewayStatus`, `recoverInterruptedTurns`, `recoverChecks`, `recoverSmokes`,
`releaseExecutor.recover`, `recoverMerges`, `mergeQueue.recover` per company, `CompanyHooks.install`,
`PendingTaint.sweepTemporaries` + `absorbPendingTaint`, `markLabsForTaintFlags`, `ExtensionTry.sweepStale` +
`BuiltinExtensions.materialize`, `SystemTimers.ensure` + `ensuredTimerCompanies`, `startWALShipping`,
`sweepStaleEngineRequests`, `startRequestPump`.

**Shutdown (`shutdown(bound:)`, `:693`).** Steps: litestream, sleep guard, then every task slot (turns, health, git,
check, merge, timer, smoke, release, concierge, secrets reload, push, stop observers, preview pass, **engine requests
pump**), previews `stopAll`, runner `waitForChildren`, **model gateway stop**; then `clearOwnerPresence`,
`clearModelProbeBlock`, `setGatewayStatus(nil)`, and the past-bound kill. Note: `gateTask` and `taintRetryTask` are in
`isIdle` but **not** cancelled in `shutdown` — `TaskRegistry` must reproduce that exactly (or the difference is a
deliberate fix, raised to the controller).

---

## (b) `Orchestrator` stored members → participant

**120 stored members** (105 plain `let`/`var` + **15** task slots with `didSet { resumeIdleWaitersIfIdle() }`; the spec
says 12 task maps). All are declared in `Orchestrator.swift` (lines 14–245 and 584–618). Computed: `engineGit`,
`otherChildren`, `previewChildren`, `awakeWork`, `isIdle`.

**Task slots (→ `TaskRegistry`, Task 9).** Dictionaries (9): `tasks` (turns), `healthTasks`, `gitTasks`, `checkTasks`,
`mergeTasks`, `timerTasks`, `conciergeTasks`, `smokeTasks`, `releaseTasks`. Single (6): `secretsTask`, `gateTask`,
`taintRetryTask`, `pushTask`, `stopObserverTask`, `previewTask`. Not in `isIdle` (runs for the engine's life):
`requestPump`, `walShipper`.

| Proposed owner | Members |
|---|---|
| Orchestrator (dependencies, injected, stay) | `store`, `runner`, `paths`, `config`, `clock`, `memory`, `connectivity`, `disk`, `exec`, `claudePath`, `vault`, `blocking`, `engineId`, `logSink`, `tools`, `helperBinary`, `helper`, `backupTools`, `walSleeper` |
| Orchestrator (idle machinery → `TaskRegistry`) | `idleWaiters`, `nextIdleWaiter` |
| 1 `StopStep` | `engineStoppedNow`, `stopObserved`, `stopObserverTask`, `stopObservers`, `stopPollSleep` |
| 2 `SecretsStep` | `secretsTask` |
| 3 `HealthStep` | `health`, `healthTasks`, `lastPressure`, `unrecordedTurns` (used by `+Health`), `infraCooldown` (written in `+Health` and `+Gateway`, read by admission: **shared**, keep on the actor) |
| **NEW** `TaintHoldStep` | `taintHoldMemory`, `taintHoldLatch`, `taintHoldsUnreadableAlerted`, `taintRetryTask` |
| **NEW** sleep guard | `sleepGuard` (also a shutdown step) |
| 5 `LeaseStep` | `lastSweep`, `worktreeFailures`, `gitTasks` (also used by `+Restore`, `+Merge`, `+Stop`: **shared**) |
| 6 `RestoreMarkerStep` | `ignoredRestoreMarker`, `staleRestoreEventsExpired`, `restoreHooks` |
| 7 `SweepStep` | `lastLiveness` |
| 8a `MemoryIngestStep` / 8b `HandbookStep` | `handbookSkeletons`, `lastHandbookRefresh` |
| **NEW** `GateStep` (C3b) | `gateTask`, `lastShareSweep` |
| 11 `TimerStep` | `timerTasks`, `ensuredTimerCompanies`, `timerJobs` |
| 12 `PushStep` | `pushDispatcher`, `pushTask` |
| 13 `UsageStep` (+ X1 billing) | `loggedPaceClosed`, **`subscriptionOpenByCompany`**, **`loggedPolicyClosed`**, **`loggedUnattended`**, **`recordedOwnerAway`**, **`ownerPresence`** (also read by `+Canary`), **`engineGateway`**, **`gatewayProblem`**, **`gatewayPrefix`** (gateway members are also turn-launch and shutdown state) |
| 14 `CheckStep` | `checkTasks`, `checkRunner`, `checkBaseEnvironment` |
| 15 `MainGuardStep` | `mainBlocked` (read by `+Leases` dispatch: **shared**) |
| 16 `MergeStep` | `mergeQueue` (public), `mergeTasks`, `mergeBackoff`, `mergeFaults`, `mergeCheckDeferrals` |
| 17 `PreviewStep` | `previewRunner`, `previewTask`, **`lastPreviewTickWasDemo`** |
| 18 `SmokeStep` | `smokeChecks`, `smokeSlots` (public), `smokeTasks`, `smokeBackoff` |
| 19 `ReleaseStep` | `releaseExecutor` (public), `releaseTasks` |
| 20 `CanaryStep` | `sandboxCanary`, `canaryWaiting`, `canaryLogged`, `canaryFailedAt`, `canaryFailures`, `canarySettings`, `fingerprintCache`, `probesDigestCache`, **`canaryGatewayRoutes`**, **`canaryWanted`**, **`canarySpecs`**, **`canarySpecShapes`**, **`canaryCliKeys`**, **`buildWaiting`**, **`canaryWatchedAt`**, **`canaryStaleSpecKeys`** (also `+Show`), **`canaryWatches`**, **`canaryWatchProblem`** |
| **NEW** `ModelProbeStep` | `modelProbe`, `modelProbeRecovered`, `modelProbeCanaryWait`, `modelProbeCanaryBlockLogged` |
| **NEW** `ConciergeStep` | `conciergeTasks`, `ownerLane`, `conciergeUncheckedBuild` |
| **NEW** `MeasureStep` | `measureRecorder` |
| Admission (stays) | `runningByCompany`, `tasks`, `infraCooldown` |
| Dispatch (stays) | `dispatching`, `dispatchBackoff`, `lastDispatch` |
| `TurnLauncher` (Task 11) | `mcpExecutable`, `mcpEnvironment`, `profileCeiling`, `sandboxEnvironment`, `planSelector`, `turnExpectations`, `transcripts` |
| Start/stop only (WAL, request pump) | `walShipper`, `requestPump` |

**Shared state** (read or written by more than one step): `infraCooldown`, `gitTasks`, `mainBlocked`, `ownerPresence`,
`canaryStaleSpecKeys`, `engineGateway`, `runningByCompany`. Task 9 must decide where each lives (the actor, or the
`TickContext`) before Task 10's extraction.

---

## (c) Store files → target

`Sources/BrahmaCore/Store/` holds **72** files (spec §9 counted a Store core of ≈ 16). **62** of them declare
`extension Store`; **54 more `extension Store` files live outside `Store/`** across 20 directories (spec: 26), plus 3 in
`Orchestrator*.swift` (`Orchestrator.swift`, `+Budget`, `+Review`). Under R-L3 those 54 go with their directory.

Proposed BrahmaStore core = **18 files, 5,215 lines** (`Migrations.swift` alone is 2,297). 11 files are new since the
spec's list (marked).

| File | Lines | Target | Note |
|---|---|---|---|
| `ArtifactStaging.swift` | 85 | BrahmaDomain/Refs |  **not in spec §6.3 list** |
| `Migrations+DB.swift` | 33 | BrahmaStore | `registerPlanDB1` |
| `Migrations+GateProof.swift` | 14 | BrahmaStore | `registerGateProof` |
| `Migrations+Measure.swift` | 55 | BrahmaStore | `registerPlanX6a` |
| `Migrations+PR.swift` | 263 | BrahmaStore | `registerPlanX8` |
| `Migrations+PlanO.swift` | 96 | BrahmaStore | `registerPlanO` |
| `Migrations+PlanS.swift` | 57 | BrahmaStore | `registerPlanS` (last) |
| `Migrations+Rebuild.swift` | 143 | BrahmaStore | DB-1 table-rebuild helper |
| `Migrations.swift` | 2297 | BrahmaStore | migrator; registers every plan |
| `Store+ArtifactDigest.swift` | 56 | BrahmaDomain/Refs |  **not in spec §6.3 list** |
| `Store+Artifacts.swift` | 470 | BrahmaDomain/Refs |  |
| `Store+AskLifecycle.swift` | 319 | BrahmaDomain/Inbox |  |
| `Store+Asks.swift` | 930 | BrahmaDomain/Inbox |  |
| `Store+Attrition.swift` | 312 | BrahmaDomain/Lifecycle |  |
| `Store+Audit.swift` | 560 | BrahmaDomain/Work |  |
| `Store+Digest.swift` | 66 | BrahmaDomain/Owner |  |
| `Store+Engine.swift` | 22 | BrahmaStore | engine row (refs `DoctorReport`) |
| `Store+Extensions.swift` | 193 | BrahmaDomain/Extensions |  |
| `Store+Gateway.swift` | 789 | BrahmaDomain/Billing/Gateway |  **not in spec §6.3 list** |
| `Store+Grants.swift` | 397 | BrahmaDomain/Access |  |
| `Store+Handbook.swift` | 585 | BrahmaDomain/Handbook |  |
| `Store+Hosting.swift` | 98 | BrahmaDomain/Hosting |  |
| `Store+HumanTasks.swift` | 350 | BrahmaDomain/Owner |  |
| `Store+IssueComments.swift` | 209 | BrahmaDomain/PR (or BrahmaGit: Task 5 decides; `MergeQueue` refs PR types) | Plan X8 **not in spec §6.3 list** |
| `Store+Leases.swift` | 374 | BrahmaDomain/Work |  |
| `Store+Liveness.swift` | 234 | BrahmaDomain/Work |  |
| `Store+MCPAuth.swift` | 153 | BrahmaDomain/Turns |  |
| `Store+MainGuard.swift` | 320 | BrahmaGit | spec §6.3 |
| `Store+Maintenance.swift` | 47 | BrahmaStore | DB-1 `optimizeIfDue` (**NEW**) |
| `Store+MapFeed.swift` | 196 | BrahmaDomain/Messaging |  |
| `Store+Memory.swift` | 130 | BrahmaDomain/Memory |  |
| `Store+MemoryEntries.swift` | 333 | BrahmaDomain/Memory |  |
| `Store+Merge.swift` | 453 | BrahmaGit | spec §6.3 |
| `Store+MergeQueue.swift` | 613 | BrahmaGit | spec §6.3 |
| `Store+MergeSettings.swift` | 200 | BrahmaGit | spec §6.3 |
| `Store+Messaging.swift` | 135 | BrahmaStore | channels/messages |
| `Store+ModeRequests.swift` | 158 | BrahmaDomain/Modes |  |
| `Store+Modes.swift` | 257 | BrahmaDomain/Modes |  |
| `Store+Notices.swift` | 76 | BrahmaStore | owner prefs + notices (refs `OwnerPrefs`, `OwnerNotice`, `TimerSchedule`) |
| `Store+Org.swift` | 235 | BrahmaDomain/Org |  |
| `Store+OwnerGuard.swift` | 167 | BrahmaDomain/Safety (canary rows) |  |
| `Store+OwnerView.swift` | 74 | BrahmaDomain/Owner |  |
| `Store+OwnerWork.swift` | 20 | BrahmaDomain/Owner |  |
| `Store+PR.swift` | 387 | BrahmaDomain/PR (or BrahmaGit: Task 5 decides; `MergeQueue` refs PR types) | Plan X8 **not in spec §6.3 list** |
| `Store+PRActionApproval.swift` | 140 | BrahmaDomain/PR (or BrahmaGit: Task 5 decides; `MergeQueue` refs PR types) | Plan X8 **not in spec §6.3 list** |
| `Store+PRFeedback.swift` | 157 | BrahmaDomain/PR (or BrahmaGit: Task 5 decides; `MergeQueue` refs PR types) | Plan X8 **not in spec §6.3 list** |
| `Store+PRLanding.swift` | 208 | BrahmaDomain/PR (or BrahmaGit: Task 5 decides; `MergeQueue` refs PR types) | Plan X8 **not in spec §6.3 list** |
| `Store+PRMerge.swift` | 128 | BrahmaDomain/PR (or BrahmaGit: Task 5 decides; `MergeQueue` refs PR types) | Plan X8 **not in spec §6.3 list** |
| `Store+Pacing.swift` | 171 | BrahmaDomain/Billing |  **not in spec §6.3 list** |
| `Store+Preview.swift` | 341 | BrahmaDomain/Preview |  |
| `Store+Push.swift` | 103 | BrahmaDomain/Owner |  |
| `Store+Release.swift` | 975 | BrahmaDomain/Release |  |
| `Store+RemoteMain.swift` | 92 | BrahmaDomain/PR (or BrahmaGit: Task 5 decides; `MergeQueue` refs PR types) | Plan X8 **not in spec §6.3 list** |
| `Store+ResourcePurge.swift` | 801 | BrahmaDomain/Resources |  |
| `Store+Resources.swift` | 957 | BrahmaDomain/Resources |  |
| `Store+Review.swift` | 345 | BrahmaDomain/Work |  |
| `Store+Sandbox.swift` | 219 | BrahmaDomain/Sandbox |  |
| `Store+Secrets.swift` | 856 | BrahmaStore | secrets metadata (refs `GitWorkspace`, `HandoffDraft`, `LandingSwitch`, `ToolError`, `Redactor`, `SecretVault`) |
| `Store+Sessions.swift` | 282 | BrahmaStore | sessions (refs `MessageRouter`) |
| `Store+Sprints.swift` | 449 | BrahmaDomain/Work |  |
| `Store+StallReport.swift` | 169 | BrahmaDomain/Owner |  |
| `Store+Taint+Memory.swift` | 87 | BrahmaDomain/Safety (taint) |  |
| `Store+Taint.swift` | 802 | BrahmaDomain/Safety (taint) |  |
| `Store+Timers.swift` | 88 | BrahmaDomain/Timers |  |
| `Store+Transcripts.swift` | 62 | BrahmaStore | transcripts |
| `Store+UltraApprovals.swift` | 165 | BrahmaDomain/Modes |  |
| `Store+Usage.swift` | 47 | BrahmaStore | usage/rate limits (refs `RateLimitInfo`) |
| `Store+Vacancies.swift` | 84 | BrahmaDomain/Org |  |
| `Store+Verification.swift` | 558 | BrahmaDomain/Work |  |
| `Store+WorkItems.swift` | 845 | BrahmaDomain/Work |  |
| `Store+WorkspacePaths.swift` | 85 | BrahmaStore | S15-R6 workspace path repair (**NEW**) |
| `Store.swift` | 645 | BrahmaStore | class, init, open-time guards (DB-1 G1), company/agent reads |

Counts: BrahmaStore 18, BrahmaGit 4, BrahmaDomain 50

**Core Store functions that live outside `Store/` today** (Task 4 must pull them, or their `extension Store` halves, into
BrahmaStore, or every target above Store needs them — the type scan does not see method calls, so the compiler will):
- `transition(agentId:…)`, `appendEvent(_:)` — `Lifecycle/AgentLifecycle.swift:24, :170`
- `engineStopped()` — `Safety/EmergencyStop.swift:87` (spec: "engine stop/hold" is core)
- `engineHold()` — `Engine/EngineHealth.swift:129`
- `accrueActiveTime`, `activeNow` — `Engine/CompanyClock.swift:78`
- `Store+Control.swift` lives in `Lifecycle/`, `Store+EngineRequests.swift` in `Engine/`.

**`Store.init` observers.** `Store.swift:122` still prepends `OutcomeFactsObserver(catalog:)`, `EpisodeObserver(catalog:)`,
`TaintedCommitObserver()` (spec order unchanged), so `Store.standard` (Task 4) is still needed. **But `Store.init` now
takes a required `migrations: MigrationPolicy`** (DB-1, no default): `Store.standard(path:…)` must take and forward it.
`Store(path:` call sites today: **8 in Sources** (`CLISupport`, `MCPCommand`, `OwnerMCPCommand`, `AppDelegate`,
`AppModel`, `Gateway/ProbeScratch`, `Safety/Taint`, `Turns/PreToolHook`) and **259 in Tests**.

---

## (d) Directory dependency scan (spec §6.1 method) and cycle cuts

Edges are `from -> to N` = N distinct type names declared (top level) in `to` and referenced in `from`. `Orchestrator` =
`Orchestrator*.swift` except `OrchestratorLock.swift`; `Root` = `Paths.swift`, `TerminalText.swift`,
`OrchestratorLock.swift`, `Exports.swift`. Types declared in BrahmaSafety are not counted (already below everything).

```
Access -> Model 6, Sandbox 3, Root 1, Orchestrator 1, Extensions 1, Org 1, Work 1, Store 1, Principal 1
Backup -> Model 10, Refs 5, Safety 4, Store 4, PR 4, Root 3, Resources 3, Release 3, Engine 2, Access 2, Git 1, Util 1, Handbook 1, MCP 1, Timers 1
Billing -> Model 17, Gateway 5, Engine 3, Runtime 3, Scheduler 2, Work 1, Store 1, Show 1
Changes -> Refs 8, Show 3, Store 2, Model 2, Principal 1, Messaging 1, Util 1, Memory 1
Collab -> Refs 27, Model 14, Resources 10, Show 5, Messaging 3, Memory 2, Principal 2, Safety 2, Store 1, Root 1, Platform 1, Scheduler 1, Org 1
Engine -> Model 12, Safety 8, Backup 5, Work 5, Runtime 5, Gateway 5, Store 4, Refs 4, Principal 3, Git 3, Root 2, MCP 2, Turns 2, Extensions 2, Messaging 1, Billing 1, Util 1, Orchestrator 1, Merge 1, Scheduler 1
Extensions -> Model 9, Store 6, Safety 4, Refs 4, Turns 4, Orchestrator 2, Sandbox 2, Work 2, Runtime 2, Principal 2, Access 2, Git 2, Root 1, MCP 1, Util 1, Engine 1
Gateway -> Model 16, Safety 5, Sandbox 5, Runtime 5, Work 3, Turns 3, Orchestrator 2, MCP 2, Net 2, Root 1, Store 1, Git 1, Show 1, Util 1, Engine 1, Billing 1
Git -> Util 2, Refs 2, Safety 2, Org 2, Platform 1, Scheduler 1, Extensions 1
Handbook -> Model 8, Memory 5, Store 4, Show 1, Refs 1, Collab 1, Util 1, Org 1, Release 1, Work 1, Owner 1, Resources 1, Engine 1
Helper -> Git 1, Store 1
Hosting -> Safety 3, Root 3, Release 3, Model 2, Preview 2, Store 1, Orchestrator 1, Util 1
Lifecycle -> Model 7, Store 2, Messaging 1, Refs 1
MCP -> Model 25, Show 12, Store 9, Memory 9, Extensions 8, Safety 7, Owner 6, Refs 6, Engine 6, Work 4, Outcomes 3, Messaging 3, Collab 3, Access 3, Git 2, Verify 2, Root 1, Turns 1, Org 1, PR 1, Util 1, Release 1, Handbook 1, Preview 1
Measure -> Model 3, Git 2, Work 2, Store 1, Runtime 1, Release 1, PR 1
Memory -> Model 11, Store 3, Resources 2, Handbook 2, Messaging 1, Root 1, Show 1, Util 1, Work 1, Org 1
Merge -> Model 9, Git 5, Safety 4, Root 3, PR 3, MCP 3, Store 2, Preview 2, Verify 2, Util 2, Engine 2, Orchestrator 1, Work 1, Org 1, Turns 1, Refs 1
Messaging -> Model 10, Store 2, Refs 1, Safety 1, Collab 1
Model -> Merge 2, Org 1, Work 1, Modes 1, PR 1, Release 1, Show 1, Turns 1
Modes -> Model 10, Work 6, Engine 4, Turns 3, Store 2, Runtime 2, Safety 2, Scheduler 2, Principal 1, Root 1, Orchestrator 1, MCP 1
Orchestrator -> Model 23, Safety 19, Work 18, Engine 15, Turns 14, Store 13, Modes 12, Runtime 11, Backup 9, Scheduler 9, Billing 7, Release 7, Refs 7, Show 6, Git 5, Gateway 5, Sandbox 5, Extensions 5, Preview 5, Timers 4, Util 3, Access 3, Merge 3, Org 2, Owner 2, Memory 2, MCP 1, Messaging 1, Root 1, Measure 1, Hosting 1, Verify 1, Handbook 1, Resources 1
Org -> Model 9, Extensions 6, Git 5, Safety 3, Handbook 2, Store 2, Principal 2, Root 1, Work 1, Sandbox 1, Messaging 1, Util 1
Outcomes -> Model 11, Principal 2, Store 1, Root 1, Safety 1, Util 1, Work 1
Owner -> Model 12, Hosting 3, Safety 3, Store 1, Show 1, Work 1, Scheduler 1, Release 1, Access 1, Extensions 1, Engine 1, Timers 1
PR -> Model 9, Safety 5, Git 4, Merge 4, Store 2, Principal 2, Util 2, Org 1, Refs 1, Resources 1, Work 1, Root 1
Preview -> Model 8, Safety 3, Sandbox 2, Store 1, Messaging 1, Root 1, Release 1, Util 1, Principal 1, Helper 1, Git 1
Principal -> Model 7, Store 3, Safety 2, Merge 2, Access 2, Preview 1, Release 1, Engine 1
Refs -> Model 13, Memory 9, Engine 7, Resources 7, Store 4, Git 4, Preview 4, Principal 3, Show 3, Backup 3, Handbook 3, Safety 2, Changes 2, Extensions 1, Util 1, Root 1, Merge 1, Turns 1, Collab 1, Org 1
Release -> Hosting 9, Model 8, Preview 6, Safety 4, Store 3, Root 3, Owner 3, Principal 2, Helper 1, Util 1, Git 1, Orchestrator 1
Resources -> Safety 3, Root 1, Platform 1, Memory 1
Root -> Safety 1
Runtime -> Work 7, Model 4, Turns 4, Safety 3, Sandbox 3, Modes 3, Orchestrator 2, MCP 2, Root 1, Util 1, Engine 1, Store 1, Show 1, Gateway 1
Safety -> Runtime 11, Model 10, Gateway 6, Sandbox 6, Turns 5, Engine 4, Store 3, Orchestrator 3, Root 2, Preview 2, Extensions 2, Owner 2, Billing 1, Show 1, Net 1, Util 1, Git 1, Verify 1, Memory 1, MCP 1, Org 1
Sandbox -> Model 4, Verify 2, Orchestrator 2, Store 2, Principal 1, Git 1, Merge 1, Root 1, Backup 1, Work 1, Util 1, MCP 1, Runtime 1
Scheduler -> Model 3, Runtime 1, Work 1, Store 1, Engine 1
Show -> Refs 14, Model 11, Memory 10, Scheduler 5, Turns 5, Work 4, Safety 3, Store 2, Util 2, Principal 2, Preview 1, Handbook 1, Resources 1, Messaging 1, Changes 1, Owner 1, Runtime 1, Release 1, Collab 1, Root 1
Store -> Model 58, Work 30, PR 24, Memory 15, Handbook 15, Owner 15, Resources 15, Safety 13, Org 13, Access 12, Refs 10, Preview 9, Merge 8, Modes 8, Release 8, Extensions 7, Engine 7, Hosting 7, Sandbox 5, Timers 5, Billing 4, Gateway 4, Scheduler 4, Root 3, Principal 3, Backup 3, Collab 3, Messaging 3, Runtime 3, Verify 3, Orchestrator 3, Util 2, Git 2, Turns 2, Outcomes 1, Show 1, MCP 1
Timers -> Store 2, Root 1, Util 1, Backup 1
Turns -> Model 19, Runtime 11, Safety 8, Work 8, Store 5, Show 4, Org 3, Owner 2, Preview 2, Collab 1, Backup 1, MCP 1, Merge 1, Root 1, Git 1, PR 1, Util 1, Sandbox 1
Util -> Root 1
Verify -> Util 1
Work -> Model 20, Store 5, Scheduler 4, Org 3, Modes 3, Principal 2, Git 2, Verify 2, Measure 1, Turns 1, Safety 1, Engine 1, Billing 1, Show 1, Runtime 1, Messaging 1
```

**Against the spec's numbers** (spec base `planC-collab` 91e84e9):

| Spec cut | Spec count | Today |
|---|---|---|
| `Model → features` | 12 | **9 types** (Merge 2, Org, Work, Modes, PR, Release, Show, Turns); by target: Model→Git 2, Model→Domain 7 |
| `Util → {Owner 2, Verify 1}` | 3 | **0 to features**: `Util → Root 1` (`Paths`); but `Paths.swift → OwnerShellGuard` (Safety dir) is a Foundation→Domain cut |
| `Git → {…}` | 8 | **11** by directory (Util 2, Refs 2, Safety 2, Org 2, Platform, Scheduler, Extensions); by target (Git = `Git/`+`Merge/`+4 Store files): **Git→Domain 28, Git→AgentTools 3, Git→Engine 6** |
| `Domain → Orchestrator` | 9 | **18** directory references into `Orchestrator*.swift`; by target **Domain→Engine 36 types**, because `Engine/`, `Scheduler/` and `Verify/` are referenced from everywhere |
| `Store core → features` (observers) | 3 | **Store→Domain 31, Store→Git 3, Store→Engine 4, Store→AgentTools 1** |
| `Safety → …` | handled by S | `Safety` dir (left in BrahmaCore) → Runtime 11, Model 10, Gateway 6, Sandbox 6, Turns 5, Engine 4, Store 3, Orchestrator 3, … |

**Target-level back edges** (proposed mapping: Foundation = `Util/`, `Platform/`, root files; Model = `Model/`; Store =
the 18 core files above; Git = `Git/`, `Merge/`, `Store+Merge*`, `Store+MainGuard`; AgentTools = `MCP/`; Engine =
`Orchestrator*`, `Scheduler/`, `Engine/`, `Verify/`; Domain = everything else, including `PR/`, `Gateway/`, `Billing/`,
`Runtime/`, `Sandbox/`, `Measure/`, `Outcomes/`, `Principal/`, `Helper/`, `Net/`, `Safety/`). **133 distinct upward
type edges** in 13 target pairs. Every one is a cut (move the type down, or inject it). The spec planned ≈ 35.


#### Foundation -> Domain: 1 types
- `OwnerShellGuard` (Safety/OwnerShellGuard.swift) <- Paths.swift

#### Model -> Git: 2 types
- `MergeSettings` (Merge/Merge.swift) <- Model/Company.swift
- `MergeStrategy` (Merge/Merge.swift) <- Model/Company.swift

#### Model -> Domain: 7 types
- `AutonomyPreset` (Work/Autonomy.swift) <- Model/Company.swift
- `LandingMode` (PR/LandingMode.swift) <- Model/Company.swift
- `Milestone` (Release/Milestones.swift) <- Model/Sprint.swift
- `PackCatalog` (Org/IndustryPack.swift) <- Model/Agent.swift
- `RoutedTarget` (Show/ShowRouting.swift) <- Model/Gateway/TurnGrant.swift
- `TurnTokenFormat` (Turns/TurnTokenFormat.swift) <- Model/Gateway/GatewayToken.swift
- `UltraCaps` (Modes/Ultra.swift) <- Model/Company.swift

#### Store -> Git: 3 types
- `GitError` (Git/GitWorkspace.swift) <- Store/Store.swift
- `GitWorkspace` (Git/GitWorkspace.swift) <- Store/Store+Secrets.swift, Store/Store.swift
- `JournalProbe` (Merge/MergeJournal.swift) <- Store/Store.swift

#### Store -> Domain: 31 types
- `BackupService` (Backup/BackupService.swift) <- Store/Store.swift
- `EpisodeObserver` (Memory/EpisodeRecorder.swift) <- Store/Store.swift
- `ExtensionTry` (Extensions/ExtensionTry.swift) <- Store/Store.swift
- `GateTokenRing` (Collab/GateProof.swift) <- Store/Store.swift
- `HandoffDraft` (Work/Handoff.swift) <- Store/Store+Secrets.swift
- `LandingSwitch` (PR/LandingMode.swift) <- Store/Store+Secrets.swift
- `MemoryShadowMemo` (Memory/MemoryShadow.swift) <- Store/Store.swift
- `MessageRouter` (Messaging/MessageRouter.swift) <- Store/Store+Sessions.swift
- `NoticeKind` (Owner/OwnerNotices.swift) <- Store/Store+Notices.swift
- `NoticeUrgency` (Owner/OwnerNotices.swift) <- Store/Store+Notices.swift
- `OrgError` (Org/OrgPlan.swift) <- Store/Store.swift
- `OutcomeFactsObserver` (Work/OutcomeFacts.swift) <- Store/Store.swift
- `OwnerImpersonation` (Safety/Taint.swift) <- Store/Store.swift
- `OwnerNotice` (Owner/OwnerNotices.swift) <- Store/Store+Notices.swift, Store/Store+Secrets.swift
- `OwnerPrefs` (Owner/OwnerNotices.swift) <- Store/Store+Notices.swift
- `OwnerPrincipal` (Principal/OwnerPrincipal.swift) <- Store/Store+Secrets.swift, Store/Store+WorkspacePaths.swift
- `OwnerShellGuard` (Safety/OwnerShellGuard.swift) <- Store/Store.swift
- `PackCatalog` (Org/IndustryPack.swift) <- Store/Store.swift
- `ProcessRole` (Principal/OwnerPrincipal.swift) <- Store/Store+Secrets.swift, Store/Store+WorkspacePaths.swift, Store/Store.swift
- `RateLimitInfo` (Runtime/TurnValues.swift) <- Store/Store+Usage.swift
- `Redactor` (Safety/Secrets.swift) <- Store/Store+Secrets.swift, Store/Store.swift
- `RefHooks` (Refs/RefRecords.swift) <- Store/Store.swift
- `RepoImport` (Org/RepoImport.swift) <- Store/Store.swift
- `RepoImportError` (Org/RepoImport.swift) <- Store/Store.swift
- `SecretError` (Safety/Secrets.swift) <- Store/Store+Secrets.swift
- `SecretName` (Safety/Secrets.swift) <- Store/Store+Secrets.swift
- `SecretVault` (Safety/Secrets.swift) <- Store/Store+Secrets.swift
- `SourceTreeGuard` (Safety/SourceTreeGuard.swift) <- Store/Store.swift
- `StoreHelperSlot` (Refs/WorktreeDiffs.swift) <- Store/Store.swift
- `TaintedCommitObserver` (Refs/RefTaint.swift) <- Store/Store.swift
- `TimerSchedule` (Timers/EngineTimer.swift) <- Store/Store+Notices.swift

#### Store -> AgentTools: 1 types
- `ToolError` (MCP/CompanyTools.swift) <- Store/Store+Secrets.swift

#### Store -> Engine: 4 types
- `DoctorReport` (Engine/Doctor.swift) <- Store/Store+Engine.swift
- `EngineAlerts` (Engine/EngineAlerts.swift) <- Store/Store+Secrets.swift, Store/Store.swift
- `EngineTokenRing` (Engine/EngineProof.swift) <- Store/Store.swift
- `StoreRouteSlot` (Engine/Store+EngineRequests.swift) <- Store/Store.swift

#### Git -> Domain: 28 types
- `AutoMergeAssessment` (Work/Review.swift) <- Store/Store+MergeQueue.swift
- `BackupService` (Backup/BackupService.swift) <- Store/Store+MainGuard.swift
- `ClaudeProcessRunner` (Turns/TurnRunner.swift) <- Merge/DevMergeScenario.swift
- `EmergencyStopObserver` (Safety/EmergencyStop.swift) <- Merge/MergeQueue.swift
- `EngineExport` (Preview/EngineExport.swift) <- Merge/MergeQueue.swift
- `EngineLayout` (Preview/EngineLayout.swift) <- Merge/MergeQueue.swift
- `ExtensionLimits` (Extensions/ExtensionFormat.swift) <- Git/GitWorkspace.swift
- `MergeRecoveryResult` (PR/MergeQueue+PR.swift) <- Merge/MergeQueue.swift
- `MergeSafety` (Work/MergeSafety.swift) <- Store/Store+Merge.swift, Store/Store+MergeQueue.swift
- `MessageRouter` (Messaging/MessageRouter.swift) <- Store/Store+Merge.swift, Store/Store+MergeQueue.swift
- `OwnerPrincipal` (Principal/OwnerPrincipal.swift) <- Store/Store+MainGuard.swift
- `PRLandingBeginning` (PR/PRLandingBeginning.swift) <- Merge/MergeQueue.swift
- `PathOverlap` (Work/PathOverlap.swift) <- Merge/DevMergeScenario.swift
- `ProcessRole` (Principal/OwnerPrincipal.swift) <- Store/Store+MainGuard.swift, Store/Store+MergeSettings.swift
- `RefText` (Refs/WorkRef.swift) <- Merge/ClientConfigWatch.swift
- `RemoteMainFetching` (PR/PRLandingBeginning.swift) <- Merge/MergeQueue.swift
- `RepoImport` (Org/RepoImport.swift) <- Git/GitWorkspace.swift
- `RepoImportError` (Org/RepoImport.swift) <- Git/GitWorkspace.swift
- `RestoreMarker` (Backup/Restore.swift) <- Store/Store+MainGuard.swift
- `ReviewDigest` (Work/Review.swift) <- Store/Store+Merge.swift
- `RoleKind` (Org/IndustryPack.swift) <- Merge/DevMergeScenario.swift
- `SafeGit` (Refs/SafeGit.swift) <- Git/GitWorkspace+HelperCommit.swift
- `SecretScan` (Safety/Secrets.swift) <- Merge/MergeQueue.swift, Store/Store+MergeQueue.swift
- `SecretVault` (Safety/Secrets.swift) <- Merge/DevMergeScenario.swift
- `SourceTreeGuard` (Safety/SourceTreeGuard.swift) <- Git/GitWorkspace+Containment.swift
- `StoppedByOwner` (Safety/EmergencyStop.swift) <- Git/GitWorkspace.swift, Merge/MergeQueue.swift
- `VerificationStatus` (Store/Store+Verification.swift) <- Merge/Merge.swift, Merge/MergeQueue.swift
- `WorktreeStatusSubject` (Refs/WorktreeDiffs.swift) <- Git/GitWorkspace+HelperCommit.swift, Git/GitWorkspace.swift

#### Git -> AgentTools: 3 types
- `CompanyTools` (MCP/CompanyTools.swift) <- Merge/DevMergeScenario.swift
- `JSONValue` (MCP/JSONValue.swift) <- Merge/DevMergeScenario.swift
- `ToolError` (MCP/CompanyTools.swift) <- Merge/DevMergeScenario.swift

#### Git -> Engine: 6 types
- `Candidate` (Scheduler/Scheduler.swift) <- Git/GitWorkspace.swift
- `CheckRunning` (Verify/CheckRunner.swift) <- Merge/MergeQueue.swift
- `CheckScripts` (Verify/CheckScripts.swift) <- Merge/MergeQueue.swift
- `EngineAlerts` (Engine/EngineAlerts.swift) <- Merge/MergeQueue.swift, Store/Store+MainGuard.swift, Store/Store+Merge.swift
- `EngineHealth` (Engine/EngineHealth.swift) <- Merge/MergeQueue.swift
- `Orchestrator` (Orchestrator.swift) <- Merge/DevMergeScenario.swift, Merge/MergeQueue.swift

#### Domain -> AgentTools: 3 types
- `CompanyTools` (MCP/CompanyTools.swift) <- Runtime/Claude/ClaudeSettings.swift
- `JSONValue` (MCP/JSONValue.swift) <- Backup/TranscriptCapture.swift, Extensions/ExtensionFormat.swift, Extensions/ExtensionImporter.swift, Extensions/ExtensionValidator.swift, Gateway/Canonical.swift, Gateway/ModelProbe.swift, Modes/ControlProbe.swift, Modes/LiveProbeGates.swift, Runtime/Claude/ClaudeSettings.swift, Runtime/Claude/StreamParser.swift, Safety/Secrets.swift, Safety/Taint.swift, Turns/PreToolHook.swift, Turns/TurnRunner.swift
- `MCPServer` (MCP/MCPServer.swift) <- Gateway/ProbeScratch.swift, Sandbox/SettingsFile.swift

#### Domain -> Engine: 36 types
- `CanaryShape` (Orchestrator+Ultra.swift) <- Runtime/AgentRuntime.swift, Safety/SandboxCanary.swift
- `Candidate` (Scheduler/Scheduler.swift) <- Collab/OwnerCollab.swift, Collab/Share.swift, Show/GlobalSearch.swift
- `CheckPaths` (Verify/CheckScripts.swift) <- Store/Store+Verification.swift
- `CheckReach` (Verify/CheckScripts.swift) <- Store/Store+Audit.swift, Work/Review.swift
- `CheckRunning` (Verify/CheckRunner.swift) <- Sandbox/SandboxedCheckRunner.swift
- `CheckScripts` (Verify/CheckScripts.swift) <- Store/Store+Audit.swift, Store/Store+Verification.swift
- `ClaudeTmp` (Orchestrator+Sandbox.swift) <- Gateway/ProbeScratch.swift, Safety/SandboxCanary.swift
- `Doctor` (Engine/Doctor.swift) <- Billing/BillingSettings.swift, Modes/LiveProbeGates.swift, Safety/SandboxCanary.swift
- `DoctorItem` (Engine/Doctor.swift) <- Backup/WALShipping.swift, Safety/ClaudeBuildHold.swift, Safety/SandboxCanary.swift
- `DoctorReport` (Engine/Doctor.swift) <- Store/Store+StallReport.swift
- `EngineAlerts` (Engine/EngineAlerts.swift) <- Backup/TranscriptCapture.swift, Extensions/ExtensionLibrary.swift, Gateway/ModelGateway.swift, Handbook/HandbookExporter.swift, Refs/FileVouch.swift, Refs/Purge.swift, Refs/RefTaint.swift, Refs/SecretGate.swift, Refs/TaintHold.swift, Runtime/Claude/GatewayConfigDir.swift, Runtime/Claude/GatewayShellPrefix.swift, Store/Store+IssueComments.swift, Store/Store+OwnerGuard.swift, Store/Store+PR.swift, Store/Store+PRFeedback.swift, Store/Store+PRMerge.swift, Store/Store+RemoteMain.swift, Store/Store+ResourcePurge.swift, Store/Store+Taint.swift
- `EngineDiffArgs` (Engine/EngineRoute.swift) <- Refs/WorktreeDiffs.swift
- `EngineDiffResult` (Engine/EngineRoute.swift) <- Refs/WorktreeDiffs.swift
- `EngineGateway` (Engine/EngineGateway.swift) <- Safety/CanaryGateway.swift
- `EngineHealth` (Engine/EngineHealth.swift) <- Store/Store+Verification.swift
- `EngineHold` (Engine/EngineHealth.swift) <- Store/Store+StallReport.swift, Store/Store+Verification.swift
- `EngineRoute` (Engine/EngineRoute.swift) <- Refs/WorktreeDiffs.swift
- `EngineRouteError` (Engine/EngineRoute.swift) <- Refs/WorktreeDiffs.swift
- `EngineStatusArgs` (Engine/EngineRoute.swift) <- Refs/WorktreeDiffs.swift
- `EngineStatusResult` (Engine/EngineRoute.swift) <- Refs/WorktreeDiffs.swift
- `HoldReason` (Engine/EngineHealth.swift) <- Principal/AlertScope.swift
- `MemoryPressure` (Scheduler/MemoryPressure.swift) <- Show/Concierge.swift, Store/Store+StallReport.swift, Work/Liveness.swift
- `ModeCanary` (Engine/ModeCanary.swift) <- Modes/ControlProbe.swift, Safety/SandboxCanary.swift
- `Orchestrator` (Orchestrator.swift) <- Extensions/ExtensionLibrary.swift, Extensions/ExtensionTry.swift, Hosting/ProviderProbe.swift, Release/DevReleaseScenario.swift, Sandbox/SandboxedCheckRunner.swift, Store/Store+Release.swift
- `Pace` (Scheduler/Pacing.swift) <- Store/Store+Pacing.swift, Work/Liveness.swift
- `PaceState` (Scheduler/Pacing.swift) <- Modes/Ultra.swift, Work/ModePolicy.swift
- `PathRules` (Verify/CheckScripts.swift) <- Work/Review.swift
- `PlanTier` (Engine/CompanyClock.swift) <- Billing/PacingPreset.swift, Modes/Ultra.swift, Work/ModePolicy.swift
- `ProcessCheckRunner` (Verify/CheckRunner.swift) <- Safety/SandboxCanary.swift, Sandbox/SandboxedCheckRunner.swift
- `SandboxEnvironment` (Orchestrator+Sandbox.swift) <- Access/Grants.swift, Gateway/ProbeScratch.swift, Modes/LiveProbeGates.swift, Runtime/AgentRuntime.swift, Runtime/Claude/ClaudeRuntime.swift, Safety/SandboxCanary.swift, Sandbox/SandboxScope.swift, Store/Store+Grants.swift
- `SandboxRefusal` (Orchestrator+Sandbox.swift) <- Extensions/ExtensionTry.swift
- `SettingsError` (Engine/CompanyClock.swift) <- Billing/BillingSettings.swift, Modes/UltraReservation.swift, Owner/OwnerNotices.swift, Store/Store+Audit.swift, Store/Store+Leases.swift
- `TurnEnd` (Orchestrator.swift) <- Store/Store+Audit.swift, Store/Store+Review.swift
- `UsageCalibration` (Scheduler/Pacing.swift) <- Modes/Ultra.swift, Show/Concierge.swift, Show/ShowRequests.swift, Store/Store+UltraApprovals.swift
- `UsageDecision` (Scheduler/UsageGate.swift) <- Billing/PacingPreset.swift, Show/Concierge.swift, Show/ShowRequests.swift, Work/Liveness.swift
- `UsageGate` (Scheduler/UsageGate.swift) <- Billing/PacingPreset.swift, Owner/Digest.swift, Show/ShowRequests.swift, Store/Store+Pacing.swift, Store/Store+StallReport.swift

#### AgentTools -> Engine: 8 types
- `CheckScripts` (Verify/CheckScripts.swift) <- MCP/WorkTools.swift
- `EngineCommitArgs` (Engine/EngineRoute.swift) <- MCP/WorkTools.swift
- `EngineCommitResult` (Engine/EngineRoute.swift) <- MCP/WorkTools.swift
- `EnginePublishArgs` (Engine/EngineRoute.swift) <- MCP/QueueTools.swift
- `EnginePublishResult` (Engine/EngineRoute.swift) <- MCP/QueueTools.swift
- `EngineRemoveArgs` (Engine/EngineRoute.swift) <- MCP/WorkTools.swift
- `EngineRouteError` (Engine/EngineRoute.swift) <- MCP/QueueTools.swift, MCP/WorkTools.swift
- `PathRules` (Verify/CheckScripts.swift) <- MCP/WorkTools.swift

**Reading of the cut list (what it means for Tasks 2–6):**
- **Most Domain→Engine and AgentTools→Engine edges are value types in `Engine/`, `Scheduler/` and `Verify/`**
  (`EngineAlerts`, `EngineRoute*` args/results, `UsageDecision`, `UsageGate`, `PlanTier`, `SettingsError`, `Pace*`,
  `CheckScripts`, `PathRules`, `CheckReach`, `MemoryPressure`, `DoctorItem`). Moving `Scheduler/`'s value files,
  `Verify/CheckScripts.swift`, `Engine/EngineRoute.swift`, `Engine/EngineAlerts.swift` and `Engine/CompanyClock.swift`
  down (BrahmaModel or BrahmaDomain) removes ~30 of the 44. What stays engine-only is `Orchestrator` itself
  (6 users: `ExtensionLibrary`, `ExtensionTry`, `ProviderProbe`, `DevReleaseScenario`, `SandboxedCheckRunner`,
  `Store+Release`, plus `MergeQueue`/`DevMergeScenario` in Git), `SandboxEnvironment`/`SandboxRefusal`/`ClaudeTmp`
  (`Orchestrator+Sandbox.swift`), `CanaryShape` (`Orchestrator+Ultra.swift`), `TurnEnd`, `Doctor`, `EngineGateway`,
  `ModeCanary`, `ProcessCheckRunner`.
- **Store core → Domain (31)** is dominated by `Store.swift`'s members (`BackupService` for the pre-migration
  snapshot, `RepoImport`, `MemoryShadowMemo`, `GateTokenRing`, `StoreHelperSlot`, `StoreRouteSlot`, `EngineTokenRing`,
  `JournalProbe`, `RefHooks`) and `Store+Secrets.swift` (`Redactor`, `SecretVault`, `SecretName`, `SecretError` in
  `Safety/Secrets.swift`). `Safety/Secrets.swift` and `Principal/OwnerPrincipal.swift` (`OwnerPrincipal`,
  `ProcessRole`) and `Owner/OwnerNotices.swift` (`OwnerPrefs`, `OwnerNotice`, `NoticeKind`) belong in BrahmaModel or
  BrahmaStore. `BackupService` in `Store.init` (pre-migration snapshot) is a real behaviour edge: inject it (a
  snapshot closure) or move `BackupService`'s snapshot path down.
- **Git → Domain (28)**: `Merge/MergeQueue.swift` is the hub (PR landing, preview export, secret scan, emergency stop,
  check scripts, `Orchestrator`). The cheapest shape may be to keep `MergeQueue.swift` and `DevMergeScenario.swift` out
  of BrahmaGit (in BrahmaEngine/BrahmaDomain) and move only `Git/` plus the merge value files and the 4 Store files.
- `MCP/JSONValue.swift` is used by 13 Domain files: move `JSONValue` to BrahmaModel (BrahmaEngineClient's `Envelope`
  also wants a `JSONValue`; Task 14 should reuse it, not add a second).
- **Recommendation for the controller:** Tasks 2, 5 and 6 as written ("Model 12 refs, Util 3, Git 8, Domain→Engine 9")
  are under-scoped by ~4×. Either re-plan the layer cut with these lists (a "value-type pull-down" task before Task 4),
  or merge Domain/Engine/AgentTools into fewer targets first.

---

## (e) `OrchestratorLock` sites

`Sources/BrahmaCore/OrchestratorLock.swift` (86 lines): `acquire(paths:engine:)`, `acquireForEngine(paths:retryAfter:)`
(X1-51: one short retry), `holder(paths:)`, `holderStart(paths:)`; lock file `<home>/orchestrator.lock`.
**10 acquire sites** (plan: 6). Holding = takes the lock for the duration of a body (Task 16 wraps these with
`EngineSuspension`); probe = takes and drops it at once to ask "is an engine running".

| # | Site | Kind | In plan's 6? | Task 16 action |
|---|---|---|---|---|
| 1 | `Backup/Restore.swift:447` (`restore`) | holding | yes (Restore ×2) | wrap |
| 2 | `Backup/Restore.swift:282` (`planRestore`) | **probe** (`_ = try acquire`, "nothing is held after this") | yes (Restore ×2) | must ask the service, not suspend it (a probe that suspends the engine would be a behaviour change) |
| 3 | `Release/DevReleaseScenario.swift:44` | holding | yes | wrap |
| 4 | `Hosting/ProviderProbe.swift:101` | holding | yes | wrap |
| 5 | `Store/Store+Taint.swift:728` `LabProvenance.engineLock` → callers `clearCompanyMark` `:705`, `clearMachineMark` `:717`, `Org/RepoImport.swift:324` (`trust`) | holding | yes (as `Store+Taint.engineLock` + `RepoImport`) | wrap once in `engineLock` |
| 6 | **`Merge/DevMergeScenario.swift:44`** | holding | **no (NEW)** | wrap |
| 7 | **`Engine/Doctor.swift:651`** (`engineRunning`) | **probe** | **no (NEW)** | ask the service |
| 8 | **`Sources/brahma/WorkspacesCommand.swift:33`** (`workspaces repair-paths --yes`, S15-R6) | holding | **no (NEW)** | wrap |
| 9 | `Sources/brahma/RunCommand.swift:47` (`acquireForEngine`) | engine | engine | becomes `EngineRunCommand` (Task 17); refuses while the service runs |
| 10 | `Sources/BrahmaAppModel/Engine/EngineHost.swift:144` (`acquireForEngine`) | engine | engine | deleted with `EngineHost` (Task 19) |

Readers of the lock's record (not acquirers; they must keep working when launchd's service holds it):
`Safety/EmergencyStop.swift:258` (`holder`, SIGTERMs the engine pid on `brahma stop`), `brahma/MeasureCommand.swift:73,85`
and `Measure/Soak.swift` (`holderStart`, the soak's engine start time).

---

## (f) Plan S as merged vs spec §4

Read: `docs/superpowers/plans/2026-11-21-planS-engine-safety.md` incl. the "As implemented" notes (S10a, S10b, S11,
S12b, fix rounds), "Combine notes (2026-12-13)" and "Final review minors (2026-12-13)"; checked against the tree.

| Spec §4 row (what R assumed) | As merged on main | R action |
|---|---|---|
| `BrahmaSafety` target, deps `CSandboxCheck` only, re-exported by BrahmaCore | **Delivered as `BrahmaSafety`** (`Package.swift`: `.target(name: "BrahmaSafety", dependencies: ["CSandboxCheck"])`), re-exported by `Sources/BrahmaCore/Exports.swift`. 62 files in `Archive/ Artifacts/ Helper/ Path/ Policy/ Process/ Prompt/ Sandbox/`. | Task 3: verify only. `Exports.swift` becomes part of the umbrella. |
| Path layer: `EngineFiles`, `SafeFS`, `SandboxPath`, `SafeRead`, `Place`, + `AwakeTime`, `SHA256`, `SHA1` | **Delivered**: `Path/{EngineFiles,SafeFS,SandboxPath,SafeRead,Place,SHA256,SHA1}`, `Process/AwakeTime.swift`. **Also moved in** (not in §4): `Path/DirectoryListing.swift` (was `Util/`), `Path/PathBytes.swift` (byte-path layer), `Path/SettingsFile.swift`, `Path/SourceTree.swift`. | Plan's Foundation list must drop `DirectoryListing` (already in Safety). |
| Process: `ProcessGroup`/`GroupRun`, `ProcessTable`, `ChildEnvironment`, `Spawn`, `ToolPaths` | **Delivered**: `Process/{ProcessGroup (holds GroupRun),ProcessTable,ChildEnvironment,ChildGroups,Spawn,ToolPaths}`. **`ToolPaths.fixedLaunchctl = "/bin/launchctl"` already exists** (S7b canary cleanup). **`Spawn` already has `.session` leadership (`POSIX_SPAWN_SETSID`)** and `GroupRun(newSession:)`. | Task 17: no `ToolPaths.launchctl` kernel edit and no new-session edit needed; **R's only BrahmaSafety edit is `LocalSocket`** (Task 14). |
| Sandbox runtime and renderer, `GitHardening` | **Delivered**: `Sandbox/{SandboxedRunner,SeatbeltProfile,SeatbeltRunner,EgressProxy,EngineListeners,GitHardening,PermissionProfile,ProtectedPaths,SandboxDomains,SandboxError,SandboxPolicy (ValidatedPolicy),UnsandboxedRunner}` | Task 18 edits `SeatbeltProfile.render` — that is inside BrahmaSafety too: **add it to the Global Constraint's allowed-edit list** (or render the deny rule from the factory). |
| `Principal`/`Purpose`/`PolicyDecision`/`SandboxPolicyFactory`/`Decision` | **Delivered** in `Policy/`: `Principal.swift`, `Purpose.swift`, `Decision.swift`, `SandboxPolicyFactory.swift` (holds `PolicyDecision`), plus `Reach`, `HelperReach`, `CompanyWorkspace`, `CompanyLayoutRules`. There is **no `BrahmaSafety/Principal/`** directory. | Task 18 path: `Sources/BrahmaSafety/Policy/SandboxPolicyFactory.swift`. |
| `PromptBuilder`/`RenderedPrompt`/`ToolOutput` | **Delivered**: `Prompt/{PromptBuilder (RenderedPrompt),ToolOutput,Trusted,Untrusted,UntrustedBlock,Provenance}` | none |
| Helper protocol, client and server | **Delivered**: `Helper/{HelperProtocol,HelperClient,HelperServer,HelperPool,HelperLimits,HelperBinary,LoopbackHTTP,SeatbeltHelperTransport,Ops/}` | none |
| `brahma-helper` executable, deps `BrahmaSafety` only | **Delivered** (`Sources/brahma-helper/`, 8 lines; `KernelBoundaryTests.helperDependsOnlyOnKernel`) | none |
| `PrincipalResolver` stays in BrahmaCore | **Delivered as** `Sources/BrahmaCore/Principal/PrincipalResolver.swift` with `ActionSubject`, `AlertScope`, `OwnerPrincipal` | Moves to BrahmaDomain/Principal (spec). But `OwnerPrincipal`/`ProcessRole` are used by Store core and Git (table d): they go **down** (BrahmaStore or BrahmaModel), not to Domain. |
| `Decision` + required `AlertScope { .company, .allCompanies(GlobalAlert) }` | **Delivered**: `Decision` in `BrahmaSafety/Policy/Decision.swift`; `AlertScope`/`GlobalAlert` in **`BrahmaCore/Principal/AlertScope.swift`** (not in the kernel). `AlertScope.swift` references `HoldReason` (`Engine/EngineHealth.swift`) — a Domain→Engine cut. | R does not touch alerts; Task 6 must still place `AlertScope` below `HoldReason`'s users. |
| `SafetyLintTests` scans **`Sources/BrahmaCore` and `Sources/brahma` only**; baseline `rule → file → count` | **Changed.** `SafetyLint.scanned = ["Sources/BrahmaCore", "Sources/brahma", "Sources/BrahmaSafety"]` (`SafetyLintTests.swift:579`); the path rules also scan `Sources/BrahmaAppModel` and `Sources/BrahmaKeychain` (`pathCodeAlso`). The lint is **1,281 lines with 136 path literals under `Sources/BrahmaCore`/`brahma`**: per-rule zero scopes (`agentFacing` = `Refs/ Preview/ MCP/`, `Changes/`, `Store+Artifacts.swift`, `Principal/`, `Verify`, `Sandbox`), per-file exemptions and a `pathRemoveAllowed` table with reasons. Baseline: **19 rules, 2,408 hits** (non-zero: `failOpen` 1,053 in 198 files; `promptEscape` 432/25; `descriptor` 351/74; `fileAPI` 330/88; `pathRemove` 121/44; `dirWalk` 48/28; `loopbackHTTP` 40/6; `sandboxPolicy` 12/1; `trustedToken` 11/2; `turnScope` 5/5; `spawn` 3/2; `companyWorkspace` 2/2; zero: `alertScope`, `idSubject`, `pathPrefix`, `pathSplit`, `prompt`, `publicBool`, `slashLiteral`). | Task 1 must re-key **every scope, exemption and allowlist path** through `MovedPaths`, not just the roots and baseline keys. `SafetyLintRootsTests.baselineKeysRenamedNotDropped` pins the totals above. BrahmaSafety is already scanned. |
| `SandboxPolicyFactory` the only policy constructor; canary re-run with helper probes (S16) | **Delivered**; probes in `BrahmaCore/Safety/{CanaryProbes,BuiltinCanaryProbes,GeneratedCanaryProbes,CanaryProbeSet,SeatbeltDenyRules}.swift`. The canary key includes the probe set digest. | Task 18: the new `engine-socket` probe joins `CanaryProbeSet` (key digest changes → canary re-runs; expected). |
| Helper ops replace in-engine probes, `DeploySmoke`, `worktreeDiff/Status`, `TextExtract`, staging (S9–S12, S10b) | **Delivered**, plus the S10a **engine route** (a turn's `brahma mcp` asks the engine through DB rows: `Engine/Store+EngineRequests.swift`, `Engine/EngineRoute.swift`, the request pump in `Orchestrator.startRequestPump`) and `GitWorkspace+HelperCommit.swift`. | `EngineRoute*` types are used by MCP (AgentTools→Engine 7): move them down. The request pump is an engine-lifetime task: the service must start/stop it (Task 15). |
| (not in §4) | **New in S:** `Safety/BoundedRemoval.swift`, `Safety/SourceTreeGuard.swift`, `Safety/ClaudeBuildHold.swift`, `Safety/MacOSBuild.swift`, `Safety/CanaryGateway.swift`, `KernelBoundaryTests`, `PathFuzzTests`, migrations `vS-canary-auto`, `vS-engine-requests`, `vS-ask-filed-taint` (`registerPlanS`, registered **last**). | Task 3's list of `Safety/` files left in BrahmaCore grows from 8 to 17 (table d places them). |

**Safety lint path literals that Task 1 must route through `MovedPaths`:** `SafetyLintTests.swift` (136). Other static
guards pinning `Sources/BrahmaCore`/`Sources/brahma` paths: **34 test files, 236 literals** (plan §9 M3: 8 files):
29 in BrahmaCoreTests (`ClaudeBuildHoldTests`, `DiffCommentTests`, `EmergencyStopTests`, `EngineGateTests`,
`EngineGitGuardTests`, `EngineRequestTests`, `ExtensionImporterTests`, `FileVouchTests`, `GatewayEgressLintTests`,
`GatewayFailOpenLintTests`, `HelperClientTests`, `MainGuardTests`, `Measure/MainAcceptanceRecordTests`,
`Measure/MeasureLintTests`, `Measure/MeasureStepTests`, `MigrationFreezeTests`, `ModelProbeStepTests`,
`NoKeychainTests`, `Outcomes/MigrationVOTests`, `Outcomes/NoNetworkInOutcomesTests`, `Outcomes/OwnerClientRoleTests`,
`Outcomes/OwnerToolsLintTests`, `PR/X8MigrationLiteralsTests`, `RestoreTests`, `RuntimeIdLintTests`,
`SafetyLintTests`, `SecretTests`, `ShortSecretTests`, `ToolOutputTests`) and 5 in BrahmaAppModelTests
(`DisplayLintTests`, `FinalFixWave2GTests`, `FinalFixWaveGTests`, `FinalWaveB6Tests`, `OwnerPrincipalTests`).

**Allowlist sizes for `GuardAllowlistTests.countsArePinned` (Task 1 Step 1):**

| Allowlist | Today | Plan assumed |
|---|---|---|
| `EngineGitGuardTests.gitCommandFiles` | **8** (`Git/GitWorkspace.swift`, `Git/GitWorkspace+HelperCommit.swift`, `Git/GitCommand+Bounded.swift`, `Refs/SafeGit.swift`, `PR/GitPush.swift`, `PR/LivePushRunner.swift`, `PR/GitCredentialCall.swift`, `PR/GitFetch.swift`) | 2 |
| `MainGuardTests.noToolPathWritesMain` allowed writers | 4 (`Store.swift`, `Store+MainGuard.swift`, `Store+Merge.swift`, `Orchestrator+Restore.swift`) + the `MCP/` prefix | list |
| `EmergencyStopTests` MCP dir | 1 (`Sources/BrahmaCore/MCP`) | 1 |
| `NoKeychainTests` roots | 2 (`Sources/BrahmaCore`, `Sources/BrahmaSafety`) | — |
| `SecretTests` file reads | 2 (`Sources/brahma/RunCommand.swift`, `Sources/brahma/CLISupport.swift`) | 1 |
| `AwakeTimeTests` roots | 2 (`Sources`, `Tests`: whole trees, nothing to rename) | — |
| `ExtensionImporterTests` reads | 2 reads of `Extensions/ExtensionImporter.swift` | — |
| `SafetyLint.scanned` / `pathCodeAlso` | 3 / 2 | 2 |
| `safety-lint-baseline.json` | 19 rules, 2,408 hits, hits by root: BrahmaCore 2,146 · BrahmaSafety 189 · brahma 70 · BrahmaAppModel 3 (`pathRemove`) — see per-rule list above | — |

---

## Spikes

### Step 4 — `bindat`/`connectat`: **NOT AVAILABLE on macOS** → Task 15 uses the absolute path with the ≤ 103-byte check

Scratch only (`/private/tmp/claude-501/s/848774181091/scratchpad/planR-spike/src/spike.swift`, 25 lines, Swift, under
`#if canImport(Darwin)`), built with `xcrun swiftc -O`, run on macOS 27.2.1 (the plan said 14; this is the dev Mac).

- The macOS SDK declares neither: no `bindat`/`connectat` in `usr/include/sys/socket.h`, no `SYS_bindat`/`SYS_connectat`
  in `sys/syscall.h` (it has `connectx` 447 and the `*at` file calls only), no export in `libsystem_kernel.tbd`.
- Runtime: `dlsym(RTLD_DEFAULT, …)` for `bindat`, `connectat`, `__bindat`, `__connectat` → all **nil**. (They are
  FreeBSD calls; Linux has none either.)
- Absolute-path fallback, in a 0700 run dir: a 77-byte path → `bind` ok, `listen` 0, `connect` ok; a **103-byte** path →
  ok; a **104-byte** path does not fit (`sun_path` is 104 bytes including the NUL). So the limit is **≤ 103 bytes**, as
  the plan says.
- The default socket path `~/Library/Application Support/Brahma/run/engine.sock` is **65 bytes** for this user.
- Consequence for `LocalSocket` (Task 14): open the run dir `O_DIRECTORY|O_NOFOLLOW`, check owner/0700 on that
  descriptor, then bind/connect by absolute path and re-check (`fstatat(dirfd, name, AT_SYMLINK_NOFOLLOW)`: a socket,
  owned by us) after `bind`; refuse a path over 103 bytes with a typed error naming `BRAHMA_HOME` as the fix. The
  `fchdir`+relative-bind trick is process-wide and not thread-safe: do not use it. Remove the "`bindat` when Step 4
  passed" branches from Tasks 14 and 15.

### Step 5 — schema guard: **today's `Store.init` already refuses a newer database** → Task 16 adds no `databaseNewer`

Scratch test in a scratch worktree (`/private/tmp/claude-501/s/848774181091/scratchpad/planR-schema`, detached at
f1c9b943, file `Tests/BrahmaCoreTests/PlanRSchemaGuardSpikeTests.swift`, **not committed**, worktree removed after).
The test builds a *newer* migrator (`Migrations.migrator()` + a real migration `vZZ-planR-newer` that creates a table),
migrates a fresh file DB with it, then opens it with today's `Store(path:backupsDir:migrations:)`:

```
PLANR-SPIKE policy=apply error=Optional(the database was written by a newer Brahma (it has migrations this build does not know: vZZ-planR-newer); run the newer build or restore a backup)
PLANR-SPIKE policy=refuseIfPending error=Optional(the database was written by a newer Brahma (it has migrations this build does not know: vZZ-planR-newer); run the newer build or restore a backup)
PLANR-SPIKE backups=[]
✔ Test newerMigratorRefused() passed after 0.812 seconds.
```

Both policies throw `StoreError.newerSchema(unknown: ["vZZ-planR-newer"])` before any write (`Store.swift:135–144`,
DB-1 G1, `migrator.hasBeenSuperseded`), and no pre-migration snapshot is taken. Existing pins:
`StoreOpenGuardTests.newerSchemaRefusedBeforeAnyWrite`, `newerSchemaMessage`; `RestoreError.newerSchema` refuses a newer
snapshot; `AppDelegate.swift:133` and `StopCommand.swift:19` already handle `.newerSchema`/`.migrationPending`.
(Build: cold `swift test --filter`, 163 s.)

**Task 16 change:** drop `StoreError.databaseNewer(known:applied:)`. The service maps the existing
`StoreError.newerSchema(unknown:)` (and `.migrationPending(count:)`) to `failed("database is newer than this engine
(build X)")`. `ServiceUpgradeTests.olderEngineRefusesNewerSchema` asserts that mapping only.

### Step 2 — `claude -p` under launchd: **DONE 2026-12-13 (controller, owner-delegated)**

Result: with bare `claude`, exit 127 `command not found` (login zsh under launchd lacks `~/.local/bin`). With the absolute path `/Users/chandra/.local/bin/claude`: exit 0, `"result":"ok"`, `is_error:false`, no login prompt or dialog. Auth works under launchd. **Consequence:** Tasks 15/17 resolve `claude` to an absolute path (ToolPaths) at install time and never rely on PATH in the LaunchAgent; doctor reports a missing path.

(Original procedure kept below.)

Not run: it spends the owner's Claude account, registers a launchd job in the owner's GUI session and must be watched.
The owner runs, in Terminal (not inside an agent turn):

```sh
SPIKE=$(mktemp -d /tmp/brahma-spike.XXXXXX)
cat > "$SPIKE/dev.brahma.spike.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>dev.brahma.spike</string>
  <key>ProgramArguments</key><array>
    <string>/bin/zsh</string><string>-lc</string>
    <string>claude -p "say ok" --output-format json &gt; $SPIKE/out.json 2&gt; $SPIKE/err.txt; echo \$? &gt; $SPIKE/exit.txt</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
EOF
plutil -lint "$SPIKE/dev.brahma.spike.plist"
launchctl bootstrap gui/$(id -u) "$SPIKE/dev.brahma.spike.plist"
for i in $(seq 1 180); do [ -s "$SPIKE/exit.txt" ] && break; sleep 1; done
echo "exit: $(cat "$SPIKE/exit.txt")"; cat "$SPIKE/out.json"; cat "$SPIKE/err.txt"
launchctl print gui/$(id -u)/dev.brahma.spike | head -40     # only if it did not finish
launchctl bootout gui/$(id -u)/dev.brahma.spike
rm -rf "$SPIKE"
```

Expected: exit 0 and JSON whose `"result"` contains `ok`. If `err.txt` says `command not found`, rerun with
`$(command -v claude)` (absolute) in place of `claude` to separate a PATH problem from auth. **An auth error blocks spec
item 5 (§6.4.11): stop and report to the controller before Task 15.** Record: exit code, the `result` text, and
whether a login prompt or dialog appeared.

### Step 3 — Keychain dialog from a LaunchAgent: **DONE 2026-12-13 (owner ran it)**

Result: the macOS Keychain dialog **appeared in the owner's session** from the LaunchAgent-run `brahma secret load`, and the owner clicked Allow. The printed output is inconclusive: the wait loop stopped on stderr's `BRAHMA_OWNER_KEY_STORE=file` warning line before `secret load` finished, and `bootout` then ended the job. **Consequence:** interactive Keychain reads from the service work, so Task 19 keeps IPC `LoadSecrets(interactive: true)`. The spike-3 fallback (the app's in-app read plus the `secretsVersion()` signal) stays documented but unused. Task 19's live test must wait for the load result itself, not just for any stderr line. Cleanup was verified: the Keychain item was deleted, the job unloaded, and the demo dir removed.

(Original procedure kept below.)

Not run: it raises a system Keychain dialog in the owner's session and needs the owner to answer it. Demo home only;
the owner key goes to a file store so only the secret read can prompt. In Terminal:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
cd /Users/chandra/brahma-wt/planR
swift build --product brahma
B="$PWD/.build/debug/brahma"
DEMO=$(mktemp -d /tmp/brahma-kc-spike.XXXXXX)
export BRAHMA_HOME="$DEMO/home" BRAHMA_WORKSPACES="$DEMO/ws" BRAHMA_OWNER_KEY_STORE=file
"$B" owner init
"$B" company create KCSpike --agents 0 --goal "keychain spike"
"$B" company list                                    # note the slug (expected: kcspike)
printf 'spike-value-0123456789abcdef' | "$B" secret set kcspike SPIKE_KEY
CID=$(sqlite3 "$BRAHMA_HOME/brahma.sqlite" "SELECT id FROM company WHERE slug='kcspike'")
# "written by a different build": replace the item so its ACL trusts only /usr/bin/security, not this brahma
security delete-generic-password -s dev.brahma.secrets -a "$CID:SPIKE_KEY"
security add-generic-password -s dev.brahma.secrets -a "$CID:SPIKE_KEY" -w 'spike-value-0123456789abcdef'
cat > "$DEMO/dev.brahma.spike.kc.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>dev.brahma.spike.kc</string>
  <key>ProgramArguments</key><array><string>$B</string><string>secret</string><string>load</string></array>
  <key>EnvironmentVariables</key><dict>
    <key>BRAHMA_HOME</key><string>$DEMO/home</string>
    <key>BRAHMA_WORKSPACES</key><string>$DEMO/ws</string>
    <key>BRAHMA_OWNER_KEY_STORE</key><string>file</string>
  </dict>
  <key>StandardOutPath</key><string>$DEMO/out.txt</string>
  <key>StandardErrorPath</key><string>$DEMO/err.txt</string>
  <key>RunAtLoad</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
EOF
plutil -lint "$DEMO/dev.brahma.spike.kc.plist"
launchctl bootstrap gui/$(id -u) "$DEMO/dev.brahma.spike.kc.plist"
# Watch the screen: expected a macOS dialog "brahma wants to use your confidential information stored in
# "dev.brahma.secrets" in your keychain". Answer "Allow" (not "Always Allow").
for i in $(seq 1 120); do [ -s "$DEMO/out.txt" ] || [ -s "$DEMO/err.txt" ] && break; sleep 1; done
cat "$DEMO/out.txt" "$DEMO/err.txt"                  # expected: "loaded 1 secret"
launchctl bootout gui/$(id -u)/dev.brahma.spike.kc
security delete-generic-password -s dev.brahma.secrets -a "$CID:SPIKE_KEY"
rm -rf "$DEMO"
```

Record: whether the dialog appeared, who it named, and the output. If no dialog appears and the load fails
(`errSecInteractionNotAllowed` or a timeout), the app's "Load secrets" keeps an in-app Keychain read and posts a DB
signal to the service instead of IPC `LoadSecrets(interactive: true)`: **note it for Task 19** (and Task 14's
`LoadSecrets` message becomes app-side).

---

## Drift since the plan was written

The plan and spec were written on `planC-collab` 91e84e9. Main has since merged 4a/C/4b, DB-1, X8, X1, O core, the
gate-proof fix, X6a, S (and its follow-ups), and G. Each item: what changed → what R's later tasks must change.

### Header, constraints, toolchain
1. **Spec path.** Header points at an old worktree → cite `docs/superpowers/specs/2026-11-21-restructure-service-design.md`.
2. **Toolchain.** Plan: Swift 6.2. Main builds with **Swift 6.4.2** (manifest still `swift-tools-version: 6.0`,
   `.macOS(.v14)`). → update the Tech Stack line; `package` access is unaffected.
3. **Commit trailer.** Plan constraint adds a `Claude-Session:` line; the controller's current instruction is
   `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` only. → controller to rule; Task 0 used the latter.
4. **Non-core targets.** The plan's exemption list (BrahmaApp, BrahmaAppModel, BrahmaMapKit, BrahmaKeychain) omits
   `brahma-pdf` (PDFKit/CoreGraphics, Darwin-only) and `brahma-helper`. → add `brahma-pdf` to the exemptions;
   `brahma-helper` stays core (it is portable and depends on BrahmaSafety only).

### Targets and modules that now exist
5. **`Package.swift` today:** `CSandboxCheck`, `BrahmaSafety` (→ CSandboxCheck), `BrahmaCore` (→ GRDB, BrahmaSafety),
   `BrahmaKeychain` (→ BrahmaCore), `BrahmaAppModel` (→ BrahmaCore, BrahmaKeychain), `BrahmaMapKit` (→ BrahmaAppModel),
   executables `BrahmaApp`, `brahma`, `brahma-pdf`, `brahma-helper`; tests `BrahmaSafetyTests`, `BrahmaCoreTests`
   (resources `Fixtures`), `BrahmaAppModelTests`, `BrahmaMapKitTests`. → `ModuleGraphTests.allowedEdges` (Task 1)
   starts from these, including `BrahmaMapKit → BrahmaAppModel` and `BrahmaMapKitTests`.
6. **BrahmaSafety exists and is scanned by the lint** (`SafetyLint.scanned` already includes it). → Task 3 is
   verification only (as planned); Task 1 Step 4b's "widen from BrahmaCore+brahma" starts from 3 roots + 2 path-rule
   roots, not 2.
7. **New BrahmaCore directories not in spec §6.1's Domain list:** `Billing/` (6, X1), `Gateway/` (18, X1 model gateway),
   `Measure/` (9, X6a), `Outcomes/` (5, O), `PR/` (40, X8), `Runtime/` (12), `Sandbox/` (3), `Principal/` (4, S),
   `Helper/` (1, S), `Net/` (1). → Task 6 must assign each; table (d) puts them in Domain, but `Gateway/`
   (engine-lifetime server, `EngineGateway`) and `Runtime/` (turn launch) are candidates for BrahmaEngine, and `PR/`'s
   git plumbing (`GitPush`, `GitFetch`, `GitWorkspace+RemoteMain`) for BrahmaGit.
8. **Test volume.** `Tests/BrahmaCoreTests` has **404** files (plan: 189); `BrahmaSafetyTests` (16) has its own
   `TestSupport.swift`/`TestScratch.swift`. → Task 12's split script and test-count expectation use 404; the support
   target replaces the Safety, AppModel and MapKit `TestScratch` copies.

### Files that moved or grew
9. `Util/` now holds only `Blocking`, `EngineGitGuard`, `OwnerKey`, `StableHash`; **`DirectoryListing` moved to
   `BrahmaSafety/Path/`**; `Platform/` is `Quarantine.swift` only. → Task 2's Foundation list drops `DirectoryListing`
   (and lists `OwnerKey.swift` once, not twice).
10. `Exports.swift` (`@_exported import BrahmaSafety`) already exists in BrahmaCore. → Task 2's `Umbrella.swift` adds to
    it (or replaces it), keeping the BrahmaSafety re-export.
11. `GitWorkspace.swift` is **4,063** lines (plan 3,944) and is already partly split: `Git/GitWorkspace+Containment`,
    `Git/GitWorkspace+HelperCommit` (S10b), `Git/GitCommand+Bounded` (X6a), `Git/RepositoryGate`,
    `Merge/GitWorkspace+Queue`, `PR/GitWorkspace+RemoteMain` (X8). → Task 5's 4-way split works around these.
12. `Sandbox/ClaudeSettings.swift` → `Sandbox/SettingsFile.swift`; `Turns/StreamParser.swift` →
    `Runtime/Claude/StreamParser.swift` (S combine). → only matters for `MovedPaths` seeds.
13. `EngineSetup` lives in **`BrahmaApp/AppDelegate.swift:18`**, not AppModel; `ToolLocator` in
    `BrahmaAppModel/Engine/ToolLocator.swift`; `EngineHost.swift` is **286** lines (spec 230). → Task 15's
    `ToolEnvironment.swift` moves `EngineSetup.resolveTools` out of the **app executable** (an executable target's code
    cannot be imported: it must move first).
14. `Store+Asks.swift` **930** lines (spec 733), `Store+AskLifecycle.swift` **319** (307). → Task 8 sizing.
15. Core Store functions sit outside `Store/` (`Lifecycle/AgentLifecycle.swift`, `Safety/EmergencyStop.swift`,
    `Engine/EngineHealth.swift`, `Engine/CompanyClock.swift`); 54 `extension Store` files outside `Store/` (spec: 26).
    → Task 4 must pull the core halves down (table c).

### Plan S's delivered names (see (f))
16. `ToolPaths.fixedLaunchctl` and `Spawn`'s `.session` leadership **already exist**. → Task 17 needs no kernel edit for
    them; drop "add `ToolPaths.launchctl`" and "add a new-session option" (keep only `LocalSocket` as R's kernel edit).
17. `SeatbeltProfile.render` is in **BrahmaSafety**. → Task 18's socket-deny render is a kernel edit: add it to the
    Global Constraint's allowed list with the same security review, or carry the rule through `SandboxPolicyFactory`.
18. `SandboxPolicyFactory` path: `Sources/BrahmaSafety/Policy/SandboxPolicyFactory.swift`; no `BrahmaSafety/Principal/`.
19. `AlertScope`/`GlobalAlert` are in `BrahmaCore/Principal/AlertScope.swift`, not the kernel, and reference
    `HoldReason` (Engine). → Task 6 placement.
20. `SafetyLintTests` is 1,281 lines with 136 hard-coded `Sources/BrahmaCore|brahma` paths (scopes, exemptions,
    `pathRemoveAllowed`). → Task 1 must route all of them through `MovedPaths`, not only roots and baseline keys;
    `baselineKeysRenamedNotDropped` pins 19 rules / 2,408 hits.
21. `launchctl` already appears in 7 source files (kernel `ToolPaths`, `SeatbeltProfile`; BrahmaCore canary probes,
    `ClaudeSettings`). → Task 17's `ServiceGuardTests.launchctlOnlyInInstall` must ban *invocations*
    (`Spawn` of `ToolPaths.fixedLaunchctl`, `SMAppService`, `bootstrap gui/`) or allowlist those 7 files with reasons.
22. S10a added the **engine request pump** (`startRequestPump`, an engine-lifetime task) and `Store+EngineRequests` /
    `EngineRoute`. → Task 15: the service starts and stops it; Task 9: it is not in `isIdle` (keep it out).

### X1, X6a, O, C, DB-1, S additions to the tick and the Store
23. **Tick: 51 steps, 30 step ids** (table a). New since the spec: `taintHold` (Ruling 23/FW-1: gates merge, release,
    admission and dispatch), `sleepGuard` update, `sweepShowRequests` (C4c), `idleRituals` (X1 T15), `gate` (C3b,
    **between memory ingest and the handbook skeleton**), billing/presence/daily share inside usage (X1 T14/T15,
    Ruling 80), `canaryWatch` (S7c), `modelProbe` (X1 T13), `concierge` (C4c, between admission and dispatch),
    `measure` (X6a, runs under a stop), `optimize` (DB-1). → Task 9's literal id list and gate table come from (a);
    Task 10 adds `TaintHoldStep`, splits `KnowledgeStep` into `MemoryIngestStep`/`HandbookStep` with `GateStep`
    between; Task 11 adds `ModelProbeStep`, `ConciergeStep`, `MeasureStep`, `OptimizeStep`. Rows 1–12 / 13–20 become
    1–16 / 17–28 (28 participants + admission + dispatch).
24. **`TickContext` needs** `taintHeld`, `taintUnknown`, `preset` (`PacingPreset`), `ownerZone`, `idleRituals`,
    `calibration`, `reservedLE`, `reaped`; `UsageDecisions` needs `subscriptionDecisions` and `gatewayAgents`
    (admission passes `gatewayAgents` to `Scheduler.select`; concierge reads `subscriptionDecisions`).
25. **Orchestrator: 120 stored members, 15 task slots** (spec: 12 maps). `gateTask`/`taintRetryTask` are in `isIdle`
    but not cancelled by `shutdown`; `requestPump`/`walShipper` are outside `isIdle`. → `TaskRegistry` must preserve
    both sets exactly (pin them in Task 9).
26. **Recovery order is 29 items** (plan lists 12) — see (a). → `RecoveryOrderTests` literal.
27. **New `Orchestrator+*.swift` files** not in the plan's delete lists: `+Gateway` (363), `+ModelProbe` (300),
    `+Pacing` (117), `+Show` (114), `+Measure` (21). `+Budget` and `+Review` also hold `extension Store` blocks. → Task
    10/11 file lists.
28. **Store:** `Store.init` has a **required `migrations: MigrationPolicy`** (DB-1) → `Store.standard` takes and
    forwards it (8 Sources + 259 Tests call sites). `StoreError.newerSchema(unknown:)` and `.migrationPending(count:)`
    exist → Task 16 adds no error type (Step 5). New Store state (`optimizeClock`, `helperSlot`, `routeSlot`,
    `engineTokens`, `memoryShadowMemo`) references Domain/Engine types → Task 4 cut list (table d).
29. **Lock sites: 10** (plan 6): + `DevMergeScenario`, `Doctor.engineRunning` (probe), `brahma workspaces
    repair-paths` (S15-R6); `planRestore` is a probe. → Task 16 file list (table e); probes ask the service and must not
    suspend it.
30. **Company-owned writers added by X8/O** (`Store+PR*`, `Store+RemoteMain`, `Store+IssueComments`, `Outcomes/`) →
    Task 7's follow-up list.
31. `MCP/JSONValue.swift` already exists (13 Domain users). → Task 14's `Envelope.body: JSONValue` reuses it after it
    moves to BrahmaModel; no second `JSONValue`.

### Migration registration (no R migration, but moves and P)
32. `Migrations.migrator()` (`Migrations.swift:644–655`) registers, in order: `registerPlan5`, `registerPlanL`,
    `registerPlan4b`, `registerPlanML`, `registerPlanDB1`, `registerPlanX8`, `registerPlanX1`, `registerPlanO`,
    `registerGateProof`, `registerPlanX6a`, **`registerPlanS` (last)**; split across `Migrations.swift` (2,297 lines)
    and 7 `Migrations+*.swift` files. → All 9 files go to BrahmaStore together; `MigrationFreezeTests` (6 path literals),
    `PR/X8MigrationLiteralsTests` and `Outcomes/MigrationVOTests` re-key through `MovedPaths`; P's
    `"vP-change-topics"` registers **after `registerPlanS`**.

### Things the plan got right that still hold
- Agent/item state sets, `Store.ownerDecide`/`ownerAnswer`/`ownerRescind`/`acknowledge` as the only owner-decision
  entry points, observer order `[OutcomeFacts, Episode, TaintedCommit]`, `orchestrator.lock` at `<home>/orchestrator.lock`,
  `BrahmaPaths.runDir = <home>/run`, `brahma stop` working without a database (`stopWithoutDatabase`).

### Biggest items that change R's task list
1. **Cycle cuts are ~4× the spec** (133 upward type edges vs ≈ 35). Add a "pull value types down" task (Engine/,
   Scheduler/, Verify/ values, `JSONValue`, `EngineRoute*`, `Secrets`/`OwnerPrincipal`/`OwnerNotices` values) before
   Task 4, or re-plan the target split.
2. **Tick has 30 step ids, not 22**; Knowledge must split around `gate`; 7 new participants; 15 task slots.
3. **`bindat` does not exist on macOS**: drop it from Tasks 14/15 (absolute path ≤ 103 bytes).
4. **Schema guard already exists**: Task 16 drops `databaseNewer`.
5. **Guard allowlists and the lint are much larger** (34 files / 236 path literals; `gitCommandFiles` 8, not 2).
6. **Kernel edits:** `ToolPaths.launchctl`/new-session already delivered; `SeatbeltProfile.render` (Task 18) is a new
   kernel edit to authorise.
7. **Lock sites 10, not 6**, two of them probes.

---

## Task 0b delta, `main` 7ba8e199 (Plan O integration tip; `planR` f24f9bfe = R's docs rebased onto it)

Re-run with the committed ledger tooling, on 7ba8e199 and, for a like-for-like baseline, on f1c9b943 (a `git archive`
export in the scratchpad):
- `.superpowers/sdd/planR/scripts/depscan.py` — inv (d)'s method plus the rev 3 corrections (names a file shadows with a
  nested declaration and `.`-qualified members are skipped; code inside string interpolation is kept; an
  `extension Orchestrator` block counts as a reference). Graph A and B mappings as data; `--simulate <file>` moves named
  top-level declarations first. On f1c9b943 it reproduces rev 3's **26** edges exactly (same pairs, same type names).
  Python 3 (`python3 -I`), not Swift or shell: ledger tooling only, nothing builds or runs it.
- `.superpowers/sdd/planR/scripts/counts.sh` — the hand counts below. Its member count uses one fixed rule (4-space
  stored `let`/`var` inside `actor Orchestrator`, not computed): **119 on f1c9b943** where Task 0's hand count said 120,
  and its `Store(path:` count reads 261 in Tests where Task 0 said 259 (comments included). Deltas below are
  method-consistent (both trees by the script).

Plan O merged lanes A and B plus its app, gate, red-team and mirror fixes: 368 files, +23,127/−1,706 since f1c9b943.

### (a) Tick: **no new or moved step**
The `schedule(now:)` top-level statement list is identical (script diff empty, line numbers aside). Step ids stay **30**,
the pinned sequence stays 37 entries. One new **sub-step inside `handbook`**: the refresh (`:856–868`) now passes
`archives: scanning ? .held : .later` to `HandbookRefresh.run` and calls `scanMirrorArchives(companyId:)` when the mirror
scan is running or the sweep left archives waiting. It sits inside the refresh's existing `HandbookRefresh.isHeld` guard,
so `TickGatesTests`' `handbook` row is unchanged. Recovery order (`start()`): unchanged (29 items). `+Review` (gated diffs,
client name) and `+Sandbox` (`SandboxEnvironment.current(claudeTmpRoot:)`) changed bodies only.

### (b) Stored members and slots
- **+3 members** (119 → 122 by the script): `mirrorTask`, `mirrorQueue` (`[String]`), `mirrorScanWillSweep` (a tests-only
  `@Sendable` hook).
- **Task slots 15 → 16**: `mirrorTask` (`Task<Void, Never>?`, `didSet { resumeIdleWaitersIfIdle() }`) — 9 dictionaries +
  **7** singles (`secretsTask`, `gateTask`, `mirrorTask`, `taintRetryTask`, `pushTask`, `stopObserverTask`,
  `previewTask`). It is in `isIdle` **and** in `shutdown`'s cancel-and-await list (`"resource mirror scan"`, after
  `"engine requests"`), unlike `gateTask`/`taintRetryTask`.
- **New detached task**: `scanMirrorArchives` (`Orchestrator.swift:1152`) starts `Task.detached { [self] in … }` that
  loops `while let next = await nextMirrorScan()`: a **pull** back onto the actor per company (`nextMirrorScan` pops
  `mirrorQueue`, and clears `mirrorTask` itself when the queue is empty or the task is cancelled), not a single finish
  callback. Owner: `HandbookStep` (row 12). Concurrency rule 2 applies: the loop captures `store`, `paths`, `blocking`
  and the engine only; `nextMirrorScan` becomes a `package` actor method that delegates to the participant (no
  `StepResult` case needed).
- `nonisolated let`s: still **24**.

### (c) Store
- `Store/` **72 → 73** files: + `Store/ErrorText.swift` (`public enum ErrorText`, the CLI's printable error text; GRDB
  error types only). Graph B: Domain with the rest of `Store/`. Graph A / 13b: Store core (no feature types).
- `extension Store` files outside `Store/`: **57 → 62** (54 → 59 plus the 3 `Orchestrator*` files): + `Outcomes/ClientText`,
  `Outcomes/NextTasks`, `Outcomes/NotificationActionPolicy`, `Outcomes/ReplayExport`, `Outcomes/SetupChecklist` (all
  Domain under graph B).
- `Store(path:` sites: Sources **8** (same 8 files), Tests 261 → **279**. Every one passes `migrations:`.

### (d) Upward edges under graph B: **26, unchanged set; 1 new cut row**
`depscan.py --graph B` on 7ba8e199: **26** — the same 26 type names in the same 5 pairs as rev 3 (Foundation→Domain 1,
Model→Domain 7, Git→Domain 6, Domain→AgentTools 4, Domain→Engine 8). Multi-target names: 0. New *users* of those types:
- `JSONValue` ← `Preview/BackendAdapter.swift` (covered by the `JSONValue` move).
- `Orchestrator` ← `Store/Store+Secrets.swift:564` (`Orchestrator.withheldCheckTail`): covered by the existing
  `withheldCheckTail` row; add it as a third caller.
- `Orchestrator` ← `Store/Store+ResourcePurge.swift:936` (`Orchestrator.gateArchives(store:paths:companyId:)`, a
  `public nonisolated static` at `Orchestrator.swift:1179`): **new cut row** for Task 1b Group 4. Its body uses
  `Orchestrator.ownerSandboxRunner` (already moving to the Domain namespace `SandboxBaselines`), `Vault`, `ContentVault`,
  `SandboxedUnzipReader`, `SandboxedPDFReader` (all Domain). Cut: the body moves to `SandboxBaselines.gateArchives` (Domain);
  `Orchestrator.gateArchives` stays as a public forwarder (public surface unchanged); `Store+ResourcePurge` calls
  `SandboxBaselines.gateArchives`.
Total graph-B cut rows: rev 3's list + 1 (≤ 10: no stop).

### (e) Lock sites: **unchanged (10)**
Same 10 sites; only line numbers moved (`ProviderProbe.swift` 101 → 111, `Store+Taint.swift` 728 → 744). Readers unchanged.

### (f) Guards, lints, tests
- Path literals `Sources/BrahmaCore|Sources/brahma` in tests: **236 in 34 files → 239 in 37 files**. New files (1 each,
  all `Sources/BrahmaCore/Outcomes/…` reads): `Outcomes/OutcomeSummaryTests`, `Outcomes/OutcomeStampTests`,
  `Outcomes/NextTasksTests`. `SafetyLintTests` still 159 matches (136 scope/exemption/allowlist paths). Also counted now
  (Task 0 did not): `Sources`-relative `"BrahmaCore/…"` path pins in `GatewayEgressLintTests` (allowed set, read path),
  `RuntimeIdLintTests.runtimeDir`, `OwnerPrincipalTests` (expected mint sites, read path); Task 1 routes those too.
- Allowlists: unchanged — `gitCommandFiles` 8, `MainGuardTests` writers 4 + `MCP/`, `EmergencyStopTests` MCP dir 1,
  `NoKeychainTests` roots 2, `SecretTests` reads 2, `AwakeTimeTests` roots 2, `ExtensionImporterTests` reads 2,
  `SafetyLint.scanned` 3 / `pathCodeAlso` 2, **`pathRemoveAllowed` 44**.
- Safety-lint baseline: **19 rules, 2,401 hits** (was 2,408): `failOpen` 1,053 → 1,047, `promptEscape` 432 → 430,
  `descriptor` 351 → 352, the rest unchanged. By root: BrahmaCore 2,140 · BrahmaSafety 189 · brahma 69 · BrahmaAppModel 3.
- Display-lint baseline (`Tests/BrahmaAppModelTests/Fixtures/display-lint-baseline.json`): 15 rules, **8 hits**
  (`escape` 8 in 4 files), the same on both trees.
- Test files: BrahmaCoreTests 404 → **455**, BrahmaAppModelTests 133 → **144**, BrahmaSafetyTests 16 → **17**,
  BrahmaMapKitTests 7. Files with `@testable import BrahmaCore`: 469 → **526**. New fixture
  `Tests/BrahmaCoreTests/Fixtures/unit-tier-baseline.tsv` (Plan P tiers: keyed by test path; Task 12 must re-key it when
  test files move) and `scripts/test.sh` (unit/process tiers, `--changed`).
- `Package.swift`: unchanged.

### Consequences for the plan (applied in this commit)
- Task 1: 37 files / 239 literals; `pathRemoveAllowed` 44; display-lint 8; safety lint 19 / 2,401.
- Task 1b Group 4: + `Orchestrator.gateArchives` row; `withheldCheckTail` gains `Store+Secrets:564`.
- Task 9: **16** slots (7 singles); the shutdown set is all 16 plus `requestPump`; the mirror scan's pull loop.
- Task 10 row 12 (`HandbookStep`): + `mirrorQueue`, `mirrorScanWillSweep`; `mirrorTask` in the registry.
- Test wiring: 526 files with `@testable import BrahmaCore`.

## Rev 4 (SVC-0) light-graph scan, `planR` 3003ecf8 (on `main` 93e59665)

Owner decision C3 (consolidated plan §5.1): service only + light split. `depscan.py` gains `--graph L` (Foundation, Model,
Core; everything not in `Util/`, `Platform/`, `Model/` or the three root files maps to Core).
- `depscan.py --graph L`: **8 upward type edges** — Foundation→Core 1 (`OwnerShellGuard` ← `Paths.swift`), Model→Core 7
  (`AutonomyPreset`, `LandingMode`, `MergeSettings`, `MergeStrategy`, `PackCatalog`, `TurnTokenFormat`, `UltraCaps`).
  Multi-target names: 0. Graph B on the same tree: the same 26 as Task 0b.
- Simulated moves (`AutonomyPreset`, `LandingMode`, `MergeSettings`, `MergeStrategy`, `TurnTokenFormat`, `UltraCaps`,
  `PlanTier`, `JSONValue` → Model; `StoppedByOwner` → Foundation): **2 remain**, the partial move (`OwnerShellGuard` →
  `TurnEnvironment`) and the inversion (`PackCatalog`, `roleWeight` moves up). `StoppedByOwner`'s move changes nothing
  under L; rev 4 leaves it in place.
- Test literals that a light move touches: about 10 file literals under `Util/`, `Platform/`, `Model/`, `Paths.swift`,
  `TerminalText.swift`, `OrchestratorLock.swift`, `MCP/JSONValue.swift`; 12 whole-root scopes (`"Sources/BrahmaCore"` and
  the `Sources`-relative `"BrahmaCore"`); later moves `Sources/brahma/RunCommand.swift` (SecretTests, safety-lint baseline)
  and `Sources/BrahmaAppModel/Engine/ToolLocator.swift` (SafetyLintTests, baseline).
- Lock sites re-read: unchanged set of 10; `Store+Taint.swift` callers at `:721`/`:733`, `engineLock` at `:743`;
  `ProviderProbe.swift:111`. `Orchestrator.swift` 2,896 lines; `shutdown(bound:)` at `:701`, `held` at `:767`.

## SVC-2 (Tasks 1b, 2, 3) as built, `planR` on 6803ca2c

- **Targets.** `BrahmaFoundation` (→ BrahmaSafety): `Util/{Blocking,EngineGitGuard,OwnerKey,StableHash,TurnEnvironment}.swift`,
  `Platform/Quarantine.swift`, `Paths.swift`, `TerminalText.swift`, `EngineLock.swift` (was `OrchestratorLock.swift`; the
  class is `EngineLock`, `public typealias OrchestratorLock = EngineLock`, `OrchestratorLockError` kept). `BrahmaModel`
  (→ BrahmaFoundation, BrahmaSafety, GRDB): all of `Model/**` (18 entries), including Group 2's `AutonomyPreset`,
  `LandingMode`, `MergeSettings`, `MergeStrategy`, `PlanTier`, `UltraCaps`, `TurnTokenFormat`, `JSONValue`.
- **Type moves (Task 1b).** Group 1: the turn variables' values → `TurnEnvironment` (Foundation); `OwnerShellGuard`,
  `TurnContainment`, `MCPConfig` keep forwarders. Group 2: the six types above split one per file into `Model/` in place;
  `TurnTokenFormat`, `JSONValue` moved whole; `roleWeight` moved up to `Org/RoleWeight.swift` (the inversion);
  `PR/LandingMode.swift` renamed `PR/LandingSwitch.swift` (two `LandingMode.swift` in one module are not allowed).
- **Access.** `internal` → `package` only where a source target needed it (compiler-driven): `Blocking` and its members,
  `EngineGitGuard` and `engine`/`willRunGit`/`takeViolations`, `ChannelMember` and its members, `Sender.id`,
  `Ask.clientSource`/`taintedByClientAlone`, `JSONValue`'s five `*Value` accessors and `from(_:)`, `WorkItem.validatePaths`, the
  `WorkItemPatch.touches*` flags, `WorkEventKind.feed`, `Sprint.day`, `Blocking.init`. **Explicit `package init`s** (memberwise, same
  labels, order and defaults): the synthesized memberwise init is `internal`, and BrahmaCore builds these across the module
  boundary: `Turn`, `WorkItem`, `WorkItemEvent`, `WorkNotice`, `Ask`, `Channel`, `ChannelMember`, `Message`, `InboxItem`,
  `Company`, `Sprint`, `SprintProgress`, `BrahmaPaths.ExtensionDirs`. Not `public`, so the surface golden does not move.
- **Public surface.** The one accepted diff: `class OrchestratorLock` → `class EngineLock` (its five members re-qualified)
  plus `typealias OrchestratorLock`.
- **depscan `--graph L`.** 0 upward edges before the move (Group 2). After it the script, which reads `Sources/BrahmaCore`
  only, has nothing left to count; the compiler holds the layering from here (Foundation and Model cannot import Core).
- **Task 3.** `ModuleGraphTests.kernelBoundary` reads the manifest: `BrahmaSafety` → `CSandboxCheck` only, `brahma-helper` →
  `BrahmaSafety` only, no target below BrahmaCore reaches it, and BrahmaModel's closure is Foundation, Safety, CSandboxCheck,
  GRDB. The `Safety/` files S left in BrahmaCore **stay in BrahmaCore** under rev 4: 18 today, the 17 of (S) plus
  `InvisibleMarkers.swift` (6b012634, 2026-12-15). Only `TurnEnvironment`'s values moved down (Group 1).
