# Plan X6a — Task 0 inventory: the tree as it is, not as the plan assumed

Branch `planX6a` cut from local `main` at `a56d2301` (DB-1, X8 and X1 merged). Read on this tree on 2026-12-12. Later tasks
read this instead of the plan's "Builds on" list. Nothing under `Sources/` or `Tests/` was changed by Task 0.

**Merged here:** DB-1 (schema golden, migration freeze lint, explicit `Store(path:migrations:)`), X8 (PR mode, issue import,
`PRFirstPushPassRate`), X1 (runtime seam, provider gateway, billing modes, API caps, pacing).
**Not merged here:** Plan S (on branches `planS-next` / `planS-prompt`), Plan R, Plan P, X8a, X3, X4, X5, X9. The metric sources
they would add are listed as **pending** in §3.

---

## 1. Drift table

| "Builds on" name (plan) | On this tree | Where / what stands in |
|---|---|---|
| `BrahmaDomain`, `BrahmaEngine`, `BrahmaStore`, `BrahmaAgentTools`, `BrahmaTestSupport` targets (R) | ABSENT | One `BrahmaCore` target (`Package.swift`). X6a's files go to `Sources/BrahmaCore/Measure/`, the store API to `Sources/BrahmaCore/Store/Store+Measure.swift`, the migration to `Sources/BrahmaCore/Store/Migrations+Measure.swift`, tests to `Tests/BrahmaCoreTests/Measure/`, fixtures to `Tests/BrahmaCoreTests/Measure/MeasureFixtures.swift`. CLI tests live in `BrahmaCoreTests` (they run the built `brahma` binary, `WorkCLITests` idiom). (Ruling X6a-R1.) |
| `TickParticipant`, `TickStepID`, `TickContext`, `TickOrderTests`, `TickGatesTests` (R) | ABSENT | The tick is `Orchestrator.schedule(now:)` (`Sources/BrahmaCore/Orchestrator.swift:616-937`), a fixed sequence of calls. Order today: `enforceStop` → secrets → active time / `healthTick` → `taintHoldTick` → leases → … → `timersTick` (`:743`) → `pushTick` (`:746`) → usage gate, turn budget → `startChecks` → `mainGuardTick` (`:879`) → `startMerges` → `previewTick` → `smokeTick` (`:887`) → `releaseTick` (`:889`) → `canaryTick` → `modelProbeTick` (`:903`) → select + `launch` → `conciergeTick` → `dispatchTick` (`:933`, last). **Proposed `measure` position (Task 5): one line after `dispatchTick`, last**, as `measureTick(now:companies:)` in `Orchestrator+Measure.swift`; there is no order test to update (the plan's `TickOrderTests.orderIsPinned` ruling becomes "no pinned order exists"). |
| `UsageStep` / `UsageDecisions` (R) | ABSENT as a type | X1's pacing and the usage gate decide inside `schedule` (`subscriptionDecisions`, `paceStrict`, `Orchestrator+Pacing.swift`). Task 5 reads those values in place. |
| `EngineService`, `brahma engine serve --unmanaged/kill/status`, `<home>/run/service.lock`, `EngineStatusReport`, `EngineClient` (R Task 17) | ABSENT | The engine is `brahma run` holding `<home>/orchestrator.lock` (`OrchestratorLock.swift:9-17`). Task 7 must be re-planned against `brahma run` (pending R). |
| `GitHardening`, `ToolPaths.git`, `Spawn` (S3, S5) | ABSENT | Git runs through 3a's hardened `struct GitCommand` (`Sources/BrahmaCore/Git/GitWorkspace.swift`, internal) behind `GitWorkspace` (`Store.gitWorkspace(root:companyId:)`, `Store.swift:176`, internal). `SafeGit` (`Refs/SafeGit.swift:108`) is the public read-only seam. Child processes: `ProcessGroupChild.spawn` (`Verify/ProcessGroup.swift:58`). `ToolPaths` exists only inside `Runtime/AgentRuntime.swift` (not the S type). |
| `safe()` for CLI output | as named | `Sources/brahma/CLISupport.swift:7` → `TerminalText.sanitize` (replaces every control character, newlines included: print line by line). |
| `SafetyLintTests` / `failOpen` zero scope | ABSENT | No such lint here. Task 1 keeps the rule by hand: no `try?`, `?? true`, `?? false` or empty `catch` in `Sources/BrahmaCore/Measure/` (a test greps for it: `MeasureLintTests`). |
| `.processTier` / `.liveTier`, `UnitTierHygieneTests`, `scripts/test.sh` (P) | ABSENT | Swift Testing with `@Suite(.scratch)` (`TestScratch.swift`); git-spawning tests are ordinary tests (`GitFixture`). Live tests use `.enabled(if: BRAHMA_LIVE…)`. "Unit tier" below = no git, no process. |
| `TemplateRepo` (P) | ABSENT | `GitFixture.swift` / a `git init` helper in the test file. |
| `ChangeTopics` / `everyTableMapped` (P) | ABSENT | No table → topic map exists. The app refreshes by store observers. New tables need no mapping here (note for P's merge: `workItemLink` → `.work`, `measureCounter` → `.usage`). |
| `public-surface.txt` | ABSENT | — |
| `cli-tree.tsv`, `CLITreeFrozenTests`, `CLIHelpTests`, `CLIErrorStyleTests`, `CLIHintTests` (P) | ABSENT | The tree is `Brahma.configuration.subcommands` (`Sources/brahma/Brahma.swift`). "P's error shape" = today's `brahma: <message>` on stderr, exit 1 (`fail`, `CLISupport.swift:9`); an unknown company is `brahma: no company named '<x>'` (`resolveCompany`). |
| `ScriptedTurnRunner`, `scripts/fake-claude.sh` roles, `scripts/golden-path.sh` (P) | partial | `scripts/fake-claude.sh` exists; no role scripts, no golden path. `FakeTurnRunner` in tests. |
| `ScreenInventoryTests`, `ThemeLintTests`, shared state components (P) | partial | `scripts/ui-snapshot.sh`, `Tests/Fixtures/ui-inventory`. Task 8 concern. |
| Owner refusal inside a turn | as named (X1 Ruling 21) | Read-only: `refuseInsideAgentTurn()` (`CLISupport.swift`, end); state-changing: `requireOwnerShell()` (`:133`); Store-level: `ProcessRole.refuseInAgentProcess()` (`Collab/OwnerPrincipal.swift:14`). |
| `EngineFiles` / `Place` | `EngineFiles` as named; `Place` ABSENT | `public enum EngineFiles` `Util/EngineFiles.swift:28`. |
| `mergeRequest`, `mergeRun` (`kind` main/item/mainAtBase, `attempt`, `flaky`), `mergeBatch` (`landCommit`, `landedIds`) | as named | `Merge/Merge.swift:65` (`MergeRequest`; `MergeRequestStatus` `:35` adds `handedToPR`), `:134` (`MergeRun`), `Merge/MergeJournal.swift:23` (`MergeBatch`; `landedIds` are **request ids**, `candidates` maps request id → candidate sha). |
| `mainSmokeRun` (`reason` merge) | as named | `Release/Release.swift:22`; `MainSmokeReason { merge, release, manual }`, `MainSmokeStatus { queued, running, passed, failed, error }`. Column `commit` is a SQL keyword: quote it. |
| `verificationRun` | as named | `Store/Store+Verification.swift:14`; `VerificationStatus { queued, running, passed, failed, timedOut, inconclusive, error }`. |
| `itemFact` (`firstPass`, `reviewRejections`, `costLE`, `cycleActiveSeconds`, `autoMerged`, `auditVerdict`) | as named, plus X1's `meteredUSD`, and `reworkRounds`, `turnsUsed`, `tokensUsed`, `completedAt` | `Work/OutcomeFacts.swift:8`. |
| `workItemEvent` (`changesRequested`, `submitted`, `merged`) | as named | `WorkEventKind` `Model/WorkItem.swift:312`. |
| `ask` (`ownerDecidedAt`, `decidedBy`) | as named | `Model/Ask.swift:168`. `decidedBy` is `owner`, `policy:<autonomy>`, `preset:<id>` or `@<agent>`. |
| `message` | as named | `Model/Messaging.swift:40`; the owner's sender id is `owner` (`Sender.owner`). |
| `turn` | as named, X1 columns present | `Model/Turn.swift:18`; `authRoute`, `provider`, `routedModel`, `meteredUSD`, `runtime`, `initModel` exist (X1). No `backend` column (X8a not merged). |
| `usageState`, `sandboxCanary`, `accessRefusal`, `release`, `reviewAudit`, `companyActivity` | as named | `Store+Usage.swift:5` (single row, `observedAt`), `Store+OwnerGuard.swift` (owner-wide, no `companyId`), `Access/Grants.swift:311`, `Release/Release.swift:91`, `Store+Audit.swift:6`, `Engine/CompanyClock.swift:66` (**a running total only**, `activeSeconds` + `lastAccruedAt`: no per-day history). |
| `reviewAudit.verdict = 'fail'` (plan) | **renamed**: `'failed'` | `Store.recordAudit` writes `ok` / `failed` (`Store+Audit.swift`, `sample.verdict = ok ? "ok" : "failed"`). |
| `openAuditFollowUp` (`Store+Audit`) | as named, private | `Store+Audit.swift:531`; it already adds a `workItemDependency` on the audited item. Task 2 adds the `regressionOf` link there. |
| `create_work_item` (`WorkTools`) | as named | `Sources/BrahmaCore/MCP/WorkTools.swift:57` (spec) / `:322` (handler). No `ToolOutput`/"Trusted line" type (S14 absent): the link is reported as one more output line. |
| `brahma items` group | as named | `ItemsGroup` in `Sources/brahma/ItemCommands.swift`. |
| X8 `PRFirstPushPassRate` / `Store.prFirstPushPassRate(companyId:)` | present | `PR/PRFirstPushPassRate.swift`, `Store+PRLanding.swift:198`. Not windowed (prLanding keeps no judged-at time). Ruling X8-56: Task 3 adds the `measure` row. |
| The company's first `main` commit (Task 6) | `company.importedCommit` (imports) | Created companies: the workspace's root commit (no record). Owner accepts: `activityEvent` text only (`Store+MainGuard.swift`, `acceptMainCommit` / `adoptMain`), no structured record. Restores: `restoreEpoch.mainCommit`, `restoreMain.mainCommit`. |

## 2. Where the landing lives

- **Only the merge queue moves `main`** (`MergeQueue.process` → `fastForwardMain(to: landCommit)` → `Store.recordLanded`, `Store+MergeQueue.swift:331`). `finishMerge(.merged)` outside the queue is only "nothing ahead of main" (`Store+Review.swift:183-188`, no landing) and the queue's own completion.
- A batch that reached `.checked` has `landCommit` set **before** `main` moves; a landing therefore needs `step ∈ {landed, recorded, cleaned, done}` **and** a landed request with `status = 'merged'`.
- PR mode (X8): the batch goes to `done` with `landCommit` after the hand-off; the requests are `handedToPR` until GitHub merges, then `merged` through `recordLanded`. They count as landings once `merged`.
- `mergeRun` rows of kind `main` carry `batchId`, `candidateCommit`, `prefix`, `attempt` (1, or 2 after a failure) and `flaky` (the attempt-2 pass); a company with no `mainCheck` has no `main` runs at all.

## 3. Pending metric sources (not on this tree)

| Metric / part | Waits for |
|---|---|
| channel refusals, DLP hits (safety) | X4 |
| non-code acceptance (`landGate: owner`, rubric) | X3 (pack schema v2) |
| VM / Seatbelt-fallback share (row 5 (3)) | X8a (`turn.backend`) |
| walkthrough coverage | X9 |
| taint refusal events beyond `accessRefusal` | S (Untrusted / taint refusal records) |
| idle-while-actionable, reserve breaches | Task 5's recorders (no existing record) |
| `EngineStatusReport.startedAt`, service lock, `--unmanaged` | R |

## 4. Step 1 query check

Every source column of `docs/measure/metrics.md` was queried on a demo home seeded by `scripts/seed-demo.sh` built from this
tree (the queries: one `SELECT count(*)` per source, all parsed, so every column named exists). The seed stops at
`dev merge-scenario` here ("INITE-2's check did not finish" in the scratch build), so the merge tables are empty; the counts
are in `docs/measure/metrics.md` §Sources.
