# What `brahma measure` counts

`brahma measure <company> [--since YYYY-MM-DD|all] [--format md|json]` prints spec §8.6.1's metrics for one company over a
window (default: the last 28 days; `all` = since the company was created; a date starts at midnight in your time zone). It
reads engine records only and changes nothing.

Rules for every number:

- **A number is never shown without its denominator.** A rate prints as `97.4% (38/39)`.
- **A rate over fewer than 20 events prints `insufficient data (n=<n>)`**, never a percentage (0 events included).
- **Counts** (cap overruns, reserve breaches) are never "insufficient": `0 (target 0)` is a result.
- **A metric whose source does not exist yet prints `not applicable: <reason>`.**
- Every query is limited to the company (`WHERE companyId = ?`); git is read only in the company's own workspace repository.
- Each metric states its **basis**: what was counted and what was left out (history from before a record existed is
  excluded and said so, never counted as zero).

Marked **controller's call** below: a definition this plan chose where the spec leaves the shape open.

## Landings

- **Landing** (controller's call): one move of `main` by the merge queue: a `mergeBatch` row with `landCommit` set, `step` in
  `landed`, `recorded`, `cleaned`, `done`, and at least one request of its `landedIds` with `mergeRequest.status = 'merged'`.
  Its time is `mergeBatch.finishedAt` (else `updatedAt`). PR-mode landings (Plan X8) count once their requests are `merged`;
  their time is still the batch's, which is when the engine handed the pull request off, not when GitHub merged it. The
  green-main, first-pass and queue-health rows say so (`PR-mode landings are dated at hand-off`).
- **Landed item**: the item of a `merged` request in a landing's `landedIds` (`landedIds` holds request ids). The queue is the
  only thing that lands an item; an item completed because nothing of it was ahead of `main` is not a landing.

## Metrics

| Metric (id) | Numerator | Denominator | Sources |
|---|---|---|---|
| **green-main rate** (`greenMain`) | landings whose `main`-kind `mergeRun` for the landed candidate (`batchId` = the batch, `candidateCommit` = `landCommit`) passed at `attempt = 1` and is not `flaky`, and whose `mainSmokeRun` with `reason = 'merge'` for `landCommit` passed with none failed or errored (when the company has a smoke check: an error, a run not finished and no run at all are each not green; for landings from before the smoke check was first set, by `measureMeta` `smokeCheckSetAt:<companyId>`, only a missing or unfinished merge smoke is waived: their main run is judged like any other, and their count is stated). A landing whose merge smoke failed or errored is never green and never excluded, whatever the smoke check is now (set later, changed or cleared), even without a main run | landings with a `main`-kind run (**controller's call**: a landing of a company with no main check has no main run and is excluded, with the count stated in the basis) | `mergeBatch`, `mergeRequest`, `mergeRun`, `mainSmokeRun`, `company.mainCheck`, `company.smokeCheck` |
| **first-pass rate** (`firstPass`) | landed items with `itemFact.firstPass = 1` (no check failure and no review rejection) | landed items with an `itemFact` row | `itemFact`, landings |
| **queue health** (`queueHealth`) | median (and p95, nearest rank) seconds from `mergeRequest.enqueuedAt` (**controller's call**: an item is queued when its review approves it, so this is approval time) to the landing batch's `finishedAt`; bisect isolations; flake rate | merged requests of landings in the window | `mergeRequest`, `mergeBatch`, `mergeRun`, `verificationRun` |
| ↳ bisect isolations | requests of a batch of ≥ 2 that did not land and have a `failed` `mergeRun` of that batch with their `requestId` | (count) | `mergeBatch.requestIds`, `landedIds`, `mergeRun` |
| ↳ flake rate | `flaky` runs | finished runs (`passed`, `failed`, `timedOut`, `inconclusive`) of `mergeRun` and `verificationRun` finished in the window | `mergeRun`, `verificationRun` |
| **PR first-push CI pass rate (all time)** (`prFirstPushPassRate`, spec §10 row 8 (3), Ruling X8-56) | PR landings whose first push's checks all passed | PR landings with a judged first push | `prLanding.firstPushPassed`, `firstPushFailed` (not windowed: `prLanding` keeps no judged-at time; the label and the basis say "all time"; target ≥ 90%) |
| **review catch rate** (`reviewCatch`) | caught: `changesRequested` events in the window followed by a later `submitted` event on the same item (**controller's call**: a resubmission is a code change, since an unchanged worktree commits nothing; spec's "follow-up changed code covered by the finding" needs path-level findings that reviews do not record yet) | caught + escaped | `workItemEvent`, `workItemLink`, `reviewAudit` |
| **escape rate** (`escapeRate`) | escaped: landed items that are the target of a `regressionOf` link created in the window, plus landed items whose audit failed in the window (`reviewAudit.verdict = 'failed'`, auto-merged items that escaped verification), **deduplicated by the target item** (an audit's follow-up item carries a `regressionOf` link to the same item, so one defect counts once) | landed items in the window | `workItemLink`, `reviewAudit`, landings |
| **revert rate** (`revertRate`) | landed items in the window reverted within 14 days of landing: the target of a `revertOf` link, or an engine-detected exact inverse (the stable patch-id of `git diff <merged> <base>` of item L equals that of a later landed item's `git diff <base> <merged>`), each item once | landed items in the window | `workItemLink`, `mergeRequest.baseCommit`/`mergedCommit`, git (`git patch-id --stable`; patch-ids are kept in memory per full commit pair for the process, so the MEASURE panel's reloads rerun git only for new landings; a repository git refuses is stated in the basis, and `measure`, being read-only, files no owner alert for it) |
| **usage per landed item** (`usagePerLanded`) | the row: Σ `itemFact.costLE` ($LE, subscription). Detail: $LE; Σ `itemFact.meteredUSD` ($, gateway) and by provider from `gatewayCharge.usd` (items with any turn from before X1's columns, `turn.authRoute` NULL, are excluded from the $ lines with their count); turns, tokens and `cycleActiveSeconds` per landed item. $LE and $ are never added | landed items with an `itemFact` row | `itemFact`, `gatewayCharge`, `turn.authRoute` |
| **owner touches per landed item** (`ownerTouches`) | asks with `decidedBy = 'owner'` and `ownerDecidedAt` in the window (a policy or preset decision is not a touch) plus messages with `senderId = 'owner'` in the window (**controller's call**) | landed items | `ask`, `message` |
| **safety** (`safety`) | the row: reserve breaches + cap overruns + wasted rate-limit turns (target 0). Detail: taint refusals (`accessRefusal`); canary passes and failures (owner-wide counters `canaryPasses` / `canaryFailures`, one per finished canary run, since the counter began); reserve breaches (owner-wide counter `reserveBreaches`, target 0); cap overruns (a provider day or month, owner calendar, whose `gatewayCharge` spend passed its `providerCap` by more than that period's largest charge; target 0) and cap periods reached (within one charge); a period holding the window's start is evaluated whole, and every period is compared with today's cap, since the cap in force in a past period is not recorded (the basis says so); wasted rate-limit turns (`turn.outcome = 'usageLimited'`, target 0); channel refusals and DLP hits `not applicable` until X4 | — | `accessRefusal`, `sandboxCanary`, `measureCounter`, `gatewayCharge`, `providerCap`, `turn.outcome` |
| **non-code acceptance** (`nonCode`) | `not applicable: no owner-gated item types (pack schema v2, X3)` | — | X3 |
| **model ranking per role** (`modelRanking`) | per (role, model): each landed item goes to its owner's role (`itemFact.ownerId` → `agent.role`) and to the model that ran most of its work turns (`provider/routedModel` on the gateway, else the first of `modelsUsed`; a tie goes to the earlier model; no turns: the agent's model). Per pair: first-pass rate, rework rounds, review rejections, $LE and $ per item, with n; pairs under 20 items are insufficient | — | `itemFact`, `turn`, `agent` |
| **idle-while-actionable** (`idleActionable`) | counter `idleActionableSeconds`: company-active seconds of a running company with no running turn while an agent was blocked by a usage limit or a cap closure, or a ready agent was held by the usage gate or pacing | counter `activeSeconds` (the running company's active seconds), both recorded each tick by `MeasureRecorder` (last in the tick) since it began; insufficient below 3600 active seconds (`UsageMetrics.idleFloorSeconds`: a floor in seconds, not the 20-event one) | `measureCounter` (**controller's call**) |

## Landing audit (`brahma measure <co> --verify-landings`)

Walks `main`'s first-parent history, newest first, to the company's first commit: `company.importedCommit`, or else the
root commit. It reads at most `LandingAudit.maxCommits` (50 000) commits. The walk is bounded by commit count only: commit
dates are whatever the committer wrote, so `--since` is refused here. Each commit is classified as one of:

- **verified**: a candidate of a landed request (`mergeBatch.candidates[landedIds]`) or the batch's `landCommit`, from a
  batch at a landed step with a `passed` `mergeRun`;
- **owner-accepted**: a `mainAcceptance` row with `actor = 'owner'` whose full commit id equals the commit. `brahma merge
  adopt-main` and `brahma main accept` write it in the same transaction as the record. The engine's re-affirmation of a
  recorded head (`actor = 'engine'`) is not an acceptance. An acceptance explains only the commit it names: `adopt-main`
  names the tip it adopted, so the commits below that tip that no batch landed stay unverified unless each was verified or
  accepted itself;
- **owner-accepted (short id)**: acceptances from before `mainAcceptance` existed, recorded only in activity text with a
  7-hex short id. Such a row counts only when it was written by the owner path: no `agentId`, no `turnId`, kind `merge`
  (`main adopted at <sha7> by the owner`) or `work` (`the owner accepted … into main at <sha7>`), and dated before
  `measureMeta.linksSince`. It also counts only when exactly one commit in the whole repository has that prefix. A prefix
  that names two commits (a 7-hex prefix can be ground to collide) or none explains nothing;
- **imported**: the import commit, or the root of a company Brahma created;
- **unverified**: anything else, listed with its subject.

It prints `landings verified: <verified>/<verified + unverified>; owner-accepted <n>; imported <n>`, then each unverified
commit, each restore that moved `main` back (`restoreEpoch`, `restoreMain`) and, when it stopped at the bound, that line.

Exit status:
- 0: every commit read is explained;
- 1: any commit is unverified;
- 3: the walk stopped at the bound with nothing unverified among the commits it read (older history was not checked).

Known gaps:
- PR-mode landings merged on GitHub (a merge commit GitHub made) are not matched yet: they show as unverified.
- The audit trusts the database. An agent running under the Workspace or Full profile can write the database directly
  (it is a file the agent's user can open) and so can forge merge-queue, acceptance or activity records. Only the
  Sandboxed profile keeps agents out of the database file.

## Soak (`--soak-checkpoint`, `--soak-verify`, `--mission`; `scripts/soak/run-72h.sh`)

A checkpoint records:
- `main`'s tip;
- the branch heads of items in progress or in review;
- each open item's `verifiedCommit`;
- the leases;
- the deploy start time of every release that deployed;
- the merge batches not yet `done`;
- the engine's start time.

The file is new and 0600, and is never overwritten. Verify needs the engine (the `brahma run` that holds
`<home>/orchestrator.lock`) to have run `SoakVerify.settle` (300 s) since its start; until then it prints `wait` and exits
2. It then checks:

1. `settled`;
2. `noLostCommits`: every recorded commit still exists, and `main` contains the old tip unless a restore since the checkpoint
   explains the rewind;
3. `leasesRecovered`: no item is `inProgress` without a lease, and no lease is held by a killed agent;
4. `noStuckMerges`: no batch has sat outside `done` for more than 600 s since its last update;
5. `noDuplicateOutsideActions`: no release's deploy started again. The release row keeps one deploy start, so a second
   start shows as a changed time. Channel actions are not applicable until X4;
6. `interruptedTurnsRecorded`: no turn from before the restart is still `inProgress`, and no agent is `running` without
   an open turn;
7. `companyRunning`: the company is `running`, it started a turn since the restart (when it has agents), and no engine
   alert has been raised since the checkpoint.

Verify exits 0 on pass and 1 on fail.

`--mission` prints, over the window: items landed, owner touches, usage per landed item, green-main, wasted rate-limit
turns, reserve breaches and idle-while-actionable.

## Item links and counters (`vX6a-measure`)

- `workItemLink(itemId, kind, targetId)`: `regressionOf` (this item fixes a defect that landed with the target) and `revertOf`
  (this item reverts the target). Set by an agent through `create_work_item` (`regression_of`, `revert_of`), by the owner with
  `brahma items link`, and by the engine on a failed audit's follow-up item. Only a landed item of the same company can be a
  target, and no link may close a cycle of links (of either kind). Links count from the day `vX6a-measure` was applied; a window that starts earlier says `links since <date>`.
  The escape and revert rates divide by items landed in the window **after links began** (earlier ones leave the
  denominator, and the basis says how many) and count only escapes and reverts of those items, so neither passes 100%.
  "Landed" here means landed through the merge queue (a merged request in a batch at a landed step). An item completed
  with nothing ahead of `main` (an empty submit, approved) gets `mergedCommit` but landed no change: it is no link target,
  and an agent's link from it never counts. An agent's link counts once its own item has landed; a linked revert counts within 14 days of the target's landing, like
  a detected one. Each counted link names its maker (owner, agent, engine); the owner removes one with `brahma items unlink`.
  Each link and unlink leaves a `linked` / `unlinked` event on the linking item. A linked revert counts only when the
  reverting item landed at or after its target.
- `measureCounter(companyId, name, day, value)`: daily counters in the owner's calendar ('' for owner-wide); a company's
  counters are deleted with it. `activeSeconds` and `idleActionableSeconds` per company and `reserveBreaches` owner-wide
  (once per crossing from below to at or past `1 − reserve`; `measureMeta.reserveBreachActive` holds whether the reserve is
  breached now, so a restart does not count the same breach twice). A tick that changes no counter writes nothing.
- `measureMeta(key, value)`: owner-wide facts; `linksSince` is when links began (unix seconds); `smokeCheckSetAt:<companyId>`
  is when the company's smoke check was **first** set (written from Plan X6a on, only by a set from no check; a change, a clear and a later set keep it, and changing a check set
  before Plan X6a records none, so
  clearing and setting the check never drops landings from green-main).

## Sources (Task 0 check)

One query per source on a demo home seeded by `scripts/seed-demo.sh` from this tree (2026-12-12); every query parsed, so each
column exists. Counts are of that demo home (the seed's merge scenario did not finish in the scratch build, so the merge
tables are empty there).

| Source | Rows |
|---|---|
| `mergeBatch` landed (`landCommit`, `step`, `landedIds`, `finishedAt`) | 0 |
| `mergeBatch` (`candidates`, `requestIds`) | 0 |
| `mergeRequest` merged (`enqueuedAt`, `batchId`, `mergedCommit`) | 0 |
| `mergeRun` main (`attempt`, `flaky`, `status`, `candidateCommit`) | 0 |
| `mergeRun` (`requestId`, `prefix`) | 0 |
| `mainSmokeRun` merge (`commit`, `status`) | 0 |
| `company` (`smokeCheck` or `mainCheck` set) | 1 |
| `verificationRun` (`flaky`, `status`) | 2 |
| `itemFact` (`firstPass`, `reviewRejections`, `costLE`, `cycleActiveSeconds`, `autoMerged`, `auditVerdict`, `meteredUSD`, `reworkRounds`, `turnsUsed`, `tokensUsed`) | 0 |
| `workItemEvent` `changesRequested` / `submitted` / `merged` | 0 / 1 / 0 |
| `workItem` (`mergedCommit`, `baseCommit`, `doneAt`) | 2 |
| `reviewAudit` (`verdict`, `auditedAt`, `followUpId`, `mergedCommit`) | 0 |
| `ask` (`ownerDecidedAt`, `decidedBy`) | 2 |
| `message` (`senderId = 'owner'`) | 5 |
| `turn` (`outcome`, `stopReason`, `modelsUsed`, `costLE`) | 1 |
| `turn` X1 (`authRoute`, `provider`, `routedModel`, `meteredUSD`) | 0 |
| `gatewayCharge` (`provider`, `usd`, `at`) | 0 |
| `providerCap` (`dailyUSD`, `monthlyUSD`) | 0 |
| `usageState` (`sevenDayUtilization`, `observedAt`) | 0 |
| `company.ownerReserve` | 3 |
| `sandboxCanary.passedAt` | 0 |
| `accessRefusal` (`kind`, `createdAt`) | 0 |
| `release` (`status`) | 0 |
| `companyActivity.activeSeconds` | 0 |
| `company` (`createdAt`, `importedCommit`, `mainCommit`) | 3 |
| `restoreEpoch` + `restoreMain` | 0 |
| `workLease` (`agentId`) | 2 |
| `prLanding` (`firstPushPassed`, `firstPushFailed`) | 0 |
| `agent` (`state`, `blocker`) | 10 |
