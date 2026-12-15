# Plan R — Restructure and engine service Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

## Revision log

**Rev 2, 2026-12-13, after Task 0 (`.superpowers/sdd/planR/inventory.md`, commit 5f55b207 on `main` f1c9b943).** Rev 1 was written on `planC-collab` 91e84e9. Since then main has merged 4a, C, 4b, DB-1, X8, X1, O core, the gate-proof fix, X6a, S and its follow-ups, and G. Task 0 measured the drift, and this revision applies it.

| # | What changed | Why (inventory section) |
|---|---|---|
| 1 | **The target graph is now coarser (graph B, below).** BrahmaStore is no longer a separate target in R: `Store/` stays in BrahmaDomain, and its extraction moves to the measured Task 13b. `Engine/`, `Scheduler/`, `Verify/` and `Merge/` go to BrahmaDomain. BrahmaGit is narrowed to `Git/` plus `SafeGit`, and sits **below** the domain. BrahmaEngine is the Orchestrator alone. | (d): the spec's graph has **133** upward type edges (it planned ≈ 35). Graph B needs **≈ 24** type cuts plus 8 files of `Orchestrator` statics. |
| 2 | **New Task 1b: pull value types down (in place).** It runs before any target split and has an exact list per destination. | (d) |
| 3 | **New Task 0b: rebase the inventory on `main` after Plan O lanes A and B land.** No code move starts before it. | Lanes A and B (`planO-a`, `planO-b`) add tick and Store code. |
| 4 | Tasks 9–11 now use **30 step ids** and **28 participants** (rev 1 had 22 ids and 20 participants). `KnowledgeStep` is split into `MemoryIngestStep` and `HandbookStep`, around the new `GateStep`. There are 7 new participants. `TaskRegistry` holds **15** slots. The recovery order has **29** items. | (a), (b) |
| 5 | Task 16 covers **10** lock sites: 6 holding sites to wrap, 2 probes that ask the service, and 2 engine sites. **`StoreError.databaseNewer` is dropped**: the existing `StoreError.newerSchema(unknown:)` and `.migrationPending(count:)` are reused. | (e), Step 5 spike |
| 6 | Tasks 14 and 15 use **an absolute socket path of 103 bytes or less** (`bindat`/`connectat` do not exist on macOS). | Step 4 spike |
| 7 | Task 18's `SeatbeltProfile.render` change is now **proposed ruling R-R1**, which **needs a controller ruling before Task 18**. Task 17 makes **no** kernel edit, because `ToolPaths.fixedLaunchctl` and `Spawn`'s `.session` already exist. | (f) |
| 8 | Guard numbers: **34** test files and **236** path literals, plus `SafetyLintTests`' 136 scope paths; `gitCommandFiles` has **8** entries; there are **404** test files; the lint baseline is **19 rules / 2,408 hits**. Store: **72** files in `Store/`, **54** `extension Store` files outside it, an 18-file core, `Store.init` requires `migrations:`, and there are **8 + 259** `Store(path:` call sites. | (c), (f) |
| 9 | New Global Constraints: `migrations:` on every Store; BoundedRemoval/`pathRemove`; the PathBytes lints; the Plan G display lints; existing CLI output frozen; Opus for every implementer and review; owner spikes 2 and 3 stay owner items, with the tasks they gate named. As a result, Task 17 no longer edits `brahma doctor` or `brahma status` (decision O-3). | controller brief |
| 10 | Housekeeping: the spec path now points at this repo; the toolchain is Swift 6.4.2; `brahma-pdf` joins the non-portable exemptions; the commit trailer is `Co-Authored-By` only; `DirectoryListing` is dropped from Foundation (it is already in BrahmaSafety); the `Exports.swift` re-export is kept; P's `"vP-change-topics"` registers after `registerPlanS`. | drift 1–4, 9, 10, 32 |
| 11 | **Scan caveat.** At least 5 of the 133 edges are false positives: a nested type of the same name in the referencing file (`Milestone`, `RoutedTarget`, `Candidate` ×2, `MCPServer`). Task 0b's scan skips shadowed names, and the compiler is the final judge. | checked against the tree for this revision |

**Rev 3.2, 2026-12-15, Task 0b on 7ba8e199 (Plan O integration tip).** The inventory's "Task 0b delta" section has the numbers. No tick step was added or moved, and the graph-B edge set is the same 26. Changes here: the mirror-scan slot (`mirrorTask`, 16 slots, Task 9), its state in `HandbookStep` (Task 10), one new Group 4 cut (`Orchestrator.gateArchives`, Task 1b), and Task 1's and the test wiring's counts (37 files / 239 literals, 2,401 lint hits, `pathRemoveAllowed` 44, display lint 8, 526 test files with `@testable import BrahmaCore`).

**Rev 3.1, 2026-12-13, re-review edits.** Five changes:
1. `withEngineSuspended` takes no `build:`; the service skips the stamp check for the `.suspender` role.
2. `LabProvenance.engineLock`'s three callers are wrapped, not `engineLock` itself.
3. `performTurn` becomes `internal`; `finish(_:on:)` is declared on the protocol and takes a Sendable `StepResult`.
4. `ServiceState` and `InstallerStatus` are declared in BrahmaEngineClient, and Engine → EngineClient is allowed (for the `Dev/` sites).
5. `TurnEnvironment` is `package`.

Nit: `CLIOutputFreezeTests` moves in Task 17.

**Rev 3, 2026-12-13, after plan review (verdict: needs revision, targeted).** Graph B and R-R1 stand. The 14 review edits are applied, and two of them are controller rulings.

| # | What changed | Where |
|---|---|---|
| 1 | Task 1b now covers the two edges it missed (`CollabToolBudget`, `ModelProbeGate`), plus `SourceTreeError` and the `DevReleaseScenario.tokenSecret` use in `DevHost.swift`, which the re-scan found. `ShellPrefix.MCPServer` is recorded as a false positive. **The re-scan on f1c9b943 finds 26 upward edges under graph B before Task 1b and 0 after it**, so graph B is acyclic at type level. | Task 1b |
| 2 | `TurnEnd` goes to Domain (`Turns/`), not Model, because it carries `TurnResult` and `InfraInput`. `PlanTier` moves down to Model, because `UltraCaps.of(PlanTier)` needs it. | Task 1b |
| 3 | `OwnerShellGuard` stays in Domain: it uses `Store.flat`, `TurnContainment` and `MCPConfig`. Only `isTurnEnvironment` and the three variable names move down, as Foundation's `TurnEnvironment`. | Tasks 1b, 2, File Structure |
| 4 | Each move task now does its own test wiring: new `@testable import`s in the 469 (526 at Task 0b) test files, plus the test-target dependencies. | "Test wiring" section; Tasks 2, 5, 6, 12, 14, 17 |
| 5 | `BrahmaServiceTests` is created in Task 14 and `BrahmaCLITests` in Task 17. The 20 test files that use `Bundle.module` get a support accessor. | Tasks 12, 14, 17 |
| 6 | **Controller ruling: gates are descriptive in R.** Behaviour is kept by the order pin and the existing guards. Nothing newly gates `ensureHandbookSkeleton`. `.secrets` means `store.secretsHeld`. | Task 9 |
| 7 | The order pin now covers sub-steps (`blocking`, `info`, `infraCooldown`, `ready`, `mergingHolders`, `canary.watch`, `canary.held`). `TickContext` carries them, and the canary vs. modelProbe order around `heldAgentIds` is pinned. | Task 9 |
| 8 | Concurrency rules: the 24 `nonisolated let`s stay on the actor; the detached gate and taint-retry tasks capture only Sendable inputs; `performTurn` stays a `nonisolated` method on the actor. | Tasks 9–11 |
| 9 | `EngineSuspension` moves to BrahmaEngineClient, with a new Domain → EngineClient edge. The client is synchronous, with request timeouts. | Tasks 14, 16 |
| 10 | **Controller ruling: fix, don't pin.** `shutdown` cancels and awaits `gateTask` and `taintRetryTask` before the Store closes, with a test. The `upgradePending` hook is named `Orchestrator.setServiceHold(_:)`. Exit 75 counts as clean. Clearing `crashLoop` is defined. | Tasks 9, 15, 16 |
| 11 | `brahma engine serve [--unmanaged]` is added. The CLI goldens are captured in Task 1. The extra `engine` line in `brahma --help` is accepted as additive. | Tasks 1, 17 |
| 12 | The canary probe test uses a listener that writes a token, plus an unsandboxed control run, so it cannot pass vacuously. | Task 18 |
| 13 | `fchmodat` on the socket path. `BuildStamp` is passed in from each executable. | Task 14 |
| 14 | Owner spike 2 now runs before Task 14. Spike 3's fallback names the existing signal: `Store.ownerLoadSecrets` bumps `secret.updatedAt`, which changes `secretsVersion()`, which the engine's `reloadSecretsIfDue` already watches. | Owner items |

Old task numbers are kept, so the inventory's "Task N" references still hold. The execution order is **0 → 0b → 1 → 1b → 2 → 3 → 5 → 6 → 7 → 8 → 9 → 10 → 11 → 12 → 13 → 14 → 15 → 16 → 17 → 18 → 19 → 20**. Task 4 only runs inside Task 13b, or right after 1b if the controller picks graph A.

---

**Goal:** Split `BrahmaCore` into layered SwiftPM targets, break the `Orchestrator` tick into `TickParticipant`s, and run the engine as a per-user launchd service (`brahma engine serve`), with the app and the CLI as clients over a local control socket. Owner-visible behaviour stays the same, except that the engine survives an app quit.

**Architecture:**
- **Coarse layers first (graph B).** BrahmaSafety (Plan S kernel) → BrahmaFoundation → BrahmaModel → BrahmaGit → BrahmaDomain (with `Store/`) → BrahmaAgentTools → BrahmaEngine → BrahmaCore (umbrella, `@_exported`) → BrahmaEngineClient / BrahmaService.
- `ModuleGraphTests` enforces the graph, and cross-module internals use `package` access.
- Tick steps become non-Sendable participants isolated to the Orchestrator actor through `isolated` parameters. The tick gains no suspension point, and its order does not change.
- The service is the existing `brahma` helper binary under a generated LaunchAgent plist. The socket is a control plane only; the DB stays the message bus.

**Tech Stack:** Apple Swift 6.4.2 toolchain (manifest stays `swift-tools-version: 6.0`, `.macOS(.v14)`), SwiftPM `package` access (SE-0386), GRDB.swift 7.x, swift-argument-parser 1.5+, Swift Testing, launchd/`launchctl` (Darwin only), POSIX Unix-domain sockets.

**Spec:** `docs/superpowers/specs/2026-11-21-restructure-service-design.md` in this repo (cited as *spec §n*). Background: `docs/superpowers/specs/2026-11-21-design-analysis-input.md`. **Inventory:** `.superpowers/sdd/planR/inventory.md` (cited as *inv (a)–(f)*).

**Builds on, all merged first:** 4a, C, 4b leftovers, DB-1, X8, X1, O core, the gate-proof fix, X6a, **Plan S** and its follow-ups, Plan G (`main` f1c9b943), and **Plan O lanes A and B** (`planO-a`, `planO-b`, in flight; see Sequencing). Plan S delivered `BrahmaSafety`, `brahma-helper`, `Decision`/`AlertScope`, `Spawn`/`ToolPaths`, `SandboxPolicyFactory` and `SafetyLintTests`; inv (f) maps each one to what R does with it.

## Sequencing against in-flight work

- **Plan O lanes A and B** add tick steps, Store files and migrations. R's **code moves (Task 1b onward) start only after both lanes are merged to `main`** and Task 0b has re-run the inventory on that `main`.
- Tasks 0b and 1 can be prepared earlier, but Task 1's pinned counts are taken from Task 0b's numbers.
- Any plan that merges to `main` while R runs forces R to rebase. Rerun the Task 0b scan, and append the delta to the inventory before the next move commit.
- P follows R. P's `"vP-change-topics"` migration registers after `registerPlanS` (and after any O-lane registration).

## Owner items (not done by implementers)

| Item | What | Gates |
|---|---|---|
| **Owner spike 2**: `claude -p` under launchd | inv "Spikes, Step 2" (script there). An auth error blocks spec §6.4.11 item 5, and with it the whole service half. | **Must run before Task 14.** Tasks 14–20 do not start until it is recorded. |
| **Owner spike 3**: Keychain dialog from a LaunchAgent | inv "Spikes, Step 3". | **Task 19's secrets steps.** If it fails, the fallback uses the **existing signal, with no migration**. The app keeps its in-app interactive read, `Store.ownerLoadSecrets(vault:)` (`AppModel+Secrets.swift:15`), which rewrites the `secret` rows' `updatedAt`. That changes `Store.secretsVersion()` (`"<count>:<max(updatedAt)>"`, `Store+Secrets.swift:595`), which the engine's `reloadSecretsIfDue` (`Orchestrator.swift:1077`) already polls every tick. The service then retries its non-interactive reload with no IPC. Task 14 keeps the `LoadSecrets` message type either way. |
| **Ruling R-R1**: socket deny in `SeatbeltProfile.render` | See Task 18. | **Task 18.** |
| **Decision O-3**: service lines in `brahma doctor`/`brahma status` | Frozen CLI output means rev 1's four doctor lines and one status line move to `brahma engine status`. The owner may still ask for them in `doctor`/`status`. | Task 17 (only if the owner wants them) |
| **Graph choice** (controller, with the owner) | B (recommended) vs A (spec) vs C. See "Target graph". | Task 1b's scope, and Tasks 2–6 |

## Global Constraints

Copied from earlier plans and still binding:
- Prefix every `swift`, `xcrun` and `codesign` command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. The manifest stays `swift-tools-version: 6.0` and `.macOS(.v14)`.
- Every core target stays Linux-portable. Core means everything except BrahmaApp, BrahmaAppModel, BrahmaMapKit, BrahmaKeychain and `brahma-pdf`. No AppKit, SwiftUI, Observation, UserNotifications, CryptoKit, PDFKit or `Bundle.module` in core. Darwin-only code (launchd, `getpeereid`, `LOCAL_PEERPID`, `kqueue`) sits behind `#if canImport(Darwin)`.
- Agent states stay exactly `ready, running, blocked, sleeping, killed`. Item statuses stay exactly `backlog, ready, inProgress, inReview, done, blocked`.
- Durations use awake time (`AwakeTime`) or company-active seconds, never `Date` differences. Clocks are injected.
- Owner decisions exist only through `Store.ownerDecide`, `ownerAnswer`, `ownerRescind` and `acknowledge`.
- Agent-controlled text printed by the CLI goes through `safe()`. In the app it goes through `Text(verbatim:)`/`SafeMarkdown` and Plan G's gated display types. Text read off the socket is treated the same way.
- No test touches the Keychain or launchd. `NoKeychainTests` stays green. The new `ServiceGuardTests` bans launchd *invocations* outside `Sources/BrahmaService/Install/` (Task 17).
- Tests use Swift Testing, with one `@Suite struct <FileName>` per new test file.
- Every task ends with `DEVELOPER_DIR=… swift build` green for all targets, and `DEVELOPER_DIR=… timeout -k 30 1800 swift test` green. Rerun known flakes alone before calling a failure real.
- Never `pkill`/`kill` processes you did not start. Never run two worktrees' full suites at once.
- Every commit message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. That is the controller's current instruction; rev 1's `Claude-Session:` line is dropped.

R additions:
- **Behaviour identical.** The tick order, gating, DB rows, prompts and agent argv do not change. `brahma mcp` and `brahma hook pre-tool|post-tool` keep their argv, and `SandboxCanaryKey` inputs do not change, except where Task 18 changes the probe set, which is an expected, recorded canary re-run.
- **Existing CLI output is frozen.** Every existing `brahma` command keeps its stdout, stderr and exit codes byte for byte. New output appears only under the new `brahma engine …` group. `brahma run` stays as an alias of `brahma engine run` with identical output. No existing command gains a line unless the owner rules for it (O-3).
- **Moves are `git mv`.** One module per commit. A move commit edits moved file bodies only for imports and `internal` → `package`. Task 1b's in-place moves cut whole declarations into new files named after the type, again with no body edits.
- **Access:**
  - Never add `public` to make something compile; use `package`.
  - `PublicSurfaceTests` (Task 1) pins the umbrella's public names.
