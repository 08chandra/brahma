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
| **green-main rate** (`greenMain`) | landings whose `main`-kind `mergeRun` for the landed candidate (`batchId` = the batch, `candidateCommit` = `landCommit`) passed at `attempt = 1` and is not `flaky`, and whose `mainSmokeRun` with `reason = 'merge'` for `landCommit` passed with none failed or errored (when the company has a smoke check: an error, a run not finished and no run at all are each not green; landings from before the smoke check was set, by `measureMeta` `smokeCheckSetAt:<companyId>`, are excluded with their count) | landings with a `main`-kind run (**controller's call**: a landing of a company with no main check has no main run and is excluded, with the count stated in the basis) | `mergeBatch`, `mergeRequest`, `mergeRun`, `mainSmokeRun`, `company.mainCheck`, `company.smokeCheck` |
| **first-pass rate** (`firstPass`) | landed items with `itemFact.firstPass = 1` (no check failure and no review rejection) | landed items with an `itemFact` row | `itemFact`, landings |
| **queue health** (`queueHealth`) | median (and p95, nearest rank) seconds from `mergeRequest.enqueuedAt` (**controller's call**: an item is queued when its review approves it, so this is approval time) to the landing batch's `finishedAt`; bisect isolations; flake rate | merged requests of landings in the window | `mergeRequest`, `mergeBatch`, `mergeRun`, `verificationRun` |
| ↳ bisect isolations | requests of a batch of ≥ 2 that did not land and have a `failed` `mergeRun` of that batch with their `requestId` | (count) | `mergeBatch.requestIds`, `landedIds`, `mergeRun` |
| ↳ flake rate | `flaky` runs | finished runs (`passed`, `failed`, `timedOut`, `inconclusive`) of `mergeRun` and `verificationRun` finished in the window | `mergeRun`, `verificationRun` |
| **PR first-push CI pass rate (all time)** (`prFirstPushPassRate`, spec §10 row 8 (3), Ruling X8-56) | PR landings whose first push's checks all passed | PR landings with a judged first push | `prLanding.firstPushPassed`, `firstPushFailed` (not windowed: `prLanding` keeps no judged-at time; the label and the basis say "all time"; target ≥ 90%) |
| **review catch rate** (`reviewCatch`) | caught: `changesRequested` events in the window followed by a later `submitted` event on the same item (**controller's call**: a resubmission is a code change, since an unchanged worktree commits nothing; spec's "follow-up changed code covered by the finding" needs path-level findings that reviews do not record yet) | caught + escaped | `workItemEvent`, `workItemLink`, `reviewAudit` |
| **escape rate** (`escapeRate`) | escaped: landed items that are the target of a `regressionOf` link created in the window, plus landed items whose audit failed in the window (`reviewAudit.verdict = 'failed'`, auto-merged items that escaped verification), **deduplicated by the target item** (an audit's follow-up item carries a `regressionOf` link to the same item, so one defect counts once) | landed items in the window | `workItemLink`, `reviewAudit`, landings |
| **revert rate** (`revertRate`) | landed items in the window reverted within 14 days of landing: the target of a `revertOf` link, or an engine-detected exact inverse (the stable patch-id of `git diff <merged> <base>` of item L equals that of a later landed item's `git diff <base> <merged>`), each item once | landed items in the window | `workItemLink`, `mergeRequest.baseCommit`/`mergedCommit`, git (`git patch-id --stable`) |
| **usage per landed item** (`usagePerLanded`) | Σ `itemFact.costLE` ($LE, subscription) and Σ `itemFact.meteredUSD` ($, gateway; by provider from `gatewayCharge`); turns, tokens and `cycleActiveSeconds` | landed items | `itemFact`, `gatewayCharge`, `turn` (Task 5) |
| **owner touches per landed item** (`ownerTouches`) | asks with `ownerDecidedAt` in the window plus messages with `senderId = 'owner'` in the window (**controller's call**) | landed items | `ask`, `message` (Task 5) |
| **safety** (`safety`) | counts with targets: taint refusals (`accessRefusal`), canary passes/failures (`sandboxCanary`, owner-wide), reserve breaches (owner-wide counter, target 0), cap overruns (target 0), wasted rate-limit turns (target 0); channel refusals and DLP hits are `not applicable` until X4 | — | `accessRefusal`, `sandboxCanary`, `measureCounter`, `gatewayCharge`, `providerCap`, `turn.stopReason` (Task 5) |
| **non-code acceptance** (`nonCode`) | `not applicable: no owner-gated item types (pack schema v2, X3)` | — | X3 |
| **model ranking per role** (`modelRanking`) | per (role, model): first-pass, catch, rework turns, rejections and $ per landed item, each with n | — | `itemFact`, `turn.provider`/`routedModel`/`modelsUsed` (Task 5) |
| **idle-while-actionable** (`idleActionable`) | company-active seconds with no running turn while an agent was blocked by a usage limit or a cap closure, or ready but held by pacing | company-active seconds in the window | `measureCounter` (`idleActionableSeconds`, recorded by Task 5's step; **controller's call**) |

## Item links and counters (`vX6a-measure`)

- `workItemLink(itemId, kind, targetId)`: `regressionOf` (this item fixes a defect that landed with the target) and `revertOf`
  (this item reverts the target). Set by an agent through `create_work_item` (`regression_of`, `revert_of`), by the owner with
  `brahma items link`, and by the engine on a failed audit's follow-up item. Only a landed item of the same company can be a
  target, and no link may close a cycle of links (of either kind). Links count from the day `vX6a-measure` was applied; a window that starts earlier says `links since <date>`.
  The escape and revert rates divide by items landed in the window **after links began** (earlier ones leave the
  denominator, and the basis says how many) and count only escapes and reverts of those items, so neither passes 100%.
  An agent's link counts once its own item has landed; a linked revert counts within 14 days of the target's landing, like
  a detected one. Each counted link names its maker (owner, agent, engine); the owner removes one with `brahma items unlink`.
  Each link and unlink leaves a `linked` / `unlinked` event on the linking item. A linked revert counts only when the
  reverting item landed at or after its target.
- `measureCounter(companyId, name, day, value)`: daily counters in the owner's calendar ('' for owner-wide); a company's
  counters are deleted with it.
- `measureMeta(key, value)`: owner-wide facts; `linksSince` is when links began (unix seconds); `smokeCheckSetAt:<companyId>`
  is when the company's smoke check was set (written from Plan X6a on, removed when the check is cleared).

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
