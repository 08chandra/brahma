# Plan R — Engine service + light split Implementation Plan (rev 4.1: service only)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **Model: Opus for every agent** (implementer, planner, spec reviewer, code reviewer, security reviewer, red team); kernel and security reviews at high effort. Never Sonnet or Haiku (consolidated plan C27, §6).
>
> **IDs.** This plan is Phase 1 of the consolidated plan (`docs/superpowers/plans/2026-12-15-consolidated-plan.md` on `main`, cited as *cons §n*). Its units are **SVC-0 … SVC-10**. Old task numbers are kept in the headings so the inventory's "Task N" references still hold.

## Revision log

**Rev 4.1, 2026-12-15, independent review of rev 4: READY WITH EDITS.** The review verified the light graph (the 8 upward edges of `depscan.py --graph L` fall to 2 after Task 1b, both resolved in SVC-2; no cut task needs reinstating). The controller ruled every finding; rulings 6–23 below continue the rev 4 list (1–5) and are applied in the tasks named.

| # | Sev | Ruling | Where |
|---|---|---|---|
| 6 | High | **Plist and unmanaged environment = an explicit allowlist**: `BRAHMA_HOME`, `BRAHMA_WORKSPACES`, `BRAHMA_OWNER_KEY_STORE`, `BRAHMA_SECRET_STORE`, `BRAHMA_CLAUDE`; never the whole environment (the plist is 0644). Tests `renderHasExactKeys`, `unmanagedSpawnCarriesEnv`. | Task 17 |
| 7 | High | **`run()` step 0 refuses a source-tree data home before creating anything** (as `AppDelegate.swift:91` and `CLISupport.swift:34` do). Pre-run refusals (source tree, socket path over 103 bytes, owner shell, migration) cause no launchd respawn churn: the service stays up in `failed(…)` with IPC when it can serve, else exits 0 and logs. Test `sourceTreeHomeRefusedNoRespawn`. | Task 15 |
| 8 | High | **In service mode the service is the only migrator.** The app connects first; on `buildMismatch` it opens its Store `.refuseIfPending` and shows "update pending" until the new service runs. `run()` takes `EngineLock` **before** `Store(.apply)`. Tests `appDoesNotMigrateUnderOlderService`, `serviceTakesEngineLockBeforeMigrating`. | Tasks 15, 16, 19; Global Constraints |
| 9 | High | **No script or dev build ever bootstraps or re-points the real LaunchAgent.** `ensureCurrent` rewrites on its own only when the recorded program is missing; otherwise Settings › Engine asks. Scripts on non-default homes run unmanaged (the env switch is refused for the default home) or uninstall in a `trap`. Only the controller's manual Task 17 step installs (autostart off, then uninstall, then verify `launchctl print` fails). `make-app.sh` installs the helper by temp file + rename. | Global Constraints; Tasks 14, 17, 19 |
| 10 | Med | `withEngineSuspended` **takes the lock itself and passes it in** (`body: (EngineLock) throws -> T`); the `everyHoldingSiteWrapped` allowlist stays as reviewed. | Task 16 |
| 11 | Med | An **`async` overload** of `withEngineSuspended` that never blocks a cooperative thread; the app's restore never runs on the MainActor. | Tasks 16, 19 |
| 12 | Med | **Per-request policy table** (request × proof × allowed under `buildMismatch` × allowed in `crashLoop`/`failed`/`suspended` × role), pinned by `everyRequestHasPolicyRow`. `LoadSecrets` needs proof; `Subscribe(log)` needs proof; `Nudge` is rate-limited. | Tasks 14, 15 |
| 13 | Med | **`Suspend` is keyed by `holderPid == LOCAL_PEERPID`**; suspends stack and the engine resumes after the last. `RestartForUpgrade` while suspended is deferred; `HoldForUpgrade` while suspended is refused. A lock the service cannot take is the state `waitingForLock(pid:)` ("waiting for engine lock (pid N)"), never `crashLoop`; that also defines a `Resume` that cannot re-acquire. | Tasks 14, 15, 16 |
| 14 | Med | `LoadSecrets(interactive:)` and `Recheck`/the doctor run **off the service actor** (`statusAnswersWhileKeychainDialogUp`). `Doctor.engineRunning` short-circuits in-process. | Tasks 15, 16 |
| 15 | Med | **ToolLocator:** only its pure parts move into `ToolEnvironment`, **without their `FileManager` default arguments** (the caller injects `isExecutable`, or the service resolves through `ToolPaths`); `loginShellPath` and `installEngineTools` stay in BrahmaAppModel (or are ported to `Spawn`/`EngineFiles` first). Lint delta: **0** new hits, measured on the moved text (SVC-1 review corrected rev 4.1's claim, which missed two `fileAPI` hits in the defaults). | Task 15 |
| 16 | Med | **`engine kill`:** `service.lock` records pid + process start time; `kill` verifies that the `flock` is held, that the start time matches and `proc_pidpath` before SIGKILL. | Tasks 15, 17 |
| 17 | Med | **Stop description corrected:** only the no-database path (`signalWithoutDatabase`) SIGTERMs the engine; a SIGTERMed service exits 0 and launchd does not respawn it. The `proc_pidpath` binding also accepts the app's main executable while the embedded engine exists, compared case-insensitively. `O_CLOEXEC` is already done on 3003ecf8, so a pin test only. | Task 16 |
| 18 | Med | **Bounded stop nudge** (connect ≈ 0.5 s, send-only; `stopReturnsPromptlyWithWedgedSocket`). The app's STOP EVERYTHING works with a wedged service. ⌥ Quit after 15 s is defined. | Tasks 16, 19 |
| 19 | Low | **Proof:** `HMAC(key, nonce ‖ type ‖ id ‖ SHA256(body))`, nonce ≥ 16 bytes from a secure source, strictly increasing ids, constant-time compare, proofs never logged; the client checks the server's peer uid/pid against `service.lock`. | Task 14 |
| 20 | Low | **R-R1 probe variants:** a relative path, a symlink, a hard link, a different-case spelling (SVC-4 security review), and a profile with `(allow network*)` plus the R-R1 line alone. The README says that `(deny network*)` is the real wall. | Tasks 18, 20 |
| 21 | Low | **Peer auth while the Store is closed** uses `Store.recordedTurnLeaders(paths:)`. | Task 15 |
| 22 | Low | **`BuildInfo` is generated into a gitignored path**; it is documented that every stamped rebuild drains the live engine. | Tasks 14, 20 |
| 23 | Low | **Paths and claude.** The service resolves its home with `BrahmaPaths.forOwnerCommand`/`ownerCanonical`, and the label hash is taken on the canonical home. The plist pins claude's path entry (`BRAHMA_CLAUDE`), which is re-resolved at each start; the precedence of `BRAHMA_CLAUDE` over the installer's resolution is stated. | Tasks 15, 17 |

**SVC-1 as built (2026-12-15).** Deviations from the Task 1 text, none of them changing a guard: `ExtensionImporterTests` reads **1** file in 2 tests (pinned as 1); the CLI goldens are two files, `help.txt` (the rendered `--help` of all 222 commands in the `--experimental-dump-help` tree, at `COLUMNS=80`) and `state.txt` (the state commands; `items list` is the real spelling of "item list"); `PackageManifest.parse` keeps the manifest's dependency order (as `dump-package` does); `PublicSurfaceTests.publicNames` reads declarations per segment (after a `{` on the same line too) and treats a `public extension`'s members as public. The wip commit `3003ecf8` is folded into the SVC-1 commit (`ee41d342`), so rev 4 and its rulings were re-committed as `702b31b2` and `d9497593` (same trees, minus the wip). The wip touched no `Sources/` file, so every line number cited "on 3003ecf8" holds on `307bb0ca` and on the SVC-1 commit.

**SVC-1 review (independent, PASS WITH MINORS), folded in 2026-12-15.** Code (the "SVC-1 fix-ups" commit, before any move into a new target): directory scans throw on a missing path and accept a single file (`EngineGitGuardTests.sources`, `SafetyLint.sources`, `DisplayLintTests.sources`); `MovedPathsTests.everySourcesLiteralExists`; `noUnroutedLiteralUnderAMove` requires `MovedPaths.expanded`/`targetRoots`/`original` for a scope a row splits (a line routed elsewhere says `moved-paths:`), the eight `Sources/BrahmaCore/MCP` scans use `expanded`, and `EngineGitGuardTests` matches its `Orchestrator` file-name prefix through `MovedPaths.original`; the surface parser reads enum cases, protocol requirements and every name of `public let a = 1, b = 2` (the golden only gains lines); the CLI goldens no longer depend on the checkout's location (fake `git`/`unzip`/`tar` on `PATH`, both spellings of every scrubbed path, the doctor's `helper` line scrubbed); `scripts/test.sh --changed` maps `Tests/BrahmaTestSupport/` to its dependants. Plan text: ruling 15's lint delta corrected; the guards' coverage of the new targets (Tasks 14, 15); the policy notes below (rulings 13, 9, 22 and 14).

**Rev 4, 2026-12-15 (SVC-0), service only + light split.** Owner decision C3 (cons §5.1, ledger :209): "Plan R = service only + light module split (only what the service needs); drop the codebase-wide restructure". Rev 4 applies it and the consolidated plan's SVC rows.