- **`migrations:` on every Store.** Every `Store(` call in new or moved code passes `migrations:` explicitly. No default is ever added to `Store.init`. The service opens with `.apply`, as the app does today (`AppDelegate.swift:107`). `brahma mcp`/owner-MCP keep `.refuseIfPending`, and the CLI keeps `MigrationPolicy.forCLI`.
- **Removals go through `BoundedRemoval`.** The `pathRemove` lint rule's baseline (121 hits in 44 files) and `pathRemoveAllowed` do not grow. Moved entries are re-keyed through `MovedPaths`. R's new code (stale socket, log rotation, plist rewrite, crash-loop file) removes only through `BoundedRemoval` or S's `EngineFiles`.
- **The PathBytes lints stay at zero.** The `pathPrefix`, `pathSplit` and `slashLiteral` rules stay at zero hits. Path comparisons and splits use `PathBytes`. The 103-byte socket check counts `utf8` bytes and does not compare strings.
- **The Plan G display lints stay green.** `DisplayLintTests` (+`G12a`) and `Fixtures/display-lint-baseline.json` (shrink-only) do not grow. `EngineConnection`, `EngineSettingsPanel` and the banners render socket text through the gated display types only.
- **Guard allowlists:**
  - Static guard tests are re-pointed through `MovedPaths` (Task 1) and never grow.
  - `GuardAllowlistTests` pins each allowlist's count, using Task 0b's numbers (Task 0's are in Task 1).
- **S's safety lint keeps covering moved code.**
  - Task 1 makes `SafetyLint.scanned` computed: every core source target. It also re-keys every scope, exemption and `pathRemoveAllowed` path, plus `safety-lint-baseline.json`, through `MovedPaths` with identical counts (19 rules, 2,401 hits at Task 0b; 2,408 at Task 0).
  - R's new code adds **no** baseline entry. Processes go through S's `Spawn` with `ToolPaths`, data-home files through `Place`/`EngineFiles`, and sockets through `LocalSocket` (Task 14).
  - **R edits code inside `Sources/BrahmaSafety` only in `Net/LocalSocket.swift` (Task 14), plus `Sandbox/SeatbeltProfile.swift` if ruling R-R1 is granted (Task 18).** Both are security-reviewed on Opus at high effort, as S's kernel tasks are.
- **No migration.** R adds no DB migration.
- **Engine mode switch until Task 19.** `BRAHMA_ENGINE_MODE=embedded` keeps the old in-app `EngineHost` path working until Task 19 deletes it. It is the rollback switch while the service tasks land.
- **Models.** Every implementer, spec reviewer, code-quality reviewer and security reviewer runs on **Opus**: never Sonnet or Haiku. Kernel and security reviews run at high effort.
- **Service constants** (`EngineServiceConfig`, `static let`):

| Constant | Value |
|---|---|
| Socket path / lock / starts file | `<home>/run/engine.sock` (0600; **absolute path, ≤ 103 UTF-8 bytes**, else a typed refusal naming `BRAHMA_HOME`), `<home>/run/service.lock`, `<home>/run/service-starts` |
| Log | `<home>/logs/engine.log` 0600, dir 0700; rotate at start over 20 MB, keep 3, cap 100 MB total |
| Frame cap | 1 MiB; 4-byte big-endian length + UTF-8 JSON `Envelope` |
| Protocol | `1` |
| Upgrade drain | 600 s awake |
| Upgrade exit code | 75 |
| Crash loop | 5 unclean starts within 600 s (injected clock) |
| Client reconnect backoff | 0.1 s doubling to 5 s, reset on success |
| Shutdown bound (⌥ Quit, `engine stop`) | 15 s (today's `EngineHost.stop`) |
| launchd | `RunAtLoad true`, `KeepAlive {SuccessfulExit false}`, `ThrottleInterval 10`, `ExitTimeOut 30`, `ProcessType Standard`, `LimitLoadToSessionType Aqua` |
| Label | `dev.brahma.engine` (default home) or `dev.brahma.engine.<fnv1a64(canonicalHomePath) lowercase hex, first 8>` |
| Owner decisions (01:16, spec RQ1–RQ4) | `keepRunningOnQuit = true`, `autostart = true`, `upgradePolicy = .drain`, `foregroundRunAllowed = true` |

## Target graph

**Measured (inv (d)).** The spec's graph (A) has **133 distinct upward type edges** in 13 target pairs:

| Pair | Edges |
|---|---|
| Domain→Engine | 36 |
| Store→Domain | 31 |
| Git→Domain | 28 |
| AgentTools→Engine | 8 |
| Model→Domain | 7 |
| Git→Engine | 6 |
| Store→Engine | 4 |
| Store→Git | 3 |
| Git→AgentTools | 3 |
| Domain→AgentTools | 3 |
| Model→Git | 2 |
| Foundation→Domain | 1 |
| Store→AgentTools | 1 |

At least 5 of them are false positives (rev log 11). Three hubs dominate:
- `Store.swift`'s stored members and observers;
- `Merge/MergeQueue.swift`;
- the value types in `Engine/`, `Scheduler/` and `Verify/` that every feature reads.

**Graph A (spec §6.1)**, `Foundation → Model → Store → Git → Domain → AgentTools → Engine`, needs about 128 cuts. Many of them are behavioural rather than value moves: `BackupService` in `Store.init`, the observers, `RepoImport`, `MessageRouter`, `MergeQueue`'s use of PR landing, preview export and checks. That is about four times the spec's estimate, and it puts R's real goal (the service) behind weeks of cutting. **Not recommended now.**

**Graph B (recommended):**

```
BrahmaSafety                          (S kernel; unchanged)
  ↑ BrahmaFoundation                  Util/, Platform/, Paths.swift, TerminalText.swift, EngineLock (was OrchestratorLock), TurnEnvironment, StoppedByOwner
  ↑ BrahmaModel                       Model/ + Task 1b's pulled-down values (+ GRDB)
  ↑ BrahmaGit                         Git/ + Refs/SafeGit.swift + WorktreeStatusSubject + SourceTreeGuard/SourceTreeError   (no Store, no Merge)
  ↑ BrahmaDomain                      Store/ (all 72 files, Migrations*), every feature dir, Merge/, PR/, Engine/, Scheduler/, Verify/,
                                      Runtime/, Gateway/, Billing/, Sandbox/, Safety/ (left by S), Principal/, Measure/, Outcomes/, … (+ GRDB)
  ↑ BrahmaAgentTools                  MCP/
  ↑ BrahmaEngine                      Orchestrator.swift, Tick/, Turns/TurnLauncher.swift
  ↑ BrahmaCore (umbrella)             Exports.swift/Umbrella.swift (@_exported), nothing else
BrahmaEngineClient → BrahmaSafety, BrahmaFoundation, BrahmaModel     (holds EngineSuspension, Task 16)
BrahmaDomain       → BrahmaEngineClient                                (rev 3: the lock sites call EngineSuspension; acyclic, client is below Domain)
BrahmaEngine       → BrahmaEngineClient                                (rev 3.1: the Dev/ lock sites, DevMergeScenario and DevReleaseScenario, live in Engine)
BrahmaService      → BrahmaCore, BrahmaEngineClient
BrahmaKeychain     → BrahmaCore (lowered to Foundation+Model only if it compiles unchanged)
BrahmaAppModel     → BrahmaCore, BrahmaKeychain, BrahmaEngineClient, BrahmaService;  BrahmaMapKit → BrahmaAppModel
brahma (CLI)       → BrahmaCore, BrahmaEngineClient, BrahmaService;  brahma-helper → BrahmaSafety only
```

**Graph B needs 26 cuts, and none remain after Task 1b (rev 3 re-scan, f1c9b943).** The re-scan uses inv (d)'s method with two corrections: it skips names the referencing file shadows with a nested declaration, and it skips `.`-qualified members. Before 1b, graph B has **26** upward type edges:

| Pair | Edges |
|---|---|
| Foundation→Domain | 1 |
| Model→Domain | 7 |
| Git→Domain | 6 |
| Domain→AgentTools | 4 |
| Domain→Engine | 8 |

After the 1b list is simulated declaration by declaration (each moved block carries its own references), **0 remain**, so the graph is acyclic at type level. Task 0b re-runs the scan on the post-O `main`. The scan does not see free functions or method calls, so the compiler is the final judge in Tasks 2–6. That is close to the spec's original budget. Why B:
1. **It keeps the boundaries R needs.**
   - The engine boundary: Domain cannot call the Orchestrator. Tasks 9–11 and the service rely on it.
   - The agent-facing boundary: `MCP/` sits above the domain, matching the lint's `agentFacing` scope.
   - Git plumbing sits below everything that uses it.
   - The client stays a thin, portable target that does not import BrahmaCore.
2. **It moves the expensive cuts into a measured, optional task.** The Store target (Task 4, about 36 more cuts, most of them behavioural) and the domain sub-split move to Task 13 (13a, 13b). Each of those must show a build-time win before it is done.
3. **Store core is only 5,215 of 122,705 lines** (inv (c)). A separate Store target buys little build time. Its layering value (features cannot reach `writer`) is also partial, because 54 `extension Store` files live in the features anyway.

**Graph C** merges Domain, AgentTools and Engine into one target (about 15 cuts). It is not recommended: it drops the compile-time Domain ↛ Orchestrator rule, and it lets the agent-facing `MCP/` call the engine. Graph B's extra cost over C is only about 9 cuts.

**If the controller picks A,** Task 1b also does Task 13b's Store list, Task 4 runs between Tasks 3 and 5, BrahmaGit takes `Merge/`, the 4 `Store+Merge*`/`MainGuard` files and the Git→Domain list, and `Engine/`/`Scheduler/`/`Verify/` go to BrahmaEngine with the full Domain→Engine list in inv (d). Add about 8–10 implementer-days.

## Review Focus

1. **The service is reachable by an agent.** A sandboxed turn connects to `<home>/run/engine.sock`, or a Workspace-profile turn's Bash sends `resume`.
   - Expected: Seatbelt denies the sandboxed connect, and the canary probe proves it. A non-sandboxed agent without the owner key gets `ownerProofRequired`.
   - Tests: Task 15 `ServiceAuthTests.mutationWithoutProofRefused` and `peerUnderTurnLeaderRefused`; Task 18 `CanaryProbeTests.engineSocketDenied` and `SeatbeltProfileTests.noUnixSocketAllow`.
2. **The emergency stop while the service is wedged, crash-looping or mid-upgrade.**
   - Expected: `brahma stop` still writes the row and signals every recorded group (it SIGTERMs the lock holder, which is now the service, read through `EngineLock.holder`), and no new turn starts after the service comes back.
   - Tests: Task 16 `ServiceKillSwitchTests.stopWorksWithServiceWedged`, `stopDuringUpgradeDrainHolds` and `stopSignalsServicePid`.
3. **Two engines on one data home**: launchd, plus `--unmanaged`, plus `brahma engine run`, plus the app on an old build.
   - Expected: exactly one holds `orchestrator.lock`. A second `serve` exits 0 with a message, and `engine run` refuses.
   - Tests: Task 15 `ServiceLockTests.secondServeExitsZero`; Task 17 `EngineRunCommandTests.refusesWhileServiceRuns`.
4. **Upgrade and downgrade around a migration.**
   - Expected:
     - the pre-migration snapshot exists before the first new write;
     - an older binary on a newer DB refuses with today's `StoreError.newerSchema(unknown:)` before any write, and the service shows it as `failed("database is newer than this engine (build X)")`;
     - drained turns are recorded as interrupted, never lost.
   - Tests: Task 16 `ServiceUpgradeTests.drainThenExit75` and `olderEngineRefusesNewerSchema`.
5. **A tick-order or gating drift hidden in the participant extraction, or a safety lint that silently stops covering moved code.** Examples: memory ingest running under the owner's stop; the canary hold computed after admission; `ready` read after the canary; `gate` moved out from between ingest and the handbook; `measure` gated by the stop; a new gate on `ensureHandbookSkeleton`.
   - Expected: identical order (including sub-steps) and identical guards. The only intended change is the ruled fix that `shutdown` now awaits `gateTask` and `taintRetryTask`.
   - Tests: Task 9 `TickOrderTests.orderIsPinned`, `TickGatesTests.gatesMatchToday`, `TaskRegistryTests.slotSetsPinned` and `ShutdownTests.gateAndTaintRetryAwaitedBeforeStoreClose`. Every Task 10–11 commit runs the full `OrchestratorTests`. Task 1 adds `SafetyLintRootsTests.coversEveryCoreTarget` and `baselineKeysRenamedNotDropped`.

---

## File Structure (graph B)

```
Package.swift                                   targets per "Target graph"; BrahmaCore becomes the umbrella
Sources/BrahmaFoundation/   (moved) Util/{Blocking,EngineGitGuard,OwnerKey,StableHash}.swift, Platform/Quarantine.swift, Paths.swift,
                            TerminalText.swift, OrchestratorLock.swift→EngineLock.swift; new (Task 1b) TurnEnvironment.swift, StoppedByOwner.swift
                            (OwnerShellGuard.swift stays in Domain: it uses Store.flat)
Sources/BrahmaModel/        (moved) Model/* + Task 1b's pulled-down values (one file per type)
Sources/BrahmaSafety/       Plan S's target. R adds Net/LocalSocket.swift (Task 14); Sandbox/SeatbeltProfile.swift only under R-R1 (Task 18)
Sources/BrahmaGit/          Git/* (GitWorkspace split: GitCommandRunner, GitWorktrees, GitQueries + existing +Containment,
                            +HelperCommit, GitCommand+Bounded, RepositoryGate), SafeGit.swift, WorktreeStatusSubject.swift, SourceTreeGuard.swift
Sources/BrahmaDomain/       Store/ (72 files incl. Migrations*), every other BrahmaCore dir except MCP/ and Orchestrator*;
                            new Store/CompanyScope.swift, Inbox/AskService.swift, Verify/CheckBaseline.swift, Sandbox/SandboxEnvironment.swift
Sources/BrahmaAgentTools/   MCP/*
Sources/BrahmaEngine/       Orchestrator.swift, Tick/*.swift (participants), Tick/{TickParticipant,TickContext,TaskRegistry}.swift,
                            Turns/TurnLauncher.swift, the Orchestrator-only extensions moved out of Domain (ExtensionTry.run's engine half)
Sources/BrahmaCore/         Exports.swift (@_exported import of every layer, BrahmaSafety kept)
Sources/BrahmaEngineClient/ Wire/{Envelope,Messages,Framing}.swift EngineClient.swift SyncEngineClient.swift EngineSuspension.swift
                            EngineStatusReport.swift BuildStamp.swift (no `current`; executables pass theirs) OwnerProof.swift
Sources/BrahmaService/      EngineService.swift ServiceStateMachine.swift (transitions; the ServiceState enum is in EngineClient) ServiceLocks.swift IPCServer.swift PeerAuth.swift CrashLoopGuard.swift ServiceLog.swift
                            Suspension.swift UpgradeDrain.swift ToolEnvironment.swift (ToolLocator + EngineSetup.resolveTools moved here)
                            Install/{ServiceInstaller,LaunchAgentPlist,Launchctl,UnmanagedLauncher}.swift
Sources/brahma/             EngineCommands.swift (engine group), EngineRunCommand.swift (was RunCommand.swift), BuildInfo.swift (generated);
                            modified StopCommand (nudge), WorkspacesCommand (suspension wrapper), Brahma.swift (registers engine)
Sources/BrahmaAppModel/Engine/EngineConnection.swift (replaces EngineHost.swift; ToolLocator.swift moves out)
                            modified AppModel.swift AppModel+Secrets.swift AppModel+Work.swift MenuBar/MenuBarSummary.swift
Sources/BrahmaApp/          modified AppDelegate.swift (EngineSetup moves out) Harness.swift Views/EngineBanner.swift Views/MenuBarContent.swift;
                            new Views/EngineSettingsPanel.swift
Tests/BrahmaTestSupport/    TestSupport GitFixture FakeSandbox ManualClock TestScratch MovedPaths FakeLaunchctl FakeEngineClient
                            TestFixtures.swift (the Bundle.module accessor) Fixtures/
Tests/{BrahmaGitTests,BrahmaDomainTests,BrahmaAgentToolsTests,BrahmaEngineTests,BrahmaServiceTests,BrahmaCLITests,BrahmaGuardTests}/  (Task 12)
Tests/BrahmaGuardTests/     ModuleGraphTests PublicSurfaceTests GuardAllowlistTests ServiceGuardTests SafetyLintRootsTests (+ moved static guards)
.superpowers/sdd/planR/scripts/   depscan + tick/slot/lock/guard counters (ledger tooling, Task 0b)
scripts/make-app.sh         writes Sources/brahma/BuildInfo.swift; scripts/split-tests.sh; scripts/smoke-app.sh
README.md                   "Running the engine"
```

---

## Task list and sizes

Sizes are in implementer-days on Opus under subagent-driven execution: S ≤ 0.5, M ≈ 1, L ≈ 2–3. The review rounds are extra.

| Task | Title | Size | Gate / notes |
|---|---|---|---|
| 0 | Inventory and spikes | done | 5f55b207 |
| **0b** | Rebase inventory on `main` after Plan O lanes A and B | S | **No code move before it** |
| 1 | Guard rails before any move | L | 37 files / 239 literals + 136 lint paths (Task 0b) |
| **1b** | Pull value types down (in place) | L | Graph B list; under A, also 13b's list |
| 2 | BrahmaFoundation and BrahmaModel | M | |
| 3 | Verify the BrahmaSafety boundary | S | |
| 4 | BrahmaStore core | (L) | **Deferred to 13b** under graph B |
| 5 | BrahmaGit (narrow) and the GitWorkspace split | M | |
| 6 | BrahmaDomain, BrahmaAgentTools, BrahmaEngine | L | |
| 7 | `CompanyScope` | M | |
| 8 | `AskService` | M | |
| 9 | Tick scaffolding, `TaskRegistry`, order, gate and slot pins | M | |
| 10 | Participants 1–16 and recovery order | L | |
| 11 | Participants 17–28 and `TurnLauncher` | L | |
| 12 | Test targets and `BrahmaTestSupport` | L | 404 files |
| 13 | Optional splits, measure first (13a domain split, 13b Store target) | M (+L each if its gate passes) | |
| 14 | `BrahmaEngineClient` + `LocalSocket` | M | **Owner spike 2 recorded before Task 14**; kernel review |
| 15 | `BrahmaService` | L | |
| 16 | Suspend/resume, upgrade drain, schema mapping, kill switch | L | |
| 17 | Installer and the `brahma engine` CLI group | M | Decision O-3 only if the owner wants doctor/status lines |
| 18 | Socket deny and canary probe | S | **Ruling R-R1 before Task 18** |
| 19 | App becomes a client | L | **Owner spike 3 before the secrets steps** |
| 20 | Docs, measurements, cleanup | S | |

Total: about 22–27 implementer-days plus review rounds, or roughly 5–6 calendar weeks at the owner's pacing. Rev 1 estimated 9–12 days on a codebase half this size.

---

## Test wiring for every move task (Tasks 1b, 2, 5, 6, 12, and new targets in 14–17)

Today **526** test files (Task 0b; 469 at Task 0) use `@testable import BrahmaCore`: BrahmaCoreTests, BrahmaAppModelTests and BrahmaMapKitTests. `@testable import` of the umbrella does **not** expose the `internal` declarations of the modules it re-exports. `package` declarations are visible to every target in the package, including tests, but `internal` ones are not. So **each task that creates a target does all of the following in the same task (and in the same commit as the move):**

1. **`Package.swift`.** Add the new target to the `dependencies` of every test target whose files reference it. Until Task 12 that means `BrahmaCoreTests`, and also `BrahmaAppModelTests`/`BrahmaMapKitTests` if `grep` shows they use it. SwiftPM debug builds already enable testability, so no flag is needed.
2. **Imports.** Run `scripts/add-testable-import.sh <Target>` (written in Task 2, kept for P). It is an idempotent text edit with no other change to the file. For each test file containing `@testable import BrahmaCore`, it inserts `@testable import <Target>` on the next line, keeping the block sorted. It adds the import to **every** such file rather than guessing usage: an unused `@testable import` costs nothing and does not warn.
3. **Access.** Run the build, and change `internal` → `package` only where a *source* target needs it (Global Constraint). A test's need for an `internal` name is met by step 2, never by widening access.
4. **Fixtures.** Fixtures stay in `BrahmaCoreTests/Fixtures` (`Bundle.module`) until Task 12 moves them (see Task 12).
5. **Checks.** Run the full suite and check that the test count is unchanged. Record the count in the commit body.

New test targets are created by the task that first needs them:
- `BrahmaTestSupport` (with `MovedPaths` only) in **Task 1**;
- `BrahmaGitTests`, `BrahmaDomainTests`, `BrahmaAgentToolsTests`, `BrahmaEngineTests` and `BrahmaGuardTests` in **Task 12** (the split);
- `BrahmaServiceTests` in **Task 14** (with `WireTests`);
- `BrahmaCLITests` in **Task 17**, which also moves the CLI tests and `CLIOutputFreezeTests` out of `BrahmaCoreTests`.

Each new test target depends on `BrahmaTestSupport` plus the targets it tests.

### Task 0: Inventory and spikes — DONE (5f55b207)

The results are in `.superpowers/sdd/planR/inventory.md`: tables (a)–(f), the spikes, and the drift list. Spikes 4 and 5 are resolved: there is no `bindat` on macOS, and `Store.init` already refuses a newer schema. **Spikes 2 and 3 are owner items** (see "Owner items"). Task 20 deletes no `LaunchAgentSpikeTests.swift`, because none was committed.

### Task 0b: Rebase the inventory on `main` after Plan O lanes A and B land

**Precondition:** `planO-a` and `planO-b` are both merged to `main`.

**Files:**
- Modify: `.superpowers/sdd/planR/inventory.md` (append "Task 0b delta, `main` <sha>")
- Create: `.superpowers/sdd/planR/scripts/` holding the scan tooling, so that Tasks 1b, 13 and any rebase can re-run it. This is ledger tooling, not product code. It holds:
  - `depscan.swift` or a shell script: the inv (d) method, plus **skipping a name that the referencing file shadows with a nested declaration**, plus the target mapping for graphs A and B as data;
  - `counts.sh`, which prints:
    - the `schedule(now:)` call list;
    - the stored members and `didSet { resumeIdleWaitersIfIdle() }` slots;
    - `OrchestratorLock.` sites;
    - the `Store/` file count and the count of `extension Store` files outside it;
    - `Store(path:` sites in Sources and Tests;
    - the `Sources/BrahmaCore|Sources/brahma` literals per test file;
    - the guard allowlist sizes;
    - the `.swift` count under each test target;
    - the safety-lint and display-lint baseline totals.

- [ ] **Step 1:** `git rebase main` on `planR` (docs only, so it should be conflict-free). Run `counts.sh` and `depscan` (graph B mapping).
- [ ] **Step 2:** Append the delta to the inventory. For each table, list what changed against Task 0:
  - **new or moved tick steps**, with id and position;
  - new stored members and slots;
  - new lock sites;
  - new Store files, with their target;
  - new upward edges under graph B, which are **added to Task 1b's list**;
  - new guard literals and allowlist counts.
- [ ] **Step 3:** If the delta adds tick steps, update Task 9's literal id list and Task 10/11's participant rows in this plan, in the same commit. If it adds more than 10 graph-B cuts, stop and report to the controller before Task 1b.
- [ ] **Step 4: Commit:** `docs(planR): Task 0b inventory delta on main <sha>`.

### Task 1: Guard rails before any move

**Files:**
- Create: `Tests/BrahmaCoreTests/{ModuleGraphTests,PublicSurfaceTests,GuardAllowlistTests,SafetyLintRootsTests}.swift`, `Fixtures/public-surface.txt`, `Fixtures/module-graph.json`
- Create: the `BrahmaTestSupport` library target with only `Tests/BrahmaTestSupport/MovedPaths.swift` (no dependencies). `BrahmaCoreTests` and `BrahmaAppModelTests` depend on it.
- Modify: the **34** path-pinning test files from inv (f), so that they read `Sources/BrahmaCore|brahma` paths through `MovedPaths.current(_:)`:
  - 29 in BrahmaCoreTests: `ClaudeBuildHoldTests`, `DiffCommentTests`, `EmergencyStopTests`, `EngineGateTests`, `EngineGitGuardTests`, `EngineRequestTests`, `ExtensionImporterTests`, `FileVouchTests`, `GatewayEgressLintTests`, `GatewayFailOpenLintTests`, `HelperClientTests`, `MainGuardTests`, `Measure/{MainAcceptanceRecordTests,MeasureLintTests,MeasureStepTests}`, `MigrationFreezeTests`, `ModelProbeStepTests`, `NoKeychainTests`, `Outcomes/{MigrationVOTests,NoNetworkInOutcomesTests,OwnerClientRoleTests,OwnerToolsLintTests}`, `PR/X8MigrationLiteralsTests`, `RestoreTests`, `RuntimeIdLintTests`, `SafetyLintTests`, `SecretTests`, `ShortSecretTests`, `ToolOutputTests`;
  - 5 in BrahmaAppModelTests: `DisplayLintTests`, `FinalFixWave2GTests`, `FinalFixWaveGTests`, `FinalWaveB6Tests`, `OwnerPrincipalTests`.
  - Use Task 0b's list if it differs. That is **239 literals in 37 files** (Task 0b: + `Outcomes/{OutcomeSummaryTests,OutcomeStampTests,NextTasksTests}`; 236 in 34 at Task 0), plus the `Sources`-relative `"BrahmaCore/…"` pins in `GatewayEgressLintTests`, `RuntimeIdLintTests` and `OwnerPrincipalTests`, plus `SafetyLintTests`' **136** scope, exemption and `pathRemoveAllowed` paths.
- Modify: `SafetyLintTests` (`SafetyLint.scanned` becomes computed) and `Fixtures/safety-lint-baseline.json` (keys)

**Interfaces:**
- Produces:
  - `enum MovedPaths { static func current(_ oldPath: String) -> String; static let table: [String: String] }`. It starts empty and each move task fills it. It is a prefix-aware lookup, so a directory move re-keys every file under it.
  - `ModuleGraphTests.allowedEdges: [String: Set<String>]`. It is graph B (or the controller's pick), **starting from today's `Package.swift`**: `CSandboxCheck`, `BrahmaSafety → CSandboxCheck`, `BrahmaCore → GRDB, BrahmaSafety`, `BrahmaKeychain → BrahmaCore`, `BrahmaAppModel → BrahmaCore, BrahmaKeychain`, `BrahmaMapKit → BrahmaAppModel`, the executables `BrahmaApp`, `brahma`, `brahma-pdf` and `brahma-helper → BrahmaSafety`, and the test targets `BrahmaSafetyTests`, `BrahmaCoreTests`, `BrahmaAppModelTests` and `BrahmaMapKitTests`.
  - `public-surface.txt`: the umbrella's public type and function names, one per line, sorted.

- [ ] **Step 1: Write `GuardAllowlistTests.countsArePinned`.** It asserts these sizes (Task 0 values; use Task 0b's if they changed):

| Allowlist | Count |
|---|---|
| `EngineGitGuardTests.gitCommandFiles` | **8** |
| `MainGuardTests` allowed writers | **4** + the `MCP/` prefix |
| `EmergencyStopTests` MCP dir | **1** |
| `NoKeychainTests` roots | **2** |
| `SecretTests` file reads | **2** |
| `AwakeTimeTests` roots | **2** (whole trees) |
| `ExtensionImporterTests` reads | **2** |
| `SafetyLint.scanned` / `pathCodeAlso` | **3** / **2** (before Step 4b widens them) |
| `pathRemoveAllowed` | **44** (Task 0b) |
| `display-lint-baseline.json` total | **8** (`escape`, 4 files; Task 0b) |
| Safety-lint baseline | **19 rules / 2,401 hits** (Task 0b: BrahmaCore 2,140, BrahmaSafety 189, brahma 69, BrahmaAppModel 3; Task 0 had 2,408) |

- [ ] **Step 2: Write `PublicSurfaceTests.surfaceUnchanged`.** It runs `swift package dump-symbol-graph` on the umbrella. If that is too slow, it parses the `public` declarations in every core target's sources instead. It compares the result to `public-surface.txt`.
- [ ] **Step 3: Write `ModuleGraphTests.graphIsLayered`.** It parses the target dependencies from `swift package dump-package` JSON. Every edge must be in `allowedEdges`. Targets that do not exist yet are ignored, so the test passes today.
- [ ] **Step 4:** Route each path-pinning literal through `MovedPaths.current`. Run the full suite. Expected: green, with all counts unchanged.
- [ ] **Step 4b: Write `SafetyLintRootsTests`.**
  - `coversEveryCoreTarget`: every non-test target except BrahmaApp, BrahmaAppModel, BrahmaMapKit, BrahmaKeychain and `brahma-pdf` has its `Sources/<Target>` in `SafetyLint.scanned`. BrahmaAppModel and BrahmaKeychain stay in `pathCodeAlso`.
  - `baselineKeysRenamedNotDropped`: the per-rule totals equal Task 0b's (19 rules / 2,401 hits; 2,408 at Task 0).
  - `scopesFollowMoves`: every scope or exemption path in `SafetyLint` resolves to an existing file or directory after `MovedPaths`.

  Make `SafetyLint.scanned` computed from the `dump-package` targets. Run it. Expected: PASS.
- [ ] **Step 4c: Capture the CLI goldens now, before any code moves.** Write `Tests/BrahmaCoreTests/CLIOutputFreezeTests.swift`. It stays in `BrahmaCoreTests` through Task 12, and **Task 17** moves it to `BrahmaCLITests`.
  - Run the **built `brahma` binary** through the existing `BuiltProducts` helper. Record the stdout, stderr and exit code of a fixed command set, on a fixture `BRAHMA_HOME` with an injected environment and fake tools on `PATH`. The set is:
    - `brahma --help`;
    - every subcommand's `--help`;
    - `brahma run --help`;
    - `brahma doctor` (fake tools);
    - `brahma status`;
    - `brahma stop` / `resume`;
    - `brahma inbox list` and `brahma item list` on the fixture company.
  - Store them under `Fixtures/cli-golden/`.
  - The goldens are byte-exact. The only accepted later diff is **additive**: Task 17's new `engine` line in `brahma --help`'s subcommand list, which the controller has accepted. Task 17 updates that one golden and records the one-line diff in its commit.
- [ ] **Step 5: Commit.**

### Task 1b: Pull value types down (in place, before any target split)

Everything stays inside `Sources/BrahmaCore`, so each commit builds trivially. Types move into the directories that become lower targets: `Model/` for BrahmaModel, `Util/` for BrahmaFoundation, `Git/` for BrahmaGit. Engine-only declarations move out of Domain files.

**Rules:**
- **Kinds of cut.** A *move* cuts a whole declaration, unchanged, into a new file named after the type in the destination directory. An *inversion* moves the *referencing* member up instead, into an `extension` in the higher directory. Use an inversion when the referenced type carries behaviour, or would drag in more than two further types.
- **Forwarding.** A moved `static` keeps a forwarding `static` at its old home, so call sites compile unchanged.
- **Bookkeeping.** Record every cut in `MovedPaths.table` (file moves) and in the inventory (type moves).
- **Commits.** One commit per group below. Each commit passes the full suite and `PublicSurfaceTests`.
- **Done when** `depscan` (graph B mapping) reports **0 upward edges** and the full suite is green. Paste the scan summary into the last commit body.

**Group 1, → BrahmaFoundation:**

| Declaration | From | Used by | Cut |
|---|---|---|---|
| `OwnerShellGuard.isTurnEnvironment(_:)` and the three turn-variable names (`"BRAHMA_AGENT_ID"`, `TurnContainment.markerVariable` = `"BRAHMA_TURN_MARK"` at `Turns/TurnProcess.swift:19`, `MCPConfig.tokenVariable` = `"BRAHMA_TURN_TOKEN"` at `Turns/ClaudeCommand.swift:97`) | `Safety/OwnerShellGuard.swift:108–113` | `Paths.swift:106–109` | **Decided: partial move.** New `Foundation/TurnEnvironment.swift`: `package enum TurnEnvironment { static let agentVariable, markerVariable, tokenVariable; static let variables; static func isTurn(_ env:) -> Bool }`. `OwnerShellGuard.isTurnEnvironment`, `OwnerShellGuard.turnVariables`, `TurnContainment.markerVariable` and `MCPConfig.tokenVariable` become forwarders, so the values stay single-sourced. `Paths.swift` calls `TurnEnvironment.isTurn`. **`OwnerShellGuard.swift` itself stays in Domain**: it uses `Store.flat` (`:30`, `:58`) and `Store.runningTurnPids`. |
| `StoppedByOwner` | `Safety/EmergencyStop.swift` | `Git/GitWorkspace.swift`, `Merge/MergeQueue.swift` | move (error value) |

**Group 2, → BrahmaModel (`Model/`):**

| Type | From | Used by | Cut |
|---|---|---|---|
| `MergeSettings`, `MergeStrategy` | `Merge/Merge.swift` | `Model/Company.swift` | move |
| `AutonomyPreset` | `Work/Autonomy.swift` | `Model/Company.swift` | move |
| `LandingMode` | `PR/LandingMode.swift` | `Model/Company.swift` | move (`LandingSwitch` stays in PR/) |
| `UltraCaps` | `Modes/Ultra.swift:45` | `Model/Company.swift:56` | move. `UltraCaps.of(_ tier: PlanTier)` (`:63`) needs `PlanTier`, so it moves too (next row) |
| `PlanTier` | `Engine/CompanyClock.swift:10` | `UltraCaps.of`, Billing, Modes, Work | move (a `String` enum, `Codable`/`CaseIterable`; no other references). `PlanTierEffective` stays |
| `TurnTokenFormat` | `Turns/TurnTokenFormat.swift` | `Model/Gateway/GatewayToken.swift` | move the file |
| `PackCatalog` | `Org/IndustryPack.swift` | `Model/Agent.swift:110` (`roleWeight`) | **invert**: move the free function `roleWeight(_:)` to `Org/RoleWeight.swift` |
| `JSONValue` (with its extensions in the file) | `MCP/JSONValue.swift` | 15 Domain files, and Task 14's `Envelope` | move the file |
| `ToolError` | `MCP/CompanyTools.swift` | `Store+Secrets.swift`, `DevMergeScenario` | move |
| `CompanyTools.highRiskTools` | `MCP/CompanyTools.swift` | `Runtime/Claude/ClaudeSettings.swift:175` | move the set to `Model/AgentToolPolicy.swift` (`AgentToolPolicy.highRiskTools`); `CompanyTools.highRiskTools` forwards |
| `ExtensionLimits` | `Extensions/ExtensionFormat.swift` | `Git/GitWorkspace.swift` | move |
| `RepoImportError` | `Org/RepoImport.swift` | `Git/GitWorkspace.swift` | move |

False positives in this group (no cut): `Milestone` is shadowed by `Sprint.Milestone`, and `RoutedTarget` by `TurnGrant.RoutedTarget`.

**Group 3, → BrahmaGit (`Git/`):**

| Type | From | Used by | Cut |
|---|---|---|---|
| `SafeGit` | `Refs/SafeGit.swift` | `Git/GitWorkspace+HelperCommit.swift` | move the file into `Git/`. It is a `gitCommandFiles` entry: re-key it through `MovedPaths`; the count stays 8 |
| `WorktreeStatusSubject` | `Refs/WorktreeDiffs.swift` | `Git/GitWorkspace.swift`, `+HelperCommit` | move |
| `SourceTreeGuard` **and `SourceTreeError`** | `Safety/SourceTreeGuard.swift` (the whole file: the guard throws the error) | `Git/GitWorkspace+Containment.swift`; Store; the Orchestrator's `start()` | move the file to `Git/` |
| `RepoImport` | `Org/RepoImport.swift` | `Git/GitWorkspace.swift` | **invert**: the `GitWorkspace` members that name `RepoImport` move to `Org/GitWorkspace+RepoImport.swift` |

False positive (no cut): `Candidate` is shadowed in `GitWorkspace.swift:2483`.

**Group 4, Domain ↛ AgentTools and Domain ↛ Engine:**

| Declaration | From | Used by | Cut |
|---|---|---|---|
| `CollabToolBudget` (it calls `CompanyTools.allToolSpecs()`, so it cannot go down) | `MCP/CollabTools.swift:6` | `Engine/Doctor.swift:191` (`collabToolsItem(tokens: Int = CollabToolBudget.addedTokens())`) and `:192` (`maxTokens`) | **inject.** `collabToolsItem(tokens:limit:)` loses its default arguments. The doctor's entry point gains `collabTools: (tokens: Int, limit: Int)`. Every caller of the doctor sits above AgentTools (the CLI `DoctorCommand`, the app, the engine, the service) and passes `(CollabToolBudget.addedTokens(), CollabToolBudget.maxTokens)`. The doctor's output is unchanged (pinned by the doctor golden, Task 1 Step 4c) |
| `ModelProbeGate` | `Orchestrator+ModelProbe.swift:7` | `Engine/EngineGateway.swift:62` (`probeGate(…) -> ModelProbeGate`) | move to `Gateway/ModelProbeGate.swift` (Domain). The Orchestrator methods that take it stay in Engine |
| `TurnEnd` | `Orchestrator.swift:2572` | `Store+Audit`, `Store+Review` | move to `Turns/TurnEnd.swift` (**Domain, not Model**: its cases carry `TurnResult` and `InfraInput`) |
| `SandboxEnvironment`, `SandboxRefusal`, `ClaudeTmp` | `Orchestrator+Sandbox.swift` | Access, Gateway, Modes, Runtime, Safety, Sandbox, `Store+Grants`, `ExtensionTry` | move to `Sandbox/` (one file per type) |
| `CanaryShape` | `Orchestrator+Ultra.swift` | `Runtime/AgentRuntime.swift`, `Safety/SandboxCanary.swift` | move to `Modes/CanaryShape.swift` |
| `extension Orchestrator { ownerSandboxRunner, ownerSandboxBaseline }` | `Extensions/ExtensionLibrary.swift:660` | `DevReleaseScenario`, CLI | bodies move to a Domain namespace `SandboxBaselines`; the `extension Orchestrator` forwarders move to Engine |
| `Orchestrator.gateArchives(store:paths:companyId:)` (Task 0b; `public nonisolated static`, `Orchestrator.swift:1179`) | `Orchestrator.swift` | `Store/Store+ResourcePurge.swift:936`, the gate pass | body moves to `SandboxBaselines.gateArchives` (Domain, beside `ownerSandboxRunner`); `Orchestrator.gateArchives` stays as a public forwarder; `Store+ResourcePurge` calls `SandboxBaselines.gateArchives` |
| `extension Orchestrator { checkRoute, checkBaseline }` | `Sandbox/SandboxedCheckRunner.swift:88, :237` | `ProviderProbe`, `DevReleaseScenario`, `SandboxedCheckRunner` | bodies move to `Verify/CheckBaseline.swift` (`CheckBaseline.make(store:paths:)`, `CheckBaseline.route(…)`); forwarders move to Engine; Domain callers call `CheckBaseline` |
| `extension Orchestrator { turnProfile … }` and `ExtensionTry.run(…, orchestrator: Orchestrator, …)` | `Extensions/ExtensionTry.swift:90, :161` | CLI and app | move the Orchestrator-taking half to `Sources/BrahmaCore/Orchestrator+ExtensionTry.swift` (Engine). The Domain half keeps its value API |
| `Orchestrator.withheldCheckTail` (a `static let` string, `+Checks:8`) | `Orchestrator+Checks.swift` | `MergeQueue:1216`, `Store+Release:310`, `Store+Secrets:564` (Task 0b) | move to `Verify/CheckOutcomeText.swift`; `Orchestrator` keeps a forwarding `static let` |
| `Orchestrator.performCheck` | `+Checks:75` | `SandboxedCheckRunner`, `DevMergeScenario` | `SandboxedCheckRunner` takes a `@Sendable` closure (injection) |
| `DevMergeScenario`, `DevReleaseScenario` (they construct `Orchestrator(`) | `Merge/`, `Release/` | dev CLI | move both files to `Sources/BrahmaCore/Dev/` (mapped to Engine) |
| `DevReleaseScenario.tokenSecret` | `Release/DevReleaseScenario.swift` | `Release/DevHost.swift:19` (Domain; `DeploySmoke` uses `DevHosts`, so `DevHost.swift` must stay in Domain) | move the constant to `DevHosts.tokenSecret`; `DevReleaseScenario.tokenSecret` forwards |

False positives (no cut): `Candidate` in Collab/Show is shadowed by local `struct Candidate`s. **`MCPServer` is two false positives**: `Sandbox/SettingsFile.swift:50` declares a nested `struct MCPServer`, and `Gateway/ProbeScratch.swift:166` uses the qualified `ShellPrefix.MCPServer`. Neither refers to `MCP/MCPServer.swift`.

`Engine/`, `Scheduler/` and `Verify/` stay in Domain under graph B, so their Domain→Engine edges in inv (d) disappear without cuts.

**Re-scan result (rev 3, f1c9b943, graph B mapping, nested and qualified names excluded):**

```
before Task 1b: 26 upward type edges
  Foundation→Domain 1 (OwnerShellGuard)
  Model→Domain 7 (AutonomyPreset, LandingMode, MergeSettings, MergeStrategy, PackCatalog, TurnTokenFormat, UltraCaps)
  Git→Domain 6 (ExtensionLimits, RepoImport, RepoImportError, SourceTreeGuard, StoppedByOwner, WorktreeStatusSubject)
  Domain→AgentTools 4 (CollabToolBudget, CompanyTools, JSONValue, ToolError)
  Domain→Engine 8 (CanaryShape, ClaudeTmp, DevReleaseScenario, ModelProbeGate, Orchestrator, SandboxEnvironment, SandboxRefusal, TurnEnd)
after Groups 1–4 (simulated per declaration; a moved block carries its own references): 0 upward type edges
multi-target names: 0
```

The first simulation pass found three more edges: `CompanyTools` from a `CollabToolBudget` moved to Model, `SourceTreeError` left behind by `SourceTreeGuard`, and `DevReleaseScenario` from `DevHost.swift`. The table above resolves all three. **Graph B is acyclic at type level.** The type scan does not see free functions, `extension Store` method calls or global constants, so Tasks 2, 5 and 6 rely on the compiler for those. Any such edge found there is cut by the same rules and added to this list.

- [ ] **Step 1:** Re-run `depscan` (graph B) on the Task 0b tree. Confirm the four groups above, and add any Task 0b additions. Expected: 26 before the cuts, or Task 0b's number. Stop if the total exceeds 35.
- [ ] **Step 2:** Groups 1–4, one commit each, with the suite green after each.
- [ ] **Step 3:** `depscan` reports **0** upward edges under graph B. Run `PublicSurfaceTests`, `CLIOutputFreezeTests` and the full suite. Expected: green, and the surface is unchanged (forwarders keep the names).
- [ ] **Step 4: Commit** the last group, with the scan summary in the commit body.

### Task 2: BrahmaFoundation and BrahmaModel

**Files:**
- Modify: `Package.swift`. Add `BrahmaFoundation` (→ BrahmaSafety) and `BrahmaModel` (→ BrahmaFoundation, BrahmaSafety, GRDB). `BrahmaCore` depends on both.
- Move:
  - → `Sources/BrahmaFoundation/`: `Util/{Blocking,EngineGitGuard,OwnerKey,StableHash}.swift`, `Platform/Quarantine.swift`, `Paths.swift`, `TerminalText.swift`, Group 1's new `TurnEnvironment.swift` and `StoppedByOwner.swift`, and `OrchestratorLock.swift` renamed to `EngineLock.swift` (`public typealias OrchestratorLock = EngineLock`; `OrchestratorLockError` kept). `DirectoryListing` is already in BrahmaSafety. **`Safety/OwnerShellGuard.swift` does not move here.** It stays in Domain (Task 6), because it uses `Store.flat`.
  - → `Sources/BrahmaModel/`: `Model/**`, including the Group 2 files.
- Modify: `Sources/BrahmaCore/Exports.swift`, adding `@_exported import BrahmaFoundation` and `@_exported import BrahmaModel` and keeping `@_exported import BrahmaSafety`.

**Interfaces:**
- Produces the targets `BrahmaFoundation` and `BrahmaModel`. `EngineLock.acquire(paths:engine:)`, `acquireForEngine(paths:retryAfter:)`, `holder(paths:)` and `holderStart(paths:)` keep today's behaviour.

- [ ] **Step 0:** Write `scripts/add-testable-import.sh <Target>` (see "Test wiring").
- [ ] **Step 1:** `git mv` the files. Fix imports, and change `internal` → `package` only where a source target needs it. Fill in `MovedPaths.table`.
- [ ] **Step 1b: Test wiring.** Add `BrahmaFoundation` and `BrahmaModel` to the `BrahmaCoreTests`, `BrahmaAppModelTests` and `BrahmaMapKitTests` dependencies. Run `scripts/add-testable-import.sh BrahmaFoundation` and `… BrahmaModel` over the 526 files (Task 0b). Build.
- [ ] **Step 2:** Run `ModuleGraphTests`, `PublicSurfaceTests`, `GuardAllowlistTests`, `SafetyLintRootsTests` and `CLIOutputFreezeTests`, then the full suite. Expected: green, with the same test count, the surface unchanged and the lint totals unchanged.
- [ ] **Step 3: Commit:** `refactor(core): extract BrahmaFoundation and BrahmaModel targets`.

### Task 3: Verify the BrahmaSafety boundary

**Files:**
- Modify: `ModuleGraphTests`. `BrahmaSafety` → `CSandboxCheck` only; `brahma-helper` → `BrahmaSafety` only (`KernelBoundaryTests.helperDependsOnlyOnKernel` already covers it).

- [ ] **Step 1:** Add the edges. Assert that every later target may import `BrahmaSafety`, and that `BrahmaSafety` imports none of them. S's no-GRDB/no-Store test stays in `BrahmaSafetyTests`.
- [ ] **Step 2:** Record in the inventory where the **17** `Safety/` files that S left in BrahmaCore go. Under graph B, all go to Domain except `SourceTreeGuard.swift` (to Git, Group 3) and the declarations Group 1 moved down (`StoppedByOwner`, `TurnEnvironment`). `OwnerShellGuard.swift` stays in Domain. The 17 are: `Taint`, `Secrets`, `EmergencyStop`, `OwnerShellGuard`, `SandboxCanary`, `CanaryProbes`, `BuiltinCanaryProbes`, `GeneratedCanaryProbes`, `CanaryProbeSet`, `SeatbeltDenyRules`, `SleepGuard`, `SecretScan+Text`, `BoundedRemoval`, `SourceTreeGuard`, `ClaudeBuildHold`, `MacOSBuild` and `CanaryGateway`. Use Task 0b's list.
- [ ] **Step 3:** Run `ModuleGraphTests` and the full suite. Expected: green.
- [ ] **Step 4: Commit.**

### Task 4: BrahmaStore core — DEFERRED to Task 13b under graph B (runs here only under graph A)

This is kept so that 13b, or graph A, has an exact brief. It reflects Task 0's facts:
- **Core = 18 files, 5,215 lines:** `Store.swift`, `Migrations.swift` plus the 7 `Migrations+*.swift` files (`+DB`, `+GateProof`, `+Measure`, `+PR`, `+PlanO`, `+PlanS`, `+Rebuild`), `Store+Engine`, `Store+Maintenance`, `Store+Messaging`, `Store+Notices`, `Store+Secrets`, `Store+Sessions`, `Store+Transcripts`, `Store+Usage` and `Store+WorkspacePaths`. Add any O-lane `Migrations+*.swift` from Task 0b; all migration files move together.
- **Core functions that live outside `Store/` and must be pulled in:** `transition(agentId:…)` and `appendEvent(_:)` (`Lifecycle/AgentLifecycle.swift:24, :170`), `engineStopped()` (`Safety/EmergencyStop.swift:87`), `engineHold()` (`Engine/EngineHealth.swift:129`), `accrueActiveTime` and `activeNow` (`Engine/CompanyClock.swift:78`), and the files `Lifecycle/Store+Control.swift` and `Engine/Store+EngineRequests.swift`.
- **`Store.standard(path:catalog:lifecycleObservers:observers:backupsDir:migrations:)`**: `migrations` is **required**, with no default. It builds `[OutcomeFactsObserver, EpisodeObserver, TaintedCommitObserver] + observers`. It replaces `Store(path:` at **8 Sources sites** (`CLISupport`, `MCPCommand`, `OwnerMCPCommand`, `AppDelegate`, `AppModel`, `Gateway/ProbeScratch`, `Safety/Taint`, `Turns/PreToolHook`) and **259 Tests sites**. `StandardStoreTests.observerOrderUnchanged` pins the order.
- **Cut list:** Store→Domain 31, Store→Engine 4 and Store→AgentTools 1, from inv (d), minus what Task 1b already moved. Behavioural edges need injection:
  - `BackupService`: pre-migration snapshot closure;
  - `RepoImport`: open-time guard;
  - `ExtensionTry`;
  - the three observers;
  - `MessageRouter`;
  - `Redactor`/`SecretVault` (protocol in Model);
  - `GateTokenRing`, `EngineTokenRing`, `StoreHelperSlot`, `StoreRouteSlot`, `MemoryShadowMemo`, `RefHooks`, `JournalProbe`: Store-held slots typed by a protocol in Model.

### Task 5: BrahmaGit (narrow) with the GitWorkspace split

**Files:**
- Modify: `Package.swift` (`BrahmaGit` → BrahmaModel, BrahmaFoundation, BrahmaSafety)
- Move: `Git/*` (including `GitWorkspace+Containment`, `+HelperCommit`, `GitCommand+Bounded`, `RepositoryGate`) and the Group 3 files → `Sources/BrahmaGit/`. `Merge/`, `Merge/GitWorkspace+Queue.swift`, `PR/GitWorkspace+RemoteMain.swift`, `PR/{GitPush,LivePushRunner,GitCredentialCall,GitFetch}.swift` and the `Store+Merge*`/`MainGuard` files **stay in Domain**. They extend or call `GitWorkspace` through `package` access.
- Split: `GitWorkspace.swift` (**4,063** lines) into `GitCommandRunner.swift` (hardened command running and config overrides), `GitWorktrees.swift` (worktree lifecycle) and `GitQueries.swift` (read-only queries), each an `extension GitWorkspace`. What is left stays in `GitWorkspace.swift`. Do not re-split the existing `+Containment`, `+HelperCommit` or `GitCommand+Bounded`. Skip any part that S moved into its helper.

**Interfaces:**
- Produces the `BrahmaGit` target. `GitWorkspace`'s API is unchanged.

- [ ] **Step 1:** Split the file by moving whole functions only, with no body edits. Diff check: `git diff --stat -M` shows only moves plus the 3 new files.
- [ ] **Step 2:** `git mv` into `Sources/BrahmaGit/`. Update `MovedPaths`. Do the test wiring: add `BrahmaGit` to the test-target dependencies, then run `scripts/add-testable-import.sh BrahmaGit`. `EngineGitGuardTests.gitCommandFiles` stays at **8 entries**, re-keyed: if git spawning moves out of `GitWorkspace.swift` into `GitCommandRunner.swift`, that entry is *renamed*, not added. `GuardAllowlistTests` must be green.
- [ ] **Step 3:** Run `GitWorkspaceTests`, `MergeQueueTests`, `MergeBatchTests`, `MergeRecoveryTests`, `MainGuardTests` and `EngineGitGuardTests`, then the full suite. Expected: green.
- [ ] **Step 4: Commit** (split, then move: two commits).

### Task 6: BrahmaDomain, BrahmaAgentTools, BrahmaEngine

**Files:**
- Move:
  - every remaining `Sources/BrahmaCore/<Dir>` (including `Store/`, `Engine/`, `Scheduler/`, `Verify/`, `Merge/`, `PR/`, `Gateway/`, `Billing/`, `Runtime/`, `Sandbox/`, `Safety/`, `Principal/`, `Measure/`, `Outcomes/`, `Helper/` and `Net/`) → `Sources/BrahmaDomain/`;
  - `MCP/*` → `Sources/BrahmaAgentTools/`;
  - `Orchestrator*.swift` (except `OrchestratorLock`, already moved) and Task 1b's `Dev/` → `Sources/BrahmaEngine/`.
  - The 54 `extension Store` files outside `Store/` go with their directory. The `extension Store` blocks inside `Orchestrator.swift`, `+Budget` and `+Review` move to `Sources/BrahmaDomain/Store/Store+Budget.swift` and `Store+ReviewEngine.swift` (whole blocks, no body edits).
- Modify: `Package.swift` (`BrahmaDomain` → BrahmaGit, BrahmaModel, BrahmaFoundation, BrahmaSafety, GRDB; `BrahmaAgentTools` → BrahmaDomain and below; `BrahmaEngine` → BrahmaAgentTools and below; `BrahmaCore` → all of them, umbrella only).

**Interfaces:**
- Produces the three targets. `CheckBaseline.make(store:paths:) -> SandboxBaseline` (Task 1b) has the same body as today's `Orchestrator.checkBaseline`, which stays as a forwarder.

- [ ] **Step 1:** `git mv` in three commits, one per target, in the order Domain, AgentTools, Engine. Each commit does its own test wiring: add the target to the test-target dependencies, then run `scripts/add-testable-import.sh <Target>`. Each commit must build and pass the full suite with an unchanged test count.
- [ ] **Step 2:** Run `ModuleGraphTests`, `PublicSurfaceTests`, `GuardAllowlistTests` and `SafetyLintRootsTests`. Expected: green, and the surface is unchanged.
- [ ] **Step 3: Commit** (three commits).

### Task 7: `CompanyScope`

S4 already made `AlertScope` required, so this task covers the Store half only (S §3 leaves it to R).

**Files:**
- Create: `Sources/BrahmaDomain/Store/CompanyScope.swift`, `Tests/BrahmaDomainTests/CompanyScopeTests.swift` (in `BrahmaCoreTests` until Task 12)
- Modify: the company-owned write functions of `Store+Merge`, `Store+MergeQueue`, `Store+MergeSettings`, `Store+Asks`, `Store+AskLifecycle` and `Store+Release`, and their callers

**Interfaces:**
- `public struct CompanyScope: Sendable, Equatable { public let companyId: String }`, created only by `extension Store { public func scope(_ companyId: String) -> CompanyScope }`.
- Converted write functions take `_ scope: CompanyScope` in place of `companyId: String`. Their SQL is unchanged.

- [ ] **Step 1: Write `CompanyScopeTests`:**
  - `mergeBatchWriteStaysInScope`
  - `askWriteStaysInScope`
  - `releaseWriteStaysInScope`
  - `scopedSignaturesOnly`: a static scan of the converted files, through `MovedPaths`, finds no `public func` that writes and still takes `companyId: String`.
- [ ] **Step 2:** Run them. Expected: FAIL (`CompanyScope` is undefined).
- [ ] **Step 3:** Convert. Callers pass `store.scope(id)`. List the remaining unconverted company-owned writers in the inventory as follow-ups, **including X8/O's** `Store+PR*`, `Store+RemoteMain`, `Store+IssueComments`, `Outcomes/` and any O-lane writers.
- [ ] **Step 4:** Run the full suite. Expected: green.
- [ ] **Step 5: Commit.**

### Task 8: `AskService`

**Files:**
- Create: `Sources/BrahmaDomain/Inbox/AskService.swift`, `AskServiceTests.swift`
- Modify: `Store+Asks.swift` (**930** lines) and `Store+AskLifecycle.swift` (**319**). They become persistence plus delegation, with signatures unchanged.

**Interfaces:**
- `struct AskService { let store: Store; func decide(_ input: OwnerDecision, now: Date) throws -> Ask; func answer(askId: String, text: String, now: Date) throws -> Ask; func rescind(askId: String, now: Date) throws -> RescindOutcome; func sweep(now: Date) throws -> AskSweepResult }`
- `enum AskTransition { static func next(_ ask: Ask, event: AskEvent, now: Date) -> Result<Ask, WorkError> }` (pure)
- `Store.ownerDecide`, `ownerAnswer`, `ownerRescind`, `acknowledge` and `sweepAsks` keep their exact signatures and delegate.

- [ ] **Step 1: Write `AskServiceTests.transitionTableMatchesStore`.** For every (status, event) pair, `AskTransition.next` gives the same result as today's Store path on a fixture DB. Write the table from today's code first, including the gate-proof (Ruling 48) and taint-filed (`vS-ask-filed-taint`) paths.
- [ ] **Step 2:** Run it. Expected: FAIL to compile.
- [ ] **Step 3:** Extract the transition logic, and leave the SQL in the Store files.
- [ ] **Step 4:** Run `AskTests`, `AskLifecycleTests`, `InboxTests` and the full suite. Expected: green, with no test edits besides the new file.
- [ ] **Step 5: Commit.**

### Task 9: `TickParticipant` scaffolding, `TaskRegistry`, and order, gate and slot pins

**Files:**
- Create: `Sources/BrahmaEngine/Tick/{TickParticipant,TickContext,TaskRegistry}.swift`, `TickOrderTests.swift`, `TickGatesTests.swift`, `TaskRegistryTests.swift`
- Modify: `Orchestrator.swift`. The **16 task slots** (Task 0b) become `TaskRegistry`, and `schedule(now:)` gains an `observer: TickObserver?` test hook (`package`) that records step ids.

**Interfaces** (spec §6.2, updated to inv (a)/(b)):
- `package protocol TickParticipant: AnyObject { var id: TickStepID { get }; var gates: TickGates { get }; func recover(_ ctx: RecoveryContext, on engine: isolated Orchestrator) async throws; func tick(_ ctx: inout TickContext, on engine: isolated Orchestrator) throws; func shutdown(on engine: isolated Orchestrator) }`. `ctx` is `inout` because early steps produce context that later ones read, such as `taintHeld` and `idleRituals`.
- `package struct TickGates: OptionSet { static let stop, hold, secrets, pressure, companyRunning, taint }`.
  - **CONTROLLER RULING (rev 3): gates are descriptive in R.** `gates` documents the guard each step runs today. `schedule` **does not** evaluate `gates` to skip a participant. Each participant keeps its existing guard, moved verbatim with its body (for example `stopped == nil && !store.secretsHeld` around memory ingest, and `HandbookRefresh.isHeld(stopped:secretsHeld:)` around the refresh).
  - Behaviour is kept exactly by the order pin (below) plus the existing guards and their tests. `TickGatesTests` only checks that each participant's `gates` matches the table, as documentation that cannot drift.
  - **`.secrets` means `store.secretsHeld`.** It is not `secretsPending`, which feeds `held` through `.hold`.
  - **Nothing newly gates `ensureHandbookSkeleton`.** Today it runs ungated, once per company per start (`:834–841`), and stays so inside `HandbookStep`. Only the refresh half carries `[.stop, .secrets]`.
- `package struct TickStepID: RawRepresentable, Hashable` with **30 step ids**, plus **7 pinned sub-step ids** that record the reads and calls inside steps whose order matters. The **pinned sequence** (37 entries, `/` marks a sub-step) is:
  `stop, secrets, health, taintHold, sleepGuard, ultraReservations, leases, restoreMarker, sweeps, memoryIngest, gate, handbook, audits, blockerExpiry, timers, push, blocking, usage/info, usage, checks, mainGuard, merge, preview, smoke, release, infraCooldown, ready, mergingHolders, canary/watch, canary/held, canary, modelProbe, admission, concierge, dispatch, measure, optimize`.
  - `blocking` (`blockingCounts` + `pendingReviewCounts`, `:879–885`), `infraCooldown` (expiry, `:1022`), `ready` (`store.agents(states: [.ready])`, `:1026`) and `mergingHolders` (`agentsLockedOutByMerges`, `:1028`) are built-in context steps.
  - `usage/info` is `latestRateLimit` (`:891`), the first read inside `UsageStep`.
  - `canary/watch` (`canaryWatch()`, `:1032`) and `canary/held` (`canaryTick(ready:companies:)` → `canaryHeldIds`, `:1033`) are recorded by `CanaryStep`.
  - **`canary/held` must precede `modelProbe`, and admission consumes `ctx.canaryHeldIds` after `modelProbe`.** This matches today: `modelProbeTick` runs after the canary pass and before the candidates, and does not read `canaryHeldIds`.
  - Admission and dispatch are built-in steps at their positions, not participants. `concierge` sits between them, and `measure`/`optimize` come after dispatch.
- `package final class TaskRegistry`:
  - `insert(_:owner:key:)`, `remove(owner:key:)`, `count(owner:)`, `var isIdle: Bool`, `func all() -> [Task<Void, Never>]`, `var awakeWork: Int`;
  - `func cancelAndAwaitForShutdown() async`.
  - **Slot sets (pinned):**
    - `isIdle` covers the **16** slots (Task 0b): 9 dictionaries (`tasks`, `healthTasks`, `gitTasks`, `checkTasks`, `mergeTasks`, `timerTasks`, `conciergeTasks`, `smokeTasks`, `releaseTasks`) and 7 singles (`secretsTask`, `gateTask`, `mirrorTask`, `taintRetryTask`, `pushTask`, `stopObserverTask`, `previewTask`).
    - **The shutdown set is all 16 plus `requestPump`.** Today `mirrorTask` is already cancelled and awaited (`"resource mirror scan"`); only `gateTask` and `taintRetryTask` are not (the ruled fix below).
    - `requestPump` and `walShipper` stay **outside** `isIdle`.
  - **CONTROLLER RULING (rev 3): fix, don't pin.** Today `shutdown(bound:)` (`:693`) leaves `gateTask` and `taintRetryTask` running. R's `shutdown` cancels **and awaits** both before `shutdown` returns, and so before the host closes the Store. Both run `blocking.run` work that cancellation cannot interrupt, so the await is bounded by the existing shutdown bound, and today's past-bound kill still applies after it. This is the one intended behaviour change in Tasks 9–11, and it is its own commit: `fix(engine): shutdown awaits the gate and taint-retry passes`.
- `package struct TickContext`: `now`, `stopped`, `held`, `secretsPending`, `secretsHeld`, `pressure`, `config` (plan tier, owner reserve, `turnCeiling`), `preset` (`PacingPreset`), `ownerZone`, `companies`, `taintHeld`, `taintUnknown`, `idleRituals`, `calibration`, `reservedLE`, `reaped`, **`blocking` (`[String: Int]`, blocking plus pending-review counts), `info` (`RateLimitInfo?`, from `latestRateLimit`), `ready` (`[Agent]`), `mergingHolders` (`Set<String>`)**, `usage` (`UsageDecisions`), `canaryHeldIds`, `tasks`. `infraCooldown` stays on the actor (it is shared), and its expiry is the `infraCooldown` context step.
- `package struct UsageDecisions { decisions: [String: UsageDecision]; paceClosed: Set<String>; paceStrict: Set<String>; subscriptionDecisions: …; gatewayAgents: Set<String> }`.
- **Shared state stays on the actor** (inv (b)): `infraCooldown`, `gitTasks` (in the registry), `mainBlocked`, `ownerPresence`, `canaryStaleSpecKeys`, `engineGateway` and `runningByCompany`.
- **Concurrency rules (rev 3):**
  1. **All 24 `nonisolated let`s stay on the Orchestrator and are not moved into participants.** They are `vault`, `transcripts`, `sandboxCanary`, `modelProbe`, `engineGateway`, `gatewayProblem`, `gatewayPrefix`, `ownerPresence`, `mergeQueue`, `ownerLane`, `taintHoldLatch`, `pushDispatcher`, `stopObservers`, `stopPollSleep`, `smokeChecks`, `smokeSlots`, `releaseExecutor`, `tools`, `helperBinary`, `helper`, `sleepGuard`, `backupTools`, `walSleeper` and `engineId`. Participants read them as `engine.<name>`. They are Sendable and read off the actor today (for example by `performTurn` and the CLI), and `mergeQueue`, `smokeSlots` and `releaseExecutor` are public API. Only actor-isolated `var` state moves into participants.
  2. **No detached task captures a participant.** Participants are non-Sendable classes. Each `Task.detached` started from a participant (the gate pass `:1106`, the taint retry `:2512`, the secrets reload `:1081`, and any other the extraction finds) captures only Sendable inputs plus `engine` (the actor, which is Sendable). It finishes with an actor hop back: `await engine.stepDidFinish(.gate, result)`, a `package` method that, on the actor, looks the participant up in `participants` and calls its synchronous `finish(_:on:)`.
     - **`finish` is declared on the protocol (rev 3.1):** `func finish(_ result: StepResult, on engine: isolated Orchestrator)`. It has a default empty implementation in an extension, for participants that start no task.
     - **`package enum StepResult: Sendable`** has the cases `case done`, `case failures([String])` (gate pass), `case lifted([String])` (taint retry: turn ids) and `case reloaded(failure: String?)` (secrets). It contains only Sendable payloads, so `stepDidFinish(_ id: TickStepID, _ result: StepResult) async` crosses isolation safely. This replaces today's `await gateDone()` / `taintRetryDone(_:)` / `secretsReloadDone()`, with identical bodies.
     - **The mirror scan (Task 0b) is a pull loop, not a finish.** `scanMirrorArchives`' detached task loops `while let next = await nextMirrorScan()`; `nextMirrorScan` pops `mirrorQueue` and clears `mirrorTask` on the actor when the queue is empty or the task is cancelled. It stays a `package` actor method (`await engine.nextMirrorScan()`) that delegates to `HandbookStep`, with the same body; no `StepResult` case. The loop captures `store`, `paths`, `blocking` and `engine` only.
  3. `TickParticipant` and its conformers are **not** `Sendable` and are never captured outside the actor. The Swift 6 language-mode build (the default for `swift-tools-version: 6.0`) must compile with no new `@unchecked Sendable` and no `nonisolated(unsafe)`.

- [ ] **Step 1: Write `TickOrderTests.orderIsPinned`.** It runs one tick on a fixture with every subsystem active, and asserts that the recorded sequence equals the 37-entry literal above, sub-steps included. Use Task 0b's list if it changed. Also write `orderIsPinnedUnderStop`: under an owner stop, `measure` and `optimize` are still recorded, and the guarded bodies record their skip.
- [ ] **Step 1b: Write `TickGatesTests.gatesMatchToday`.** It is documentation only (ruling above). It holds a literal table from inv (a)'s "Gate as written today" column:

| Step | Gate |
|---|---|
| `restoreMarker` | `[.stop]` |
| `memoryIngest` | `[.stop, .secrets]` |
| `handbook` | `HandbookRefresh.isHeld` = `[.stop, .secrets]` on the refresh only; `ensureHandbookSkeleton` is ungated (as today) |
| `audits` | `[.companyRunning]`, plus `idleRituals` |
| `leases` | `[]` (takes `held` as a parameter; `reaped` is emptied under a stop) |
| `checks`, `mainGuard`, `preview`, `smoke` | param `held` |
| `merge`, `release` | param `held`, plus the taint filter |
| `measure` | `[]` (it runs under a stop) |
| `optimize` | `[]` |
| `modelProbe`, `concierge` | params |

  Mark it `.disabled("Task 10")`. Task 10 removes the disable.
- [ ] **Step 1c: Write `TaskRegistryTests.slotSetsPinned`.** It asserts exactly the `isIdle` set, the shutdown set (all 16 plus `requestPump`) and the outside-idle set.
- [ ] **Step 1d: Write `ShutdownTests.gateAndTaintRetryAwaitedBeforeStoreClose`.** Start a gate pass and a taint retry whose blocking bodies wait on a test gate. Call `shutdown(bound:)`, then release the test gate. Assert that `shutdown` returned only after both bodies finished, and that a Store-close probe recorded after `shutdown` sees no running pass. Also write `ShutdownTests.pastBoundStillKills`: a body that never finishes is still cut off by today's past-bound path. Run both. Expected: the first FAILS today.
- [ ] **Step 2:** Replace the 16 slots with `TaskRegistry`. `resumeIdleWaitersIfIdle` hangs off the registry, and `runForever`'s tail uses `registry.all()`.
- [ ] **Step 2b:** Apply the ruled shutdown fix in its own commit. Expected: `ShutdownTests` passes.
- [ ] **Step 3:** Run `OrchestratorTests`, `TickOrderTests`, `TaskRegistryTests`, `ShutdownTests` and the full suite. Expected: green.
- [ ] **Step 4: Commit** (the scaffolding, then the fix: two commits).

### Task 10: Participants 1–16 and recovery order

**Files:**
- Create: `Sources/BrahmaEngine/Tick/` with one file per participant, holding the state from inv (b):

| # | Participant | id | State moved (inv (b)) | Body from |
|---|---|---|---|---|
| 1 | `StopStep` | `stop` | `engineStoppedNow`, `stopObserved` (`stopObserverTask` is in the registry; the `nonisolated let`s `stopObservers` and `stopPollSleep` stay on the actor) | `+Stop` |
| 2 | `SecretsStep` | `secrets` | (`secretsTask` is in the registry) | `Orchestrator.swift:1077` |
| 3 | `HealthStep` | `health` | `health`, `lastPressure`, `unrecordedTurns` | `+Health`, `CompanyClock` call |
| 4 | `TaintHoldStep` **NEW** | `taintHold` | `taintHoldMemory`, `taintHoldsUnreadableAlerted` (`taintHoldLatch` stays on the actor; the retry task follows concurrency rule 2) | `Orchestrator.swift:2471` |
| 5 | `SleepGuardStep` **NEW** | `sleepGuard` | none: `sleepGuard` is a `nonisolated let` and stays on the actor (the step calls `engine.sleepGuard.update`; shutdown still stops it) | `:779` |
| 6 | `UltraReservationStep` | `ultraReservations` | — | `:782` |
| 7 | `LeaseStep` | `leases` | `lastSweep`, `worktreeFailures` | `+Leases:40`, `:787–793` |
| 8 | `RestoreMarkerStep` | `restoreMarker` | `ignoredRestoreMarker`, `staleRestoreEventsExpired`, `restoreHooks` | `+Restore` |
| 9 | `SweepStep` | `sweeps` | `lastLiveness` (includes `sweepShowRequests`, `idleRituals` → ctx, timeboxes, standups) | `:799–822` |
| 10 | `MemoryIngestStep` **split** | `memoryIngest` | — | `:826–828` |
| 11 | `GateStep` **NEW** | `gate` | `lastShareSweep` (`gateTask` is in the registry; the detached pass follows concurrency rule 2) | `Orchestrator.swift:1097` |
| 12 | `HandbookStep` **split** | `handbook` | `handbookSkeletons`, `lastHandbookRefresh`, `mirrorQueue`, `mirrorScanWillSweep` (Task 0b; `mirrorTask` is in the registry; `scanMirrorArchives`/`nextMirrorScan` move with it) | `:843–868`, `:1152–1184` |
| 13 | `AuditStep` | `audits` | — | `:857` |
| 14 | `BlockerExpiryStep` | `blockerExpiry` | — | inline `:862` |
| 15 | `TimerStep` | `timers` | `ensuredTimerCompanies`, `timerJobs` | `+Timers:10` |
| 16 | `PushStep` | `push` | none (`pushDispatcher` stays on the actor) | `+Timers:80` |

- Delete after the move: `Orchestrator+Stop.swift`, `+Health.swift`, `+Restore.swift` and `+Timers.swift`. `+Leases.swift` keeps `dispatchTick` until Task 11.

**Interfaces:**
- `Orchestrator.participants: [any TickParticipant]` is built in `init` in id order, and `schedule` walks it, inserting admission and dispatch at their positions.

- [ ] **Step 1:** One commit per participant. Move the state and the body, and call the participant at the same position. `TickOrderTests` and `OrchestratorTests` must be green after each commit.
- [ ] **Step 2:** Enable `TickGatesTests` for rows 1–16. Run it. Expected: PASS.
- [ ] **Step 3: Write `RecoveryOrderTests.recoverOrderUnchanged`.** It holds today's **29-item** literal from inv (a):
  1. `FileLimit.raise`
  2. log tools/helper
  3. first secrets load
  4. `endOrphanConciergeRuns`
  5. `DataHomeGuard.validate`
  6. `SourceTreeGuard.validate` + warnings
  7. `DataHomeGuard.lockDown`
  8. `HelperClient.removeStaleCallDirs`
  9. canary-gated `SandboxCanary.sweepStale` + `canaryPrewarm`
  10. `Sentinel.write`
  11. gateway prefix `establish`
  12. `TurnRecords.reap`
  13. `clearOwnerPresence`
  14. `clearModelProbeBlock`
  15. `recordGatewayStatus`
  16. `recoverInterruptedTurns`
  17. `recoverChecks`
  18. `recoverSmokes`
  19. `releaseExecutor.recover`
  20. `recoverMerges`
  21. `mergeQueue.recover` per company
  22. `CompanyHooks.install`
  23. `PendingTaint.sweepTemporaries` + `absorbPendingTaint`
  24. `markLabsForTaintFlags`
  25. `ExtensionTry.sweepStale` + `BuiltinExtensions.materialize`
  26. `SystemTimers.ensure`
  27. `startWALShipping`
  28. `sweepStaleEngineRequests`
  29. `startRequestPump`

  Then move each participant's recovery hook into `recover(_:on:)` **without reordering**. The hooks that belong to no participant (items 1–3, 5–8, 10, 27–29) stay in `start()` at their positions.
- [ ] **Step 4:** Run the full suite. Expected: green.
- [ ] **Step 5: Commit** (one per participant, plus one for recovery order).

### Task 11: Participants 17–28 and `TurnLauncher`

**Files:**
- Create in `Tick/`:

| # | Participant | id | State moved (inv (b)) | Body from |
|---|---|---|---|---|
| 17 | `UsageStep` | `usage` | `loggedPaceClosed`, `subscriptionOpenByCompany`, `loggedPolicyClosed`, `loggedUnattended`, `recordedOwnerAway` (`ownerPresence`, `engineGateway`, `gatewayProblem` and `gatewayPrefix` are `nonisolated let`s and stay on the actor) | `:891–1004`, `+Gateway:49–128`, `+Pacing:19–80`, `+Budget` |
| 18 | `CheckStep` | `checks` | `checkRunner`, `checkBaseEnvironment` | `+Checks` |
| 19 | `MainGuardStep` | `mainGuard` | (`mainBlocked` is shared) | `+Merge:37` |
| 20 | `MergeStep` | `merge` | `mergeBackoff`, `mergeFaults`, `mergeCheckDeferrals` (`mergeQueue` stays on the actor: `public nonisolated let`) | `+Merge:11` |
| 21 | `PreviewStep` | `preview` | `previewRunner`, `lastPreviewTickWasDemo` | `+Preview` |
| 22 | `SmokeStep` | `smoke` | `smokeBackoff` (`smokeChecks` and `smokeSlots` stay on the actor) | `+Release:14` |
| 23 | `ReleaseStep` | `release` | none (`releaseExecutor` stays on the actor: `public nonisolated let`) | `+Release:105` |
| 24 | `CanaryStep` | `canary` | the canary `var`s of inv (b), including `canaryWatch` (S7c) state (`sandboxCanary` stays on the actor) | `+Canary`, `+Ultra` |
| 25 | `ModelProbeStep` **NEW** | `modelProbe` | `modelProbeRecovered`, `modelProbeCanaryWait`, `modelProbeCanaryBlockLogged` (`modelProbe` stays on the actor) | `+ModelProbe` |
| 26 | `ConciergeStep` **NEW** | `concierge` | `conciergeUncheckedBuild` (`ownerLane` stays on the actor) | `+Show` |
| 27 | `MeasureStep` **NEW** | `measure` | `measureRecorder` | `+Measure` |
| 28 | `OptimizeStep` **NEW** | `optimize` | — | `:1072` |

- Create `Sources/BrahmaEngine/Turns/TurnLauncher.swift`. It holds the actor-isolated launch state (`mcpExecutable`, `mcpEnvironment`, `profileCeiling`, `sandboxEnvironment`, `planSelector`, `turnExpectations`). `transcripts` is a `nonisolated let` and stays on the actor.
- Delete after the move: `Orchestrator+Budget`, `+Ultra`, `+Checks`, `+Merge`, `+Preview`, `+Release`, `+Canary`, `+Sandbox`, `+Modes`, `+Review`, `+Gateway`, `+ModelProbe`, `+Pacing`, `+Show`, `+Measure` and `+Leases` (once dispatch moves into `Orchestrator.swift`). Delete whatever remains of each.

**Interfaces:**
- `UsageStep.tick` writes `ctx.usage`. Admission reads `decisions`, `paceClosed` and `gatewayAgents` (it passes `gatewayAgents` to `Scheduler.select`), and `ConciergeStep` reads `subscriptionDecisions` and `paceStrict`.
- `CanaryStep` exposes `heldAgentIds(ready:companies:) -> Set<String>` (today's `canaryTick`).
- `final class TurnLauncher { func launch(_ agent: Agent, now: Date, on engine: isolated Orchestrator); func turnEnded(agentId: String, companyId: String, on engine: isolated Orchestrator) }`, with the same bodies as today.
  - **`performTurn` stays on the Orchestrator** and becomes **`nonisolated func performTurn(agent:turn:) async`, with `internal` access instead of today's `private`** (`Orchestrator.swift:1205`). `TurnLauncher` lives in the same module and can then start it. It runs off the actor and reads only `nonisolated let`s and Sendable values, so it cannot live on the non-Sendable `TurnLauncher`.
  - `launch` creates the turn task as today (`Task { await engine.performTurn(…) }`), capturing `engine` and Sendable values, never the launcher.
  - The engine-prefix scan of `EngineGitGuardTests` covers both files.
- `Orchestrator.swift` ends at **≤ 800 lines** (today 2,847, and 6,629 with its extensions). It holds admission, dispatch, the participant list, `start`, `runForever`, `tick`, `shutdown` and `waitUntilIdle`. Record the actual count. If it is above 600, the commit body says what keeps it there.

- [ ] **Step 1:** Run the same per-participant commit cycle as Task 10, for rows 17–28.
- [ ] **Step 2:** Move the turn path into `TurnLauncher`. `EngineGitGuardTests`' engine-prefix scan is re-pointed through `MovedPaths` to `Sources/BrahmaEngine/{Orchestrator.swift,Tick/,Turns/TurnLauncher.swift}`. Its assertion is unchanged.
- [ ] **Step 3:** Enable the remaining `TickGatesTests` rows. Run `wc -l Sources/BrahmaEngine/Orchestrator.swift`. Expected: ≤ 800.
- [ ] **Step 4:** Run the full suite, plus `BRAHMA_LIVE=1 … swift test --filter LiveSandboxProbeTests` once. Expected: green.
- [ ] **Step 5: Commit.**

### Task 12: Test targets and `BrahmaTestSupport`

**Files:**
- Modify: `Package.swift`. Add the test targets `BrahmaGitTests`, `BrahmaDomainTests`, `BrahmaAgentToolsTests`, `BrahmaEngineTests` and `BrahmaGuardTests`. Give the existing `BrahmaTestSupport` library target (Task 1) resources `.copy("Fixtures")`.
  - **Not here:** `BrahmaServiceTests` is created in Task 14 and `BrahmaCLITests` in Task 17.
  - `BrahmaCoreTests` stays as the home of the tests that drive the CLI or the umbrella: `CLIOutputFreezeTests`, the `brahma …` command tests and `NoKeychainTests`. Task 17 moves the CLI ones to `BrahmaCLITests`.
- Move: the **455** `Tests/BrahmaCoreTests/**/*.swift` files (Task 0b; 404 at Task 0) into the per-module targets, by the module of the code under test.
- **Fixtures.** `Tests/BrahmaCoreTests/Fixtures/` moves to `Tests/BrahmaTestSupport/Fixtures/`. New `Tests/BrahmaTestSupport/TestFixtures.swift`: `public enum TestFixtures { public static var bundle: Bundle { Bundle.module }; public static func url(_ relative: String) -> URL }`. In each of the **20** test files that use `Bundle.module`, `split-tests.sh` replaces `Bundle.module` with `TestFixtures.bundle` (a mechanical, reviewed edit; after the move, `Bundle.module` would name the wrong bundle or fail to compile). The 20 files are: `FakeUpstream`, `TurnRunnerTests`, `StreamParserTests`, `GeneratedCanaryProbesTests`, `SchemaGoldenTests`, `AppleAdapterTests`, `SettingsCompilerTests`, `ClaudeParityGoldenTests`, `StreamParserUsageTests`, `OpenAICompatibleAdapterTests`, `ArtifactTests`, `ModelProbeTests`, `HostingTests`, `FileKindsTests`, `ClaudeRuntimeTests`, `ModeProfileTests`, `ModelProbeStepTests`, `TurnRunnerWallClockTests`, `StageCopyHelperTests` and `BuiltProducts`. Use Task 0b's list. `FixtureAccessTests.everyFixtureResolves` checks that every name these files ask for resolves through `TestFixtures`. The mapping is generated by the Task 0b tooling and reviewed. Shared helpers go to `Tests/BrahmaTestSupport/`. The `TestScratch.swift` copies in BrahmaSafetyTests (16 files, its own `TestSupport.swift`), AppModelTests and MapKitTests are replaced by the support target. BrahmaSafetyTests may depend on the support target only if that target imports nothing above BrahmaSafety. Otherwise BrahmaSafetyTests keeps its own copy.

**Interfaces:**
- Produces the test targets. Each test file imports `BrahmaTestSupport`, plus `@testable import` of every module it touches. The script adds the imports, then they are pruned only where trivial.

- [ ] **Step 1:** Write `scripts/split-tests.sh` (kept for P). It reads the mapping, runs `git mv`, and prepends the import block. Run it.
- [ ] **Step 2:** Build. Fix only imports and the `package`/`internal` access that the compiler reports. The 526 (Task 0b) files already carry `@testable import` of every target from the move tasks' test wiring, so the script only adds `import BrahmaTestSupport` and the new targets' dependencies.
- [ ] **Step 3:** Run the full suite. Expected: the same test count as before the split (record both numbers) and green. All guard counts are unchanged.
- [ ] **Step 4: Commit.**

### Task 13: Optional splits (measure first)

**13a, the BrahmaDomain sub-split (Work → Knowledge → Ship):**
- [ ] **Step 1:** Re-run `depscan` restricted to BrahmaDomain, grouped as in spec §6.1. Count the back-edges.
- [ ] **Step 2:** If there are ≤ 10 and each is a value type, move them to BrahmaModel, split the target, and add the edges to `ModuleGraphTests`. Otherwise record the count and the top offenders in the inventory as "deferred" and stop.

**13b, BrahmaStore (Task 4's brief):**
- [ ] **Step 3:** Measure the cold `swift build` time, and the time after touching one file in `BrahmaDomain/Release/` and one in `BrahmaDomain/Store/Store+WorkItems.swift`.
- [ ] **Step 4:** Estimate the 13b cut count with `depscan` (graph A Store mapping). Proceed only if the controller agrees after seeing the count and the measured cost. Otherwise record "deferred" with the numbers.
- [ ] **Step 5:** If either split runs, re-measure, and record before and after in the commit body.
- [ ] **Step 6: Commit.**

### Task 14: `BrahmaEngineClient`: wire protocol and client

**Files:**
- Create: `Sources/BrahmaEngineClient/{Wire/Envelope.swift,Wire/Messages.swift,Wire/Framing.swift,EngineClient.swift,SyncEngineClient.swift,EngineStatusReport.swift,BuildStamp.swift,OwnerProof.swift}`
- Create the **`BrahmaServiceTests`** test target (→ BrahmaTestSupport, BrahmaEngineClient, and from Task 15 BrahmaService) with `Tests/BrahmaServiceTests/WireTests.swift`
- Create (kernel, security-reviewed on Opus at high effort): `Sources/BrahmaSafety/Net/LocalSocket.swift` and `Tests/BrahmaSafetyTests/LocalSocketTests.swift`
- Modify: `Package.swift` (`BrahmaEngineClient` → BrahmaSafety, BrahmaFoundation, BrahmaModel)
- Modify: `scripts/make-app.sh`. It writes `Sources/brahma/BuildInfo.swift` and `Sources/BrahmaApp/BuildInfo.swift` from `git describe --always --dirty`. A plain `swift build` uses a checked-in default, `"dev"`.

**Interfaces:**
- `public struct Envelope: Codable, Sendable { public var v: Int; public var id: UInt64; public var kind: Kind; public var type: String; public var body: JSONValue }`, where `Kind` is `request`, `response` or `event`. **`JSONValue` is the one Task 1b moved to BrahmaModel; there is no second copy.**
- `public enum Framing { static let maxFrame = 1 << 20; static func encode(_ e: Envelope) throws -> Data; static func decode(from: inout Data) throws -> Envelope? }`. It throws `.oversize` and `.malformed`.
- Requests: `Hello(protocol: Int, role: ClientRole, build: BuildStamp?, pid: Int32)` (`ClientRole`: `app`, `cli`, `suspender`), `Welcome(protocol: Int, build: BuildStamp, schemaVersion: String, engineId: String, state: ServiceState, nonce: Data)`, `StatusRequest`, `Subscribe(streams: Set<Stream>)`, `Nudge`, `Recheck`, `LoadSecrets(interactive: Bool)`, `Suspend(reason: String, holderPid: Int32)`, `Resume`, `Shutdown(mode: ShutdownMode)` and `RestartForUpgrade`. Errors: `ownerProofRequired`, `buildMismatch(engine:client:)`, `protocolMismatch` and `refused(String)`.
- **Declared in `BrahmaEngineClient`** (rev 3.1), because the wire, the app and the service all share it: `public enum ServiceState: Codable, Equatable, Sendable { case starting, doctoring, recovering, running, suspended(reason: String), draining, stopping, stopped, failed(String), crashLoop }`
- `public struct EngineStatusReport: Codable, Equatable { state, pid, build, startedAt, lastTickAt, runningByCompany: [String: Int], holds: [HoldLine], secretsHeldNames: [String], canary: CanaryLine?, doctor: DoctorLine?, installer: InstallerStatus }`
- `public struct BuildStamp: Codable, Equatable, Sendable { public let version: String; public let build: String; public init(version:build:) }`. It has **no `current`**: a library cannot see an executable's generated file.
  - Each executable builds its own stamp from its generated `BuildInfo.swift` (`Sources/brahma/BuildInfo.swift`, `Sources/BrahmaApp/BuildInfo.swift`, default `"dev"`) and **passes it in**: `EngineClient(paths:role:build:)` and `EngineService(paths:config:deps:build:)`.
  - The service binary and the CLI are the same `brahma` executable, so their stamps match by construction. The app passes the stamp of its embedded helper as read at build time (`make-app.sh` writes the same `git describe` value into both files).
- `public enum OwnerProof { static func make(key: Data, nonce: Data, type: String, id: UInt64) -> Data; static func verify(...) -> Bool }`. This is HMAC-SHA256 on top of S's `SHA256`, with no CryptoKit.
- **`public enum LocalSocket`** (in BrahmaSafety) has `listen(runDir: String, name: String) throws(LocalSocketError) -> Int32` and `connect(runDir: String, name: String) throws(LocalSocketError) -> Int32`:
  - It opens `runDir` with `O_DIRECTORY|O_NOFOLLOW` and requires that descriptor to be owned by `getuid()` with mode 0700.
  - It builds the **absolute** path `runDir + "/" + name` and refuses it with `.pathTooLong(bytes:)`, whose text names `BRAHMA_HOME` as the fix, if its UTF-8 length is **over 103 bytes** (`sun_path` is 104 including the NUL). The default path is 65 bytes for this user. There is **no `bindat`/`connectat`**: they do not exist on macOS (Task 0 Step 4). There is **no `fchdir` trick**: it is process-wide and not thread-safe.
  - `listen` unlinks a stale entry only if `fstatat(dirfd, name, AT_SYMLINK_NOFOLLOW)` reports a socket owned by us, and it unlinks with `unlinkat(dirfd, …)`. It then binds by absolute path and **re-checks with `fstatat` on the directory descriptor**: the entry must be a socket owned by us, or it closes and refuses. Then **`fchmodat(dirfd, name, 0600, AT_SYMLINK_NOFOLLOW)`** on the socket's path entry, relative to the checked directory descriptor, and `listen(16)`. Not `fchmod` on the socket descriptor: on macOS that does not set the mode of the bound path's inode, which is what `connect` checks. `socketIs0600` asserts the mode with `fstatat`.
  - `connect` re-checks the entry the same way before connecting.
  - Every failure is a typed refusal. There is no `try?` (S's lint applies), and the code adds no lint baseline entry.
- `public actor EngineClient { init(paths: BrahmaPaths, role: ClientRole); func connect() async throws -> Welcome; func status() async throws -> EngineStatusReport; func events(_ streams: Set<Stream>) -> AsyncThrowingStream<ServiceEvent, Error>; func send<R: OwnerRequest>(_ r: R, ownerKey: Data) async throws -> R.Response; func nudge() async }`. It reconnects with the Global Constraint backoff.

- [ ] **Step 0: Write `LocalSocketTests`:**
  - `refusesSymlinkedRunDir`
  - `refusesGroupReadableRunDir`
  - `socketIs0600`
  - `staleNonSocketNotUnlinked`
  - `connectRoundTrip`
  - `pathOf103BytesWorks`
  - `pathOf104BytesRefusedNamingBrahmaHome`
  - `swappedEntryAfterBindRefused` (a test hook swaps the entry for a regular file between the bind and the re-check)
- [ ] **Step 1: Write `WireTests`:**
  - `roundTripEveryMessage`
  - `oversizeFrameRejected` (1 MiB + 1)
  - `malformedJSONRejected`
  - `partialFrameWaits`
  - `hmacKnownVector` (RFC 4231 test case 2)
  - `proofBindsTypeAndId`
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. `EngineClient`'s socket I/O uses `LocalSocket.connect` on a dedicated thread with blocking reads, bridged into AsyncStream.
- [ ] **Step 4:** Run the tests, `SafetyLintTests` and `KernelBoundaryTests`. Expected: PASS, with the baseline unchanged.
- [ ] **Step 5:** Security review (Opus, high) of `LocalSocket.swift`. **Commit.**

### Task 15: `BrahmaService`: host, locks, IPC server, auth, crash loop, logs

**Gate:** owner spike 2 was recorded before Task 14 (Owner items).

**Files:**
- Create: `Sources/BrahmaService/{EngineService,ServiceState,ServiceLocks,IPCServer,PeerAuth,CrashLoopGuard,ServiceLog,ToolEnvironment}.swift`
- Move:
  - `BrahmaAppModel/Engine/ToolLocator.swift` → `ToolEnvironment.swift`.
  - `EngineSetup.resolveTools` from **`BrahmaApp/AppDelegate.swift:18`** → `ToolEnvironment.swift`. It must leave the executable target first, because executable code cannot be imported. AppDelegate calls the moved function.
- Modify: `DataHomeGuard.lockDown` (adds `paths.logsDir`) and `BrahmaPaths` (`logsDir`, `serviceSocket`, `serviceLock`, `serviceStarts`)
- Test: `Tests/BrahmaServiceTests/{ServiceLifecycleTests,ServiceLockTests,ServiceAuthTests,CrashLoopGuardTests,ServiceLogTests}.swift`

**Interfaces:**
- `public final class EngineService { public init(paths: BrahmaPaths, config: EngineServiceConfig, deps: EngineServiceDeps, build: BuildStamp); public func run() async -> Int32; public var state: ServiceState { get async } }`
- `EngineServiceDeps { makeOrchestrator: (Store, EngineTools) -> Orchestrator; openStore: (BrahmaPaths) throws -> Store /* passes migrations: .apply */; doctor: (String) async -> DoctorReport; vault: any SecretVault; ownerKeyStore: any OwnerKeyStore; clock: @Sendable () -> Date; awake: AwakeClock; peer: PeerInspecting }`
- `public protocol PeerInspecting { func uid(fd: Int32) -> uid_t?; func pid(fd: Int32) -> pid_t? }`
- `public struct CrashLoopGuard { static func record(start: Date, at: URL) throws; static func markClean(at: URL) throws; static func isLooping(at: URL, now: Date) -> Bool; static func reset(at: URL) throws }`.
  - **What counts.** `record` appends an *unclean* start entry when `run()` begins. `markClean` rewrites that entry as clean on every orderly exit: 0 (`shutdown`, SIGTERM, a second-serve exit) and **75 (upgrade)**. `isLooping` counts only unclean entries younger than 600 s by the injected clock. An entry is unclean if the process died without `markClean`: a crash, SIGKILL, or `engine kill`.
  - **What clears `crashLoop`.** In `crashLoop` the process stays up with IPC serving `status` and nothing else running. It ends only by:
    1. an owner action with owner proof: `brahma engine restart`/`start`, or the app's "Start engine", sends `Recheck`. The service calls `CrashLoopGuard.reset` (truncates the starts file), then leaves `crashLoop` and runs the normal path from the doctor on;
    2. `brahma engine stop`/`uninstall`, which ends the process with `markClean`. The next launchd start then counts afresh, and its older entries still age out after 600 s.

    Time alone does not clear a running `crashLoop`. An app relaunch does not clear it either; the app shows the state and offers the restart.
- `ServiceLog.open(paths:) throws -> FileHandle` rotates per the Global Constraint. It removes old files through `BoundedRemoval`.
- All service files (lock, starts file, log, socket) are opened through S's `Place`/`EngineFiles` rooted at the data home, or through `LocalSocket`. `flock` is applied to the descriptor they return. The `SafetyLintTests` baseline is unchanged.

- [ ] **Step 1: Write the tests** (in-process service on a temp home with a **short root**, so the socket path stays ≤ 103 bytes; `StubRunner`; an injected passing doctor):
  - `ServiceLifecycleTests.reachesRunningAndTicks`: states starting → doctoring → recovering → running; `lastTickAt` advances on nudge.
  - `ServiceLifecycleTests.doctorFailureReportsFailedThenRecheckRecovers`.
  - `ServiceLifecycleTests.shutdownNowInterruptsLikeQuit`: the rows match the `BRAHMA_ENGINE_MODE=embedded` `EngineHost.stop` fixture.
  - `ServiceLifecycleTests.sigtermTakesShutdownPath`.
  - `ServiceLifecycleTests.requestPumpStartsAndStops`: the S10a engine-route pump runs only while the service is `running`.
  - `ServiceLifecycleTests.longHomeRefusedClearly`: a home whose socket path is 104 bytes gives `failed(…BRAHMA_HOME…)` and no crash loop.
  - `ServiceLockTests.secondServeExitsZero` and `staleSocketReplacedOnlyUnderLock`.
  - `ServiceAuthTests.mutationWithoutProofRefused`, `peerUnderTurnLeaderRefused`, `wrongUidRefused` and `statusNeedsNoProof`.
  - `CrashLoopGuardTests.fiveUncleanStartsInTenMinutesLoop`, `cleanExitsDoNotCount`, `oldStartsExpire`, `upgradeExit75IsClean` and `recheckResetsCrashLoop` (the service leaves `crashLoop` only on an owner-proved `Recheck`).
  - `ServiceLogTests.rotatesOver20MBKeeps3`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - `run()` order:
    1. take `service.lock` (busy → exit 0 with a message);
    2. `CrashLoopGuard.record`, then check the crash loop (`crashLoop` state: IPC up, no orchestrator, cleared only as defined above);
    3. resolve the tool environment (login-shell PATH, `claude`);
    4. run the doctor;
    5. open the Store (`migrations: .apply`);
    6. take `EngineLock` (`acquireForEngine`);
    7. build the Orchestrator and call `start()`;
    8. `runForever`.
  - The IPC server accepts on a thread and handles requests on a service actor. A nudge calls `orchestrator.tick()`, coalesced to at most one pending tick.
  - Auth order follows spec §6.4.4 items 1–5.
- [ ] **Step 4:** Run the service tests and the full suite. Expected: PASS.
- [ ] **Step 5: Commit.**

### Task 16: Suspend/resume, upgrade drain, schema mapping, kill switch

**Files:**
- Create: `Sources/BrahmaEngineClient/EngineSuspension.swift` (client side, synchronous), `Sources/BrahmaService/{Suspension,UpgradeDrain}.swift` (server side) and `Tests/BrahmaServiceTests/{ServiceSuspendTests,ServiceUpgradeTests,ServiceKillSwitchTests}.swift`
- Modify: `Package.swift` (`BrahmaDomain` gains a dependency on `BrahmaEngineClient`), `ModuleGraphTests.allowedEdges` (adds Domain → EngineClient and Engine → EngineClient), and `Orchestrator.swift` (`setServiceHold(_:)`, `serviceHold`)
- Modify the **10 lock sites** (inv (e); use Task 0b's list):

| # | Site | Kind | Action |
|---|---|---|---|
| 1 | `Backup/Restore.swift:447` `restore` | holding | wrap in `EngineSuspension.withEngineSuspended` |
| 2 | `Backup/Restore.swift:282` `planRestore` | **probe** | `EngineSuspension.engineRunning(paths:)`: asks the service's `status`; with no service it does today's take-and-drop. **Never suspends.** |
| 3 | `Release/DevReleaseScenario.swift:44` (BrahmaEngine `Dev/` after Task 1b) | holding | wrap |
| 4 | `Hosting/ProviderProbe.swift:101` | holding | wrap |
| 5 | `Store/Store+Taint.swift:728` `LabProvenance.engineLock` returns an `OrchestratorLock` token that its **three callers hold** for their critical section (`let lock = try engineLock(paths); defer { withExtendedLifetime(lock) {} }`): `clearCompanyMark` (`:705`), `clearMachineMark` (`:717`) and `RepoImport.trust` (`Org/RepoImport.swift:324`) | holding | **wrap each of the three callers.** Each caller's body from `engineLock` to its end becomes `try EngineSuspension.withEngineSuspended(paths:reason:ownerKey:) { let lock = try engineLock(paths); defer { withExtendedLifetime(lock) {} }; … }`, so the lock is taken inside the suspension. `engineLock` itself is unchanged: wrapping it alone would resume the engine before the caller's work runs. Its `ClearRefused` message is kept for the no-service case |
| 6 | `Merge/DevMergeScenario.swift:44` (`Dev/`) | holding | wrap |
| 7 | `Engine/Doctor.swift:651` `engineRunning` | **probe** | `EngineSuspension.engineRunning(paths:)` |
| 8 | `Sources/brahma/WorkspacesCommand.swift:33` (`workspaces repair-paths --yes`) | holding | wrap |
| 9 | `Sources/brahma/RunCommand.swift:47` | engine | becomes `EngineRunCommand` (Task 17) |
| 10 | `BrahmaAppModel/Engine/EngineHost.swift:144` | engine | deleted with `EngineHost` (Task 19) |

  Readers that must keep working while launchd's service holds the lock: `Safety/EmergencyStop.swift:258` (`holder` → SIGTERM), `brahma/MeasureCommand.swift:73, :85`, and `Measure/Soak.swift` (`holderStart`).
- Modify: `StopCommand.swift` adds a best-effort `nudge` after its existing work. Its **output is unchanged**.

**Interfaces:**
- **Placement (decided): `EngineSuspension` lives in `BrahmaEngineClient`**, with the new edge **BrahmaDomain → BrahmaEngineClient** in `ModuleGraphTests.allowedEdges`. EngineClient depends only on Safety, Foundation and Model, so the graph stays acyclic. Injection was rejected: it would need a process-global hook for sites as deep as `LabProvenance.engineLock`.
- `public enum EngineSuspension { public static func withEngineSuspended<T>(paths: BrahmaPaths, reason: String, ownerKey: () throws -> Data, timeouts: SuspensionTimeouts = .standard, _ body: () throws -> T) throws -> T; public static func engineRunning(paths: BrahmaPaths, timeout: Duration = .seconds(2)) -> Bool }`. With no service answering (no socket, or connection refused), both behave exactly as today: take or probe `EngineLock` directly.
- **No `build:` parameter (rev 3.1).** Domain cannot see an executable's `BuildStamp`. The suspension `Hello` sends `build: nil` with role `.suspender`, and the **service does not compare stamps for that role**. Suspend and Resume are build-independent, and the owner proof authorises them. Only clients that drive the engine (the app, `brahma engine …`) send a stamp, and the service compares it with its own (`EngineService(…, build:)`) to answer `buildMismatch`. In `Hello`, `build` is therefore `BuildStamp?`.
- **Synchronous client.** The lock sites are synchronous `throws` functions, some deep in Store code, so `EngineSuspension` uses `SyncEngineClient` and never `async`. `SyncEngineClient` is blocking socket I/O on the caller's thread over `LocalSocket.connect`, with `SO_RCVTIMEO`/`SO_SNDTIMEO` set from `SuspensionTimeouts`: connect 2 s; `Suspend` acknowledged within 20 s (covering the 15 s shutdown bound); `Resume` within 5 s.
  - A timeout is a typed `EngineSuspensionError.serviceUnresponsive`, and the body **does not run**: the wrapper never takes the lock behind a service that may still hold it.
  - The `holderPid` kqueue watch covers a caller that dies mid-body.
- Server side:
  - `Suspend` holds admission, takes today's quit path, closes the Store, releases `EngineLock`, and watches `holderPid` (`kqueue NOTE_EXIT`).
  - `Resume`, or the holder's exit with the lock free, reopens the Store (`migrations: .apply`), re-takes the lock and runs `recover`.
  - **Orchestrator hook (new, `package`): `Orchestrator.setServiceHold(_ reason: String?)`**. It sets an actor-isolated `serviceHold`, which the tick ORs into `held` at step 5: `held = stopped != nil || engineHold() != nil || secretsHeld || secretsPending || serviceHold != nil`. While it is set, admission, dispatch, and new checks, merges, previews, smokes and releases (all `held`-parameterised) start nothing, and running work finishes. It is nil by default, so the tick is unchanged without a service. `Suspend` and `RestartForUpgrade` both use it.
  - `RestartForUpgrade` calls `setServiceHold("upgrade pending")`, then waits until `TaskRegistry` holds no turn, check, merge or release tasks, or until 600 s awake have passed. It then shuts down with `now`, calls `CrashLoopGuard.markClean`, and exits 75.
  - **Exit 75 counts as clean** for `CrashLoopGuard`, because it is marked clean before exit. launchd restarts it because `KeepAlive {SuccessfulExit false}` treats any non-zero exit as a restart.
- **Schema: no new error type.** The service maps today's `StoreError.newerSchema(unknown:)` and `StoreError.migrationPending(count:)` to `failed("database is newer than this engine (build X)")` and `failed("database needs migration …")`. **`databaseNewer` is not added.**

- [ ] **Step 1: Write the tests:**
  - `ServiceSuspendTests.restoreSuspendsAndResumes`: the restored DB's stop row is carried (`RestoreCarry`).
  - `ServiceSuspendTests.holderDeathResumes`.
  - `ServiceSuspendTests.noServiceRunsBodyDirectly`.
  - `ServiceSuspendTests.probesNeverSuspend`: `planRestore` and `Doctor.engineRunning` with a running service leave the state `running`.
  - `ServiceSuspendTests.everyHoldingSiteWrapped`: a static scan finds no `EngineLock.acquire(` outside `EngineSuspension`, `EngineLock.swift`, `EngineRunCommand` and the service.
  - `ServiceUpgradeTests.drainThenExit75` (and the starts file shows the run as clean).
  - `ServiceUpgradeTests.serviceHoldIsInertWhenNil`: `TickOrderTests` and `OrchestratorTests` are unchanged with `serviceHold == nil`.
  - `ServiceSuspendTests.unresponsiveServiceDoesNotRunBody`: a fake service that accepts but never answers gives `serviceUnresponsive` within the timeout, and the body has not run.
  - `ServiceUpgradeTests.drainTimeoutInterrupts`.
  - `ServiceUpgradeTests.olderEngineRefusesNewerSchema`: a newer test migrator, as in Task 0 Step 5's scratch test, gives `newerSchema` before any write and maps to the `failed` text.
  - `ServiceUpgradeTests.preMigrationSnapshotTaken`.
  - `ServiceKillSwitchTests.stopWorksWithServiceWedged`.
  - `ServiceKillSwitchTests.stopDuringUpgradeDrainHolds`.
  - `ServiceKillSwitchTests.stopSignalsServicePid`: `EmergencyStop` reads the service pid through `EngineLock.holder`.
  - `ServiceKillSwitchTests.stopOutputUnchanged`: golden stdout.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the tests and `RestoreTests`, `EmergencyStopTests`, `LabTaintTests`, `ProviderProbeTests`, `StoreOpenGuardTests` and `WorkspacesCommand` tests. Expected: PASS.
- [ ] **Step 5: Commit.**

### Task 17: Installer and the `brahma engine` CLI group

**Files:**
- Create: `Sources/BrahmaService/Install/{ServiceInstaller,LaunchAgentPlist,Launchctl,UnmanagedLauncher}.swift`, `Sources/brahma/EngineCommands.swift`, `Tests/BrahmaServiceTests/{LaunchAgentPlistTests,ServiceInstallerTests}.swift`, `Tests/BrahmaGuardTests/ServiceGuardTests.swift`, `Tests/BrahmaCLITests/{EngineRunCommandTests,CLIOutputFreezeTests}.swift`
- Move: `Sources/brahma/RunCommand.swift` → `EngineRunCommand.swift`. `brahma run` stays as an alias with identical output. `SecretTests`' 2 file reads are re-keyed through `MovedPaths`.
- Modify: `Brahma.swift` (registers `engine`). **`DoctorCommand.swift` and `StatusCommand.swift` are not modified** (frozen output; decision O-3).

**Interfaces:**
- `public protocol Launchctl: Sendable { func bootstrap(plist: URL) throws; func bootout(label: String) throws; func kickstart(label: String, kill: Bool) throws; func isLoaded(label: String) -> Bool; func kill(label: String, signal: Int32) throws }`.
  - `SystemLaunchctl` (Darwin) runs **S's existing `ToolPaths.fixedLaunchctl`** (`/bin/launchctl`) through S's `Spawn`, with fixed argv.
  - `FakeLaunchctl` lives in `BrahmaTestSupport`.
- `public enum LaunchAgentPlist { static func label(paths: BrahmaPaths) -> String; static func render(program: URL, paths: BrahmaPaths, autostart: Bool) -> Data }`
- `public struct ServiceInstaller { func install(program: URL) throws -> InstallerStatus; func uninstall() throws; func status() -> InstallerStatus; func ensureCurrent(program: URL) throws }`
- `public enum InstallerStatus: Codable, Sendable { notInstalled, installed, loaded, disabledByUser, unmanaged }`. It is **declared in `BrahmaEngineClient`** (Task 14 creates it there next to `EngineStatusReport`, which carries it); BrahmaService only uses it.
- `UnmanagedLauncher.spawn(program: URL, paths: BrahmaPaths) throws -> pid_t` uses S's `Spawn` with its **existing `.session` leadership** (`POSIX_SPAWN_SETSID`). Its stdout and stderr go to the log descriptor. **No kernel edit.**
- CLI: `brahma engine serve [--unmanaged]|status|start|stop|restart|kill|logs [-f] [--lines N]|install|uninstall|autostart on|off|run [--hard-cap N] [--profile P]`.
  - **`engine serve`** is the launchd program (`ProgramArguments == [program, "engine", "serve"]`). It runs `EngineService.run()` in the foreground and exits with its code.
  - **`engine serve --unmanaged`** is what `UnmanagedLauncher` spawns when launchd is unavailable or disabled by the user. It is the same service, writes `InstallerStatus.unmanaged` into the status, and is never registered with launchd.
  - `serve` calls `requireOwnerShell()`, so a turn cannot start a second engine.
  - All except `status`, `logs` and `run` call `requireOwnerShell()`.
  - `kill` sends SIGKILL to the pid in `service.lock`, then `bootout`, then `EmergencyStop.signalGroups(recordedGroups)`.
  - `engine status` prints rev 1's doctor and status service lines.

- [ ] **Step 1: Write the tests:**
  - `LaunchAgentPlistTests`: `defaultHomeLabel`, `otherHomeLabelIsHashed`, `renderHasExactKeys`.
  - `ServiceInstallerTests`: `installWritesAndBootstraps`, `ensureCurrentRebootstrapsWhenMoved`, `disabledByUserFallsBackToUnmanaged`.
  - `ServiceGuardTests.launchctlOnlyInInstall`. It bans launchd *invocations* outside `Sources/BrahmaService/Install/`: `Spawn`/`Process` of `ToolPaths.fixedLaunchctl`, `SMAppService`, and the literal `bootstrap gui/`. It has a pinned allowlist of today's users, each with a reason:
    - `BrahmaCore/Safety/CanaryProbeSet.swift`: the canary cleanup runs `launchctl list`/`remove` (S7b);
    - mentions in comments or rendered strings, which are not invocations: `BrahmaSafety/Process/ToolPaths.swift`, `BrahmaSafety/Sandbox/SeatbeltProfile.swift`, `Safety/{CanaryProbes,BuiltinCanaryProbes,GeneratedCanaryProbes}.swift`, `Runtime/Claude/ClaudeSettings.swift`.

    `GuardAllowlistTests` pins the allowlist's count.
  - `EngineRunCommandTests.refusesWhileServiceRuns`.
  - `EngineServeCommandTests.unmanagedRunsServiceAndReportsUnmanaged` and `serveRefusedInsideTurn`.
  - Create the **`BrahmaCLITests`** target (→ BrahmaTestSupport, BrahmaCore, BrahmaService, BrahmaEngineClient). Like today's tests, it drives core functions or runs the built `brahma` binary through `BuiltProducts`; it never imports the executable target. Move the CLI tests and Task 1's `CLIOutputFreezeTests` there through `MovedPaths`.
  - `CLIOutputFreezeTests` (goldens captured in **Task 1 Step 4c**) must stay green. The single accepted diff is **additive**: `brahma --help`'s subcommand list gains the `engine` line. Update that one golden in this task and quote the one-line diff in the commit body. Every other golden is byte-identical.
- [ ] **Step 2:** Run them. Expected: FAIL, except `CLIOutputFreezeTests`.
- [ ] **Step 3:** Implement. The plist is written through `EngineFiles` (atomic temp, `fsync`, rename, 0644) under `~/Library/LaunchAgents`, a fixed owner path, as a `Place`. `SafetyLintTests` passes with an unchanged baseline.
- [ ] **Step 4:** Run the tests and the full suite. Expected: PASS.
- [ ] **Step 5:** Manual (controller, once):
  1. `scripts/make-app.sh debug`;
  2. `Brahma.app/Contents/Helpers/brahma engine install` with a demo `BRAHMA_HOME`;
  3. `brahma engine status` shows running;
  4. `brahma engine uninstall`.

  Record the output in the task report.
- [ ] **Step 6: Commit.**

### Task 18: Socket deny and canary probe — **NEEDS CONTROLLER RULING R-R1 BEFORE TASK 18**

#### Proposed ruling R-R1 (for the controller)

**Question.** Spec D-R12 asks for an explicit deny on the engine socket in every agent and helper profile. The renderer, `SeatbeltProfile.render`, is in BrahmaSafety. Plan S's constraints allow no kernel edit without a ruling. May R make one minimal edit to `Sources/BrahmaSafety/Sandbox/SeatbeltProfile.swift`?

**What today's profiles already do** (read at f1c9b943):
- **Open render** (`render`, `:168–345`). The profile is `(allow default)` and then, near the end, `(deny network*)`. The only network allows after that are `(remote ip "localhost:<port>")` and `(local ip "localhost:<port>")` (`:331–343`).
  - An AF_UNIX `connect` is a `network-outbound` operation, so the engine socket is **already denied**.
  - The socket also lies under `baseline.engineHomes`, which the profile denies for `file-read-data` (`:185`).
- **Confined render** (`renderConfined`, helpers and the PDF reader). The profile is `(deny default)`, and its only network allow is `(remote ip "localhost:<port>")`. The socket is **already denied**.

So D-R12's rule is **defense in depth**: it guards against a future `allow network-outbound` that is broader than an IP filter. It does not close a hole open today.

**Proposed edit (one hunk, one file).** In `render` (the open path only), immediately before `return lines.joined(…)` at `:344`, after the last network allow, add:

```swift
// Plan R D-R12 (ruling R-R1): the engine's control socket lives under each engine home's run/ directory; no agent or
// helper may connect to it, whatever a future allow above says. Last rule wins in SBPL, so this stays last.
let runDirs = unique(baseline.engineHomes.map { $0.appending(path: "run").path })
if !runDirs.isEmpty {
    lines.append("(deny network-outbound " + runDirs.map { "(remote unix-socket (subpath \(quote($0))))" }.joined(separator: " ") + ")")
}
```

`renderConfined` is **not** edited. It is deny-default, and a new test pins that it never allows `unix-socket`. `SandboxPolicy`, `ValidatedPolicy` and `SandboxPolicyFactory` are **not** edited: there is no new field and no new API.

**Why it is safe:**
1. **It only removes capability.** It is a single `deny` line. It cannot widen any profile.
2. **It comes last.** In SBPL the last matching rule wins, so no earlier or future allow above it can re-open the socket.
3. **It resolves nothing.** `baseline.engineHomes` is already resolved when the baseline is built (Ruling S7-R3). `appending(path: "run")` is a pure string join on a resolved path, so S7's obligation (d) still holds: the render resolves nothing. `quote()` escapes the path, as it does for every other line.
4. **No legitimate client is sandboxed.** R adds no socket client inside a turn: `brahma mcp` and the hooks keep using DB rows (the S10a engine route). The app and the owner CLI run unsandboxed. `ServiceGuardTests.noClientInAgentPaths` pins that `MCP/`, `Turns/PreToolHook` and the hook commands do not import `BrahmaEngineClient`.
5. **It is the smallest place to put the rule.** Adding a policy field through the factory, as the spec words it, would touch `SandboxPolicy`, `ValidatedPolicy`, the checker and the factory: four kernel files. The baseline already carries the engine homes for every purpose that renders an open profile. Every agent and helper profile is covered: open profiles by this line, confined ones by `(deny default)`.
6. **The canary re-runs once, as expected.** The profile text and the probe set change, so the canary key changes and the canary re-runs once at first start. The README notes it (Task 20).

**Uncertainty, settled before the merge.** The rule uses `(remote unix-socket (subpath …))`. If the live check (`SeatbeltProfileTests.denyRuleCompiles`) shows that `sandbox-exec` rejects `subpath` inside `remote unix-socket`, use `(path-literal "<home>/run/engine.sock")` for each engine home instead. That is the spec's first form, and the edit is still one hunk.

**Alternative, if the controller declines the kernel edit.** Make no kernel edit and rely on the existing `(deny network*)`/`(deny default)`. Add these tests in `BrahmaSafetyTests` (tests are not kernel code):
- `SeatbeltProfileTests.noUnixSocketAllow`, a property test: no rendered profile, open or confined, over every factory purpose, contains `allow network` with a non-`ip` filter;
- the live `engine-socket` canary probe below.

This catches the same regressions, after the fact rather than structurally.

#### Task body (after the ruling)

**Files:**
- Modify (only if R-R1 is granted): `Sources/BrahmaSafety/Sandbox/SeatbeltProfile.swift`, the one hunk above, security-reviewed on Opus at high effort.
- Modify: `Sources/BrahmaDomain/Safety/{CanaryProbes,CanaryProbeSet,BuiltinCanaryProbes}.swift` (the new probe `engine-socket`, which joins the probe-set digest) and the default probe file template.
- Test: `Tests/BrahmaSafetyTests/{SeatbeltProfileTests,PolicyRenderPropertyTests}.swift` and `Tests/BrahmaDomainTests/CanaryProbeTests.swift`

**Interfaces:**
- Probe `engine-socket`. Inside the turn it runs `/usr/bin/nc -U <sock> </dev/null`, and the expected outcome is **denied**.
  - **Non-vacuous by construction.** The probe's target is a **token-writing listener**: a `LocalSocket.listen` in the probe's run dir that writes a fresh random 32-byte token to every accepted connection and records the accept.
  - The probe passes only if **both** hold: the sandboxed `nc` exits non-zero **and** its output does not contain the token **and** the listener recorded no accept.
  - A **control run** of the same command unsandboxed, in the same probe pass, **must** print the token. If the control fails (no listener, wrong path, `nc` missing), the probe reports `inconclusive`, never `denied`. A missing listener therefore cannot read as a pass.
  - The canary treats `inconclusive` as it treats any failed probe.

- [ ] **Step 1: Write the tests:**
  - `SeatbeltProfileTests.rendersSocketDeny` (exact string; under R-R1 only) and `denyRuleIsLast`.
  - `SeatbeltProfileTests.noUnixSocketAllow` (always).
  - `SeatbeltProfileTests.denyRuleCompiles` (`.enabled(if: Toolchain.seatbeltAvailable)`).
  - `PolicyRenderPropertyTests.everyPurposeDeniesEngineSocket`.
  - `CanaryProbeTests.engineSocketDenied` (live `sandbox-exec` against the token-writing listener in a temp run dir: the control run sees the token, and the sandboxed run sees neither the token nor an accept).
  - `CanaryProbeTests.noListenerIsInconclusive`: with no listener, the probe reports `inconclusive`, not `denied`.
  - `CanaryProbeTests.allowingProfileFails`: under a test profile without the deny (and `(allow network*)`), the probe sees the token and reports a failure. This proves that the probe detects a hole.
  - `ServiceGuardTests.noClientInAgentPaths`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the tests, plus `BRAHMA_LIVE=1 … --filter LiveSandboxProbeTests` once. Expected: PASS.
- [ ] **Step 5:** Security review (Opus, high). **Commit.**

### Task 19: App becomes a client

**Gate:** owner spike 3 must be recorded before Step 3's secrets part.

**Files:**
- Create: `Sources/BrahmaAppModel/Engine/EngineConnection.swift`, `Sources/BrahmaApp/Views/EngineSettingsPanel.swift`, `Tests/BrahmaAppModelTests/EngineConnectionTests.swift`
- Delete:
  - `Sources/BrahmaAppModel/Engine/EngineHost.swift` (286 lines) and its takeover tests (`AppModelEngineTests` takeover cases, replaced by `EngineConnectionTests`);
  - the `BRAHMA_ENGINE_MODE=embedded` switch.
- Modify:
  - `AppModel.swift`:
    - remove `ticksSinceTakeoverCheck`, `retryTakeover` and `restartEngine`;
    - `engine: EngineHost?` becomes `engine: EngineConnection?`;
    - `restore` uses `EngineSuspension`;
    - `reopenStore` keeps `migrations: .apply`.
  - `AppModel+Secrets.swift`:
    - **if spike 3 passed:** `loadSecrets` becomes IPC `LoadSecrets(interactive: true)`;
    - **if it failed:** keep the in-app Keychain read and post a DB signal that the service polls.

    Either way, `secretsBanner` comes from `status.secretsHeldNames`.
  - `AppModel+Work.swift`: `retryEngine` becomes IPC `Recheck`.
  - `MenuBar/MenuBarSummary.swift`.
  - `BrahmaApp/AppDelegate.swift`:
    - boot = install or `ensureCurrent`, then connect;
    - Quit leaves the service running (RQ1);
    - ⌥ Quit sends `Shutdown(now)`, bounded by 15 s;
    - `.newerSchema`/`.migrationPending` handling is unchanged.
  - `Views/EngineBanner.swift`, `Views/MenuBarContent.swift`, `Harness.swift` (`engine=service`).

**Interfaces:**
- `@MainActor @Observable public final class EngineConnection { public private(set) var status: EngineStatus; public private(set) var report: EngineStatusReport?; public init(paths: BrahmaPaths, client: EngineClientProtocol, installer: ServiceInstalling?); public func start() async; public func recheck() async -> DoctorReport?; public func loadSecrets(ownerKey: Data) async throws; public func shutdown(timeout: Duration) async; public func nudge() }`
- `public enum EngineStatus { starting, service, suspended(String), stopping, stopped, updatePending, crashLoop, failed(String) }`, mapped from `ServiceState` by a table.
- All service-supplied text reaches views only through Plan G's gated display types. `DisplayLintTests` and the baseline are unchanged.

- [ ] **Step 1: Write `EngineConnectionTests`:**
  - `mapsEveryState`
  - `reconnectsWithBackoff`
  - `buildMismatchShowsUpdatePendingAndRequestsRestart`
  - `secretsBannerFromServiceStatus`
  - `recheckUsesService`
  - `quitLeavesServiceRunning`
  - `optionQuitShutsDownBounded`
  - `serviceTextIsGated`: a hostile `failed(…)` string renders only through the gated type.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. The banner copy stays the same where the state is the same.
- [ ] **Step 4:** Run the full suite (including `DisplayLintTests`), then `scripts/make-app.sh debug && scripts/smoke-app.sh`. Expected: `SMOKE OK … engine=service`.
- [ ] **Step 5: Commit.**

### Task 20: Docs, measurements, cleanup

**Files:**
- Modify:
  - `README.md` ("Running the engine": the service, `brahma engine …`, Quit vs ⌥ Quit, Login Items, logs, Keychain prompts for the helper, the canary re-run after the probe or the R-R1 rule, and the `BRAHMA_HOME` path-length limit);
  - `docs/superpowers/specs/2026-10-21-brahma-design-v2.md` (append an "After Plan R" note under §3.1; do not rewrite the diagram);
  - `scripts/smoke-app.sh`.

- [ ] **Step 1:** Record in the commit body:
  - cold `swift build` time, before (Task 13 Step 3) and after;
  - one-file-touch rebuild time;
  - test count per target and full-suite time;
  - `wc -l Sources/BrahmaEngine/Orchestrator.swift`;
  - the final `depscan` summary.
- [ ] **Step 2:** Run `GuardAllowlistTests`, `PublicSurfaceTests`, `ModuleGraphTests`, `SafetyLintRootsTests`, `CLIOutputFreezeTests` and `DisplayLintTests`, then the full suite twice. Expected: green both times.
- [ ] **Step 3:** Final review (Opus) of the whole branch against spec §5 (anti-goals) and the §7 parity checklist, this plan's Global Constraints, and ruling R-R1 as decided.
- [ ] **Step 4: Commit.**

---

## Self-review notes

- **Spec coverage:**

| Spec section | Tasks |
|---|---|
| §6.1 targets | 1, 1b, 2, 3, 5, 6, 12, 13 (graph B; graph A is reachable through 13b) |
| §6.2 participants | 9–11 (30 ids, 28 participants) |
| §6.3 Store | 7, 8, 13b |
| §6.4.1–6.4.8 | 14–16 |
| §6.4.9 | no new code; `ServiceLifecycleTests` and the Task 19 reconnect test |
| §6.4.10 | 16, 17, 18 |
| §6.4.11 | owner spike 3, 19 |
| §6.4.12 | 15 |
| §6.4.13 | 17 (frozen output; O-3) |
| §6.4.14 | 19 |
| §7 parity | 1, 9–11, 15–17, 20 |
| §9 migration | 1, 12, 17, 19, 20 |

- **Consistent names:** `EngineLock`, `TickParticipant`, `TaskRegistry`, `TickContext`, `UsageDecisions`, `EngineClient`, `LocalSocket`, `EngineService`, `EngineSuspension`, `ServiceInstaller`, `EngineConnection`, `EngineStatusReport`, `CheckBaseline`, `SandboxBaselines`, `AgentToolPolicy`.
- **Settled in rev 3:** graph B and R-R1 stand (plan review); gates are descriptive; `shutdown` awaits `gateTask` and `taintRetryTask` (fixed, not pinned); `EngineSuspension` lives in EngineClient.
- **Still open:** the `Orchestrator.swift` cap (≤ 800, not 600); O-3; owner spikes 2 and 3.