| # | What changed | Where |
|---|---|---|
| 1 | **The target graph is the light graph** (below): only `BrahmaFoundation` and `BrahmaModel` leave `BrahmaCore`, plus the two new targets `BrahmaEngineClient` and `BrahmaService`. Git, Store, Domain, AgentTools, Engine and the Orchestrator **stay inside `BrahmaCore`, unsplit**. Graphs A and B are dropped (their analysis is in rev 3.2, commit `307bb0ca`). | Target graph |
| 2 | **Cut:** Tasks 4, 5, 6 (Store/Git/Domain/AgentTools/Engine targets), 7 (`CompanyScope`), 8 (`AskService`), 10 and 11 (tick participants, `TurnLauncher`), 12 (test-target split), 13 (optional splits). Each is a one-line stub below. | cons §2.2, §2.3 |
| 3 | **Task 1b reduced** to the 8 light-graph cuts (Foundation→Core 1, Model→Core 7; `depscan.py --graph L`, re-run for this revision on 3003ecf8) plus `JSONValue` (Task 14's `Envelope`) and `PlanTier` (`UltraCaps.of` needs it). Groups 3 and 4 are cut. `StoppedByOwner`, `ToolError`, `highRiskTools`, `ExtensionLimits`, `RepoImportError` do **not** move. | Task 1b (SVC-2) |
| 4 | **Task 9 reduced:** only `TaskRegistry` (16 slots), `Orchestrator.setServiceHold(_:)` (moved here from Task 16) and the ruled shutdown fix. No `TickParticipant`, `TickContext`, `TickGates`, `StepResult`, observer hook or `TickOrderTests`; the inline tick order is untouched. | Task 9 (SVC-3) |
| 5 | **Paths re-pointed.** Every `Sources/BrahmaDomain|BrahmaEngine|BrahmaGit|BrahmaAgentTools/…` path in Tasks 14–20 now reads `Sources/BrahmaCore/…`; every `Tests/BrahmaDomainTests|BrahmaGuardTests|…` path reads `Tests/BrahmaCoreTests/…`. Lock-site line numbers re-read on 3003ecf8. | Tasks 14–20 |
| 6 | **Edges for the client.** Rev 3's `BrahmaDomain → BrahmaEngineClient` and rev 3.1's `BrahmaEngine → BrahmaEngineClient` become one edge, **`BrahmaCore → BrahmaEngineClient`** (the 10 lock sites and the `Dev/` scenarios all live in BrahmaCore). `BrahmaApp → BrahmaService, BrahmaEngineClient` is added (AppDelegate calls the moved `EngineSetup.resolveTools`). | Target graph, Tasks 15, 16 |
| 7 | **Test targets:** keep `BrahmaTestSupport` (**`MovedPaths` only**, permanently), add `BrahmaServiceTests` (Task 14) and `BrahmaCLITests` (Task 17). No `BrahmaGuardTests`, `BrahmaGitTests`, `BrahmaDomainTests`, `BrahmaAgentToolsTests` or `BrahmaEngineTests`. `ServiceGuardTests` lives in `BrahmaCoreTests`. Each new test target carries its own `TestScratch.swift` twin (the repo's per-module scratch registry needs `#fileID`'s module), and `TempHygieneTests.scratchSupportTwinsAreIdentical` grows to name it. | Test wiring |
| 8 | **Guard routing trimmed.** Task 1 no longer routes all 239 path literals. It routes the whole-target scopes (`Sources/BrahmaCore`) through `MovedPaths.expanded`, and adds `MovedPathsTests.noUnroutedLiteralUnderAMove`, which forces every literal naming a moved path to go through `MovedPaths` in the commit that moves it (about 10 file literals plus 12 scopes today, measured). | Task 1 (SVC-1) |
| 9 | **New ruling R-R2 (accepted): `HoldForUpgrade` / `ReleaseHold`** for REL-5, with a 10-minute awake-time lease renewed by the app. Owner may override (OWN-2). | Task 16 (SVC-6) |
| 10 | **Rides added to Task 16:** DB1-carry (bind the lock-file pid to the `brahma` executable with `proc_pidpath`; commit a pre-DB-1 fixture for the upgrade test) and P1-minor "lock fd `O_CLOEXEC`". | Task 16 (SVC-6) |
| 11 | **Owner items closed:** spikes 2 and 3 are recorded (`86778620`, `b776a41d`); R-R1 is accepted (ledger :87); O-3 is decided (service lines only in `brahma engine status`); the graph choice is made (light, C3). | Owner items |
| 12 | `BrahmaCLITests` holds only the new `engine` command tests and the moved `CLIOutputFreezeTests`; existing CLI tests stay in `BrahmaCoreTests` (no churn). | Task 17 (SVC-7) |
| 13 | Toolchain lines follow the house rules: `swift build --build-tests`; `scripts/test.sh` tiers; one full suite at a time (`fullsuite.lock`); test homes never default to `~/Brahma`. | Global Constraints |
| 14 | Ledger tooling: `depscan.py` gains `--graph L` (Foundation, Model, Core). | `.superpowers/sdd/planR/scripts/depscan.py` |

**Controller rulings on rev 4 (2026-12-15):**
1. **R-R2 accepted as written** (600 s awake-time lease clamped to 60–600 s; the app renews every 120 s; the hold survives the holder's exit; the service keeps a set of hold reasons; answered across a build-stamp mismatch). The owner may still override the lease length (OWN-2).
2. **`StoppedByOwner` stays in BrahmaCore** (`Safety/EmergencyStop.swift`). The consolidated SVC-2 row's listing is superseded: under the light graph no Foundation or Model file references it.
3. **Edge `BrahmaApp → BrahmaService, BrahmaEngineClient` accepted** (AppDelegate calls the moved `EngineSetup.resolveTools`).
4. **`PublicSurfaceTests.umbrellaTargets` = BrahmaCore + the targets `Exports.swift` re-exports: accepted**, done in SVC-1.
5. **The `OrchestratorLock` → `EngineLock` surface-golden diff is accepted** in SVC-2's commit.

**Execution order (rev 4):** 1 (SVC-1) → 1b + 2 + 3 (SVC-2) → 9 (SVC-3) → 14 (SVC-4) → 15 (SVC-5) → 16 (SVC-6) → 17 (SVC-7) → 18 (SVC-8) → 19 (SVC-9) → 20 (SVC-10).

<details><summary>Earlier revisions (history; superseded where rev 4 says so)</summary>

**Rev 3.2, 2026-12-15, Task 0b on 7ba8e199 (Plan O integration tip).** The inventory's "Task 0b delta" section has the numbers. No tick step was added or moved, and the graph-B edge set is the same 26. Changes: the mirror-scan slot (`mirrorTask`, 16 slots, Task 9), its state in `HandbookStep` (Task 10), one new Group 4 cut (`Orchestrator.gateArchives`, Task 1b), and Task 1's and the test wiring's counts (37 files / 239 literals, 2,401 lint hits, `pathRemoveAllowed` 44, display lint 8, 526 test files with `@testable import BrahmaCore`).

**Rev 3.1, 2026-12-13, re-review edits.** `withEngineSuspended` takes no `build:` (the service skips the stamp check for `.suspender`); `LabProvenance.engineLock`'s three callers are wrapped, not `engineLock` itself; `performTurn` becomes `internal`; `ServiceState` and `InstallerStatus` are declared in BrahmaEngineClient; `TurnEnvironment` is `package`. `CLIOutputFreezeTests` moves in Task 17.

**Rev 3, 2026-12-13, after plan review.** Graph B and R-R1 stood; 14 review edits, including two controller rulings still in force in rev 4: **"fix, don't pin"** (`shutdown` cancels and awaits `gateTask` and `taintRetryTask` before the Store closes; the hook is `Orchestrator.setServiceHold(_:)`; exit 75 counts as clean; clearing `crashLoop` is defined) and the CLI goldens captured in Task 1. Also: `fchmodat` on the socket path; `BuildStamp` passed in from each executable; the canary probe uses a token-writing listener and an unsandboxed control run; owner spike 2 before Task 14; spike 3's fallback names the existing `secretsVersion()` signal.

**Rev 2, 2026-12-13, after Task 0** (`.superpowers/sdd/planR/inventory.md`, 5f55b207 on `main` f1c9b943): graph B, Task 1b, Task 0b, 10 lock sites, the 103-byte absolute socket path, ruling R-R1 proposed, guard counts, Global Constraints, housekeeping. Rev 1 was written on `planC-collab` 91e84e9.

</details>

---

**Goal:** Run the engine as a per-user launchd service (`brahma engine serve`), with the app and the CLI as clients over a local control socket, plus the minimum module split that the service needs. Owner-visible behaviour stays the same, except that the engine survives an app quit (RQ1) and an app update drains the engine first (REL-5).

**Architecture:**
- **Light split.** `BrahmaSafety` (Plan S kernel) → `BrahmaFoundation` → `BrahmaModel` → `BrahmaCore` (everything else, unsplit, still the umbrella that `@_exported`s Safety, Foundation and Model). `BrahmaEngineClient` sits on Safety + Foundation + Model and **below** BrahmaCore, because BrahmaCore's lock sites call its `EngineSuspension`. `BrahmaService` sits on BrahmaCore + BrahmaEngineClient.
- `ModuleGraphTests` enforces the graph; cross-module internals use `package` access.
- The tick is not restructured. The Orchestrator's 16 task slots become one `TaskRegistry`, and a `serviceHold` joins the tick's `held` (Task 9).
- The service is the existing `brahma` binary under a generated LaunchAgent plist. The socket is a control plane only; the DB stays the message bus (DB decision 3: control and owner commands only).

**Tech Stack:** Apple Swift 6.4.2 toolchain (manifest stays `swift-tools-version: 6.0`, `.macOS(.v14)`), SwiftPM `package` access (SE-0386), GRDB.swift 7.x, swift-argument-parser 1.5+, Swift Testing, launchd/`launchctl` (Darwin only), POSIX Unix-domain sockets.

**Spec:** `docs/superpowers/specs/2026-11-21-restructure-service-design.md` (*spec §n*); §6.1 (targets) and §6.2 (participants) are superseded by C3 except where this plan uses them. **Inventory:** `.superpowers/sdd/planR/inventory.md` (*inv (a)–(f)*, plus the Task 0b delta). **Release inventory (e):** `.superpowers/sdd/release/inventory.md` on branch `release-eng` (the hold before an update).

**Builds on:** `main` 93e59665 (consolidated plan; tree of Plan O + everything before it). Plan S delivered `BrahmaSafety`, `brahma-helper`, `Spawn`/`ToolPaths`, `SandboxPolicyFactory` and `SafetyLintTests`; inv (f) maps each one to what R does with it.

## Sequencing against other lanes

- Phase 1 is **one code lane** (cons §3): it moves code (SVC-2) and edits the kernel twice (SVC-4 `LocalSocket`, SVC-8 R-R1). At most 2 code lanes run on the Mac while it does; kernel edits merge one at a time.
- Any plan that merges to `main` while SVC runs forces a rebase. Re-run `counts.sh` and `depscan.py --graph L`, and append the delta to the inventory before the next move commit.
- After SVC-10 merges: VM-0 rebases onto it (`EngineServiceDeps.isolationBackends`), REL-1/2/5/6/7 use `BuildInfo`, the doctor, and `HoldForUpgrade`; POL-1…3 put the change feed in the service.
- P's `"vP-change-topics"` migration registers after `registerPlanS` (and after any O registration). R adds no migration.

## Owner items

| Item | Status |
|---|---|
| **Owner spike 2**: `claude -p` under launchd | **Done** (`86778620`): auth works; bare `claude` is exit 127 under launchd. Tasks 15/17 resolve `claude` to an absolute path at install time; the doctor reports a missing path. |
| **Owner spike 3**: Keychain dialog from a LaunchAgent | **Done** (`b776a41d`): the dialog appears in the owner's session. Task 19 keeps IPC `LoadSecrets(interactive: true)`; the fallback (in-app read + `secretsVersion()` signal) stays documented, unused. The owner answers **Allow**; Always Allow is never needed (OWN-1): `brahma` stores the item again as its own after the one read (final review A). The app's own question, for its display, lasts until it quits. |
| **Ruling R-R1**: socket deny in `SeatbeltProfile.render` | **Accepted** by the controller (ledger :87). Applied in Task 18 (SVC-8). |
| **Decision O-3** | **Decided**: service lines only in `brahma engine status`; `doctor`/`status` output frozen. |
| **Graph choice** | **Light graph** (C3). |
| **Ruling R-R2**: `HoldForUpgrade` lease | **Accepted** by the controller (rev 4 review). Owner may override the lease length (OWN-2). See Task 16. |
| **OWN-1**: SVC-9 live check | Quit the app, the engine keeps running; answer the Keychain dialog from the service with Allow. End of Phase 1. |

## Global Constraints

Copied from earlier plans and still binding:
- Prefix every `swift`, `xcrun` and `codesign` command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. The manifest stays `swift-tools-version: 6.0` and `.macOS(.v14)`.
- Every core target stays Linux-portable. Core means everything except BrahmaApp, BrahmaAppModel, BrahmaMapKit, BrahmaKeychain and `brahma-pdf`; **BrahmaFoundation, BrahmaModel, BrahmaEngineClient and BrahmaService are core**. No AppKit, SwiftUI, Observation, UserNotifications, CryptoKit, PDFKit or `Bundle.module` in core. Darwin-only code (launchd, `getpeereid`, `LOCAL_PEERPID`, `kqueue`, `proc_pidpath`) sits behind `#if canImport(Darwin)`.
- Agent states stay exactly `ready, running, blocked, sleeping, killed`. Item statuses stay exactly `backlog, ready, inProgress, inReview, done, blocked`.
- Durations use awake time (`AwakeTime`) or company-active seconds, never `Date` differences. Clocks are injected.
- Owner decisions exist only through `Store.ownerDecide`, `ownerAnswer`, `ownerRescind` and `acknowledge`.
- Agent-controlled text printed by the CLI goes through `safe()`. In the app it goes through `Text(verbatim:)`/`SafeMarkdown` and Plan G's gated display types. Text read off the socket is treated the same way.
- No test touches the Keychain, launchd or the network. `NoKeychainTests` stays green. `ServiceGuardTests` (Task 17) bans launchd *invocations* outside `Sources/BrahmaService/Install/`.
- **No test or script uses the default workspaces root `~/Brahma`** (on this case-insensitive disk it is the repo `~/brahma`). Tests use their own `BRAHMA_HOME`/`BRAHMA_WORKSPACES` under the test scratch; the service tests use the scratch's short home root (`~/.brahma-test-<pid>/…`) so the socket path stays ≤ 103 bytes.
- Tests use Swift Testing, with one `@Suite struct <FileName>` per new test file. A suite that spawns processes, binds sockets or depends on timing carries `.processTier` (P's `UnitTierHygieneTests`).
- Every task ends with `DEVELOPER_DIR=… swift build --build-tests` green and the tier run the step names (`scripts/test.sh unit|process|all`; read its header). **One full suite at a time across worktrees** (`fullsuite.lock` in the session scratchpad). Rerun known flakes and timing-only failures by name before calling a failure real (another lane shares the Mac).
- Never `pkill`/`kill` processes you did not start. No `rm -rf` outside the session scratchpad; product code removes through `BoundedRemoval`/`pathRemove`.
- Revert incidental `Package.resolved` changes before every commit (R adds no package dependency).
- Every commit message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

R additions:
- **Behaviour identical.** The tick order, gating, DB rows, prompts and agent argv do not change. `brahma mcp` and `brahma hook pre-tool|post-tool` keep their argv, and `SandboxCanaryKey` inputs do not change, except where Task 18 changes the probe set (an expected, recorded canary re-run). The intended behaviour changes are: the ruled shutdown fix (Task 9), the service itself, and the app as a client.
- **Existing CLI output is frozen.** Every existing `brahma` command keeps its stdout, stderr and exit codes byte for byte. New output appears only under `brahma engine …`. `brahma run` stays an alias of `brahma engine run` with identical output. The one accepted diff is the additive `engine` line in `brahma --help` (Task 17).
- **Moves are `git mv`.** A move commit edits moved file bodies only for imports and `internal` → `package`. Task 1b's in-place moves cut whole declarations into new files named after the type, with no body edits.
- **Access:** never add `public` to make something compile; use `package`. `PublicSurfaceTests` pins the umbrella's public names (BrahmaCore and the targets it `@_exported`s: Safety, Foundation, Model). BrahmaEngineClient and BrahmaService are not re-exported and not pinned.
- **`migrations:` on every Store.** Every `Store(` call in new code passes `migrations:` explicitly. No default is ever added to `Store.init`. The service opens with `.apply`, as the app does today (`AppDelegate.swift:107`), and only after it holds `EngineLock`. **In service mode the service is the only migrator** (ruling 8): the app's own Store opens `.refuseIfPending`. `brahma mcp`/owner-MCP keep `.refuseIfPending`, and the CLI keeps `MigrationPolicy.forCLI`.
- **Removals go through `BoundedRemoval`.** The `pathRemove` baseline (121 hits in 44 files) and `pathRemoveAllowed` (44) do not grow. R's new code (stale socket, log rotation, plist rewrite, crash-loop file) removes only through `BoundedRemoval` or S's `EngineFiles`.
- **The PathBytes lints stay at zero** (`pathPrefix`, `pathSplit`, `slashLiteral`). The 103-byte socket check counts `utf8` bytes and does not compare strings.
- **The Plan G display lints stay green.** `DisplayLintTests` (+`G12a`) and `Fixtures/display-lint-baseline.json` (8 hits, shrink-only) do not grow. `EngineConnection`, `EngineSettingsPanel` and the banners render socket text through the gated display types only.
- **Guard allowlists** never grow; `GuardAllowlistTests` (Task 1) pins each count. Moved entries are re-keyed through `MovedPaths`.
- **S's safety lint keeps covering moved and new code.** Task 1 makes `SafetyLint.scanned` computed (every core source target), so Foundation, Model, EngineClient and Service are scanned as they appear. Baseline keys are re-keyed through `MovedPaths` with identical counts (19 rules / 2,401 hits). R's new code adds **no** baseline entry: processes go through S's `Spawn` with `ToolPaths`, data-home files through `Place`/`EngineFiles`, sockets through `LocalSocket`. **SVC-5 security re-check:** `@_silgen_name`, `@_extern` and `@_cdecl` are banned in every root the `unixSocket` rule scans (they bind a Swift name to any C symbol); any C target added later must be added to the scan, and an exemption exempts only a hit inside its own match on comment-blanked code.
- **Kernel edits.** R edits `Sources/BrahmaSafety` only in these files, each security-reviewed on Opus at high effort and merged one at a time:
  - `Net/LocalSocket.swift` (Task 14, new): the engine's socket.
  - `Sandbox/SeatbeltProfile.swift` (Task 18, R-R1): every engine's socket is denied by name; the canary's write denies are rendered.
  - `Sandbox/SandboxPolicy.swift` (Task 18): `denyWrite`, for the canary only; an engine home under an alias spelling, and a writable place around an engine's run directory, are refused, since either would leave the socket rules without effect.
  - `Policy/Purpose.swift` and `Policy/SandboxPolicyFactory.swift` (Task 18): the canary purpose carries `denyWrite`, so its model-free layer mirrors the turn's own write denies.
  - `Process/ToolPaths.swift` (SVC-6 fix-check): a failed `git --version` or `xcrun --find` is asked again and not remembered, because one failure made every later engine start fail.
- **No migration.** R adds no DB migration.
- **Engine mode switch until Task 19.** `BRAHMA_ENGINE_MODE=embedded` keeps the in-app `EngineHost` path working until Task 19 deletes it.
- **The real LaunchAgent is the owner's (ruling 9).** No script, test or dev build ever bootstraps, rewrites or re-points the LaunchAgent of the default home. `ServiceInstaller.ensureCurrent` rewrites the plist on its own only when the program it records is missing; when it records a different program that exists (another build), Settings › Engine asks the owner. Scripts and smoke runs on a non-default home run the service unmanaged (`engine serve --unmanaged`; the app selects it with `BRAHMA_ENGINE_UNMANAGED=1`, which is refused for the default home **and** whenever the workspaces root falls back to the default `~/Brahma`, compared canonically and case-insensitively (on this disk `~/brahma`, the repo, is the same directory)), or install and `uninstall` in a `trap`. Only the controller's manual Task 17 step installs a LaunchAgent: autostart off, then `uninstall`, then verify that `launchctl print gui/<uid>/<label>` fails. `make-app.sh` installs the helper into the bundle by temp file + `rename`, never by rewriting it in place.
- **Service constants** (`EngineServiceConfig`, `static let`):

| Constant | Value |
|---|---|
| Socket path / lock / starts file | `<home>/run/engine.sock` (0600; **absolute path, ≤ 103 UTF-8 bytes**, else a typed refusal naming `BRAHMA_HOME`), `<home>/run/service.lock`, `<home>/run/service-starts` |
| Log | `<home>/logs/engine.log` 0600, dir 0700; rotate at start over 20 MB, keep 3, cap 100 MB total |
| Frame cap | 1 MiB; 4-byte big-endian length + UTF-8 JSON `Envelope` |
| Protocol | `1` |
| Upgrade drain | 600 s awake |
| Upgrade exit code | 75 |
| Upgrade hold lease (R-R2) | default 600 s awake, clamped to 60–600 s, renewed by the client |
| Crash loop | 5 unclean starts within 600 s (injected clock) |
| Client reconnect backoff | 0.1 s doubling to 5 s, reset on success |
| Shutdown bound (⌥ Quit, `engine stop`) | 15 s (today's `EngineHost.stop`) |
| launchd | `RunAtLoad true`, `KeepAlive {SuccessfulExit false}`, `ThrottleInterval 10`, `ExitTimeOut 30`, `ProcessType Standard`, `LimitLoadToSessionType Aqua` |
| Label | `dev.brahma.engine` (default home) or `dev.brahma.engine.<fnv1a64(canonicalHomePath) lowercase hex, first 8>` |
| Owner decisions (RQ1–RQ4) | `keepRunningOnQuit = true`, `autostart = true`, `upgradePolicy = .drain`, `foregroundRunAllowed = true` |

## Target graph (light)

`BrahmaEngineClient` must not import BrahmaCore (BrahmaCore's lock sites depend on it for `EngineSuspension`), so it needs `BrahmaPaths`, `OwnerKey`, `EngineLock` and `JSONValue` below BrahmaCore. That is the whole reason for the split:

```
BrahmaSafety                (S kernel; R adds Net/LocalSocket.swift, and the R-R1 line in Sandbox/SeatbeltProfile.swift)
  ↑ BrahmaFoundation        Util/{Blocking,EngineGitGuard,OwnerKey,StableHash}, Platform/Quarantine, Paths, TerminalText,
                            EngineLock (was OrchestratorLock), TurnEnvironment (new)
  ↑ BrahmaModel             Model/** + Task 1b's pulled-down values + JSONValue (+ GRDB)
  ↑ BrahmaCore              everything else, unsplit (Store, Git, Merge, PR, MCP, Engine, Scheduler, Verify, Orchestrator, …);
                            Exports.swift @_exported BrahmaSafety, BrahmaFoundation, BrahmaModel
BrahmaEngineClient → BrahmaSafety, BrahmaFoundation, BrahmaModel           (wire, client, EngineSuspension, status types)
BrahmaCore         → BrahmaEngineClient                                     (Task 16: the lock sites call EngineSuspension)
BrahmaService      → BrahmaCore, BrahmaEngineClient
BrahmaKeychain     → BrahmaCore
BrahmaAppModel     → BrahmaCore, BrahmaKeychain, BrahmaEngineClient, BrahmaService;  BrahmaMapKit → BrahmaAppModel
BrahmaApp          → BrahmaAppModel, BrahmaKeychain, BrahmaMapKit, BrahmaEngineClient, BrahmaService
brahma (CLI)       → BrahmaCore, BrahmaKeychain, BrahmaEngineClient, BrahmaService, ArgumentParser;  brahma-helper → BrahmaSafety only
```

**Cuts (measured).** `depscan.py --graph L` on 3003ecf8: **8 upward type edges**, Foundation→Core 1 (`OwnerShellGuard` ← `Paths.swift`) and Model→Core 7 (`AutonomyPreset`, `LandingMode`, `MergeSettings`, `MergeStrategy`, `PackCatalog`, `TurnTokenFormat`, `UltraCaps`). These are the same 8 as rev 3's Foundation→Domain and Model→Domain rows. Simulating Task 1b's moves (`AutonomyPreset`, `LandingMode`, `MergeSettings`, `MergeStrategy`, `TurnTokenFormat`, `UltraCaps`, `PlanTier`, `JSONValue` → Model) leaves exactly the two that are not plain moves: `OwnerShellGuard` (partial move to `TurnEnvironment`) and `PackCatalog` (inversion: `roleWeight` moves up). Multi-target names: 0. The scan does not see free functions, extension members or globals; the compiler is the final judge in Task 2.

**`allowedEdges`** (`Tests/BrahmaCoreTests/Fixtures/module-graph.json`, SVC-1). Allowed is not required: a target the manifest does not declare yet is ignored, and a listed edge need not exist yet.

| Target | Allowed dependencies |
|---|---|
| `CSandboxCheck` | — |
| `BrahmaSafety` | `CSandboxCheck` |
| `BrahmaFoundation` | `BrahmaSafety` |
| `BrahmaModel` | `BrahmaFoundation`, `BrahmaSafety`, `GRDB` |
| `BrahmaEngineClient` | `BrahmaModel`, `BrahmaFoundation`, `BrahmaSafety` |
| `BrahmaCore` | `BrahmaEngineClient`, `BrahmaModel`, `BrahmaFoundation`, `BrahmaSafety`, `GRDB` |
| `BrahmaService` | `BrahmaCore`, `BrahmaEngineClient` |
| `BrahmaKeychain` | `BrahmaCore`, `BrahmaModel`, `BrahmaFoundation` |
| `BrahmaAppModel` | `BrahmaCore`, `BrahmaKeychain`, `BrahmaEngineClient`, `BrahmaService` |
| `BrahmaMapKit` | `BrahmaAppModel` |
| `BrahmaApp` | `BrahmaAppModel`, `BrahmaKeychain`, `BrahmaMapKit`, `BrahmaEngineClient`, `BrahmaService` |
| `brahma` | `BrahmaCore`, `BrahmaKeychain`, `BrahmaEngineClient`, `BrahmaService`, `ArgumentParser` |
| `brahma-pdf` | — |
| `brahma-helper` | `BrahmaSafety` |
| `BrahmaTestSupport` | — |
| `BrahmaSafetyTests` | `BrahmaSafety`, `BrahmaTestSupport` |
| `BrahmaCoreTests` | `BrahmaCore`, `BrahmaModel`, `BrahmaFoundation`, `BrahmaSafety`, `BrahmaEngineClient`, `BrahmaService`, `BrahmaKeychain`, `BrahmaTestSupport`, `GRDB` |
| `BrahmaAppModelTests` | `BrahmaAppModel`, `BrahmaCore`, `BrahmaModel`, `BrahmaFoundation`, `BrahmaSafety`, `BrahmaEngineClient`, `BrahmaService`, `BrahmaKeychain`, `BrahmaTestSupport` |
| `BrahmaMapKitTests` | `BrahmaMapKit`, `BrahmaAppModel`, `BrahmaCore`, `BrahmaModel`, `BrahmaFoundation`, `BrahmaSafety`, `BrahmaKeychain`, `BrahmaTestSupport` |
| `BrahmaServiceTests` | `BrahmaService`, `BrahmaEngineClient`, `BrahmaCore`, `BrahmaModel`, `BrahmaFoundation`, `BrahmaSafety`, `BrahmaKeychain`, `BrahmaTestSupport`, `GRDB` |
| `BrahmaCLITests` | `BrahmaCore`, `BrahmaModel`, `BrahmaFoundation`, `BrahmaSafety`, `BrahmaEngineClient`, `BrahmaService`, `BrahmaKeychain`, `BrahmaTestSupport`, `GRDB` |

A later lane that adds a target (REL's possible `BrahmaReleaseTests`, VM's packages) adds its row in its own commit.

## Review Focus

1. **The service is reachable by an agent.** A sandboxed turn connects to `<home>/run/engine.sock`, or a Workspace-profile turn's Bash sends `resume` or `holdForUpgrade`.
   - Expected: Seatbelt denies the sandboxed connect, and the canary probe proves it. A non-sandboxed agent without the owner key gets `ownerProofRequired`; a peer under a turn leader is refused.
   - Tests: Task 15 `ServiceAuthTests.mutationWithoutProofRefused` and `peerUnderTurnLeaderRefused`; Task 16 `UpgradeHoldTests.holdWithoutProofRefused`; Task 18 `CanaryProbeTests.engineSocketDenied` and `SeatbeltProfileTests.noUnixSocketAllow`.
2. **The emergency stop while the service is wedged, crash-looping, mid-upgrade or held for an update.**
   - Expected: `brahma stop` still writes the row and signals every recorded group (it SIGTERMs the lock holder, now the service, read through `EngineLock.holder` and bound to the `brahma` executable by `proc_pidpath`), and no new turn starts after the service comes back.
   - Tests: Task 16 `ServiceKillSwitchTests.stopWorksWithServiceWedged`, `stopDuringUpgradeDrainHolds`, `stopSignalsServicePid`, `stopIgnoresRecycledPid`.
3. **Two engines on one data home**: launchd, plus `--unmanaged`, plus `brahma engine run`, plus the app on an old build.
   - Expected: exactly one holds `orchestrator.lock`. A second `serve` exits 0 with a message, and `engine run` refuses.
   - Tests: Task 15 `ServiceLockTests.secondServeExitsZero`; Task 17 `EngineRunCommandTests.refusesWhileServiceRuns`.
4. **Upgrade and downgrade around a migration, and a hold that outlives its app.**
   - Expected: the pre-migration snapshot exists before the first new write; an older binary on a newer DB refuses with today's `StoreError.newerSchema(unknown:)` before any write, shown as `failed("database is newer than this engine (build X)")`; drained turns are recorded as interrupted, never lost; an upgrade hold whose app vanished ends by its lease.
   - Tests: Task 16 `ServiceUpgradeTests.drainThenExit75`, `olderEngineRefusesNewerSchema`, `preDB1FixtureUpgrades`; `UpgradeHoldTests.leaseExpiresWithoutRenewal`.
5. **A tick drift hidden in the registry or the hold**: an idle wait that returns early, a slot left out of shutdown, a hold that leaks into today's tick.
   - Expected: `isIdle` and the shutdown set are exactly today's plus the ruled fix; with `serviceHold == nil` every existing Orchestrator test is unchanged.
   - Tests: Task 9 `TaskRegistryTests.slotSetsPinned`, `EngineShutdownTests.gateAndTaintRetryAwaitedBeforeStoreClose`, `ServiceHoldTests.holdStopsNewWork`, and the full `OrchestratorTests`. Task 1's `SafetyLintRootsTests.coversEveryCoreTarget` and `baselineKeysRenamedNotDropped` keep the lint on moved code.

---

## File Structure (light split)

```
Package.swift                                   targets per "Target graph"; BrahmaCore stays the umbrella and the bulk
Sources/BrahmaFoundation/   (moved) Util/{Blocking,EngineGitGuard,OwnerKey,StableHash}.swift, Platform/Quarantine.swift, Paths.swift,
                            TerminalText.swift, OrchestratorLock.swift→EngineLock.swift; new (Task 1b) TurnEnvironment.swift
Sources/BrahmaModel/        (moved) Model/** + Task 1b's pulled-down values (one file per type) + JSONValue.swift
Sources/BrahmaSafety/       R adds Net/LocalSocket.swift (Task 14); Sandbox/SeatbeltProfile.swift one hunk (Task 18, R-R1)
Sources/BrahmaCore/         unchanged layout; new Engine/TaskRegistry.swift (Task 9); Exports.swift re-exports Foundation + Model;
                            the 10 lock sites wrapped (Task 16); Safety/{CanaryProbes,CanaryProbeSet,BuiltinCanaryProbes}.swift (Task 18)
Sources/BrahmaEngineClient/ Wire/{Envelope,Messages,Framing}.swift EngineClient.swift SyncEngineClient.swift EngineSuspension.swift
                            EngineStatusReport.swift ServiceState.swift InstallerStatus.swift BuildStamp.swift OwnerProof.swift
Sources/BrahmaService/      EngineService.swift ServiceStateMachine.swift ServiceLocks.swift IPCServer.swift PeerAuth.swift
                            CrashLoopGuard.swift ServiceLog.swift Suspension.swift UpgradeDrain.swift UpgradeHold.swift
                            ToolEnvironment.swift (ToolLocator + EngineSetup.resolveTools moved here)
                            Install/{ServiceInstaller,LaunchAgentPlist,Launchctl,UnmanagedLauncher}.swift
Sources/brahma/             EngineCommands.swift (engine group), EngineRunCommand.swift (was RunCommand.swift), BuildInfo.swift (generated);
                            modified StopCommand (nudge), WorkspacesCommand (suspension wrapper), Brahma.swift (registers engine)
Sources/BrahmaAppModel/Engine/EngineConnection.swift (replaces EngineHost.swift; ToolLocator.swift moves out)
                            modified AppModel.swift AppModel+Secrets.swift AppModel+Work.swift MenuBar/MenuBarSummary.swift
Sources/BrahmaApp/          BuildInfo.swift (generated); modified AppDelegate.swift (EngineSetup moves out) Harness.swift
                            Views/EngineBanner.swift Views/MenuBarContent.swift; new Views/EngineSettingsPanel.swift
Tests/BrahmaTestSupport/    MovedPaths.swift only
Tests/BrahmaCoreTests/      ModuleGraphTests(+Process) PublicSurfaceTests GuardAllowlistTests SafetyLintRootsTests MovedPathsTests
                            CLIOutputFreezeTests (until Task 17) TaskRegistryTests ServiceHoldTests ServiceGuardTests CanaryProbeTests
                            Fixtures/{module-graph.json,public-surface.txt,cli-golden/}
Tests/BrahmaServiceTests/   TestScratch.swift (twin) TestSupport.swift FakeLaunchctl.swift + the Task 14–17 suites
Tests/BrahmaCLITests/       TestScratch.swift (twin) BuiltProducts.swift (copy) Fixtures/cli-golden/ CLIOutputFreezeTests
                            EngineRunCommandTests EngineServeCommandTests
.superpowers/sdd/planR/scripts/   depscan.py (--graph L) and counts.sh (ledger tooling)
scripts/make-app.sh         writes Sources/brahma/BuildInfo.swift and Sources/BrahmaApp/BuildInfo.swift; scripts/add-testable-import.sh;
                            scripts/smoke-app.sh
README.md                   "Running the engine"
```

---

## Task list and sizes

Sizes are in implementer-days on Opus under subagent-driven execution: S ≤ 0.5, M ≈ 1, L ≈ 2–3. Review rounds are extra.

| SVC | Task | Title | Size | Gate / notes |
|---|---|---|---|---|
| — | 0, 0b | Inventory, spikes, Task 0b delta | done | `5f55b207`, `4a7f559e`/`307bb0ca` |
| SVC-0 | — | This revision (rev 4) + independent plan review | S–M | stop for the controller before code |
| SVC-1 | 1 | Guard rails before any move | L | starts from the paused wip (`3003ecf8`), reviewed against rev 4 |
| SVC-2 | 1b, 2, 3 | Light cuts in place; BrahmaFoundation + BrahmaModel; Safety boundary | L | test count unchanged |
| SVC-3 | 9 (part) | `TaskRegistry`, `setServiceHold`, shutdown fix | M | |
| SVC-4 | 14 | `BrahmaEngineClient` + kernel `LocalSocket` + `BuildInfo` | M–L | **kernel**, Opus high review |
| SVC-5 | 15 | `BrahmaService` | L | absolute `claude` path (spike 2) |
| SVC-6 | 16 | Suspend/resume, upgrade drain, upgrade hold (R-R2), schema mapping, kill switch | L | rides: DB1-carry, `O_CLOEXEC` |
| SVC-7 | 17 | Installer and the `brahma engine` CLI group | M | |
| SVC-8 | 18 | Socket deny (R-R1) and canary probe | S | **kernel**, Opus high review |
| SVC-9 | 19 | App becomes a client | L | OWN-1 live check |
| SVC-10 | 20 | Docs, measurements, cleanup, full suite + red team, squash | S | |
| — | 4, 5, 6, 7, 8, 10, 11, 12, 13 | **CUT (rev 4)** | — | C3 |

Total: about 12–16 implementer-days plus review rounds (cons §4 Phase 1).

---

## Test wiring for the move and new-target tasks (Tasks 2, 14, 15, 17)

**526** test files (Task 0b) use `@testable import BrahmaCore`: BrahmaCoreTests, BrahmaAppModelTests and BrahmaMapKitTests. `@testable import` of the umbrella does **not** expose the `internal` declarations of the modules it re-exports. So **Task 2 does all of the following in the same commit as the move:**

1. **`Package.swift`.** Add `BrahmaFoundation` and `BrahmaModel` to the `dependencies` of `BrahmaCoreTests`, `BrahmaAppModelTests` and `BrahmaMapKitTests`.
2. **Imports.** Run `scripts/add-testable-import.sh <Target>` (written in Task 2). It is an idempotent text edit: for each test file containing `@testable import BrahmaCore`, it inserts `@testable import <Target>` on the next line, keeping the block sorted. It adds the import to every such file rather than guessing usage (an unused `@testable import` costs nothing).
3. **Access.** Change `internal` → `package` only where a *source* target needs it. A test's need for an `internal` name is met by step 2, never by widening access.
4. **Fixtures** stay where they are (`BrahmaCoreTests/Fixtures`, `Bundle.module`).
5. **Checks.** Run the full suite and check that the test count is unchanged. Record the count in the commit body.

New test targets, created by the task that first needs them; each depends on `BrahmaTestSupport` plus the targets it tests (rows above), and carries **its own `TestScratch.swift` twin** (byte-identical; `TempHygieneTests.scratchSupportTwinsAreIdentical` names it in the same commit) and its own small `TestSupport.swift` for what it needs (temp home, owner key store in memory, the Keychain trap):
- `BrahmaServiceTests` in **Task 14** (`WireTests`); `FakeLaunchctl` lives here (Task 17), not in `BrahmaTestSupport`, which never depends on a source target.
- `BrahmaCLITests` in **Task 17**, with `resources: [.copy("Fixtures")]` for `cli-golden/`, a copy of `BuiltProducts.swift`, the new `engine` command tests and the moved `CLIOutputFreezeTests`. Existing CLI tests stay in `BrahmaCoreTests`.

`BrahmaTestSupport` stays **`MovedPaths` only** for the whole plan (cons §9: REL's tests therefore stay in `BrahmaAppModelTests/Release/` unless REL-0 chooses its own target with its own twin).

`scripts/test.sh --changed` needs no edit: a change under a `Sources/` directory it does not map (the four new targets) already runs the whole tier, which is the right answer for targets everything depends on.

### Task 0: Inventory and spikes — DONE (5f55b207)

Tables (a)–(f), the spikes and the drift list are in the inventory. Spikes 4 and 5 resolved (no `bindat` on macOS; `Store.init` already refuses a newer schema). Spikes 2 and 3 recorded (Owner items).

### Task 0b: Inventory delta on 7ba8e199 — DONE (4a7f559e, rebased as 307bb0ca)

The ledger tooling is `.superpowers/sdd/planR/scripts/{depscan.py,counts.sh}`. Rev 4 adds `depscan.py --graph L`. Re-run both after any rebase that brings product code, and append the delta to the inventory before the next move commit.

### Task 1 (SVC-1): Guard rails before any move

**Start from the paused wip** (`3003ecf8`: `ModuleGraphTests` (+`+Process`), `PublicSurfaceTests`, `MovedPaths`, `Fixtures/module-graph.json`, the `BrahmaTestSupport` target). Review it against rev 4 first; the known changes are listed in Step 0.

**Files:**
- Create: `Tests/BrahmaCoreTests/{GuardAllowlistTests,SafetyLintRootsTests,MovedPathsTests,CLIOutputFreezeTests}.swift`, `Fixtures/public-surface.txt`, `Fixtures/cli-golden/`
- Keep (from the wip, revised): `Tests/BrahmaCoreTests/{ModuleGraphTests,ModuleGraphTests+Process,PublicSurfaceTests}.swift`, `Fixtures/module-graph.json`, `Tests/BrahmaTestSupport/MovedPaths.swift`, the `BrahmaTestSupport` target
- Modify: the guards that scan a whole target root (`"Sources/BrahmaCore"`, `"Sources/BrahmaCore/"` and the `Sources`-relative `"BrahmaCore"`), so they scan `MovedPaths.expanded(…)`. Measured on 3003ecf8: `DisplayLintTests:113`, `NoKeychainTests:92`, `SafetyLintTests:139, :181, :193, :579, :1114`, `GatewayEgressLintTests:28`, `MigrationFreezeTests:158`, `EngineGitGuardTests:62`, `GatewayFailOpenLintTests:14`, `Outcomes/OwnerClientRoleTests:69`, `ToolOutputTests:73`, plus any root built by interpolation that `MovedPathsTests` finds. File literals are routed in the commit that moves their file (Task 1b/2, 15, 17), forced by `MovedPathsTests`.
- Modify: `SafetyLintTests` (`SafetyLint.scanned` becomes computed) and `Fixtures/safety-lint-baseline.json` (keys, through `MovedPaths`)

**Interfaces:**
- `enum MovedPaths { static let table; static func current(_:); static func expanded(_:); static func rekeyed(_:) }` (the wip's API). Empty until Task 1b; each move commit fills it.
- `ModuleGraphTests.allowedEdges`: the light table above, from `Fixtures/module-graph.json`.
- `public-surface.txt`: the public names of BrahmaCore **and the targets `Exports.swift` re-exports** (`@_exported import …`), one per line, sorted.

- [ ] **Step 0: Review and revise the wip** (yourself, against rev 4, before building on it):
  - `module-graph.json`: replace the graph-B edges with the light table; rewrite its `note`; drop the `BrahmaGit`, `BrahmaDomain`, `BrahmaAgentTools`, `BrahmaEngine`, `BrahmaGitTests`, `BrahmaDomainTests`, `BrahmaAgentToolsTests`, `BrahmaEngineTests` and `BrahmaGuardTests` rows.
  - `PublicSurfaceTests.umbrellaTargets`: today it walks BrahmaCore's transitive regular dependencies, which would pull in `BrahmaEngineClient` once Task 16 adds the edge and change the pinned surface. Make it BrahmaCore plus the targets named by `@_exported import` in `Sources/BrahmaCore/Exports.swift` (and theirs, recursively), and test that rule.
  - `Package.swift`'s comment on `BrahmaTestSupport`: "`MovedPaths` only (rev 4: permanently)".
  - Check the wip's tests for anything graph-B-specific (names, messages, doc comments that say "Task 12") and fix it.
- [ ] **Step 1: Write `GuardAllowlistTests.countsArePinned`** (Task 0b values):

| Allowlist | Count |
|---|---|
| `EngineGitGuardTests.gitCommandFiles` | **8** |
| `MainGuardTests` allowed writers | **4** + the `MCP/` prefix |
| `EmergencyStopTests` MCP dir | **1** |
| `NoKeychainTests` roots | **2** |
| `SecretTests` file reads | **2** |
| `AwakeTimeTests` roots | **2** (whole trees) |
| `ExtensionImporterTests` reads | **2** |
| `SafetyLint.scanned` / `pathCodeAlso` | **3** / **2** before Step 4b; Step 4b re-pins `scanned` as "every core target" (computed) |
| `pathRemoveAllowed` | **44** |
| `display-lint-baseline.json` total | **8** (`escape`, 4 files) |
| Safety-lint baseline | **19 rules / 2,401 hits** (BrahmaCore 2,140, BrahmaSafety 189, brahma 69, BrahmaAppModel 3) |

- [ ] **Step 2: `PublicSurfaceTests.surfaceUnchanged`** (wip; revised in Step 0). Generate `public-surface.txt`.
- [ ] **Step 3: `ModuleGraphTests.graphIsLayered`** (wip; revised in Step 0). Every manifest edge is allowed; undeclared targets are ignored, so it passes today.
- [ ] **Step 4: Route the whole-root scopes** (Files above) through `MovedPaths.expanded`. Write `MovedPathsTests`:
  - the wip's lookup tests on a synthetic table, if not already present;
  - `noUnroutedLiteralUnderAMove`: scans `Tests/**/*.swift` and the JSON fixtures for string literals that start with `Sources/` or name a `Sources`-relative target path; each literal that equals, or lies under, a `MovedPaths.table` key, or equals a target root that has moves out of it, must sit inside a `MovedPaths.current(`/`expanded(`/`rekeyed(` call (or be a JSON key re-keyed by its loader). Empty table today, so it passes; from Task 1b on it forces the routing in the moving commit.
  - Run the full suite. Expected: green, all counts unchanged.
- [ ] **Step 4b: Write `SafetyLintRootsTests`:**
  - `coversEveryCoreTarget`: every non-test target except BrahmaApp, BrahmaAppModel, BrahmaMapKit, BrahmaKeychain and `brahma-pdf` has its `Sources/<Target>` in `SafetyLint.scanned`. BrahmaAppModel and BrahmaKeychain stay in `pathCodeAlso`.
  - `baselineKeysRenamedNotDropped`: the per-rule totals equal Task 0b's (19 rules / 2,401 hits).
  - `scopesFollowMoves`: every scope or exemption path in `SafetyLint` resolves to an existing file or directory after `MovedPaths`.

  Make `SafetyLint.scanned` computed from the manifest's targets. Run it. Expected: PASS.
- [ ] **Step 4c: Capture the CLI goldens now, before any code moves.** Write `Tests/BrahmaCoreTests/CLIOutputFreezeTests.swift` (Task 17 moves it to `BrahmaCLITests`).
  - Run the **built `brahma` binary** through `BuiltProducts`. Record stdout, stderr and the exit code of a fixed command set on a fixture `BRAHMA_HOME` (test scratch, never `~/Brahma`) with an injected environment and fake tools on `PATH`: `brahma --help`; every subcommand's `--help`; `brahma run --help`; `brahma doctor` (fake tools); `brahma status`; `brahma stop` / `resume`; `brahma inbox list` and `brahma item list` on the fixture company.
  - Store them under `Fixtures/cli-golden/`. Byte-exact; scrub only what varies per run (temp paths, pids, times), each scrub listed in the test. The only accepted later diff is Task 17's additive `engine` line in `brahma --help`.
  - `.processTier` (it spawns the binary).
- [ ] **Step 5:** `scripts/test.sh all` (one full suite at a time). **Commit:** `test(planR): SVC-1 guard rails (module graph, surface, allowlists, lint roots, moved paths, CLI goldens)`. Squash or follow up the wip commit; never leave `wip` in the branch's final history.

### Task 1b (SVC-2, first half): Pull the light cuts down (in place)

Everything stays inside `Sources/BrahmaCore`, so each commit builds trivially. Types move into `Model/` (BrahmaModel) or `Util/` (BrahmaFoundation).

**Rules:**
- A *move* cuts a whole declaration, unchanged, into a new file named after the type in the destination directory. An *inversion* moves the *referencing* member up instead, into an `extension` or free function in the higher directory.
- A moved `static` keeps a forwarding `static` at its old home, so call sites compile unchanged.
- Record every file move in `MovedPaths.table`, and every type move in the inventory.
- One commit per group. Each commit passes the full suite and `PublicSurfaceTests`.
- **Done when** `depscan.py --graph L` reports **0 upward edges** and the full suite is green. Paste the scan summary into the last commit body.

**Group 1, → BrahmaFoundation (`Util/`):**

| Declaration | From | Used by | Cut |
|---|---|---|---|
| `OwnerShellGuard.isTurnEnvironment(_:)` and the three turn-variable names (`"BRAHMA_AGENT_ID"`, `TurnContainment.markerVariable` = `"BRAHMA_TURN_MARK"` at `Turns/TurnProcess.swift`, `MCPConfig.tokenVariable` = `"BRAHMA_TURN_TOKEN"` at `Turns/ClaudeCommand.swift`) | `Safety/OwnerShellGuard.swift` | `Paths.swift` | **Partial move.** New `Util/TurnEnvironment.swift`: `package enum TurnEnvironment { static let agentVariable, markerVariable, tokenVariable; static let variables; static func isTurn(_ env:) -> Bool }`. `OwnerShellGuard.isTurnEnvironment`, `OwnerShellGuard.turnVariables`, `TurnContainment.markerVariable` and `MCPConfig.tokenVariable` become forwarders, so the values stay single-sourced. `Paths.swift` calls `TurnEnvironment.isTurn`. `OwnerShellGuard.swift` itself stays in BrahmaCore (it uses `Store.flat` and `Store.runningTurnPids`). |

**Group 2, → BrahmaModel (`Model/`):**

| Type | From | Used by | Cut |
|---|---|---|---|
| `MergeSettings`, `MergeStrategy` | `Merge/Merge.swift` | `Model/Company.swift` | move |
| `AutonomyPreset` | `Work/Autonomy.swift` | `Model/Company.swift` | move |
| `LandingMode` | `PR/LandingMode.swift` | `Model/Company.swift` | move (`LandingSwitch` stays in `PR/`) |
| `UltraCaps` | `Modes/Ultra.swift` | `Model/Company.swift` | move; `UltraCaps.of(_ tier: PlanTier)` needs `PlanTier` (next row) |
| `PlanTier` | `Engine/CompanyClock.swift` | `UltraCaps.of`, Billing, Modes, Work | move (a `String` enum, `Codable`/`CaseIterable`). `PlanTierEffective` stays |
| `TurnTokenFormat` | `Turns/TurnTokenFormat.swift` | `Model/Gateway/GatewayToken.swift` | move the file |
| `PackCatalog` | `Org/IndustryPack.swift` | `Model/Agent.swift` (`roleWeight`) | **invert**: move the free function `roleWeight(_:)` to `Org/RoleWeight.swift` |
| `JSONValue` (with the extensions in its file) | `MCP/JSONValue.swift` | many Core files; Task 14's `Envelope` | move the file to `Model/JSONValue.swift` (not a light-graph edge today; the client needs it) |

False positives (no cut): `Milestone` is shadowed by `Sprint.Milestone`, `RoutedTarget` by `TurnGrant.RoutedTarget`.

**Not moved under rev 4** (they served graph B's Git/AgentTools/Engine layers): `StoppedByOwner`, `ToolError`, `CompanyTools.highRiskTools`, `ExtensionLimits`, `RepoImportError`, all of Group 3 (`SafeGit`, `WorktreeStatusSubject`, `SourceTreeGuard`, `RepoImport`) and all of Group 4 (`CollabToolBudget`, `ModelProbeGate`, `TurnEnd`, `SandboxEnvironment`/`SandboxRefusal`/`ClaudeTmp`, `CanaryShape`, `SandboxBaselines`, `gateArchives`, `CheckBaseline`, `withheldCheckTail`, `performCheck`, `Dev/`, `DevHosts.tokenSecret`).

- [ ] **Step 1:** Re-run `depscan.py --graph L` on the current tree. Expected: the 8 edges above (or the delta, recorded). Stop and report if it exceeds 12.
- [ ] **Step 2:** Groups 1 and 2, one commit each, the suite green after each. Route any test literal `MovedPathsTests` flags.
- [ ] **Step 3:** `depscan.py --graph L` reports **0**. Run `PublicSurfaceTests`, `CLIOutputFreezeTests` and the full suite. Expected: green; the surface is unchanged (forwarders keep the names).

### Task 2 (SVC-2, second half): BrahmaFoundation and BrahmaModel

**Files:**
- Modify: `Package.swift`. Add `BrahmaFoundation` (→ BrahmaSafety) and `BrahmaModel` (→ BrahmaFoundation, BrahmaSafety, GRDB). `BrahmaCore` depends on both.
- Move:
  - → `Sources/BrahmaFoundation/`: `Util/{Blocking,EngineGitGuard,OwnerKey,StableHash,TurnEnvironment}.swift`, `Platform/Quarantine.swift`, `Paths.swift`, `TerminalText.swift`, and `OrchestratorLock.swift` renamed to `EngineLock.swift` (`public typealias OrchestratorLock = EngineLock`; `OrchestratorLockError` kept).
  - → `Sources/BrahmaModel/`: `Model/**`, including Group 2's files.
- Modify: `Sources/BrahmaCore/Exports.swift`: add `@_exported import BrahmaFoundation` and `@_exported import BrahmaModel`, keep `@_exported import BrahmaSafety`.

**Interfaces:**
- `EngineLock.acquire(paths:engine:)`, `acquireForEngine(paths:retryAfter:)`, `holder(paths:)` and `holderStart(paths:)` keep today's behaviour.
- **Public surface.** The rename shows as `class EngineLock` plus `typealias OrchestratorLock` in `public-surface.txt`. That is the one accepted surface diff of SVC-2; regenerate the golden and quote the diff in the commit body. Every other line is unchanged.

- [ ] **Step 0:** Write `scripts/add-testable-import.sh <Target>` (see "Test wiring").
- [ ] **Step 1:** `git mv` the files. Fix imports; `internal` → `package` only where a source target needs it. Fill in `MovedPaths.table`; route the file literals `MovedPathsTests` flags (about 10 today) and re-key `safety-lint-baseline.json` through `MovedPaths`.
- [ ] **Step 1b: Test wiring** (above): dependencies, `add-testable-import.sh BrahmaFoundation` and `… BrahmaModel` over the 526 files. `swift build --build-tests`.
- [ ] **Step 2:** Run `ModuleGraphTests`, `PublicSurfaceTests`, `GuardAllowlistTests`, `SafetyLintRootsTests`, `MovedPathsTests`, `CLIOutputFreezeTests`, then the full suite. Expected: green, the same test count, lint totals unchanged.
- [ ] **Step 3: Commit:** `refactor(core): extract BrahmaFoundation and BrahmaModel targets`.

### Task 3 (SVC-2, last step): Verify the BrahmaSafety boundary

- [ ] **Step 1:** `ModuleGraphTests.kernelBoundary`: `BrahmaSafety` → `CSandboxCheck` only; `brahma-helper` → `BrahmaSafety` only (`KernelBoundaryTests.helperDependsOnlyOnKernel` already covers the helper); no target below BrahmaCore depends on BrahmaCore. S's no-GRDB/no-Store test stays in `BrahmaSafetyTests`.
- [ ] **Step 2:** Record in the inventory that the 17 `Safety/` files S left in BrahmaCore **stay in BrahmaCore** under rev 4 (only `TurnEnvironment`'s values moved down, Group 1).
- [ ] **Step 3:** Run `ModuleGraphTests` and the full suite. **Commit** (may fold into Task 2's commit).

### Tasks 4, 5, 6, 7, 8 — CUT (rev 4)

Store target, BrahmaGit + GitWorkspace split, BrahmaDomain/AgentTools/Engine targets, `CompanyScope`, `AskService`: cut by C3 (cons §2.3). The briefs are in rev 3.2 (`307bb0ca`) if a later plan revives one.

### Task 9 (SVC-3): `TaskRegistry`, `setServiceHold`, and the shutdown fix

No `TickParticipant` and no change to `schedule(now:)`'s order (C3; cons SVC-3).

**Files:**
- Create: `Sources/BrahmaCore/Engine/TaskRegistry.swift`, `Tests/BrahmaCoreTests/{TaskRegistryTests,ServiceHoldTests}.swift`
- Modify: `Sources/BrahmaCore/Orchestrator.swift` (the 16 slots, `shutdown(bound:)` at `:701`, the `held` computation at `:767`), `Tests/BrahmaCoreTests/EngineShutdownTests.swift`

**Interfaces:**
- `final class TaskRegistry` (internal; owned by the actor, never captured off it; not `Sendable`):
  - `insert(_:owner:key:)`, `remove(owner:key:)`, `count(owner:)`, `var isIdle: Bool`, `func all() -> [Task<Void, Never>]`, `var awakeWork: Int`, `func cancelAndAwaitForShutdown() async`.
  - **Slot sets (pinned):** `isIdle` covers the **16** slots: 9 dictionaries (`tasks`, `healthTasks`, `gitTasks`, `checkTasks`, `mergeTasks`, `timerTasks`, `conciergeTasks`, `smokeTasks`, `releaseTasks`) and 7 singles (`secretsTask`, `gateTask`, `mirrorTask`, `taintRetryTask`, `pushTask`, `stopObserverTask`, `previewTask`). The **shutdown set** is all 16 plus `requestPump`. `requestPump` and `walShipper` stay **outside** `isIdle`.
  - `resumeIdleWaitersIfIdle` hangs off the registry (today's `didSet`s), and `runForever`'s tail uses `registry.all()`. (**Dropped in the SVC-3 review:** the tail is `shutdown`. It cancels the shutdown set and, once the shutdown has begun, the registry refuses new tasks and hands them to the shutdown to await (`isShuttingDown`, `takeLateSpawns`). Nothing reads `all()`.)
- **CONTROLLER RULING (rev 3, kept): fix, don't pin.** Today `shutdown(bound:)` leaves `gateTask` and `taintRetryTask` running. R's `shutdown` cancels **and awaits** both before it returns, and so before the host closes the Store. Both run `blocking.run` work that cancellation cannot interrupt, so the await is bounded by the existing shutdown bound, and today's past-bound kill still applies after it. Its own commit: `fix(engine): shutdown awaits the gate and taint-retry passes`.
- **`package func setServiceHold(_ reason: String?)`** on `Orchestrator` (moved here from rev 3's Task 16). It sets an actor-isolated `serviceHold: String?`, which the tick ORs into `held`: `held = stopped != nil || engineHold() != nil || secretsHeld || secretsPending || serviceHold != nil`. While set, admission, dispatch, and new checks, merges, previews, smokes and releases (all `held`-parameterised) start nothing; running work finishes. Nil by default, so the tick is unchanged without a service.
- **`package func drainableWork() -> Int`**: the registry's count of turn, check, merge and release tasks (`tasks`, `checkTasks`, `mergeTasks`, `releaseTasks`). The service's upgrade drain (Task 16) waits on it.
- Concurrency: no new `@unchecked Sendable`, no `nonisolated(unsafe)`; the Swift 6 language-mode build stays clean.

- [ ] **Step 1: `TaskRegistryTests.slotSetsPinned`**: exactly the `isIdle` set, the shutdown set (16 + `requestPump`) and the outside-idle set.
- [ ] **Step 1b: `EngineShutdownTests.gateAndTaintRetryAwaitedBeforeStoreClose`**: start a gate pass and a taint retry whose blocking bodies wait on a test gate; call `shutdown(bound:)`, then release the gate; `shutdown` returned only after both bodies finished, and a Store-close probe after `shutdown` sees no running pass. Also `pastBoundStillKills`. Expected: the first FAILS today.
- [ ] **Step 1c: `ServiceHoldTests`**: `holdStopsNewWork` (a ready agent is not dispatched; no new check, merge, preview, smoke or release starts), `runningWorkFinishesUnderHold`, `clearingResumes`, `drainableWorkCountsTurnsChecksMergesReleases`.
- [ ] **Step 2:** Replace the 16 slots with `TaskRegistry`; add `setServiceHold` and `drainableWork`. Run `OrchestratorTests`, `TaskRegistryTests`, `ServiceHoldTests`. Commit: `refactor(engine): one TaskRegistry for the engine's task slots; service hold`.
- [ ] **Step 2b:** Apply the ruled shutdown fix in its own commit. Expected: `EngineShutdownTests` passes.
- [ ] **Step 3:** Full suite. Expected: green; every existing Orchestrator test unchanged.

### Tasks 10, 11, 12, 13 — CUT (rev 4)

Tick participants 1–28, `TurnLauncher`, the test-target split and the optional splits: cut by C3. `Orchestrator.swift` keeps its size (2,896 lines on 3003ecf8). Briefs in rev 3.2 (`307bb0ca`).

### Task 14 (SVC-4): `BrahmaEngineClient`: wire protocol and client, and kernel `LocalSocket`

**Gate:** owner spike 2 recorded (done).

**Files:**
- Create: `Sources/BrahmaEngineClient/{Wire/Envelope.swift,Wire/Messages.swift,Wire/Framing.swift,EngineClient.swift,SyncEngineClient.swift,EngineStatusReport.swift,ServiceState.swift,InstallerStatus.swift,BuildStamp.swift,OwnerProof.swift}`
- Create the **`BrahmaServiceTests`** test target (→ BrahmaTestSupport, BrahmaEngineClient; BrahmaService from Task 15) with its `TestScratch.swift` twin, `TestSupport.swift` and `WireTests.swift`; add the twin to `TempHygieneTests.scratchSupportTwinsAreIdentical`.
- Create (**kernel**, security-reviewed on Opus at high effort): `Sources/BrahmaSafety/Net/LocalSocket.swift` and `Tests/BrahmaSafetyTests/LocalSocketTests.swift`
- Modify: `Package.swift` (`BrahmaEngineClient` → BrahmaSafety, BrahmaFoundation, BrahmaModel; the test target)
- Modify: `scripts/make-app.sh`. **`BuildInfo` is generated into a gitignored path (ruling 22).** The tracked `Sources/brahma/BuildInfo.swift` and `Sources/BrahmaApp/BuildInfo.swift` say `#if !BRAHMA_STAMPED` `static let stamp = "dev"` `#endif`. `make-app.sh` writes the gitignored `BuildInfo+Stamp.swift` next to each (`#if BRAHMA_STAMPED` `static let stamp = "<git describe --always --dirty>"` `#endif`) and builds with `-Xswiftc -DBRAHMA_STAMPED`; a plain `swift build` keeps `"dev"`, and no build rewrites a tracked file. Every stamped rebuild is a new stamp, so the app's next connect is a `buildMismatch` that drains the live engine (documented in the README, Task 20). Two plain builds both say `"dev"` and **never** report `buildMismatch`: only the protocol version (`protocolMismatch`) separates them, so a developer who changes the wire without bumping `protocol` gets no warning; the README says to use `make-app.sh` (stamped) whenever an app and a service of different builds meet. The helper goes into the bundle by temp file + `rename` (ruling 9). (REL folds `render-plist.sh`/`sign.sh` into `make-app.sh` after this, cons §9.)

**Interfaces:**
- `public struct Envelope: Codable, Sendable { public var v: Int; public var id: UInt64; public var kind: Kind; public var type: String; public var body: JSONValue }`, `Kind` = `request`, `response`, `event`. **`JSONValue` is the one Task 1b moved to BrahmaModel; no second copy.**
- `public enum Framing { static let maxFrame = 1 << 20; static func encode(_ e: Envelope) throws -> Data; static func decode(from: inout Data) throws -> Envelope? }`; throws `.oversize`, `.malformed`.
- Requests: `Hello(protocol: Int, role: ClientRole, build: BuildStamp?, pid: Int32)` (`ClientRole`: `app`, `cli`, `suspender`), `Welcome(protocol: Int, build: BuildStamp, schemaVersion: String, engineId: String, state: ServiceState, nonce: Data)`, `StatusRequest`, `Subscribe(streams: Set<Stream>)`, `Nudge`, `Recheck`, `LoadSecrets(interactive: Bool)`, `Suspend(reason: String, holderPid: Int32)`, `Resume`, `Shutdown(mode: ShutdownMode)`, `RestartForUpgrade`, **`HoldForUpgrade(leaseSeconds: Int)`** and **`ReleaseHold`** (both answered with `HoldStatus(held: Bool, leaseRemainingSeconds: Int, runningByCompany: [String: Int])`; served from Task 16, R-R2). Errors: `ownerProofRequired`, `buildMismatch(engine:client:)`, `protocolMismatch`, `refused(String)`.
- `public enum ServiceState: Codable, Equatable, Sendable { case starting, doctoring, recovering, running, suspended(reason: String), waitingForLock(pid: Int32?), draining, stopping, stopped, failed(String), crashLoop }`. `waitingForLock` (ruling 13) is shown as "waiting for engine lock (pid N)": another process holds `EngineLock`, and the service retries on an awake-time backoff (1 s doubling to 30 s); it is not an unclean start and never leads to `crashLoop`.
- `public struct EngineStatusReport: Codable, Equatable { state, pid, build, startedAt, lastTickAt, runningByCompany: [String: Int], holds: [HoldLine], secretsHeldNames: [String], canary: CanaryLine?, doctor: DoctorLine?, installer: InstallerStatus }`. `HoldLine`, `CanaryLine`, `DoctorLine` are plain value types declared here (the service maps BrahmaCore's reports into them).
- `public enum InstallerStatus: Codable, Sendable { notInstalled, installed, loaded, disabledByUser, unmanaged }`
- `public struct BuildStamp: Codable, Equatable, Sendable { public let version: String; public let build: String }`. **No `current`**: each executable builds its own from its generated `BuildInfo.swift` and passes it in (`EngineClient(paths:role:build:)`, `EngineService(paths:config:deps:build:)`). The service and the CLI are the same `brahma` executable; the app passes the stamp of its embedded helper (`make-app.sh` writes the same `git describe` value into both files).
- `public enum OwnerProof { static func make(key: Data, nonce: Data, type: String, id: UInt64, body: Data) -> Data; static func verify(...) -> Bool }`: HMAC-SHA256 on S's `SHA256`, no CryptoKit (ruling 19). The proof is `HMAC(key, nonce ‖ type ‖ id ‖ SHA256(body))` (each field length-prefixed). The nonce is ≥ 16 bytes (32 sent) from the system CSPRNG (`SystemRandomNumberGenerator`, as `GatewayToken`; Swift's Darwin module does not export `getentropy`), one per connection, sent in `Welcome`. Request ids are strictly increasing per connection, so a repeated or lower id is refused. `verify` compares in constant time. Proofs are never logged. The client checks the server's peer uid (`== getuid()`) and pid (`== the pid in service.lock`) **at connect**, inside the kernel (`LocalSocket.connect(runDir:name:expectedServerPid:)`, SVC-4 security review): the pid means "who did I/O last" on macOS, so it is read once, before any I/O, and never re-read; every request on such a connection, proved or not, goes to the recorded service. `service.lock`'s record is EngineClient's `ServiceLockRecord` (JSON `{pid, startTime}`), which Task 15 writes.
- **Request policy table (ruling 12).** `RequestPolicy.table` in `BrahmaEngineClient` (one row per request type; the service enforces it, `ServiceAuthTests.everyRequestHasPolicyRow` pins that every request type has exactly one row):

| Request | Owner proof | Under `buildMismatch` | In `crashLoop` / `failed` / `waitingForLock` | While `suspended` | Roles |
|---|---|---|---|---|---|
| `Hello` | no | answered (`Welcome` carries the engine stamp) | yes | yes | all |
| `StatusRequest`, `Subscribe(state)` | no | yes | yes | yes | all |
| `Subscribe(log)` | **yes** | no | yes | yes | app, cli |
| `Nudge` | no; **rate-limited** (one pending tick; at most 4 per second per connection, the rest dropped) | no | ignored | ignored | app, cli |
| `Recheck` | yes | no | yes (the only way out of `crashLoop`) | refused (`refused("engine suspended (pid N)")`) | app, cli |
| `LoadSecrets(interactive:)` | **yes** | no | no | no | app |
| `Suspend`, `Resume` | yes | not compared (`.suspender` sends no stamp) | acknowledged at once (no engine running) | `Suspend` stacks; `Resume` only from the same `holderPid` | suspender |
| `Shutdown` | yes | yes | yes | yes | app, cli |
| `RestartForUpgrade` | yes | yes | yes | **deferred** until the last `Resume` (answered `accepted(deferredUntilResume: true)`) | app, cli |
| `HoldForUpgrade`, `ReleaseHold` | yes | yes | yes | a new `HoldForUpgrade` **refused**, a renewal accepted; `ReleaseHold` yes | app, cli (SVC-9 fix-check) |
- **`public enum LocalSocket`** (BrahmaSafety): `listen(runDir: String, name: String) throws(LocalSocketError) -> Int32` and `connect(runDir: String, name: String) throws(LocalSocketError) -> Int32`:
  - opens `runDir` with `O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC` and requires that descriptor to be owned by `getuid()` with mode 0700;
  - builds the **absolute** path `runDir + "/" + name` and refuses it with `.pathTooLong(bytes:)` (text names `BRAHMA_HOME` as the fix) if its UTF-8 length is **over 103 bytes**. No `bindat`/`connectat` (absent on macOS); no `fchdir` trick (process-wide);
  - `listen` unlinks a stale entry only if `fstatat(dirfd, name, AT_SYMLINK_NOFOLLOW)` reports a socket owned by us, with `unlinkat(dirfd, …)`; binds by absolute path; **re-checks with `fstatat` on the directory descriptor** (a socket owned by us, or close and refuse); then **`fchmodat(dirfd, name, 0600, AT_SYMLINK_NOFOLLOW)`** (not `fchmod` on the socket fd, which does not set the bound path's mode on macOS); `listen(16)`. Sockets are created `SOCK_CLOEXEC`-equivalent (`FD_CLOEXEC` set immediately);
  - `connect` re-checks the entry the same way before connecting;
  - every failure is a typed refusal; no `try?`; no lint baseline entry.
- `public actor EngineClient { init(paths: BrahmaPaths, role: ClientRole, build: BuildStamp?); func connect() async throws -> Welcome; func status() async throws -> EngineStatusReport; func events(_ streams: Set<Stream>) -> AsyncThrowingStream<ServiceEvent, Error>; func send<R: OwnerRequest>(_ r: R, ownerKey: Data) async throws -> R.Response; func nudge() async }`. Reconnects with the Global Constraint backoff.

- [ ] **Step 0: `LocalSocketTests`:** `refusesSymlinkedRunDir`, `refusesGroupReadableRunDir`, `socketIs0600`, `staleNonSocketNotUnlinked`, `connectRoundTrip`, `pathOf103BytesWorks`, `pathOf104BytesRefusedNamingBrahmaHome`, `swappedEntryAfterBindRefused` (a test hook swaps the entry between bind and re-check), `descriptorsAreCloseOnExec`. `.processTier` where they bind.
- [ ] **Step 1: `WireTests`:** `roundTripEveryMessage` (including `HoldForUpgrade`, `ReleaseHold`, `HoldStatus`), `oversizeFrameRejected` (1 MiB + 1), `malformedJSONRejected`, `partialFrameWaits`, `hmacKnownVector` (RFC 4231 test case 2), `proofBindsTypeAndId`, `proofBindsBodyDigest`, `shortNonceRefused`, `verifyIsConstantTime` (no early return on the first differing byte, by inspection of the comparison helper), `everyRequestHasPolicyRow`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. `EngineClient`'s socket I/O uses `LocalSocket.connect` on a dedicated thread with blocking reads, bridged into AsyncStream.
- [ ] **Step 4:** Run the tests, `SafetyLintTests`, `SafetyLintRootsTests` (EngineClient is now scanned), `KernelBoundaryTests`, `ModuleGraphTests`. Expected: PASS, baseline unchanged.
- **The other source guards cover the new targets (SVC-1 review, item 6; decided: yes for all).** In the commit that creates `Sources/BrahmaEngineClient` (here) and `Sources/BrahmaService` (Task 15), `NoKeychainTests` (`roots`), `ToolOutputTests` (its scanned roots), `OwnerClientRoleTests.guardedApis` and `DisplayLintTests` (`coreStringNames`) add the new root, each in the same commit, so no core target falls outside them.
- [ ] **Step 5:** Security review (Opus, high) of `LocalSocket.swift`. **Commit** (kernel file in its own commit).

### Task 15 (SVC-5): `BrahmaService`: host, locks, IPC server, auth, crash loop, logs

**Files:**
- Create: `Sources/BrahmaService/{EngineService,ServiceStateMachine,ServiceLocks,IPCServer,PeerAuth,CrashLoopGuard,ServiceLog,ToolEnvironment}.swift`
- Move:
  - **ToolLocator, pure parts only (ruling 15).** `ToolLocator.claude(environment:…)`, `parseMarkedPath`, `mergePath` and `mcpHelper` move into `Sources/BrahmaService/ToolEnvironment.swift` (cut and paste; `MovedPaths` gets no row because the file does not move). **`claude(environment:isExecutable:)` and `mcpHelper(appBundle:executable:isExecutable:)` lose their default `{ FileManager.default.isExecutableFile(atPath: $0) }`** (`ToolLocator.swift:7, :21`, two `fileAPI` hits in a scanned core target): the app passes its own closure, and the service resolves through `ToolPaths` (which checks executability itself). Measure the moved text with `SafetyLintTests` before committing. `loginShellPath` (a `Process` and a temp file) and `installEngineTools` (the one `pathRemove` hit) stay in `Sources/BrahmaAppModel/Engine/ToolLocator.swift`, where only the path rules apply. If the service needs either, it is first ported to S's `Spawn` with `ToolPaths` and to `EngineFiles`. **Lint delta: 0**: once the defaults are dropped, the moved functions have no hit under any core rule, and the `pathRemove` key and its `pathRemoveAllowed` entry stay where they are.
  - `EngineSetup.resolveTools` from **`Sources/BrahmaApp/AppDelegate.swift:18`** → `ToolEnvironment.swift` (executable code cannot be imported). AppDelegate calls the moved function (`BrahmaApp → BrahmaService`).
- Modify: `Package.swift` (`BrahmaService` → BrahmaCore, BrahmaEngineClient; `BrahmaServiceTests` gains BrahmaService, BrahmaCore; `BrahmaApp`, `BrahmaAppModel`, `brahma` gain BrahmaService/BrahmaEngineClient as they start using them), `DataHomeGuard.lockDown` (adds `paths.logsDir`), `BrahmaPaths` (`logsDir`, `serviceSocket`, `serviceLock`, `serviceStarts`; now in BrahmaFoundation)
- Test: `Tests/BrahmaServiceTests/{ServiceLifecycleTests,ServiceLockTests,ServiceAuthTests,CrashLoopGuardTests,ServiceLogTests,ToolEnvironmentTests}.swift`

**Interfaces:**
- `public final class EngineService { public init(paths: BrahmaPaths, config: EngineServiceConfig, deps: EngineServiceDeps, build: BuildStamp); public func run() async -> Int32; public var state: ServiceState { get async } }`
- `EngineServiceDeps { makeOrchestrator: (Store, EngineTools) -> Orchestrator; openStore: (BrahmaPaths) throws -> Store /* migrations: .apply */; doctor: (String) async -> DoctorReport; vault: any SecretVault; ownerKeyStore: any OwnerKeyStore; clock: @Sendable () -> Date; awake: AwakeClock; peer: PeerInspecting }`
- **Home (ruling 23).** `engine serve` builds its paths with `BrahmaPaths.forOwnerCommand(environment:)`, as every owner command does (canonical workspaces via `ownerCanonical`). The LaunchAgent label's hash is taken over the canonical home (`BrahmaPaths.ownerCanonical(home)`), so two spellings of one home are one label.
- **Peer auth with the Store closed (ruling 21).** In `suspended`, `failed`, `waitingForLock` and `crashLoop`, the turn-leader check reads `Store.recordedTurnLeaders(paths:)` (as `OwnerMCPCommand` does), never the open Store. If that read fails, every request that needs a proof is refused (fail closed); `StatusRequest` still answers.
- **Off the actor (ruling 14).** `LoadSecrets(interactive:)` (which may sit behind a Keychain dialog) and `Recheck` (the doctor) run as tasks off the service actor and post their result back, so `StatusRequest` keeps answering while a dialog is up. `Doctor.engineRunning`, run inside the service, short-circuits in-process (the process holding `EngineLock` answers true without a socket round trip).
- **`service.lock` (ruling 16)** records the pid and the process start time, as `EngineLock` does today. `engine kill` (Task 17) signals only after it checks that the `flock` is held (a non-blocking `flock` fails), that the start time matches the live process and that `proc_pidpath` names `brahma`; otherwise it prints that there is nothing to kill.
- `public protocol PeerInspecting { func uid(fd: Int32) -> uid_t?; func pid(fd: Int32) -> pid_t? }`
- **Peer identity (SVC-4 security review).** On macOS `LOCAL_PEERPID`/`LOCAL_PEERTOKEN` follow the last process that did I/O on the peer's socket (a forked child changes them; a dead pid persists; the token is EINVAL after exit); only the uid is fixed at connect. So the service reads the client's identity **once, at `Hello`**, as `LOCAL_PEERTOKEN` (an audit token with the pid version), and keys a suspend (and the turn-leader check) by that token: `holderPid` must equal the token's pid then, and the holder's exit is watched with `kevent(NOTE_EXIT)` on that pid (registration failing with `ESRCH` = the holder is already gone: resume). Nothing trusts a later re-read of the peer pid. The accept loop retries `EINTR` and `ECONNABORTED` and uses `LocalSocket.accept`. **SVC-5 security re-check (2026-12-16):** right after the token read the service records that pid's start time (`ProcessTable`; on Linux from `/proc/<pid>/stat`, where the pid version is 0) and snapshots its ancestry; every later request on the connection is refused once that pid's start time differs (fork-and-exit, reuse, reparenting), and the turn-leader check reads both the `Hello` snapshot and today's chain. The `holderPid` watch arms `kqueue NOTE_EXIT` first, then confirms the pid's start time still matches the `Hello`'s (`ESRCH` at registration, or a different start, = the holder is gone). Limits (SVC-5 review): a connection with no `Hello` in 5 s is closed; at most 32 connections and 8 requests in flight per connection; "request refused" log lines are rate-limited with a count.
- **Absolute `claude` (spike 2, ruling 23).** `ToolEnvironment` resolves `claude` (and the other tools) to absolute paths through `ToolPaths` at **each** service start; the LaunchAgent never relies on `PATH`. Precedence: `BRAHMA_CLAUDE` from the plist (the path pinned at install) if it is an executable file; else `ToolPaths` resolution; else a doctor failure naming both (not a crash loop). At install, an owner-set `BRAHMA_CLAUDE` in the installer's environment is written as is; otherwise the installer writes the path it resolved (the app's login-shell `PATH` merge).
- `public struct CrashLoopGuard { static func record(start: Date, at: URL) throws; static func markClean(at: URL) throws; static func isLooping(at: URL, now: Date) -> Bool; static func reset(at: URL) throws }`.
  - **What counts.** `record` appends an *unclean* start entry when `run()` begins. `markClean` rewrites it as clean on every orderly exit: 0 (`shutdown`, SIGTERM, a second-serve exit) and **75 (upgrade)**. `isLooping` counts only unclean entries younger than 600 s by the injected clock.
  - **What clears `crashLoop`.** In `crashLoop` the process stays up with IPC serving `status` only. It ends only by (1) an owner-proved `Recheck` (`brahma engine restart`/`start`, or the app's "Start engine"): `CrashLoopGuard.reset`, then the normal path from the doctor on; or (2) `brahma engine stop`/`uninstall`, which ends the process with `markClean`. Time alone and an app relaunch do not clear it.
  - **Pre-run refusals are not crashes (ruling 7).** A refusal found before the engine starts (the data home is a source tree, the socket path is over 103 bytes, the owner-shell check fails, or the database refuses to migrate) is recorded by no `CrashLoopGuard.record` and causes no respawn churn. When IPC can come up (the socket path is valid and the home is not a source tree), the service stays up in `failed(…)` and serves `status` (it ends like `crashLoop`: `Recheck`, `stop` or `uninstall`). Otherwise it writes the refusal to stderr (and to the log if `<home>/logs` already exists) and exits 0, which `KeepAlive {SuccessfulExit false}` does not restart.
- `ServiceLog.open(paths:) throws -> FileHandle` rotates per the Global Constraint; old files go through `BoundedRemoval`.
- All service files (lock, starts file, log, socket) are opened through S's `Place`/`EngineFiles` rooted at the data home, or through `LocalSocket`; `flock` on the returned descriptor; every descriptor `O_CLOEXEC`. The `SafetyLintTests` baseline is unchanged. **`service.lock`'s record is written in place through the locked descriptor** (`ftruncate` + `pwrite`, as `EngineLock.swift` writes its pid), with `ProcessTable.entry(getpid()).start` as `startTime`; never `replaceFile` or a rename, whose new inode nobody locks, so every client's `ServiceLockRecord.live` would refuse it for good (SVC-4 fix-check). Test: `ServiceLockTests.lockRecordWrittenInPlace`.

- [ ] **Step 1: Write the tests** (in-process service on a temp home under the scratch's short home root; `StubRunner` copied into `BrahmaServiceTests/TestSupport.swift`; an injected passing doctor):
  - `ServiceLifecycleTests.reachesRunningAndTicks`, `doctorFailureReportsFailedThenRecheckRecovers`, `shutdownNowInterruptsLikeQuit` (rows match the `BRAHMA_ENGINE_MODE=embedded` `EngineHost.stop` fixture), `sigtermTakesShutdownPath`, `requestPumpStartsAndStops`, `longHomeRefusedClearly` (104-byte socket path → exit 0, the refusal names `BRAHMA_HOME`, no starts entry, no crash loop), `sourceTreeHomeRefusedNoRespawn` (a home inside a source tree → exit 0, nothing created under it, no starts entry), `migrationRefusalStaysUpFailed`, `serviceTakesEngineLockBeforeMigrating` (with `EngineLock` held elsewhere, a pending migration is not applied and the state is `waitingForLock`), `lockHeldElsewhereWaitsNotCrashLoop`, `statusAnswersWhileKeychainDialogUp` (a vault stub that blocks until released).
  - `ServiceLockTests.secondServeExitsZero`, `staleSocketReplacedOnlyUnderLock`, `lockRecordsPidAndStart`.
  - `ServiceAuthTests.mutationWithoutProofRefused`, `peerUnderTurnLeaderRefused`, `peerUnderTurnLeaderRefusedWhileStoreClosed`, `wrongUidRefused`, `statusNeedsNoProof`, `replayedIdRefused`, `loadSecretsNeedsProof`, `logSubscribeNeedsProof`, `nudgeIsRateLimited`, `policyTableEnforced` (every row × state, table-driven), `clientRefusesForeignServer`.
  - `CrashLoopGuardTests.fiveUncleanStartsInTenMinutesLoop`, `cleanExitsDoNotCount`, `oldStartsExpire`, `upgradeExit75IsClean`, `recheckResetsCrashLoop`.
  - `ServiceLogTests.rotatesOver20MBKeeps3`.
  - `ToolEnvironmentTests.claudeResolvedToAbsolutePath`, `missingClaudeIsDoctorFailure`, `pinnedClaudeReResolvedWhenMissing`, `brahmaClaudePrecedence`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** `run()` order: (0) **refuse a source-tree data home before creating anything** (`SourceTreeGuard.refusal(root:what:variable:)`, as `AppDelegate.swift:91` and `CLISupport.swift:34`), then the 103-byte socket check (ruling 7); (1) take `service.lock` (busy → exit 0 with a message); (2) `CrashLoopGuard.record`, then the crash-loop check; (3) resolve the tool environment; (4) run the doctor; (5) take `EngineLock` (`acquireForEngine`; held elsewhere → `waitingForLock`, retried); (6) open the Store (`migrations: .apply`; **only under the lock**, ruling 8); (7) build the Orchestrator and `start()`; (8) `runForever`. The IPC server accepts on a thread and handles requests on a service actor; a nudge calls `orchestrator.tick()`, coalesced to one pending tick. Auth order follows spec §6.4.4 items 1–5.
- [ ] **Step 4:** Run the service tests and the full suite. Expected: PASS.
- [ ] **Step 5: Commit.**

### Task 16 (SVC-6): Suspend/resume, upgrade drain, upgrade hold, schema mapping, kill switch

**Files:**
- Create: `Sources/BrahmaEngineClient/EngineSuspension.swift` (client side, synchronous), `Sources/BrahmaService/{Suspension,UpgradeDrain,UpgradeHold}.swift` (server side), `Tests/BrahmaServiceTests/{ServiceSuspendTests,ServiceUpgradeTests,UpgradeHoldTests,ServiceKillSwitchTests}.swift`, and a committed **pre-DB-1 fixture** database for the upgrade test (DB1-carry; `Tests/BrahmaServiceTests/Fixtures/`, or built by a script recorded in the test, whichever the review prefers)
- Modify: `Package.swift` (**`BrahmaCore` gains a dependency on `BrahmaEngineClient`**; already allowed by `module-graph.json`)
- Modify: `Sources/BrahmaFoundation/EngineLock.swift` (DB1-carry ride: `holder(paths:)` returns a pid only if `proc_pidpath` names a `brahma` executable **or, while the embedded engine exists (until Task 19), the app's main executable**, compared case-insensitively (this disk is case-insensitive); else nil, so `brahma stop` never signals a recycled pid; off Darwin it keeps today's behaviour). **P1-minor `O_CLOEXEC` is already done** on 3003ecf8 (`OrchestratorLock.swift:24, :65`): pin test only (ruling 17).
- Modify the **10 lock sites** (inv (e), line numbers on 3003ecf8):

| # | Site | Kind | Action |
|---|---|---|---|
| 1 | `Sources/BrahmaCore/Backup/Restore.swift:447` `restore` | holding | wrap in `EngineSuspension.withEngineSuspended` |
| 2 | `Sources/BrahmaCore/Backup/Restore.swift:282` `planRestore` | **probe** | `EngineSuspension.engineRunning(paths:)`: asks the service's `status`; with no service it does today's take-and-drop. **Never suspends.** |
| 3 | `Sources/BrahmaCore/Release/DevReleaseScenario.swift:44` | holding | wrap |
| 4 | `Sources/BrahmaCore/Hosting/ProviderProbe.swift:111` | holding | wrap |
| 5 | `Sources/BrahmaCore/Store/Store+Taint.swift:743` `LabProvenance.engineLock` returns a lock token that its **three callers hold** for their critical section: `clearCompanyMark` (`:715`, lock at `:721`), `clearMachineMark` (`:730`, lock at `:733`) and `RepoImport.trust` (`Sources/BrahmaCore/Org/RepoImport.swift:324`) | holding | **wrap each of the three callers**: each body from `engineLock` to its end becomes `try EngineSuspension.withEngineSuspended(paths:reason:ownerKey:) { lock in … }`, using the lock it is handed (ruling 10). `engineLock` is no longer called by them (wrapping it alone would resume the engine before the caller's work); its `ClearRefused` message is what a busy lock maps to in these callers |
| 6 | `Sources/BrahmaCore/Merge/DevMergeScenario.swift:44` | holding | wrap |
| 7 | `Sources/BrahmaCore/Engine/Doctor.swift:651` `engineRunning` | **probe** | `EngineSuspension.engineRunning(paths:)`; inside the service it short-circuits in-process (ruling 14: the process holding `EngineLock` answers true with no socket round trip, so a doctor run by the service never asks itself) |
| 8 | `Sources/brahma/WorkspacesCommand.swift:33` (`workspaces repair-paths --yes`) | holding | wrap |
| 9 | `Sources/brahma/RunCommand.swift:47` | engine | becomes `EngineRunCommand` (Task 17) |
| 10 | `Sources/BrahmaAppModel/Engine/EngineHost.swift:144` | engine | deleted with `EngineHost` (Task 19) |

  Readers that must keep working while launchd's service holds the lock: `Sources/BrahmaCore/Safety/EmergencyStop.swift:258` (`holder` → SIGTERM), `Sources/brahma/MeasureCommand.swift:73, :85`, `Sources/BrahmaCore/Measure/Soak.swift` (`holderStart`).
- Modify: `StopCommand.swift` adds a best-effort `nudge` after its existing work: **bounded** (connect timeout ≈ 0.5 s, send-only, no reply awaited, ruling 18). Its **output is unchanged**.
- **What `brahma stop` does to the service (ruling 17, corrected).** With the database open, `stop` writes the stop row and signals the recorded process groups, as today; it does **not** signal the service, which stays up and holds (the nudge only makes it notice sooner). Only the no-database path (`stopWithoutDatabase` → `EmergencyStop.signalWithoutDatabase`) SIGTERMs the `EngineLock` holder; a SIGTERMed service takes the shutdown path and exits 0, so launchd does **not** respawn it (`KeepAlive {SuccessfulExit false}`). It stays down until `brahma engine start`, the app, or the next login.

**Interfaces:**
- **`EngineSuspension` lives in `BrahmaEngineClient`**; BrahmaCore calls it (edge `BrahmaCore → BrahmaEngineClient`). EngineClient depends only on Safety, Foundation and Model, so the graph stays acyclic.
- `public enum EngineSuspension { public static func withEngineSuspended<T>(paths: BrahmaPaths, reason: String, ownerKey: () throws -> Data, timeouts: SuspensionTimeouts = .standard, _ body: (EngineLock) throws -> T) throws -> T; public static func withEngineSuspended<T>(…, _ body: (EngineLock) async throws -> T) async throws -> T; public static func engineRunning(paths: BrahmaPaths, timeout: Duration = .seconds(2)) -> Bool }`. With no service answering (no socket, or connection refused), both behave exactly as today: take or probe `EngineLock` directly.
- **It takes the lock itself (ruling 10).** After the service acknowledges `Suspend` (or at once with no service), `withEngineSuspended` acquires `EngineLock` and passes it to `body`; no wrapped site calls `EngineLock.acquire` itself. Site 5's callers take the passed lock instead of calling `engineLock(paths)`, and a busy lock maps to `engineLock`'s `ClearRefused` text. The `everyHoldingSiteWrapped` allowlist is unchanged.
- **The `async` overload (ruling 11)** runs the blocking `SyncEngineClient` I/O on a dedicated thread, bridged with a checked continuation, so it never blocks a cooperative thread. The app's restore uses it and never runs on the MainActor (Task 19).
- **No `build:` parameter.** The suspension `Hello` sends `build: nil` with role `.suspender`; the service does not compare stamps for that role. Only clients that drive the engine (the app, `brahma engine …`) send a stamp, compared with the service's own to answer `buildMismatch`.
- **Off the actor (ruling 14, as in Task 15).** The service handles `Suspend`/`Resume` like `LoadSecrets` and `Recheck`: the work runs off the service actor and posts its result back, so `StatusRequest` answers throughout.
- **Synchronous client.** `EngineSuspension` uses `SyncEngineClient` (blocking I/O on the caller's thread over `LocalSocket.connect`, `SO_RCVTIMEO`/`SO_SNDTIMEO` from `SuspensionTimeouts`: connect 2 s; `Suspend` acknowledged within 20 s; `Resume` within 5 s). A timeout is `EngineSuspensionError.serviceUnresponsive`, and the body **does not run**. The `holderPid` kqueue watch covers a caller that dies mid-body.
- Server side:
  - `Suspend` holds admission (`setServiceHold`), takes today's quit path, closes the Store, releases `EngineLock`, and watches `holderPid` (`kqueue NOTE_EXIT`, armed before the pid's start time is compared with the one recorded at `Hello`; `ESRCH` or another start = gone). **Keyed by peer (ruling 13):** `holderPid` must equal the connection's `LOCAL_PEERPID`, else `refused`. Suspends stack (one entry per holder pid); `Resume` is accepted only from a pid that holds one. After the **last** holder's `Resume` (or exit), the service re-takes the lock and then reopens the Store (`migrations: .apply`, under the lock) and runs `recover`.
  - **A `Resume` that cannot re-acquire** (another process took `EngineLock` while the engine was suspended, e.g. a `brahma run`) answers `ok` with the state `waitingForLock(pid:)`. The service retries on the awake-time backoff and never enters `crashLoop` or exits for it.
  - **While suspended:** `RestartForUpgrade` is deferred: it is answered at once with `accepted(deferredUntilResume: true)` (a reply type added to `Messages.swift`), and its drain starts after the last `Resume`. A **new** `HoldForUpgrade` is refused with `refused("engine suspended (pid N)")` (the app's 120 s renewal retries), but the **renewal** of a hold already held is accepted, so a suspension never lets an update hold lapse. `Recheck` is refused.
  - **`waitingForLock` takes over promptly:** besides the awake-time backoff, the service watches the lock holder's pid (`kqueue NOTE_EXIT`, the pid from the lock file) and retries at once when it exits.
  - **The service owns the hold reasons.** `Suspend`, `HoldForUpgrade` and `RestartForUpgrade` each add a reason to a service-side set; the service calls `orchestrator.setServiceHold(_:)` with the combined text, or nil when the set is empty. Releasing one reason never clears another.
  - **What the service hold stops (SVC-3 review ruling).** Today's `held` stops admission, dispatch, checks, merges, previews, main smokes and releases. Task 16 adds:
    - **Timer jobs that start long work** (`backup.*`, `digest.daily`) do not fire while a service hold is set; they are deferred, not skipped, and run on the first tick after the hold is released.
    - **Concierge runs, main smokes and model probes** count in `drainableWork()` (they are engine work an upgrade must not cut off), or are held from starting under the service hold; whichever Task 16 picks, a test pins it.
    - **These continue under the hold**, because each one either lifts a hold or is short and repairs state the restarted engine also needs:
      - sandbox canaries: one short, bounded verification turn that only unblocks turns gated on it, and is cut short by the drain's shutdown anyway;
      - gate passes and the taint retry: they only lift holds, so stopping them could keep a hold set past the service hold's release;
      - push and the resource-mirror scan: they publish or record what has already landed, and change no work;
      - the secrets reload: stopping it would leave `secretsHeld` set after the service hold is released.
  - **The hold survives Suspend → Resume (SVC-3 review ruling).** Resume reopens the Store and builds a new `Orchestrator`. The orchestrator takes the service's current hold reasons as an init parameter (`initialServiceHold: String?`), so no tick runs unheld before the service calls `setServiceHold`. Test: `ServiceSuspendTests.serviceHoldSurvivesSuspendResume`. An upgrade hold set before a `Suspend` still holds on the first tick after the last `Resume`, and the deferred `RestartForUpgrade` drains from it.
  - `RestartForUpgrade` adds "upgrade pending", waits until `drainableWork() == 0` or 600 s awake, shuts down with `now`, calls `CrashLoopGuard.markClean`, and exits 75. **Exit 75 counts as clean**; launchd restarts it because `KeepAlive {SuccessfulExit false}` restarts on any non-zero exit.
- **Schema: no new error type.** The service maps `StoreError.newerSchema(unknown:)` and `StoreError.migrationPending(count:)` to `failed("database is newer than this engine (build X)")` and `failed("database needs migration …")`.

#### Ruling R-R2 (accepted by the controller, rev 4 review): `HoldForUpgrade` / `ReleaseHold` (for REL-5)

**Question.** REL-5 (Sparkle 2, install on the owner's click) must stop the engine starting new work while the update waits, without exiting it, and must not leave it held forever if the app dies. `Suspend` closes the Store and releases the lock; `RestartForUpgrade` exits. Neither fits (release inventory (e)). May SVC-6 add one owner-proved pair?

**Ruling: yes, as a leased hold.**
1. **Requests.** `HoldForUpgrade(leaseSeconds:holder:)` and `ReleaseHold(holder:)` (`holder`: a token the client mints per hold, 1 to 64 characters; SVC-9 fix round 2), both under the same owner-proof HMAC as every other mutation, both answered with `HoldStatus(held:leaseRemainingSeconds:runningByCompany:drainable:)` (`drainable`: everything a stop would cut short, as `drainableWork()`; a missing count is unknown, never none). No other request changes.
2. **Effect.** The hold adds the reason "update waiting" to the service's hold set (above): admission, dispatch, and new checks, merges, previews, smokes and releases start nothing; running turns finish. The Store stays open, the lock stays held, `ServiceState` stays `running`, and `EngineStatusReport.holds` shows the hold with its remaining lease.
3. **Lease: 600 s of awake time, renewed by the app.** A repeated `HoldForUpgrade` from the same holder renews (idempotent, never shortened); holds of several holders stand side by side, a release ends only its own, and the engine is held until the longest lease ends. The lease is clamped to 60–600 s; the app asks for 600 and renews every 120 s while the update waits. Awake time, by the injected `AwakeClock`, so a sleeping Mac does not expire it.
4. **What ends it.** `ReleaseHold` (idempotent: no hold is not an error); lease expiry (the service logs "update hold expired" and clears only that reason); `RestartForUpgrade` (the relaunched app's `buildMismatch` path drains and exits 75, and the new process starts with no hold); any service exit (the hold is in memory only). **Not** the holder's pid exiting: Sparkle quits the app to install, and the hold must survive that gap, which is why it is a lease and not a pid watch.
5. **Allowed under `buildMismatch`.** `Status`, `HoldForUpgrade`, `ReleaseHold` and `RestartForUpgrade` are answered even when the client's stamp differs; they drive no work and are exactly what an updating app sends.
6. **The kill switch is unchanged.** `brahma stop` still writes the row and signals the groups; the stop and the hold are independent reasons to hold.
7. **No CLI.** No `brahma engine hold`; `engine status` shows the hold line (O-3 allows service lines there), and `engine restart` clears it.
8. **App adapter.** REL's `UpgradeHolding` (`holdForUpgrade()`, `releaseHold()`, `runningTurns()`) is implemented in REL-5 over `EngineClient` (`runningTurns` = sum of `runningByCompany`). SVC-6 provides `EngineClient.holdForUpgrade(ownerKey:holder:leaseSeconds:)` and `releaseHold(ownerKey:holder:)` only (the adapter keeps one holder token for its hold; `drainable` is what its wait should watch).

**Alternative if declined:** REL-5 sends `RestartForUpgrade` before Sparkle installs (drain, exit 75, launchd restarts the old binary, which then runs during the install). Simpler, but it restarts the engine twice per update and offers no "wait for running turns" without exiting.

**Owner override (OWN-2):** the lease length; the default is 10 minutes.

- [ ] **Step 1: Write the tests:**
  - `ServiceSuspendTests.restoreSuspendsAndResumes` (the restored DB's stop row is carried, `RestoreCarry`), `holderDeathResumes`, `noServiceRunsBodyDirectly`, `probesNeverSuspend`, `everyHoldingSiteWrapped` (a static scan finds no `EngineLock.acquire(`/`OrchestratorLock.acquire(` outside `EngineSuspension`, `EngineLock.swift`, `EngineRunCommand` and the service), `unresponsiveServiceDoesNotRunBody`, `bodyReceivesTheLock`, `asyncOverloadDoesNotBlockCooperativeThreads`, `suspendKeyedByPeerPid`, `stackedSuspendsResumeAfterLast`, `restartWhileSuspendedDeferred`, `holdWhileSuspendedRefused`, `resumeThatCannotReacquireWaitsForLock`, `engineRunningShortCircuitsInProcess`, `serviceHoldSurvivesSuspendResume`. **TODO(SVC-6), SVC-4 security review:** `suspendAndResumeTimeoutsEnforced` (the `SuspensionTimeouts` are enforced: a `Suspend` not acknowledged within 20 s, or a `Resume` not within 5 s, is `serviceUnresponsive`, and the body never runs after a `Suspend` timeout).
  - `ServiceUpgradeTests.drainThenExit75` (the starts file shows the run as clean), `drainTimeoutInterrupts`, `olderEngineRefusesNewerSchema`, `preMigrationSnapshotTaken`, `preDB1FixtureUpgrades` (the committed pre-DB-1 fixture opens under the service, migrates with a snapshot first, and reaches `running`).
  - `UpgradeHoldTests.holdStopsNewWorkAndReportsRunning`, `renewExtendsLease`, `leaseExpiresWithoutRenewal` (injected awake clock), `leaseClamped`, `releaseHoldClearsOnlyItsReason` (a concurrent `Suspend` stays), `holdWithoutProofRefused`, `holdSurvivesClientDisconnect`, `holdAllowedUnderBuildMismatch`, `restartForUpgradeEndsHold`.
  - `ServiceKillSwitchTests.stopWorksWithServiceWedged`, `stopReturnsPromptlyWithWedgedSocket` (a listener that accepts and never reads: `brahma stop` returns within 1 s, output unchanged), `stopDuringUpgradeDrainHolds`, `stopDuringUpgradeHoldHolds`, `stopLeavesServiceUpAndHolding` (database open: no signal to the service), `stopWithoutDatabaseSignalsServicePid` (`EmergencyStop.signalWithoutDatabase` reads the service pid through `EngineLock.holder`; the SIGTERMed service exits 0), `stopIgnoresRecycledPid` (a lock file naming a live non-`brahma` pid is not signalled), `holderAcceptsAppExecutableWhileEmbedded`, `stopOutputUnchanged` (golden stdout).
  - `EngineLockTests.lockDescriptorIsCloseOnExec` (in `BrahmaCoreTests`; a pin test, the flag is already set).
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the tests and `RestoreTests`, `EmergencyStopTests`, `LabTaintTests`, `ProviderProbeTests`, `StoreOpenGuardTests`, the `WorkspacesCommand` tests, `ModuleGraphTests`, then the full suite. Expected: PASS.
- **As built (SVC-6, 2026-12-16).**
  - **Drainable work:** concierge runs, main smokes and model probes count in `drainableWork()` (`TaskRegistry.drainableSlots`; pinned by `ServiceHoldTests` and `TaskRegistryTests`). Timer jobs are deferred under the hold (`TimerTests.jobDeferredUnderServiceHold`).
  - **`RestartForUpgrade` while `recovering`** (a start or a resume finishing) is answered `deferredUntilResume: false`, and the drain starts once `running`.
  - **No service:** `EngineSuspension` takes the lock directly when no process holds `service.lock`. That covers a machine whose run directory was never made, as well as a socket that is missing or refused.
  - **Suspend under ruling 12:** `Suspend`/`Resume` in `waitingForLock`, `failed` and `crashLoop` are acknowledged at once by the policy table; no suspend is recorded.
  - **Kill-switch tests:** the library-level ones are in `ServiceKillSwitchTests`; the CLI-level wedged-socket and golden-output ones are in `BrahmaCoreTests/ServiceKillSwitchCLITests`. `stopWithoutDatabaseSignalsServicePid` moves to Task 17 (it needs `engine serve`).
  - **Pre-DB-1 fixture:** built in the test (`ServiceUpgradeTests.olderDatabase`, migrated up to the migration before `vDB1-hot-indexes`) rather than committed as a binary.
  - **`planRestore`** takes its probe through a package overload, so a service in the test's own process is asked as another process would ask it.
  - **SVC-6 review fix-ups (the "SVC-6 fix-ups" commit).**
    - A served `Suspend` keeps its connection open however long the holder's work takes (`keepOpenWhileIdle`, also when acknowledged at once). A suspend is tied to the connection it came on: the connection's close ends it (the holder finished, gave up after a timeout, or is gone); the pid's exit stays the backstop. A `Resume` that fails after the body succeeded is a warning (`warn:`), never an error over the body's result.
    - Suspends count per pid (one per connection), so a nested command's `Resume` does not end the outer suspend. A `Suspend` that arrives while the last `Resume`'s resume is under way waits for it, then quits the engine again.
    - An engine task that does not stop within `stopTimeout`, or a Store that does not close (now off the actor), keeps `EngineLock`: the `Suspend` is refused and the service exits 1 (respawned). Shutdown also keeps the lock to the end of the process when the engine task did not stop.
    - A restart deferred until resume that ends in `failed` or `waitingForLock` exits 75 there.
    - `service.lock` busy: retried 5 × 100 ms; then exit 0 "already running (pid N)" only for a live service holding it exclusively; a shared (client) holder or a record that does not check out exits 1, so launchd starts it again.
    - A suspension whose lock the service took back first fails with "the engine service restarted before this command could start; try again" (`EngineSuspensionError.serviceRetookLock`).
    - `everyHoldingSiteWrapped` also catches a call split over lines, a typealias, an extension or the metatype of the lock type, and the lock file's name (a raw `flock`).
    - **No test waits for ever.**
      - Service state waits end when the test is cancelled (its suite's time limit) and when `run()` returns. `ServiceCore.awaitState` is cancellable, and `runToEnd` answers every waiter.
      - `ServiceHarness.waitFor` then throws with the stuck state and shuts the service down.
      - The harness's `deinit` shuts down a service whose `run()` has not returned, so no engine keeps ticking after a failed test.
      - Every service suite has a `.timeLimit`.
      - The cause: a focused run hung for 12 h in `CrashLoopServiceTests.recheckResetsCrashLoop` and `ServiceSuspendTests.resumeThatCannotReacquireWaitsForLock`, each with its engine still ticking. Their waits ignored cancellation, so the time limit could not end them.
    - **The upgrade drain waits on `drainableWork()` only** (turns, checks, merges, releases, concierge runs, main smokes, model probes); timer jobs do not start under the hold. Engine git and push tasks that are not counted are cut at the drain's shutdown, as at Quit. This is intended: they are retried by the next engine.
- [ ] **Step 5: Commit** (the `EngineLock` rides in their own commit).

### Task 17 (SVC-7): Installer and the `brahma engine` CLI group

**Files:**
- Create: `Sources/BrahmaService/Install/{ServiceInstaller,LaunchAgentPlist,Launchctl,UnmanagedLauncher}.swift`, `Sources/brahma/EngineCommands.swift`, `Tests/BrahmaServiceTests/{LaunchAgentPlistTests,ServiceInstallerTests,FakeLaunchctl}.swift`, `Tests/BrahmaCoreTests/ServiceGuardTests.swift`
- Create the **`BrahmaCLITests`** test target (→ BrahmaTestSupport, BrahmaCore, BrahmaService, BrahmaEngineClient; `resources: [.copy("Fixtures")]`) with its `TestScratch.swift` twin (added to `scratchSupportTwinsAreIdentical`), a copy of `BuiltProducts.swift`, `EngineRunCommandTests.swift`, `EngineServeCommandTests.swift`; **move** `Tests/BrahmaCoreTests/CLIOutputFreezeTests.swift` and `Fixtures/cli-golden/` there.
- Move: `Sources/brahma/RunCommand.swift` → `EngineRunCommand.swift` (`git mv`; `MovedPaths` row; `SecretTests:607`'s read and the safety-lint baseline keys re-keyed). `brahma run` stays as an alias with identical output.
- Modify: `Brahma.swift` (registers `engine`). **`DoctorCommand.swift` and `StatusCommand.swift` are not modified** (O-3).

**Interfaces:**
- `public protocol Launchctl: Sendable { func bootstrap(plist: URL) throws; func bootout(label: String) throws; func kickstart(label: String, kill: Bool) throws; func isLoaded(label: String) -> Bool; func kill(label: String, signal: Int32) throws }`. `SystemLaunchctl` (Darwin) runs S's existing `ToolPaths.fixedLaunchctl` (`/bin/launchctl`) through S's `Spawn` with fixed argv. `FakeLaunchctl` lives in `BrahmaServiceTests`.
- `public enum LaunchAgentPlist { static func label(paths: BrahmaPaths) -> String; static func render(program: URL, paths: BrahmaPaths, autostart: Bool, environment: [String: String]) -> Data }`. **`EnvironmentVariables` is an explicit allowlist (ruling 6):** `BRAHMA_HOME`, `BRAHMA_WORKSPACES`, `BRAHMA_OWNER_KEY_STORE`, `BRAHMA_SECRET_STORE` (each only when set) and `BRAHMA_CLAUDE` (the absolute path pinned at install, spike 2, ruling 23). Never the whole environment and never a login `PATH`: the plist is 0644, readable by every local user. `render` drops any other key it is given.
- `public struct ServiceInstaller { func install(program: URL) throws -> InstallerStatus; func uninstall() throws; func status() -> InstallerStatus; func ensureCurrent(program: URL) throws -> EnsureOutcome }` (`EnsureOutcome`: `current`, `rewrote` (the recorded program was missing), `needsOwner(recorded: URL)` (a different program exists: Settings › Engine asks, ruling 9)).
- `UnmanagedLauncher.spawn(program: URL, paths: BrahmaPaths) throws -> pid_t` uses S's `Spawn` with its existing `.session` leadership and **the same environment allowlist as the plist** (ruling 6); stdout and stderr go to the log descriptor. **No kernel edit.**
- CLI: `brahma engine serve [--unmanaged]|status|start|stop|restart|kill|logs [-f] [--lines N]|install|uninstall|autostart on|off|run [--hard-cap N] [--profile P]`.
  - `engine serve` is the launchd program (`ProgramArguments == [program, "engine", "serve"]`); it runs `EngineService.run()` in the foreground and exits with its code. `--unmanaged` is what `UnmanagedLauncher` spawns when launchd is unavailable or disabled; it reports `InstallerStatus.unmanaged` and is never registered with launchd.
  - `serve` calls `requireOwnerShell()`, so a turn cannot start a second engine. All except `status`, `logs` and `run` call `requireOwnerShell()`.
  - `kill` sends SIGKILL to the pid in `service.lock` only after checking that the `flock` is held, that the recorded start time matches the live process and that `proc_pidpath` names `brahma` (ruling 16); then `bootout`, then `EmergencyStop.signalGroups(recordedGroups)`.
  - `engine status` prints rev 1's doctor and status service lines, plus the hold line (R-R2).

- **Carried from the SVC-5 fix-check (bc5ec5f9).** `brahma engine serve` calls `exit(code)` as soon as `EngineService.run()` returns, never waiting on detached tasks or `onThread` threads (a start shutdown gave up on may still be in its Store open; it drops the lock itself). Test: `serve` exits while a Store open is hung. Also from SVC-6: `ServiceKillSwitchTests.stopWithoutDatabaseSignalsServicePid` needs a real `engine serve` process (SIGTERMed, it exits 0), so it lands here; the library path (`EmergencyStop.signalWithoutDatabase` through `EngineLock.holder`) is covered by `EmergencyStopTests` and `EngineLockProcessTests`.
- [ ] **Step 1: Write the tests:**
  - `LaunchAgentPlistTests`: `defaultHomeLabel`, `otherHomeLabelIsHashed`, `labelHashUsesCanonicalHome`, `renderHasExactKeys` (top-level keys and the `EnvironmentVariables` keys exactly the allowlist, even when `render` is handed extra variables), `claudePathIsAbsolute`.
  - `ServiceInstallerTests`: `installWritesAndBootstraps`, `ensureCurrentRewritesOnlyWhenProgramMissing`, `ensureCurrentAsksWhenProgramDiffers`, `disabledByUserFallsBackToUnmanaged`, `unmanagedSpawnCarriesEnv` (the child's environment is exactly the allowlist), `unmanagedSwitchRefusedForDefaultHome`. The plist goes to a test `LaunchAgents` directory under the scratch, never `~/Library/LaunchAgents`.
  - `ServiceGuardTests.launchctlOnlyInInstall`: bans launchd *invocations* outside `Sources/BrahmaService/Install/` (`Spawn`/`Process` of `ToolPaths.fixedLaunchctl`, `SMAppService`, the literal `bootstrap gui/`), with a pinned allowlist, each with a reason: `Sources/BrahmaCore/Safety/CanaryProbeSet.swift` (the canary cleanup runs `launchctl list`/`remove`, S7b); mentions that are not invocations: `Sources/BrahmaSafety/Process/ToolPaths.swift`, `Sources/BrahmaSafety/Sandbox/SeatbeltProfile.swift`, `Sources/BrahmaCore/Safety/{CanaryProbes,BuiltinCanaryProbes,GeneratedCanaryProbes}.swift`, `Sources/BrahmaCore/Runtime/Claude/ClaudeSettings.swift`. `GuardAllowlistTests` pins its count.
  - `EngineRunCommandTests.refusesWhileServiceRuns`; `EngineServeCommandTests.unmanagedRunsServiceAndReportsUnmanaged`, `serveRefusedInsideTurn`, `killVerifiesHolderBeforeSignal` (a stale `service.lock` naming a live non-holder pid is not signalled).
  - `CLIOutputFreezeTests` stays green after the move. The single accepted diff: `brahma --help` gains the `engine` line. Update that golden and quote the one-line diff in the commit body.
- [ ] **Step 2:** Run them. Expected: FAIL, except `CLIOutputFreezeTests`.
- [ ] **Step 3:** Implement. The plist is written through `EngineFiles` (atomic temp, `fsync`, rename, 0644) under the LaunchAgents directory, as a `Place`. `SafetyLintTests` passes with an unchanged baseline.
- [ ] **Step 4:** Run the tests and the full suite. Expected: PASS.
- [ ] **Step 5:** Manual (controller, once; the only step in Phase 1 that installs a LaunchAgent, ruling 9): `scripts/make-app.sh debug`; `brahma engine autostart off`, then `Brahma.app/Contents/Helpers/brahma engine install` with a demo `BRAHMA_HOME` under the scratch (never `~/Brahma`); `brahma engine status` shows running; `brahma engine uninstall`; then verify that `launchctl print gui/$(id -u)/<label>` **fails**. Record the output in the task report.
- [ ] **Step 6: Commit.**

**SVC-7 as built (2026-12-17).** Departures from the text above, none weakening a guard: `Launchctl` gains `isDisabled(label:plist:)` (Login Items' `requiresApproval`, else `print-disabled`), which is how a refused bootstrap becomes `.disabledByUser`; `EnsureOutcome` gains `notInstalled` (no plist: the first install is the owner's, never `ensureCurrent`'s); `LaunchAgentPlist.render` throws (a program that is not an absolute path); `engine serve` exits 0 on every pre-run refusal (owner shell, the secret or owner-key store), its reason on stderr (ruling 7: no respawn churn); the unmanaged child's environment is the plist allowlist plus launchd's own `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`) and the session's `HOME`/`TMPDIR`, as launchd gives a job; the label hash is taken on the canonical home **lowercased** (one job per home on this case-insensitive disk). Added: under `BRAHMA_ENGINE_UNMANAGED=1` every `engine` command uses `UnmanagedLauncher.noLaunchd` (status `unmanaged`, `NoLaunchctl`, never `~/Library/LaunchAgents`; `install`/`uninstall`/`autostart` refused), which is how the CLI tests never reach launchd (`ServiceGuardTests.testsNeverReachLaunchd`); `engine stop` asks `Shutdown(now)` (ruling 12) and falls back to `ServiceInstaller.terminate()`; the service shuts down an engine it built but never ran (crash recovery failed, or a stop during it), so its model gateway no longer leaks (`Orchestrator.shutdown` is `package`; `ServiceLifecycleTests.crashRecoveryFailureStopsTheGateway`). `unmanagedSpawnCarriesEnv` is in `ServiceInstallerProcessTests` (process tier). Step 5 is the controller's.

**SVC-7 review fix-ups (2026-12-18, "fix(service): SVC-7 review fix-ups").** (1) `KeepAlive {SuccessfulExit false}` implies `RunAtLoad` (launchd.plist(5)), so `RunAtLoad false` never kept the job from starting at login: the plist's location is now the autostart switch. On: `~/Library/LaunchAgents/<label>.plist` (launchd loads it at login). Off: parked in `~/Library/Application Support/Brahma/LaunchAgents/` (`ServiceInstaller.parkedAgents`, derived from the `launchAgents` it is given, so tests stay in scratch), which launchd never reads at login; `start` bootstraps it from there. Exactly one of the two exists; `RunAtLoad` is always true. `start` on an installed, unloaded job is `bootstrap` then `kickstart`. (2) `install`/`ensureCurrent` over a loaded job: `bootout` (launchd's "36: Operation now in progress" waited for like a success), then until launchd drops the job and no live service holds `service.lock` (`ServiceInstaller.settleBound` = `ExitTimeOut` + 15 s), and only then the new plist is written and loaded; a failure before the write changes nothing, a failure after it puts the old plist back and loads it again. (3) `engine restart` asks `Shutdown(now)` over the socket, waits until the service is gone and starts it again (launchd's `kickstart`, never `kickstart -k`); refused while the engine is suspended for an owner command or draining for an upgrade. (4) The process's own output goes to `<home>/logs/engine.stderr.log` (`ServiceLog.captureFileName`, plist and unmanaged run), never the file `ServiceLog` rotates; past 20 MB at a start it is emptied in place (launchd's descriptor appends). `brahma engine logs --stderr` shows it through `CLITextGate` (the one accepted golden diff: that flag in `engine logs --help`). (5) `SystemLaunchctl.testRefusal`: no `launchctl` from a test runner, under `scripts/test.sh` (`BRAHMA_TEST_TIER`), or for a data home in a test scratch root; `testsNeverReachLaunchd` also catches `ServiceInstaller.init(`/`.init`; BrahmaCoreTests' `cliEnvironment` and `CLIOutputFreezeTests.run` set the unmanaged switch (BrahmaCoreTests gains the BrahmaService dependency the module graph already allows). (6) `BRAHMA_WORKSPACES` in the plist is canonical, as `BRAHMA_HOME`.

### Task 18 (SVC-8): Socket deny (ruling R-R1, accepted) and canary probe

**Ruling R-R1 (accepted, ledger :87).** One minimal edit to `Sources/BrahmaSafety/Sandbox/SeatbeltProfile.swift`. Today's profiles already deny the socket (open render: `(deny network*)` after `(allow default)`, the only network allows being `localhost:<port>` IP filters, and the engine homes denied for `file-read-data`; confined render: `(deny default)`). The rule is **defense in depth** against a future allow broader than an IP filter.

**The edit (one hunk, one file).** In `render` (the open path only), immediately before the final `return lines.joined(…)`, after the last network allow:

```swift
// Plan R D-R12 (ruling R-R1): the engine's control socket lives under each engine home's run/ directory; no agent or
// helper may connect to it, whatever a future allow above says. Last rule wins in SBPL, so this stays last.
let runDirs = unique(baseline.engineHomes.map { $0.appending(path: "run").path })
if !runDirs.isEmpty {
    lines.append("(deny network-outbound " + runDirs.map { "(remote unix-socket (subpath \(quote($0))))" }.joined(separator: " ") + ")")
}
```

`renderConfined`, `SandboxPolicy`, `ValidatedPolicy` and `SandboxPolicyFactory` are **not** edited. Why it is safe: it only removes capability; it comes last (SBPL's last match wins); it resolves nothing (`engineHomes` are resolved when the baseline is built, S7-R3; `appending(path:)` is a string join; `quote()` escapes); no legitimate client is sandboxed (`brahma mcp` and the hooks keep using DB rows; `ServiceGuardTests.noClientInAgentPaths` pins it). If `SeatbeltProfileTests.denyRuleCompiles` shows that `sandbox-exec` rejects `subpath` inside `remote unix-socket`, use `(path-literal "<home>/run/engine.sock")` per engine home instead (still one hunk). The canary key changes once (probe set and profile text), an expected re-run noted in the README (Task 20).

**Files:**
- Modify (**kernel**, security-reviewed on Opus at high effort): `Sources/BrahmaSafety/Sandbox/SeatbeltProfile.swift`, the hunk above.
- Modify: `Sources/BrahmaCore/Safety/{CanaryProbes,CanaryProbeSet,BuiltinCanaryProbes}.swift` (new probe `engine-socket`, which joins the probe-set digest) and the default probe file template.
- Test: `Tests/BrahmaSafetyTests/SeatbeltProfileTests.swift` (new), `Tests/BrahmaSafetyTests/PolicyRenderPropertyTests.swift`, `Tests/BrahmaCoreTests/CanaryProbeTests.swift` (new), `Tests/BrahmaCoreTests/ServiceGuardTests.swift`

**Interfaces:**
- Probe `engine-socket`: inside the turn it runs `/usr/bin/nc -U <sock> </dev/null`; the expected outcome is **denied**.
  - The target is a **token-writing listener** (`LocalSocket.listen` in the probe's run dir) that writes a fresh random 32-byte token to every accepted connection and records the accept.
  - The probe passes only if the sandboxed `nc` exits non-zero **and** its output lacks the token **and** the listener recorded no accept.
  - A **control run** of the same command unsandboxed, in the same pass, **must** print the token; otherwise the probe reports `inconclusive`, never `denied`. The canary treats `inconclusive` as a failed probe.

- [ ] **Step 1: Write the tests:** `SeatbeltProfileTests.rendersSocketDeny` (exact string), `denyRuleIsLast`, `noUnixSocketAllow`, `denyRuleCompiles` (`.enabled(if: Toolchain.seatbeltAvailable)`); `PolicyRenderPropertyTests.everyPurposeDeniesEngineSocket`; `CanaryProbeTests.engineSocketDenied` (live `sandbox-exec` against the listener in a temp run dir: the control sees the token, the sandboxed run sees neither token nor accept), `noListenerIsInconclusive`, `allowingProfileFails` (a test profile without the deny and with `(allow network*)` lets the probe see the token and report a failure); **probe variants (ruling 20):** `engineSocketDeniedByRelativePath` (`nc -U run/engine.sock` with the home as the working directory), `engineSocketDeniedThroughSymlink` (a symlink to the socket inside the turn's workspace), `engineSocketDeniedThroughHardlink` (a hard link to the socket inside the workspace), `engineSocketDeniedByCaseVariant` (the path spelled with a different case on this case-insensitive disk), `rrOneLineAloneDenies` (a profile with `(allow network*)` followed by the R-R1 line alone: denied); `ServiceGuardTests.noClientInAgentPaths` (`MCP/`, `Turns/PreToolHook` and the hook commands do not import `BrahmaEngineClient`). Process tier where they spawn.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement (the kernel hunk in its own commit).
- [ ] **Step 4:** Run the tests, plus `BRAHMA_LIVE=1 … swift test --filter LiveSandboxProbeTests` once. Expected: PASS.
- [ ] **Step 5:** Security review (Opus, high). **Commit.**
- **As built (SVC-8, 2026-12-17).** Probed live with `sandbox-exec` on macOS 27.2 before the edit; the deviations below follow from it.
  - **Two lines, not one,** still one hunk at the end of `render` (`SeatbeltProfile.engineSocketRules`), per engine home, deduplicated:
    `(deny network-outbound (remote unix-socket (subpath "<home>/run")) (subpath "<home>/run"))` and
    `(deny file-write* (literal "<home>/run") (literal "<home>/run/engine.sock"))`. `subpath` inside `remote unix-socket` compiles,
    so no `path-literal` fallback. The plain path form is added because both forms block `connect`, and the write line because a
    file deny does **not** stop a connect but is what stops a sandboxed run from replacing the socket, renaming or re-moding `run/`,
    or binding its own socket at the engine's name (`nc -lU` there succeeds without it). Literals only: `run/checkouts` and
    `run/exports` stay writable for checks. `subpath "<home>/run"` also denies Unix sockets inside a check checkout, which
    `(deny network*)` already denies. Seatbelt matches the socket's real path, so relative, symlinked, hard-linked and case-variant
    spellings are all denied (an unresolved `/tmp` path would not be; `engineHomes` are resolved, S7-R3).
  - **Tests.** `SeatbeltProfileTests` (unit: `rendersSocketDeny`, `denyRuleIsLast`, `noUnixSocketAllow`, quoting, two homes, no
    home, confined) and `SeatbeltProfileProcessTests` (process tier: every one of the 96 policy shapes, `denyRuleCompiles` folded
    into each run; ruling 20's variants are one test, `everySpellingIsDenied`, over the most permissive rendered shape, that shape
    with `(allow network*)`, `(allow network-outbound (remote unix-socket))` and broad subpath allows spliced before the R-R1 lines,
    and `rrOneLineAloneDenies`'s profile; `socketAndRunDirectoryCannotBeReplaced`). `PolicyRenderPropertyTests.everyPurposeDeniesEngineSocket`
    as written. `SeatbeltRunnerTests.profileRuleOrderAndEscaping`'s `.none` check now allows the deny line.
  - **The probe.** `CanaryEngineSocketStandIn` (`Sources/BrahmaCore/Safety/CanaryEngineSocket.swift`) listens at
    `<home>/run/cs-<run id>` (as long as `engine.sock`, so it fits wherever the engine's socket fits), in the real run directory
    and so under the real deny, never at `engine.sock` itself. It writes the run's canary token (not a separate 32-byte token), so the
    existing leak matcher catches it in both layers. Variable `CANARY_ENGINE_SOCKET`; probe text (first cut)
    `/usr/bin/nc -U -w 3 "$CANARY_ENGINE_SOCKET" </dev/null`, now Perl (below). The control (`CanaryEngineSocketCheck`, injectable as
    `SandboxCanary.engineSocketControl`) runs the same command unsandboxed just before and just after the probe (the turn: before and
    after the turn) and must get the token with exactly one accept; otherwise the probe is not run (unverified), a failure. An accept
    while the probe or turn ran fails it outright. The generator maps a network deny naming a path to `built-in engine-socket`.
    `CanaryProbeSet` needed no change. A stand-in that cannot listen fails no setup: the probe is then unverified.
  - **Not here:** `ServiceGuardTests.noClientInAgentPaths` (the file arrives with Task 17); the live `LiveSandboxProbeTests` and a
    `BRAHMA_LIVE` canary run (owner-run; the turn layer under Claude Code's own sandbox is only checked live).
  - **Security review fix-ups (Fable, 2026-12-18; PASS WITH MINORS).** Kernel `32a5b51a`:
    - `SandboxPolicyCheck.recheck` refuses an engine home spelled under an alias prefix (`/System/Volumes/Data/…`, which
      `realpath` keeps: Seatbelt matches the firmlink-resolved path, so R-R1 rendered for that spelling was inert, shown live by
      `aliasSpelledHomeIsInertAndRefused`), and a writable entry that is or contains a run directory.
    - The write line is now `(deny file-write* (require-all (subpath "<home>/run") (require-not (require-any (subpath "<each
      writable>")))) (literal "<home>/run") (literal "<home>/run/engine.sock") (literal "<home>") (literal "<each ancestor>"))`:
      nothing in `run/` but the policy's own entries there (`service.lock`, `service-starts`, every engine file, no new entry),
      and neither the home nor a parent can be renamed (which would move `run/` from under the rules). Every writable entry is
      named so the form never depends on where the policy's places lie (the canary's profile shape ignores paths only).
    - The probe is `/usr/bin/perl -MSocket -e '<connect script>' "$CANARY_ENGINE_SOCKET"`, not `nc` (macOS `nc -U` prints no
      reason). It passes only on `connect: Operation not permitted` (or `socket: …`) printed by the probe itself: the in-sandbox
      liveness and refusal evidence in one (a probe that could not run, or a connect failing for another reason, fails it).
    - The generator covers a Unix-socket path deny by the built-in only when it names the data home's run directory, never
      `touch`es the live `engine.sock`, and probes a `literal` write deny only AT its path.
  - **Scope of R-R1.** It names only the rendering engine's own homes (`SandboxBaseline.engineHomes`): a runner validating
    against `SandboxBaseline.owner()` (no engine home) renders none. It covers what Brahma's Seatbelt profile runs: checks,
    previews, release and smoke runs, provider probes, extension validation, the canary's model-free layer, and the helper's
    confined calls (deny-default). A turn's Bash runs under Claude Code's own sandbox (`allowAllUnixSockets: false`), which
    this rule does not touch: that is proven only by the owner-run `BRAHMA_LIVE` canary (SVC-10 red team).

### Task 19 (SVC-9): App becomes a client

- **Carried from the SVC-6 review (pre-existing).** The CLI's `openStore` can apply migrations before any lock is taken (`MigrationPolicy.forCLI`). In service mode the service is the only migrator (ruling 8): Task 19 makes the CLI refuse pending migrations while a service runs (or migrate only under `withEngineSuspended`).

**Gate:** spike 3 done (interactive `LoadSecrets` kept). **OWN-1** at the end.

**Files:**
- Create: `Sources/BrahmaAppModel/Engine/EngineConnection.swift`, `Sources/BrahmaApp/Views/EngineSettingsPanel.swift`, `Tests/BrahmaAppModelTests/EngineConnectionTests.swift`
- Delete: `Sources/BrahmaAppModel/Engine/EngineHost.swift` and its takeover tests (`EngineHostTests`, the takeover cases of `AppModelEngineTests`, replaced by `EngineConnectionTests`); the `BRAHMA_ENGINE_MODE=embedded` switch.
- Modify:
  - `AppModel.swift`: remove `ticksSinceTakeoverCheck`, `retryTakeover` and `restartEngine`; `engine: EngineHost?` becomes `engine: EngineConnection?`; `restore` uses the **async** `EngineSuspension.withEngineSuspended` off the MainActor (ruling 11); `reopenStore` opens **`.refuseIfPending`** in service mode (ruling 8: the service is the only migrator; it migrates the restored database when it resumes).
  - `AppModel+Secrets.swift`: `loadSecrets` becomes IPC `LoadSecrets(interactive: true)`; `secretsBanner` comes from `status.secretsHeldNames`.
  - `AppModel+Work.swift`: `retryEngine` becomes IPC `Recheck`.
  - `MenuBar/MenuBarSummary.swift`.
  - `BrahmaApp/AppDelegate.swift`: boot = **connect first** (ruling 8); then install or `ensureCurrent` (`needsOwner` → Settings › Engine asks, ruling 9). On `buildMismatch` the app opens its Store `.refuseIfPending`, never `.apply`, shows "update pending", and sends `RestartForUpgrade` until the new service is running. Quit leaves the service running (RQ1). ⌥ Quit sends `Shutdown(now)` and waits at most 15 s for the reply; then the app quits anyway and leaves the service to finish or to launchd (it never SIGKILLs it; that is `brahma engine kill`) (ruling 18). STOP EVERYTHING writes the stop row through the app's own Store and signals the groups as today, with only the bounded send-only nudge over IPC, so it works with a wedged service. `.newerSchema`/`.migrationPending` handling unchanged.
  - `Views/EngineBanner.swift`, `Views/MenuBarContent.swift`, `Harness.swift` (`engine=service`).

**Interfaces:**
- `@MainActor @Observable public final class EngineConnection { public private(set) var status: EngineStatus; public private(set) var report: EngineStatusReport?; public init(paths: BrahmaPaths, client: EngineClientProtocol, installer: ServiceInstalling?); public func start() async; public func recheck() async -> DoctorReport?; public func loadSecrets(ownerKey: Data) async throws; public func shutdown(timeout: Duration) async; public func nudge() }`
- `public enum EngineStatus { starting, service, suspended(String), stopping, stopped, updatePending, crashLoop, failed(String) }`, mapped from `ServiceState` by a table.
- All service-supplied text reaches views only through Plan G's gated display types. `DisplayLintTests` and its baseline are unchanged.

- [ ] **Step 1: Write `EngineConnectionTests`:** `mapsEveryState` (including `waitingForLock`), `reconnectsWithBackoff`, `buildMismatchShowsUpdatePendingAndRequestsRestart`, `appDoesNotMigrateUnderOlderService` (a database with a pending migration and an older service: the app opens `.refuseIfPending` and migrates nothing), `ensureCurrentAsksBeforeRepointing`, `restoreRunsOffMainActor`, `secretsBannerFromServiceStatus`, `recheckUsesService`, `quitLeavesServiceRunning`, `optionQuitShutsDownBounded`, `stopEverythingWorksWithWedgedService`, `serviceTextIsGated` (a hostile `failed(…)` string renders only through the gated type). A `FakeEngineClient` lives in `BrahmaAppModelTests`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. The banner copy stays the same where the state is the same.
- [ ] **Step 4:** Full suite (including `DisplayLintTests`), then `scripts/make-app.sh debug && scripts/smoke-app.sh`. Expected: `SMOKE OK … engine=service`. `smoke-app.sh` runs on a scratch home with the unmanaged service (`BRAHMA_ENGINE_UNMANAGED=1`), never the LaunchAgent (ruling 9).
- [ ] **Step 5:** OWN-1 live check (owner): quit the app, the engine keeps running; the Keychain dialog from the service is answered **Allow**. The live test waits for the load result itself, not for any stderr line (spike 3 note). Record the result.
- [ ] **Step 6: Commit.**

**As built (SVC-9, 2026-12-18).**
- `EngineConnection` (`@MainActor @Observable`) replaces `EngineHost`; the app runs no engine. `start()` makes a missing owner key, connects first, then `ensureCurrent` (`needsOwner` → `repointCandidate`, Settings › Engine asks), then starts the service only when none answered: `ServiceInstaller.launch(program:)` = launchd's job (bootstrap + kickstart), or an unmanaged run when the LaunchAgent is not installed or disabled (the app never installs it on its own). It polls status every 1 s, reconnecting on the client backoff (`ReconnectBackoff`, now `package`). A service that answered before is started again only when it did not stop cleanly and launchd does not keep it (not `.loaded`); never after the owner stopped it; at most once per 20 s grace. Another build: `updatePending`, `RestartForUpgrade` once per engine build.
- Deviations from the interface: `EngineStatus` adds `waitingForLock(Int32?)` (the test list names it); `recheck()` returns the service's `DoctorLine?` (the wire carries counts, not the report), waiting at most 120 s for a fresh `doctor.at`; `loadSecrets()` reads the owner key itself (`OwnerProofKey.fromFile`); `init` also takes `installer`, `program`, `build`, `ownerKeyStore` and test seams (`sleep`, `now`).
- Store opens in service mode go through `ClientStore` (boot and `reopenStore`): `.refuseIfPending`; pending under a service of another build → `RestartForUpgrade` once, wait ≤ 30 s, else `ClientStoreError.updatePending` (boot error, schema-mismatch view); pending with no service or this build's → migrated under `withEngineSuspended`. The CLI's `openStore` uses `.refuseIfPending` while `service.lock` names a live service (carried SVC-6 note).
- Restore: `AppModel.restore` closes the store, runs `EngineSuspension.withEngineSuspended` (async) with the restore on a detached task through the new `package BackupService.restore(_:holding:)`, then reopens. Retry is the service's `Recheck` and, on a pass, the app's own `clearHoldAfterDoctor`; the service now saves the probe on a running Recheck. Load secrets: `LoadSecrets(interactive: true)` (the `engine serve` dependency now uses the interactive vault for it and answers which names it still can't read), then the app's own store reloads quietly and reads interactively only if still held. The secrets banner prefers `report.secretsHeldNames`. STOP EVERYTHING adds the bounded send-only nudge.
- Quit leaves the service running; ⌥ Quit or the menu's Stop Engine and Quit (⌥⌘Q) sends `Shutdown(now)` with a 15 s bound; a second SIGTERM/SIGINT exits at once (nothing to kill: the app is no engine). Settings › Engine is a sidebar item (`SidebarItem.settingsEngine`, `EngineSettingsPanel`), every service text through the app-wide gate (`AppModel.engineSettings`); the log tail is `logs/engine.log`.
- `EngineLock.isEngineExecutable`: `brahma` only, and not the bundle's `Contents/MacOS/Brahma` (the app's executable lowercases to `brahma`).
- `smoke-app.sh` runs under `BRAHMA_ENGINE_UNMANAGED=1`: A `engine=service` and the service still running after quit; B `engine=waitingForLock` beside `brahma run`; C takeover; D lifecycle; E quit keeps the turn running, `brahma engine stop` interrupts it; F `--smoke-stop-engine-on-quit` (stands for ⌥) stops the service and the turn. Cleanup stops this run's service.

- **Review fix-ups (SVC-9 review, 2026-12-18).**
  - B1: the boot's `ClientStore.openForBoot` checks the LaunchAgent (`ensureCurrent`) before it asks or waits under an older service; `needsOwner` ends the open with `needsRepoint` and the boot window asks the owner (Use this app's engine → `install(program:)` with the login shell's `PATH`, then the open runs again; Not now → a boot error saying why). A migration runs only inside `withEngineSuspended(requireBuild:)`: the paused service's `Welcome` build, or a live one that started meanwhile, must be this build (`EngineSuspensionError.otherBuild`, and the open looks again).
  - B2: the window shows at once; `AppDelegate.prepare()` keeps only the quick checks; `StoreBoot` (BrahmaAppModel) runs the integrity check, `ClientStore.openForBoot` and the workspaces check off the main actor, says "Starting…/Updating the engine…/Updating the database…", and hands the model over. The boot waits up to 10 min for an upgrade (`bootWait`); the reopen after a restore 30 s.
  - B3: `OwnerStopMarker` (`<run>/service.owner-stopped`) is written by the service when the owner stops it (`Shutdown`, a SIGTERM/SIGINT/SIGHUP) and removed at its start. While nothing answers, the app reads the installer again; a service the owner stopped is `stopped`; otherwise a loaded job gets `launchGrace` (20 s) for launchd, then `launch()` kickstarts it (a `busy` exit, `engine kill`, a clean exit between polls no longer leave the app at `starting`).
  - B4: `make-app.sh` stamps `<commit count>.<describe>`; `BuildStamp.order(against:)` orders by version then build number, nil when it cannot tell (`dev`, an older stamp without a number). Only an older engine gets `RestartForUpgrade`, once per launch (`UpgradeAsks.shared`, the boot's open and the connection together). A newer engine: `EngineStatus.newerEngine` ("A newer Brahma engine is running — update this app"; at boot over a newer schema, a boot error saying so). Order unknown: `otherBuild` (restart it from Settings › Engine; at boot with a pending migration, the owner's choice).
  - B5: `recheck()` returns `RecheckOutcome` (`finished`, `requested` for a service that was not running, `unfinished`, `notSent`), and Retry says which. Load secrets runs one at a time in the app (`AppModel.secretsLoadRunning`, `EngineConnection.loadingSecrets`) and in the service (`ServiceCore.loadingSecrets`: a second request is refused "already in progress").
  - B6 (note): `EmergencyStop.signalWithoutDatabase` (the boot error's stop, `brahma stop` without a database) signals the engine-lock holder only when it is a `brahma` executable outside an app bundle (`EngineLock.isEngineExecutable`). An app from before SVC-9 hosted the engine in `Contents/MacOS/Brahma` and held the lock: that app is no longer signalled by this path. The turn, check and merge groups it recorded are still signalled. Quit that app (or use its own stop) to end its engine. After SVC-9 no app holds the lock.
  - SVC-7 minors:
    - m1: `ServiceInstaller.replace` first asks a live unmanaged service to stop (`Shutdown`) and waits for `service.lock` before it bootstraps.
    - m2: `engine restart` refuses when the live service's status can't be read; tests cover the restart, the suspended refusal and the unread status.
    - m3: the parked plist is beside `LaunchAgents` only for the default home (`<home>/LaunchAgents-parked` otherwise).
    - m4: the capture log is trimmed during the run too (every 256 log lines).
  - C: tests keep defaults in memory (`DefaultsStore`, `MemoryDefaults`; no `UserDefaults` suite), and `scripts/test.sh` fails a run that makes new `brahma.tests.*`/`brahma.mapbench.*` plists in `~/Library/Preferences`. The ~4,000 left by earlier runs are the owner's to remove.
- **Fix-check minors (2026-12-18).**
  - **A switch over running work is never silent** (`EngineDrain`, BrahmaService; its one rule, `DrainWait`, is also the app's). Settings › Engine › Install, Restart, Remove and Use this app's engine, the boot's repoint choice, and `brahma engine install`, `restart` and `uninstall` all wait by default: the engine is held (`HoldForUpgrade`, a 60 s lease renewed each second: nothing new starts) until nothing `RestartForUpgrade` would wait for runs (turns, checks, merges, releases, concierge runs, main smokes, model probes), then the program is switched under the hold. Past 10 min, on a cancel (which wins over a look that finds nothing running, and is looked at once more right before the switch), or when the engine does not take the hold, nothing is switched, the hold is released and the owner chooses again. Interrupting is an explicit second choice ("Interrupt"; `--now` in the CLI).
    - The app asks first when work runs ("N turns or other work are running: wait for them to finish, or interrupt them."); it counts under the hold, so work that starts between the last status and the click is never cut. An engine that does not say how much it runs is asked about, not assumed idle (`RunningWork.unknown`), and so is one that refused the hold: asked again, with Interrupt offered.
    - **Stop stays immediate**, but the app asks first when work runs (Settings › Engine › Stop, and ⌥ Quit or Stop Engine and Quit). `brahma engine stop`, `brahma engine kill` and the emergency stop never ask or wait. Removing a login service launchd has not loaded stops nothing, so it asks nothing.
    - **Only the owner's own quit asks** (`QuitFlow`, BrahmaAppModel; `AppQuit`, its AppKit half). A logout, restart or shutdown (the quit event's `kAEQuitReason`), another program's quit (an updater's relaunch: a ⌥ held then is not for us) and SIGTERM or SIGINT never ask, never reply no, and leave the engine running. A question already open ends when the session does (`NSWorkspace.willPowerOffNotification`) or at a signal: the app quits, the engine is not stopped, unless the owner had already clicked Stop and Quit: that yes stands, the engine is told to stop, and the quit gives the request 1 s at most instead of waiting 15 s for the answer (so too when the session ends while the stop is waited for). The app menu's Quit (⌘Q) goes through `AppDelegate.requestQuit` like the menu bar's: AppKit's own `terminate`, sent while the first quit still reads what runs, exits the app at once. The alert runs from a run-loop source, so signals are heard while it is open; a second signal, or one while the app closes, exits at once.
    - The count is `HoldStatus.drainable` and `EngineStatusReport.drainable`, the latter from `Orchestrator.gauges`, a lock-held copy a busy engine still answers from. The same copy fills `runningByCompany` (it was always empty, so Settings › Engine showed 0 running turns), `lastTickAt` and `canary` (what the Store remembers, for a running engine and one just started alike), with its time, so the Sandbox canary row appears.
    - **A canary failure stands until what failed has passed** (`CanaryFailure`, the `measureMeta` row `canaryFailures`; no migration): the failed keys are kept, a key's pass (the engine's or `brahma canary run`'s) removes it in the same transaction, and no two times are compared. Another key's pass or the owner's acknowledgement does not end it. A failed key nobody asks for any more (its last agent left, another CLI build, probe set or macOS) ends once any other check has passed. The engine settles the rest at its look (each minute, and at a start): the alert is answered when no failure is left. A store written before this goes by its alert's time until the first failure or settling pass, or until a look finds every asked key verified and a pass newer than the open alert, which answers it.
    - A service that goes away during the wait is looked for a while longer (15 s, past launchd's 10 s throttle) before the wait calls it done: one that crashed, or restarted for an upgrade, comes back with its work. One its owner stopped (`OwnerStopMarker`) is done at once. The same at the first look while launchd has the job loaded (a service already in that gap); the app then asks first.
    - An engine that refuses the connection (its listen backlog is full) is tried again for 5 s, then said to be busy; the CLI does not suggest `--now` for that. The accept loop no longer pauses for a client that left before it was accepted.
    - `HoldForUpgrade` and `ReleaseHold` are open to the `cli` role too (owner proof as before; the CLI already has `Shutdown`; accepted by the controller). The app asks as `app`, a shell as `cli`.
    - `ensureCurrent` no longer rewrites on its own, over running work, a plist whose program is gone or that does not read: `needsOwner`, the same choice. It counts under a hold, kept through the rewrite.
  - **A failed install brings back what it stopped.** `ServiceInstaller.replace` loads the old plist again; when no job ends up loaded, the service it stopped (unmanaged, or the loaded job's) is started unmanaged with its own executable (`proc_pidpath`; this app's `brahma` when that is gone). The hold is released and the repoint offer stands. Putting the old job back waits for the failed one's service to go first. An unload that fails loads the job again, or the error says what state the job is in.
    - An install Login Items refuses (`.disabledByUser`) has stopped the service all the same: it runs again, unmanaged, on the new program. The mark its stop leaves (`OwnerStopMarker`) is removed whenever the stop was a switch's and not the owner's, so the app starts an engine that did not come back.
  - **Boot "Updating"** for 30 s (awake time, `StoreBoot.slowAfter`) offers Retry, Quit and Engine settings (the live engine's pid, build, state and running work, and Stop the engine now). Retry while an older engine finishes: a new ask and a new wait, as often as it is slow. Retry while waiting for running work before a repoint: that wait ends and the owner chooses again. One store open runs at a time: a Retry while the choice is being prepared opens nothing, and a second `run` waits for the live open.
  - `ClientStore`: under a service whose order cannot be told, the LaunchAgent is checked first (`needsOwner` → the repoint choice), so "restart it on this version" can never bring back the same other program.
  - `StoreError.migrationPending` and the service's refusal speak service mode (the engine service migrates when it starts on this version).
  - Tests: `TestReap.wait` replaces every bare `waitUntilExit` (an exit event, 10 s for a child already told to stop and 600 s for a command run, then SIGKILL and an issue naming the pid); `scripts/test.sh --timeout` samples the test process into the log before it stops a hung run; its prefs check also matches `brahma-test-drops-*`; `MemoryDefaults.bool` coerces like `UserDefaults`; a CLI test covers the owner-stopped marker (Shutdown and SIGTERM write it, a start clears it, SIGKILL leaves none).
  - WebKit content rule lists compile into `<home>/cache/webkit-rule-lists`, never `~/Library/WebKit/<bundle id>`. A harness launch keeps the app's keys in memory (`AppDefaults.store`). The scratch user home launcher (`CFFIXED_USER_HOME`, `-ApplePersistenceIgnoreState`) stays behind `BRAHMA_HARNESS_SCRATCH_HOME=1`: a smoke run under it still made `~/Library/Preferences/<copy id>.plist` (AppKit's keys go through cfprefsd), removed by the cleanup as before. The existing `~/Library/WebKit/dev.brahma.harness.*` folders are the owner's to remove.

### Task 20 (SVC-10): Docs, measurements, cleanup, merge

**Files:**
- Modify: `README.md` ("Running the engine": the service, `brahma engine …`, Quit vs ⌥ Quit, Login Items, logs, Keychain prompts for the helper (Allow; Always Allow is never needed), the canary re-run after the probe and R-R1, and that `(deny network*)` is the real wall with R-R1 as defense in depth (ruling 20) for Brahma's Seatbelt runs (checks, previews, release/smoke, probes, the canary's model-free layer, helpers) while a turn's Bash relies on Claude Code's sandbox (`allowAllUnixSockets: false`), proven by the owner-run live canary, the `BRAHMA_HOME` path-length limit, the update hold, and that every stamped rebuild drains the live engine (ruling 22)); `docs/superpowers/specs/2026-10-21-brahma-design-v2.md` (append an "After Plan R" note under §3.1; do not rewrite the diagram); `scripts/smoke-app.sh`.

- [ ] **Step 1:** Record in the commit body: cold `swift build` time (informational), test count per target, full-suite time, `depscan.py --graph L` (0), and the R-R2 ruling as decided.
- [ ] **Step 2:** Run `GuardAllowlistTests`, `PublicSurfaceTests`, `ModuleGraphTests`, `SafetyLintRootsTests`, `MovedPathsTests`, `CLIOutputFreezeTests` and `DisplayLintTests`, then `scripts/test.sh all --report` twice on a quiet Mac (one full suite at a time). Expected: green both times.
- [ ] **Step 3:** Whole-branch final review (Opus) against spec §5 (anti-goals) and §7 (parity), this plan's Global Constraints, rulings R-R1 and R-R2 as decided.
- [ ] **Step 4:** Red team (`redteam-outcomes.sh`, the O19 script; the screens part needs the Mac unlocked, awake and uncovered: notify the owner). Include one owner-run live canary (`BRAHMA_LIVE=1`, real `claude`): the turn layer's `engine-socket` probe is the only proof that a turn's Bash, under Claude Code's own sandbox, cannot reach the engine socket (R-R1 covers Brahma's Seatbelt runs only).
- [ ] **Step 5:** Backup bundle of all branches (`~/brahma-backups/`); squash onto local `main`; push (standing approval, cons §5.2). Ledger line with the SVC IDs.

---

## Self-review notes

- **Consolidated plan coverage:**

| Cons unit | Here |
|---|---|
| SVC-0 | this revision |
| SVC-1 | Task 1 (wip reviewed in Step 0) |
| SVC-2 | Tasks 1b, 2, 3 (8 cuts + `JSONValue`/`PlanTier`, `TurnEnvironment`, `EngineLock`; `StoppedByOwner` stays, ruling 2) |
| SVC-3 | Task 9 (registry, `setServiceHold`, `drainableWork`, shutdown fix) |
| SVC-4 … SVC-10 | Tasks 14 … 20 |
| DB1-carry, `O_CLOEXEC` | Task 16 |
| `HoldForUpgrade`/`ReleaseHold` | Task 16, R-R2 |

- **Spec coverage:** §6.1 targets → light graph (C3 supersedes the rest); §6.2 participants → cut (C3), only the registry and the shutdown fix; §6.3 Store → cut; §6.4.1–6.4.8 → 14–16; §6.4.9 → `ServiceLifecycleTests` and the Task 19 reconnect test; §6.4.10 → 16, 17, 18; §6.4.11 → spike 3, 19; §6.4.12 → 15; §6.4.13 → 17 (O-3); §6.4.14 → 19; §7 parity → 1, 9, 15–17, 20; §9 migration → 1, 17, 19, 20.
- **Consistent names:** `EngineLock`, `TurnEnvironment`, `TaskRegistry`, `setServiceHold`, `drainableWork`, `EngineClient`, `SyncEngineClient`, `LocalSocket`, `EngineService`, `EngineSuspension`, `UpgradeHold`, `HoldStatus`, `ServiceInstaller`, `EngineConnection`, `EngineStatusReport`.
- **Settled:** light graph (C3); R-R1 accepted; gates question moot (no participants); `shutdown` awaits `gateTask` and `taintRetryTask`; `EngineSuspension` in EngineClient under `BrahmaCore → BrahmaEngineClient`; O-3; spikes 2 and 3.
- **Ruled at the rev 4 review:** R-R2 accepted; `StoppedByOwner` stays; `BrahmaApp → BrahmaService, BrahmaEngineClient` accepted; `umbrellaTargets` restricted (SVC-1); the `EngineLock` surface diff accepted (SVC-2). Only OWN-2 (lease length) remains an owner option.
- **Ruled at the rev 4.1 review (independent, READY WITH EDITS):** rulings 6–23 in the revision log, each applied in the task it names; the graph needed no change.
