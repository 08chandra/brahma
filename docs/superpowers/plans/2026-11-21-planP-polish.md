# Plan P — Polish before dogfood Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Before the first dogfood run:
- every existing screen gets a polish pass against the visual-design spec, keeping its layout and content (owner decision 01:13). Hard-to-use spots go to the owner as a write-up and are not changed until approved;
- the five usability fixes the owner approved at 01:25 are built: the agent map, goal and weekly share, keyboard and VoiceOver, stuck agents and Inbox wording, and the Inbox at the top of the sidebar;
- every CLI command, kept exactly as it is, gets clear help, examples and actionable errors (owner decision 01:16);
- a deterministic goal-to-preview test runs on every task;
- the ten recurring flakes are fixed at the root, and the unit tier runs in under 90 s;
- the app updates from engine change notifications instead of a 500 ms poll.

**Architecture:**
- **Test tiers.** There are three: `.unit` (the default, no sleeps or real processes), `.process` and `.live`. Event waits and injected clocks replace sleeps, a shrink-only hygiene scan holds the line, and a `scripts/test.sh` wrapper runs each tier.
- **Change notifications.** Change topics are SQLite trigger counters, so they work across processes. R's service pushes them over its socket, and the app reloads only the snapshot parts whose topics moved. A 2 s topic poll and a 60 s full refresh are the fallback.
- **App.**
  - A frozen accessibility inventory per screen guards the layout.
  - The theme gets type and spacing scale tokens, two contrast-fixing token values (`text2`, `accentText`) and shared empty/loading/error components, enforced by a shrink-only theme lint.
  - Heavy views are measured with `--perf-bench`.
- **CLI.** The command tree is frozen by a fixture. Help text gets examples that a test parses, error messages follow one shape, and hint strings are checked to resolve.

**Tech Stack:** Swift 6.2 toolchain (manifest `swift-tools-version: 6.0`, `.macOS(.v14)`), GRDB.swift 7.x (SQLite triggers, `PRAGMA data_version`), swift-argument-parser 1.5+, Swift Testing, SwiftUI/AppKit (app targets only), bash for scripts.

**Spec:** `/Users/chandra/agent-company/.claude/worktrees/plan-refactor-polish/docs/superpowers/specs/2026-11-21-polish-design.md` (cited as *spec §n*), including its "Owner decisions, 2026-11-21" (01:13 app, 01:16 CLI and engine, 01:25 approved usability fixes U-1…U-5; spec §5.1.7). The usability review input is `docs/superpowers/specs/2026-11-21-usability-review-input.md`. It builds on the Plan R spec `2026-11-21-restructure-service-design.md` (*R §n*) and on R's plan.

**Builds on, all merged first:** 4a, C, the 4b leftovers, S and **R**. P uses these R deliverables:
- the module and test targets;
- `BrahmaTestSupport`;
- `EngineService`, which runs in process for tests;
- `EngineClient` and the `Subscribe` stream;
- `EngineConnection` and `FakeEngineClient`;
- `scripts/split-tests.sh`.

From Plan S, P relies on these:
- S moved the loopback probes for `WebAdapter`/`BackendAdapter` readiness, smoke and demo, plus `DeploySmoke`, into `brahma-helper` (S9).
- S moved `ProcessTable`, `GroupRun` and `AwakeTime` into `BrahmaSafety` (S3).
- `SafetyLintTests` applies to P's code too.

The counts in this plan were taken on `planC-collab` 91e84e9. **Task 1 Step 1 regenerates them on merged `main`.**

## Rev 2 (2026-12-18, POL-0): re-pathed onto the post-SVC layout

The consolidated plan (`plans/2026-12-15-consolidated-plan.md`, Phase 3) renames Tasks 5–20 to POL-1…POL-19 and drops R's full module split, so many paths below were wrong. This block overrides the rest of the file wherever they disagree. Tasks 1–4 are done on `main` ("As implemented (pre-R)" below).

**Where and when.**
- POL starts early (consolidated §10.2 pace rulings) on branch `planP-pol`, cut from `planR` `e9fec02e` (SVC-6 done; SVC-7 in flight on `planR`). The branch merges `planR` later, so its changes are additive and stay off `Sources/brahma/EngineCommands.swift`, `Sources/BrahmaService/Install/` and the CLI goldens.
- POL-1 and POL-2 run now. POL-3 (Task 7) waits for SVC-9, because the app is not yet a client of the service (`AppModel` still runs the engine in-process and has no `EngineClient`).

**Toolchain and models.**
- Swift 6.4.2 or later. The owner's Mac runs Xcode's Swift 6.4.4. The manifest stays `swift-tools-version: 6.0`, `.macOS(.v14)`. Every `swift` command keeps the `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` prefix.
- Every `swift test` / `scripts/test.sh` run by an agent is wrapped in `timeout 900` (§10.2 P7). Service suites carry `.timeLimit`.
- Models (§10.2 P6): Opus implements. Fable does the kernel, security and plan reviews. This replaces "Opus, per the owner's model policy" in Task 20 Step 3.
- The commit trailer is `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. The old `Claude-Session` line is dropped.

**The layout.** The module graph is `BrahmaSafety → BrahmaFoundation → BrahmaModel → BrahmaCore`. `BrahmaEngineClient` sits on Safety/Foundation/Model, below BrahmaCore, which imports it. `BrahmaService` sits on BrahmaCore and the client. There is no `BrahmaStore`, `BrahmaDomain`, `BrahmaEngine`, `BrahmaGuardTests`, `BrahmaAppTests` or `BrahmaCLITests` target (the last arrives only if SVC-7 creates it).

| Plan P path | Real path (rev 2) |
|---|---|
| `Sources/BrahmaStore/ChangeTopics.swift` | `Sources/BrahmaCore/Store/ChangeTopics.swift` |
| `Sources/BrahmaStore/Migrations.swift` (`"vP-change-topics"`) | `Sources/BrahmaCore/Store/Migrations+PlanP.swift` (`registerPlanP`, called after the last registration in `migrator()`: `registerPlanS` on this tree; after `registerPlanX4`'s `vX8-isolation` and LEAK-3's migration when those land first) |
| `Topic` "in `BrahmaStore`" | `Sources/BrahmaEngineClient/Wire/ChangedEvent.swift`, beside `ChangedEvent`. The wire and BrahmaCore both need `Topic`. The client may not import BrahmaCore, but BrahmaCore already imports the client. Putting it in BrahmaModel would widen the umbrella's public surface instead. |
| `Tests/BrahmaStoreTests/{ChangeTopicsTests,ChangeTopicsBenchTests}.swift` | `Tests/BrahmaCoreTests/Store/ChangeTopicsTests.swift`, `Tests/BrahmaCoreTests/Store/ChangeTopicsTests+Process.swift` (the bench is `.processTier`, so it gets its own suite file per the P 1–4 precedent) |
| `Restore` writes a new `changeEpoch` | `Sources/BrahmaCore/Backup/Restore.swift` (`recordRestoreEvent`) |
| `Sources/BrahmaService/ChangeFeed.swift` | unchanged. It hooks into `EngineService.swift` (`ServiceCore`). |
| `Sources/BrahmaEngineClient/Wire/Messages.swift` (`Stream.changes`, `ChangedEvent`) | `EventStream.changes` and `ServiceEvent.changed(ChangedEvent)` in `Messages.swift`. The new `RequestPolicy` row is `subscribeChanges`. The client API is `EngineClient.changes()` (`Sources/BrahmaEngineClient/ChangeEvents.swift`). |
| `Tests/BrahmaServiceTests/ChangeFeedTests.swift` | unchanged (plus `ChangeFeedTests+Process.swift` for the in-process service leg) |
| `Sources/BrahmaAppModel/Live/{ChangeSubscription,SnapshotParts}.swift` | unchanged (the `Live/` folder exists) |
| R's `EngineConnection`, `FakeEngineClient` | Neither exists. POL-3 uses `EngineClient` (SVC-9 wires it into the app) and a fake defined in `Tests/BrahmaAppModelTests`. |
| `Sources/BrahmaDomain/<Dir>/…` | `Sources/BrahmaCore/<Dir>/…` (for example `Sources/BrahmaCore/Lifecycle/Store+Control.swift` for `ownerRetryNow`) |
| `Sources/BrahmaEngine/Turns/TurnRegistry.swift` | `Sources/BrahmaCore/Turns/TurnProcess.swift` (as implemented in P 1–4) |
| `Sources/BrahmaEngine/Testing/ScriptedTurnRunner.swift`, `Tests/BrahmaEngineTests/GoldenPathTests.swift` | `Sources/BrahmaCore/Testing/ScriptedTurnRunner.swift`, `Tests/BrahmaCoreTests/GoldenPathTests.swift` |
| `Tests/BrahmaGuardTests/{UnitTierHygiene,ThemeLint,…}Tests.swift` | `Tests/BrahmaCoreTests/…` for core lints (P 1–4 precedent). App lints (`ThemeLintTests`) go in `Tests/BrahmaAppModelTests/…`. |
| `Tests/BrahmaCLITests/{CLITreeFrozen,CLIHelp,CLIErrorStyle,CLIHint}Tests.swift` + `Fixtures/cli-tree.tsv` | `Tests/BrahmaCLITests/…` if SVC-7 created that target, else `Tests/BrahmaCoreTests/CLI/…` with the fixture in `Tests/BrahmaCoreTests/Fixtures/`. The CLI goldens (`Fixtures/cli-golden/help.txt`) already freeze the help text, so Task 8's string edits regenerate them in the same commit. |
| `Tests/BrahmaAppTests/ScreenInventoryTests.swift` | `Tests/BrahmaAppModelTests/ScreenInventoryTests+Process.swift` (`.processTier`; it launches the built app through `scripts/ui-inventory.sh`) |
| `Sources/BrahmaApp/Theme/{BrahmaTheme,ThemeHex}.swift` | `Sources/BrahmaApp/Theme/BrahmaTheme.swift` and `Sources/BrahmaAppModel/Presentation/ThemeHex.swift` (the single source is already in the model target) |
| `brahma engine serve --unmanaged` (Task 18) | the SVC-7 command (whatever spelling SVC-7 lands) |

**Counts regenerated on `planR` `e9fec02e`** (they replace spec §6's `planC-collab` column):

| What | Count | How counted |
|---|---|---|
| Database tables | 152 in `sqlite_master`, which is 136 real tables once FTS virtual and shadow tables (15) and `grdb_migrations` are excluded. Each gets a topic or an `unobserved` reason (POL-1). | `Tests/BrahmaCoreTests/Fixtures/schema/golden.txt` |
| Screens | 46 top-level view files and 7 subfolders (`Changes`, `Handbook`, `Map`, `Outcomes`, `Preview`, `Refs`, `Resources`) | `Sources/BrahmaApp/Views` |
| CLI tree | 68 visible top-level entries, 222 commands with a help page, 183 of them leaves | `Fixtures/cli-golden/help.txt`. SVC-7 adds the `engine` subcommands, and POL-4 re-counts after it. |
| CLI abstracts / discussions / option help | 215 / 37 / 426 | `abstract:` / `discussion:` / `help:` in `Sources/brahma` |
| CLI error messages | 322 `fail(` + 49 `ValidationError(` | `Sources/brahma` |
| Hint strings naming commands | 287 in 121 files | string literals containing `brahma <word>` in `Sources/**/*.swift` |
| README `brahma …` lines | 213 | `README.md` |
| Test files that invoke the CLI | 34 | `Tests/` |
| Unit-tier construct baseline | 228 rows: 87 `Task.sleep`, 22 `Thread.sleep`, 21 `usleep`, 122 `Process()`, 110 shell `sleep`, 49 `Date()` deadlines, 11 port binds | `Tests/BrahmaCoreTests/Fixtures/unit-tier-baseline.tsv` |
| App polling loops | `AppModel.startPolling` 500 ms, plus `MapController` and the map panel loops (unchanged since spec §6) | `Sources/BrahmaAppModel` |

**Rows queued from other lanes** (VM and REL are on their own branches; none is merged here):
- **POL-1.** When `planX4-vm` merges, its `vX8-isolation` tables get topics: `isolationImage` → `engine`, `vmInstance` → `engine`, `isolationNotice` → `inbox`.
  - If VM lands on `main` before POL, `registerPlanP` moves after `registerPlanX4` and the three tables join vP's frozen list, since vP has not shipped.
  - If POL lands first, VM adds a `vX8-isolation-topics` migration with the three tables' triggers, copied from `ChangeTopics.triggerSQL`.
  - LEAK-3 ("migration in the same window as POL-1") follows the same rule for any table it adds. A column added to `ask` needs nothing.
  - `ChangeTopicsTests.everyTableMapped` and `everyMappedTableHasTriggers` fail until this is done.
- **POL-4.** The frozen CLI tree includes SVC-7's `engine …` rows, VM's `isolation` rows and REL's release rows, as merged.
- **POL-6.** The screen inventory includes VM's ISOLATION panel, SVC-9's Settings › Engine and REL's Updates.

**Deviations from Tasks 5–6 as written** (POL-1, POL-2):
- **Frozen list in the migration.** The migration holds its own frozen list of (table, topic) pairs and builds the triggers from it. `MigrationFreezeTests` forbids a migration from calling live code such as `ChangeTopics.map`. `ChangeTopicsTests` pins the live map, the frozen list and the schema to each other. A later lane that adds a table adds its triggers in its own migration (copied from `ChangeTopics.triggerSQL`).
- **Trigger names.** Triggers are `ct_<table>_i|u|d`. The epoch is `lower(hex(randomblob(16)))` (literal SQL, no `UUID()`).
- **`activityEvent` is cursor-polled (as implemented, POL-1).** `ChangeTopicsBenchTests` measured a trigger on `activityEvent` at 0.67 of the insert throughput without one (`message`: 0.86; gate 0.80; in memory, wall time, at a load average of ~150). Wall time proved too noisy under that load (`message` 0.77 to 1.14), so the bench now times the writing thread's CPU: `activityEvent` 0.72, `message` 0.83. Task 5's rule applies: the table has no trigger.
  - POL-1 review: the in-memory copy left out the log page the counter's update writes. The bench now runs on a file-backed WAL store in scratch, with the Store's own settings. There `message` measured 0.80, right at the gate, so `changeTopic` became `WITHOUT ROWID`: one b-tree keyed by topic, where a rowid table with a TEXT key searched its autoindex and then the table. The gate stays 0.80. `vP-change-topics` is unreleased, so the migration itself changed. With that, on file and in CPU time: `message` 0.87, 0.88 and 0.88 over three runs, `activityEvent` 0.79, 0.74 and 0.68 (still under, still cursor-polled). `message` has TEXT ids and no AUTOINCREMENT sequence, so it could not have been cursor-polled the same way.
  - Its topic (`events`) is read from its AUTOINCREMENT sequence (`sqlite_sequence`), which every insert already moves. That is the same newest-row cursor the app reads the feed by (`events(afterId:)`).
  - The `events` topic still arrives through the same feed. `ChangeTopics.cursorPolled` lists such tables.
  - The bench now fails only if a table under the gate is still trigger-mapped.
- **Unobserved tables.**
  - `companyActivity` is written by `accrueActiveTime` on every tick, so as a topic it would move every second. Views read it on their part's reload and on the 60 s safety refresh.
  - `measureCounter`, for the same reason (POL-1 review). `MeasureRecorder.record` adds every running company's active and idle seconds to it on every tick, so a `usage` push went out about once a second for as long as the engine ran. The measure views reload when `usage` moves for its other tables (`measureMeta` among them, which a reserve breach writes) and on the safety refresh. `vP-change-topics` is unreleased, so its frozen list changed with it. `ChangeTopicsTickTests.idleTicksMoveNoTopic` runs idle ticks of a running company and fails if any topic moves, which catches the next per-tick writer. With `measureCounter` mapped again it fails ("idle ticks moved [usage]").
  - The engine's internal queues and caches: `engineRequest`, `gateRequest`, `turnCredential`, `refCounter`, `taintOrder`, `memoryCursor`, and the `memoryShadow*` search shadow.
  - `changeTopic` and `changeEpoch` themselves.
  - Each has its reason in `ChangeTopics.unobserved`.
- **Dedicated read connection.** `ChangeFeed` reads `PRAGMA data_version` on a read-only connection of its own (`ChangeWatch`), not on the Store's pool. The counter is per connection, and a pool's reads move between connections.
  - The watch follows the service's Store: it is closed whenever the Store is (suspend, restore, stop), so a restore's openers check never finds it.
  - A Store reopened after a resume is read in full, and the new epoch or seqs are pushed.
  - A check holds the feed's lock only to snapshot and to apply. The I/O (open, `data_version`, the counters, a close) and the sends happen outside it, and a generation counter drops a reading taken from a source that was replaced meanwhile. So `subscribe`, `unsubscribe` and `setSource`, called from the service's actor, never wait on a read's 1 s busy timeout (POL-1 review).
  - A source a check opens is stored at once, or closed at once if the source was replaced meanwhile. `setSource(nil)` (a suspend) and `stop` wait for an open in progress, at most 2 s. So once they return nothing of the old Store's is open, and a restore's openers check right after a suspend finds the file closed (fix-check; `ChangeFeedTests.noSourceWaitsForAnOpenInProgress`). A read in progress on a stored source is waited for by GRDB itself: `DatabaseQueue.close` runs on the connection's serial queue.
- **The restore's new epoch is in the swapped-in file.** `carryForward` rotates the epoch on the staged copy, in the same transaction as the carry and before the rename, so it is atomic with the swap. `recordRestoreEvent` (step 6) rotates it once more, which is harmless. A restore whose step 6 fails still leaves a new epoch (`restoreWhoseRecordingFailsStillChangesEpoch`).
- **No tick hook.** The feed checks every 100 ms of awake time while at least one connection subscribes to `changes`. It does not also check on the engine tick: with no subscriber there is no one to push to, and while subscribed the 100 ms check already runs more often than the 1 s tick. `Orchestrator` is not touched.
- **Coalescing.** It is per subscriber, leading edge plus trailing edge. A change goes out at once, and the changes inside the next 100 ms go out as one event with the final seqs.
- **`ChangeFeed`'s API (as implemented, POL-2).**
  - `ChangeFeed(clock:trigger:coalesce:)`. The Store comes in through `follow(_ store:)` / `setSource(_:)`, not `init(store:)`, because the service's Store comes and goes.
  - `subscribe(_ id: ObjectIdentifier, send:)` and `unsubscribe(_:)` are keyed by the connection, in place of a returned token.
  - `check() -> ChangedEvent?` returns the counters when this check read new ones.
  - `stop()` ends it at the service's stop.
  - `ServiceCore.store`'s `didSet` calls `follow`. The client side is `EngineClient.changes() -> AsyncStream<ChangedEvent>`.
- **Wire and policy.**
  - `subscribeChanges` needs no proof (topic ids and counters only, no data; DB decision 3).
  - It is for the `app` and `cli` roles, and is served under a build mismatch, when unhealthy and while suspended, like the state stream. This matters because a combined `[.state, .changes]` subscription falls under the changes row, and refusing it would cost the app its state stream during an upgrade.
  - It counts toward the 16 unproved subscriptions (`maxUnprovedSubscribers`) and is exempt from the idle close, like every subscription.
  - **A new client and an older engine.** `EngineClient.events` sends one Subscribe for the union of every subscriber's streams, and an engine that predates `changes` would refuse that whole Subscribe. Its strict body check (`IPCServer.bodyIsStrict`) runs first and answers `refused("malformed request")`.
    - `Welcome` gains an optional `capabilities` list (`WireCapability.changes`). The engine fills it in; an older client ignores the key.
    - The client asks for `changes` only from an engine that lists it. Otherwise it subscribes to the rest, and only the subscribers that asked for `changes` alone end.
    - The fallback, for an engine that lists `changes` and still refuses it the way an older build does ("malformed request", or "the engine does not know that request" from a missing policy row), is the same: drop `changes` and send the Subscribe again.
    - Any other refusal (build or protocol mismatch, owner proof, the subscription cap) is not retried and ends every stream, as before.
    - Tests: `ChangeFeedProcessTests.olderEngineEndsOnlyTheChangesStream`, `olderEngineRefusalDropsOnlyChanges`, `otherRefusalIsNotRetried`.

**For POL-3 (Task 7), from the POL-2 review.** Nothing is pushed while the engine is suspended, stopped or failed, because the feed follows the service's Store and there is none open then. In those states a connected `changes` stream is silent whether or not the database changed: a CLI write or a restore during a suspend pushes nothing until the Store reopens, and only then are the full counters (and a new epoch after a restore) pushed. So the app must not take a connected but silent stream as live. It reads the engine's state from the state stream, and in any state but running it falls back to its own poll (`Store.changeSeqs()` every 2 s), as it does with no service at all.

## Global Constraints

All of Plan R's Global Constraints still apply. Copied here:
- Prefix every `swift`, `xcrun` and `codesign` command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- Core targets stay Linux-portable.
- Durations use awake or company-active time, and every clock is injected.
- Owner decisions go only through `Store.ownerDecide`, `ownerAnswer`, `ownerRescind` and `acknowledge`.
- CLI output of agent text goes through `safe()`. The app shows it with `Text(verbatim:)` or `SafeMarkdown`.
- No test touches the Keychain or launchd.
- Use Swift Testing, with one `@Suite struct <FileName>` per new file.
- Every task ends with a green `swift build` and a green full suite.
- Never `pkill`/`kill` a process you did not start.
- Every commit ends with:
  `Co-Authored-By: Claude <your actual model name> <noreply@anthropic.com>`
  `Claude-Session: https://claude.ai/code/session_01EwQXUbQgFTPnqvkUUwLRgW`

P additions:
- **UI uses BrahmaTheme** (Plan 2; `docs/superpowers/specs/2026-10-20-visual-design.md`):
  - 24 pt sidebar rows; 28 pt panel header strips with uppercase labels;
  - an accent 2 pt bar or underline marks a selection;
  - mono count chips; zebra tables;
  - no ad-hoc colors, fonts or radii.
- **Agent-facing CLI is frozen.** `brahma mcp`, `brahma hook pre-tool` and `brahma hook post-tool` keep their names and argv.
- **The CLI is frozen except for text** (decision 01:16).
  - No command is added, removed, renamed or regrouped, and no option or argument changes.
  - Exit codes, normal stdout and `--json` output stay byte-identical. Only `--help` output and stderr error text change.
- **The app's layouts are frozen** (decision 01:13).
  - Every screen keeps its panels, columns, controls, rows and order, and the sidebar keeps its 14 fixed rows.
  - The `ScreenInventoryTests` baseline (Task 10) may gain labels, help and identifiers only.
  - The only exceptions are the approved fixes U-1…U-5 (Tasks 12a–12c). Each updates the baseline in its own commit, tagged `approved U-n`. U-5 (Inbox to the top) is the only sidebar change.
- **Held review items are not built:** review #6, #7, #9, #10, #11, and the non-drawing parts of #8 and #12 (spec "Owner decisions", 01:25).
- **Usability findings are proposals.** Nothing in `docs/superpowers/audits/2026-11-planP-usability-findings.md` is built until the owner marks it `approved`.
- **Owner gates do not change.** Message edits never move a `requireOwnerShell()` or `BRAHMA_AGENT_ID` check.
- **Tests are never deleted or `.disabled`** to fix a flake. A test moved to `.process` keeps a unit-tier sibling that covers its logic.
- **Tiers.**
  - `.unit` is the default and has no trait. It allows no `Task.sleep`, `Thread.sleep`, `usleep`, shell `sleep N`, `Process()`, real port bind, or `Date()` deadline, except for entries on the shrink-only baseline (Task 1).
  - `.process` runs only when `BRAHMA_TEST_TIER` is `process` or `all`.
  - `.live` is the existing `BRAHMA_LIVE=1`.
- **S's safety lint.** P adds no `SafetyLintTests` baseline entry. `ProcessInspecting` uses `kill`/`sysctl`, which the lint does not cover. Anything needing `Process()`/`open(` goes through S's `Spawn`/`Place`.
- **Migration.** One new migration, `"vP-change-topics"`, appended after the last migration on merged `main`. Earlier migrations are never edited.
- **Pinned numbers** (each is a `static let` on the named type):

| Constant | Value | Owner |
|---|---|---|
| Unit-tier budget | < 90 s wall on an idle machine | `scripts/test.sh --report` |
| Golden-path unit test | < 30 s, ≤ 400 ticks | `GoldenPathTests.maxTicks` |
| Change feed check while subscribed | every 100 ms awake + every tick | `ChangeFeed.checkInterval` |
| Notification coalescing | ≤ 1 per 100 ms per connection | `ChangeFeed.coalesce` |
| App fallback topic poll (no service) | 2 s | `ChangeSubscription.fallbackInterval` |
| App safety full refresh | 60 s | `ChangeSubscription.safetyRefresh` |
| Notice delivery | on `inbox` topic + safety refresh | `AppModel` |
| Trigger overhead gate | insert throughput on `activityEvent`, `message` ≥ 80 % of no-trigger | `ChangeTopicsBenchTests` |
| `text2` / new `accentText` | #84919E / #609FF3 (`accent` fill stays #2D72D2) | `ThemeHex` |
| Contrast minimums | text 4.5 : 1, UI components 3 : 1 (WCAG AA) | `ThemeContrastTests` |
| `LoadingState` delay | 300 ms | `LoadingState.delay` |
| Heavy-view budgets | spec §5.1.5 table (first render 150–300 ms by view; scroll p95 ≤ 16.7 ms) | `PerfBudgets` |
| Help abstract | ≤ 80 chars, imperative | `CLIHelpTests` |
| Sleep detector in `scripts/test.sh` | awake vs wall divergence > 30 s → "machine slept during run: rerun" | script |

## Review Focus

1. **Polish quietly changes a screen.** Examples: a removed column, a reordered panel, a control moved into an overflow menu, agent text cut with no way to read the rest. Expected: the inventory diff shows only added labels and help, and full text stays reachable through `.help`. → Task 10 `ScreenInventoryTests.inventoryUnchanged`; Task 12 `TruncationTests.fullTextInHelp`. Approved changes appear only in commits tagged `approved U-n`, and Task 12a `SidebarOrderTests.inboxFirstOthersUnchanged` pins the one sidebar move.
2. **A change made by another process never shows up** (a CLI `brahma approve`, an agent's `brahma mcp` write, a restore), or the app keeps a stale Inbox count. Expected: visible within 250 ms with the service up and within 2 s without it. A restore forces a full reload. → Task 5 `ChangeTopicsTests.crossProcessWriteBumpsTopic`; Task 7 `ChangeSubscriptionTests.epochChangeReloadsAll`, `fallbackPollsWithoutService`.
3. **A new table added by a later plan is silently not observed.** Expected: the build fails until the table is mapped or marked unobserved with a reason. → Task 5 `ChangeTopicsTests.everyTableMapped`.
4. **A help example or hint names a command or option that does not exist,** or an improved error message leaks agent text unescaped or drops the original cause. Expected: every example parses, every hint resolves, `safe()` still wraps agent text, and the cause is still present. → Task 8 `CLIHelpTests.examplesParse`; Task 9 `CLIHintTests.everyHintResolves`, `CLIErrorStyleTests.causeKept`, `agentTextStillSafe`.
5. **A flake fix that only hides the race.** Examples: a longer timeout, or a test that now passes because it checks less. Expected: every fixed test asserts at least what it asserted before, plus the positive leg where one was missing. The unit tier has no wall-clock waits. → Tasks 2–4 (each fix lists the kept assertions); Task 1 `UnitTierHygieneTests.baselineOnlyShrinks`.

---

## File Structure

```
Tests/BrahmaTestSupport/TestTier.swift              TestTier, .process / .live traits
Tests/BrahmaTestSupport/EventWait.swift             Signal (continuation-backed), waitFor(_:)
Tests/BrahmaTestSupport/TemplateRepo.swift          cached git template, cp -c clone
Tests/BrahmaGuardTests/UnitTierHygieneTests.swift   + Fixtures/unit-tier-baseline.tsv
scripts/test.sh                                     tiers, --changed, --report, caffeinate, sleep detector
Sources/BrahmaDomain/Preview/PortAllocating.swift   protocol + SystemPortAllocator (was PortAllocator)
Sources/BrahmaEngine/Turns/TurnRegistry.swift       clock/sleeper seams, instance per Orchestrator
Sources/BrahmaDomain/Backup/ProcessInspecting.swift seam for WALShipper.reapStale
Sources/BrahmaDomain/Release/DevHost.swift          serve(connection:) seam
Sources/BrahmaStore/ChangeTopics.swift              Topic, map, unobserved, trigger SQL, read
Sources/BrahmaStore/Migrations.swift                "vP-change-topics"
Sources/BrahmaService/ChangeFeed.swift              data_version watch, push `changed`
Sources/BrahmaEngineClient/Wire/Messages.swift      Stream.changes, ChangedEvent
Sources/BrahmaAppModel/Live/ChangeSubscription.swift
Sources/BrahmaAppModel/Live/SnapshotParts.swift     split of Snapshot.load + dependencies
Sources/BrahmaApp/Theme/{BrahmaTheme,ThemeHex}.swift   type/spacing scale tokens, text2/accentText values
Sources/BrahmaApp/Theme/States.swift                EmptyState, LoadingState, ErrorState
Sources/BrahmaApp/Harness.swift                     --ui-inventory, --ui-state, --perf-bench
Sources/BrahmaApp/Views/**                          polish edits only (no layout change)
Sources/BrahmaAppModel/Presentation/PerfBudgets.swift
Tests/BrahmaAppModelTests/{ThemeContrastTests,TruncationTests,PresentationPerfTests}.swift
Tests/BrahmaGuardTests/ThemeLintTests.swift         + Fixtures/theme-lint-baseline.json
Tests/Fixtures/ui-inventory/<screen>.json           frozen before polish; scripts/ui-inventory.sh; Tests/BrahmaAppTests/ScreenInventoryTests.swift
docs/superpowers/audits/2026-11-planP-ui-audit.md, 2026-11-planP-usability-findings.md
Sources/brahma/*.swift                              abstracts, discussions (EXAMPLES), option help, error text only
Tests/BrahmaCLITests/{CLITreeFrozenTests,CLIHelpTests,CLIErrorStyleTests,CLIHintTests}.swift + Fixtures/cli-tree.tsv
scripts/{cli-tree,perf-bench}.sh
Sources/BrahmaEngine/Testing/ScriptedTurnRunner.swift   (package; test support for the golden path)
Tests/BrahmaEngineTests/GoldenPathTests.swift
scripts/golden-path.sh, scripts/fake-claude-roles/{ceo,lead,eng,reviewer}.sh
README.md
```

---

### Task 1: Tiers, the hygiene baseline, `scripts/test.sh`, shared-resource isolation

**Files:**
- Create: `Tests/BrahmaTestSupport/TestTier.swift`, `EventWait.swift`, `TemplateRepo.swift`, `Tests/BrahmaGuardTests/UnitTierHygieneTests.swift`, `Fixtures/unit-tier-baseline.tsv`, `scripts/test.sh`, `Sources/BrahmaDomain/Preview/PortAllocating.swift`
- Modify:
  - `Preview/Supervision.swift`: `PortAllocator.range`/`allocate` move behind `SystemPortAllocator`. `PreviewRunner` takes `any PortAllocating`, with the same default range `47100...47999`.
  - `Orchestrator+Sandbox` successor (R's `TurnLauncher`): `defaultClaudeTmpRoot` comes from `SandboxEnvironment.claudeTmpRoot`. The default stays `/private/tmp/b-<uid>`. Tests set it under the scratch root.
  - `TestScratch.swift` (the support target): the startup sweep removes only roots whose pid is dead **and** whose `.owner` marker names this checkout's path.

**Interfaces:**
- Produces:
  - `enum TestTier { static var process: Bool; static var live: Bool }`. `process` is true when `BRAHMA_TEST_TIER` is `process` or `all`. `live` keeps the existing `BRAHMA_LIVE == "1"`.
  - `extension Trait where Self == ConditionTrait { static var processTier: Self; static var liveTier: Self }`
  - `final class Signal: Sendable { func fire(); func wait() async }`, backed by a continuation and safe to fire before `wait`.
  - `func waitFor(_ signal: Signal) async`
  - `enum TemplateRepo { static func clone(into dir: URL) throws }`. It makes one `git init` plus one commit per process, then `cp -c -R`.
  - `public protocol PortAllocating: Sendable { func allocate(excluding: Set<Int>) throws -> Int }`
  - `struct SystemPortAllocator: PortAllocating { var range: ClosedRange<Int> = 47100...47999 }`
  - In test support: `RangePortAllocator(base: 47100 + (getpid() % 80) * 10, width: 10)`.
  - `scripts/test.sh [unit|process|all] [--changed] [--report]` exits with the `swift test` status. `--report` prints the 15 slowest suites and the test count per tier.

- [ ] **Step 1:** Regenerate the spec §6 counts on merged `main`. Write `unit-tier-baseline.tsv`, one `file<TAB>construct<TAB>count` row per test file per construct, with the constructs from the Global Constraints. Generate it with a scan script kept at `scripts/unit-tier-scan.sh`.
- [ ] **Step 2: Write `UnitTierHygieneTests`.**
  - `baselineOnlyShrinks`: for each unit-tier file (any file whose suite lacks `.processTier`/`.liveTier`), the current counts are ≤ the baseline's.
  - `noNewFileInBaseline`: a file not in the baseline has 0 of each construct.
- [ ] **Step 3:** Run it. Expected: PASS against the freshly generated baseline.
- [ ] **Step 4:** Implement the seams above. Then write:
  - `PortAllocatingTests.rangeAllocatorStaysInRange`;
  - `ScratchSweepTests.foreignCheckoutRootsUntouched` (a root with a live-looking marker for another path survives the sweep);
  - `SandboxEnvironmentTests.claudeTmpRootDefaultUnchanged`.
- [ ] **Step 5:** Write `scripts/test.sh`.
  - It runs `caffeinate -i` around `swift test`.
  - It records `AwakeTime`-equivalent uptime (`sysctl kern.monotonicclock_usecs` vs `date +%s`) at start and end, and prints the sleep warning when they diverge by more than 30 s.
  - It exports `BRAHMA_TEST_TIER`.
  - With `--changed`, it maps `git diff --name-only main...` source paths to their test targets and passes `--filter` per target.
- [ ] **Step 6:** Run `scripts/test.sh unit --report`. Expected: green, with a report. Record the baseline wall time in the commit body.
- [ ] **Step 7: Commit.**

### Task 2: App-model flakes: `peopleOptional`, `retryEngineClearsAccountHold`, `staleMemoryResultsDropped`

**Files:**
- Modify: `Tests/BrahmaAppModelTests/MapControllerTests.swift` (`live()` takes a `MapTestClock`), `WorkModelTests.swift:136`, `SearchModelTests.swift` (`Gate`), `Sources/BrahmaAppModel/Work/AppModel+Work.swift` (`retryEngine` uses `clock()`)

**Interfaces:**
- Consumes: Task 1 `Signal`; R's `FakeEngineClient`.

- [ ] **Step 1: `peopleOptional`** (spec §5.4 row 1). `live(_:_:people:clock:)` passes the clock to `MapController(…, clock:)`. The test pins the clock, then asserts:
  - first poll: `calls == 1`;
  - second poll, clock unchanged: `calls == 1` (kept assertion);
  - after `clock.advance(10)` and a poll: `calls == 2` (new positive leg).
- [ ] **Step 2: `retryEngineClearsAccountHold`.**
  - Use `FakeEngineClient(recheck: .passing)` and an injected `AppModel` clock. There is no engine process or lock.
  - Kept assertion: `#expect(try w.store.engineHold() == nil)`.
  - Add: `#expect(try w.store.events(...).contains { $0.text.contains("hold cleared") })`, matching today's activity text exactly. Read it from `clearHoldAfterDoctor`.
- [ ] **Step 3: `staleMemoryResultsDropped`.**
  - `Gate` gains `let waiting = Signal()`, fired inside the gate before it blocks.
  - The test awaits `gate.waiting.wait()` instead of `eventually`, with the suite's `.timeLimit(.minutes(1))` as the only bound.
  - The assertions are unchanged.
- [ ] **Step 4:** Run each test 50 times: `for i in $(seq 50); do swift test --filter '<name>' || break; done`. Then run the unit tier. Expected: 50/50, then green.
- [ ] **Step 5:** Regenerate the baseline (counts must drop). Commit.

### Task 3: Process-bound flakes: `stopKillsProcessGroup`, `demoTimeout`, `devHost…`, `realServerIfPythonAvailable`, `loopbackListenOnlyOwnPorts`

**Files:**
- Modify:
  - `Tests/.../PreviewSupervisionTests.swift`
  - `CLIAdapterTests.swift`
  - `LiveCLITests.swift`
  - `WebAdapterTests.swift`
  - `SeatbeltRunnerTests.swift`
  - `Sources/BrahmaDomain/Release/DevHost.swift`, adding `func serve(connection fd: Int32)` (`package`), which is the body of today's private `handle(_:)`
- Create: `Tests/BrahmaSafetyTests/SeatbeltProfileLoopbackTests.swift` (or the test target S created for the profile)

**Interfaces:**
- Consumes: Task 1 `PortAllocating`, `RangePortAllocator` and `.processTier`.
- First read the merged versions of these tests. S9 moved the adapters' loopback probes into the helper, so `WebAdapterTests` and `PreviewSupervisionTests` may already drive `HelperClient` fakes. Apply each fix below to the test as merged, and keep its assertions.

- [ ] **Step 1: `stopKillsProcessGroup`.**
  - Unit test `PreviewStopLogicTests.stopTerminatesThenKills`: a fake `SandboxedProcess` records `terminate(grace:)` → SIGTERM, then SIGKILL after the grace on `ManualClock`. Assert the order and the 5 s grace value.
  - The real-process test moves to `.processTier`. Its script writes `echo $! >> pids` per child, and the test reads the pids file and checks them through `ProcessTable`, not `ps`.
  - Kept assertions: three or more members, the leader alive before stop, and every member gone after.
- [ ] **Step 2: `demoTimeout`.**
  - `FakeSandboxRunner` returns `CheckOutcome(timedOut: true, output: "started\n")`.
  - Assert the `PreviewUpdate` message equals today's timeout message (read it from `CLIAdapter.runDemo`) and contains `started`.
  - Delete the `Date()` assertion. Real timeout enforcement is covered by `GroupRunTests` with a stepping clock: add `GroupRunTests.timeoutKillsOnSteppingClock` if no such test exists.
- [ ] **Step 3: `devHostServesOnlyItsFolderAndGrantsOnlyTheCopy`.**
  - The unit leg uses `socketpair(AF_UNIX, SOCK_STREAM)`, writes `GET / HTTP/1.1\r\n\r\n`, calls `server.serve(connection:)`, and reads the status line.
  - It asserts `404`, then `serve(folder: "R-1")`, then `200`. These are the same assertions as today.
  - The TCP + URLSession leg moves to `.processTier`.
- [ ] **Step 4: `realServerIfPythonAvailable`** moves to `.processTier`. It uses `RangePortAllocator`. The `port+1` assertion becomes "the second run's output contains `Operation not permitted`".
- [ ] **Step 5: `loopbackListenOnlyOwnPorts`.**
  - The unit test `SeatbeltProfileLoopbackTests.rendersOwnPortsOnly` renders `.loopbackListen(allow: true, ports: [p])` and asserts the exact `(allow network-bind network-inbound (local ip "localhost:<p>"))` line, with no line for `p+1`.
  - The kernel test moves to `.processTier, .serialized`, with a per-run nonce payload. A listener that exits 0 without the nonce is retried up to 3 times.
- [ ] **Step 6:** Run the unit tier, then `scripts/test.sh process`. Expected: both green. Run each unit sibling 50 times. Expected: 50/50.
- [ ] **Step 7:** Regenerate the baseline. Commit.

### Task 4: Containment and WAL flakes: `TurnContainmentTests`, `stalePidHandled`

**Files:**
- Modify:
  - `Sources/BrahmaEngine/Turns/TurnRegistry.swift`: inject `clock: AwakeClock` and `sleep: @Sendable (Duration) async throws -> Void` into `claim` and `waitUntilGone`. Add an instance per Orchestrator, with `TurnRegistry.shared` kept as the default.
  - `Sources/BrahmaDomain/Backup/WALShipping.swift`: `reapStale` uses `ProcessInspecting`, exposed on `WALShipper.init`.
  - `Tests/.../TurnContainmentTests.swift`, `BackupTargetTests.swift`
- Create: `Sources/BrahmaDomain/Backup/ProcessInspecting.swift`, `Tests/.../WALReapTests.swift`

**Interfaces:**
- Produces:
  - `public protocol ProcessInspecting: Sendable { func arguments(of pid: pid_t) -> [String]?; func isAlive(_ pid: pid_t) -> Bool; func signal(_ pid: pid_t, _ sig: Int32) -> Bool }`
  - `struct SystemProcesses: ProcessInspecting`, with today's `ProcessArguments.of`, `kill(pid,0)` and `kill`.
  - `WALShipper.init(…, processes: any ProcessInspecting = SystemProcesses())`.

- [ ] **Step 1: Write `WALReapTests`** (unit):
  - `staleLitestreamGetsTermThenKill`: the fake process stays alive after TERM. Assert TERM, then a `grace` sleep on the injected sleeper, then KILL, with argv re-checked before KILL.
  - `unrelatedPidNeverSignalled`.
  - `unreadablePidFileRemoved`.
  - `argvChangedBetweenChecksNotKilled`.
- [ ] **Step 2:** Run them. Expected: FAIL. Implement the seam. Run again. Expected: PASS.
- [ ] **Step 3:** `stalePidHandled` moves to `.processTier`. It passes `note: { lines.append($0) }` and prints `lines` in the `#require` message. The kept assertion is "the stale litestream was left running" → `!stale.isRunning`.
- [ ] **Step 4: `TurnContainmentTests`.**
  - `waitFailsClosedOnDeadlineAndCancellation` uses an injected `ManualClock` and sleeper, which makes it unit tier.
  - The scripts behind `pid(in:)`, `gone()` and `markerProbeMatchesOnlyThisTurnsSandbox` write a `ready` file after `sandbox-exec` applies, for example `touch ready` as the first command inside the profile. The fixed 300 ms and 50 ms sleeps go.
  - The escapee tests (spec §5.4 row) move to `.processTier`, keeping `.serialized`.
- [ ] **Step 5:** Run the unit tier and `scripts/test.sh process`. Run the unit siblings 50 times. Expected: green, 50/50.
- [ ] **Step 6:** Regenerate the baseline. Commit.

### As implemented (pre-R): Tasks 1–4

Tasks 1–4 were pulled forward and landed before Plan R. R's targets (`BrahmaDomain`, `BrahmaEngine`, `BrahmaTestSupport`, `BrahmaGuardTests`) and `FakeEngineClient` did not exist yet, so the work was adapted to the targets on `main`. Each seam is a protocol or an injected default, and no file was moved. R relocates them later.

**Paths**
- Test support went where the helpers already lived. `TestTier`, `.processTier`/`.liveTier`, `Signal`, `waitFor` and `TemplateRepo` were appended to `TestScratch.swift`, which keeps its four byte-identical copies (`TempHygieneTests.scratchSupportTwinsAreIdentical`). `RangePortAllocator` is `Tests/BrahmaCoreTests/RangePortAllocator.swift`.
- `UnitTierHygieneTests` is in `BrahmaCoreTests` and its baseline is `Tests/BrahmaCoreTests/Fixtures/unit-tier-baseline.tsv`, because `BrahmaGuardTests` does not exist yet.
- `PortAllocating`/`SystemPortAllocator` are `Sources/BrahmaCore/Preview/PortAllocating.swift`. `PortAllocator` stays as the static facade. `PortAllocator.port(for:store:allocator:)` and `PreviewRunner(…, ports:)` take the allocator.
- `ProcessInspecting`/`SystemProcesses` are `Sources/BrahmaCore/Backup/ProcessInspecting.swift`. Besides argv, alive and signal, the protocol also carries `lookup` (uid, start time), `uptime` and `pause`, because the reap reads all of them.
- `TurnRegistry` is `Sources/BrahmaCore/Turns/TurnProcess.swift`. It takes `clock: any AwakeClock` and `sleep:` as `init` arguments, not as arguments to `claim`. The per-Orchestrator instance is left to R: `ClaudeProcessRunner.registry` is still the shared default.

**Tiers**
- A process-tier test moves to its own `@Suite(.scratch, .processTier)` in `<File>+Process.swift`, never to a single `@Test` trait. This lets the hygiene scan classify whole files, and lets `scripts/test.sh process` filter by suite name.
- Controller ruling (review fix): when `BRAHMA_TEST_TIER` is unset, a plain `swift test` runs the process tier too, so every security test runs by default. The fast unit-only run is opt-in, through `scripts/test.sh unit` (`BRAHMA_TEST_TIER=unit`). `scripts/test.sh` defaults to `all`.
- The live tier keeps its existing inline `BRAHMA_LIVE` gate. The scan treats that gate the same as `.liveTier`.
- Construct patterns are shared by `scripts/unit-tier-scan.sh` and `UnitTierHygieneTests`:
  - `Task.sleep`, `Thread.sleep`, `usleep(`, `Process()`;
  - shell `sleep <digit>`;
  - `bind(`;
  - `Date().addingTimeInterval(` and `Date() <|>`.

**Seams**
- `claudeTmpRoot`: `SandboxEnvironment.current(claudeTmpRoot:)` was added, and `current` keeps `/private/tmp/b-<uid>`. The non-live tests already inject a root (`World`) or never launch a sandboxed turn, so no test call site changed. The live tests, which are owner-run, still use the default.
- Scratch sweep: each root gets a `.owner` file holding the checkout path, and the sweep removes only dead-pid roots whose marker names this checkout. A root with no marker predates the marker and goes once it is a day old.

**Task 2**
- There is no `FakeEngineClient`. `AppModel.recheckOverride` (internal) stands in for the engine's recheck, and `retryEngine` now uses `clock()`.
- The activity text is `"engine resumed"`, from `Store.clearHold`, which `clearHoldAfterDoctor` calls.

**Task 3**
- The stop's TERM, grace and KILL logic was extracted to `GroupStop.stop` in `Spawn.swift`, with uptime and pause injected. `PreviewStopLogicTests` drives it on a manual clock.
- `demoTimeout` uses `FakeSandbox.scriptedRun` and has no `Date()` assertion. Enforcement is covered by the new `GroupRunTests.timeoutKillsOnSteppingClock` (process tier).
- `DevHostServer(unlistened:)` plus `serve(connection:)` carry the socket-pair unit leg. The TCP leg is `LiveCLIProcessTests.devHostServesOverTCP`.
- `realServerIfPythonAvailable` keeps `exitCode != 0` and adds the `Operation not permitted` check.
- The kernel loopback test, and the two whole-toolchain builds (`swiftBuildAndXcodebuildUnderToolchain`, `swiftBuildChecksStillWorkUnderTheCheckReadScope`), are in `SeatbeltRunnerProcessTests`.

**Task 4**
- The whole `TurnContainmentTests` suite is `.processTier, .serialized`, because every test left in it spawns.
- Its pure tests moved to `TurnContainmentLogicTests` (unit): the registry wait on `ManualAwakeClock`, the records, the sweep over a given table, and the self-test backoff.
- The 300 ms, 100 ms and 50 ms fixed sleeps became event waits:
  - the argv reads as the exec'd command, which happens after `sandbox-exec` has applied its profile;
  - an atomically renamed ids file.

**Security tests and their tiers.** All of these run in `scripts/test.sh process` and `all`:
- `TurnContainmentTests` (process);
- `SeatbeltRunnerProcessTests` (process);
- `BackupTargetProcessTests.stalePidHandled` (process);
- `WebAdapterProcessTests` (process).

Their unit siblings run in the default tier:
- `TurnContainmentLogicTests`;
- `SeatbeltProfileLoopbackTests`;
- `WALReapTests`;
- the rest of `SeatbeltRunnerTests`.

**Extra flakes (outside the plan's list)**

These moved to the process tier. Every assertion was kept, and each test's unit siblings stay in the default tier.
- `highlighterFuzz`: the outputs stay unit. The 1 s per-input budget is `CodeHighlighterTimingTests.highlighterFuzzWithinBudget`, which runs the same body.
- `asyncSlots…` and `offPoolThreadsAreCapped`: the whole `HelperPoolStarvationTests` suite moved.
- `helperBoundHoldsWhilePoolStarved` and `misbehavingHelperNeverYieldsSuccess` are in `HelperClientProcessTests` (security).
- `acceptLoopServesAndStopsCleanly` is in `GatewayServerProcessTests`.
- `keyNowhereAfterTurn`: the whole `GatewayKeyLeakTests` suite moved (security). Its own doc already called it process tier.
- `stopHaltsRunningDemo` and `stopCancelsCLIStartInFlight` are in `DemoProcessTests`.

These stay open:
- `helperIsBuilt`: it fails only while another build rewrites `.build` in the same checkout.
- `boardReloadsOffTheTick`: it needs a clock seam in `ChangesTabModel`'s board loop.
- `becomesRunningWhenReachable` and `smokeResultsRecorded`: not reproduced.
- `smokeGoesThroughHelperOnce` and `poolLimitsConcurrency`: both failed in the load-50 full run.

### Task 5: Change topics (migration, map, triggers)

**Files:**
- Create: `Sources/BrahmaStore/ChangeTopics.swift`, `Tests/BrahmaStoreTests/{ChangeTopicsTests,ChangeTopicsBenchTests}.swift`
- Modify: `Sources/BrahmaStore/Migrations.swift` (`"vP-change-topics"`), and `Restore` (it writes a new `changeEpoch` after replacing the DB)

**Interfaces:**
- Produces:
  - `public enum Topic: String, CaseIterable, Codable, Sendable { case companies, agents, turns, messages, work, inbox, preview, releases, resources, handbook, memory, usage, engine, events }`
  - `public enum ChangeTopics { static let map: [String: Topic]; static let unobserved: [String: String] /* table → reason */; static func triggerSQL(table: String, topic: Topic) -> [String]; }`
  - `extension Store { public func changeSeqs() throws -> (epoch: String, seqs: [Topic: Int64]) }`
  - The migration creates the two tables of spec §5.5, seeds one row per `Topic` with `seq = 0`, writes `changeEpoch` with a new UUID, and creates three triggers (INSERT, UPDATE, DELETE) per mapped table.

- [ ] **Step 1: Write the tests:**
  - `everyTableMapped`: every table in `sqlite_master` (excluding `sqlite_%`, `grdb_%` and FTS shadow tables) is in `map` or `unobserved`.
  - `insertUpdateDeleteBumpOnce`: one row write bumps its topic by exactly 1 and the others by 0.
  - `crossProcessWriteBumpsTopic`: a second `Store` instance on the same file (standing in for another process) writes, and the first reads the bumped seq.
  - `rollbackDoesNotBump`.
  - `restoreChangesEpoch`.
  - `ChangeTopicsBenchTests.triggerOverheadWithinGate` (`.processTier`): 10,000 inserts into `activityEvent` and `message` with and without triggers (an in-memory copy of the schema). Ratio ≥ 0.80. If it fails, move that table to `unobserved` with reason "cursor-polled (bench)", and the app keeps its cursor for it (Task 7).
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. The map is generated from merged `main`'s table list in Step 1, and every table gets a decision.
- [ ] **Step 4:** Run the store tests, `RestoreTests`, `StoreMigrationTests` and the full suite. Expected: green.
- [ ] **Step 5: Commit.**

### Task 6: `ChangeFeed` in the service

**Files:**
- Create: `Sources/BrahmaService/ChangeFeed.swift`, `Tests/BrahmaServiceTests/ChangeFeedTests.swift`
- Modify: `Sources/BrahmaEngineClient/Wire/Messages.swift` (`Stream.changes`, `ChangedEvent`), `EngineService.swift` (owns a feed, hooks the tick and subscribers)

**Interfaces:**
- Produces:
  - `public struct ChangedEvent: Codable, Equatable, Sendable { public var epoch: String; public var seqs: [Topic: Int64] }`
  - `final class ChangeFeed { init(store: Store, clock: AwakeClock, trigger: ChangeFeedTrigger = .timer(.milliseconds(100))); func check() -> ChangedEvent? /* nil when data_version and seqs unchanged */; func subscribe(_ send: @escaping @Sendable (ChangedEvent) -> Void) -> SubscriptionToken }`. It coalesces to ≤ 1 per 100 ms per subscriber.
  - `ChangeFeedTrigger.manual` exists for tests.

- [ ] **Step 1: Write the tests:**
  - `unchangedDataVersionReadsNothing`: a spy counts `changeTopic` reads, and the count is 0 when `PRAGMA data_version` did not move.
  - `externalWritePushesTopics`.
  - `coalescesBursts`: 50 writes within 100 ms on `ManualClock` produce one event with the final seqs.
  - `subscriberGetsCurrentSeqsOnSubscribe`.
  - `serviceStreamDeliversChanged`: the in-process service and an `EngineClient` subscribed to `.changes`, then a write through a second `Store`, then an event.
- [ ] **Step 2:** Run them. Expected: FAIL. Implement. Run again. Expected: PASS.
- [ ] **Step 3: Commit.**

### Task 7: App consumes change notifications

**Files:**
- Create: `Sources/BrahmaAppModel/Live/ChangeSubscription.swift`, `Live/SnapshotParts.swift`, `Tests/BrahmaAppModelTests/ChangeSubscriptionTests.swift`
- Modify:
  - `AppModel.swift`: `startPolling` becomes `startUpdates(mode:)`. `updateMode: UpdateMode` (`.notifications` default, `.polling` keeps today's 500 ms loop).
  - `Live/Snapshot.swift`: `load` composes the parts and is kept for `.polling` and the safety refresh.
  - `Map/MapController.swift`: polls on the `messages`/`agents`/`work` topics instead of its timer while subscribed.
  - `Chat/ChatModel.swift` (refresh on `messages`).

**Interfaces:**
- Consumes: Task 6 `ChangedEvent`, R's `EngineConnection`.
- Produces:
  - `enum SnapshotPart: CaseIterable { companies, selectedAgents, channels, work, preview, releases, resources, lastTurns, usage, engine }`
  - `SnapshotParts.dependencies: [SnapshotPart: Set<Topic>]` and `static func load(_ parts: Set<SnapshotPart>, into: inout Snapshot, store: Store, selectedCompanyId: String?) throws`
  - `@MainActor final class ChangeSubscription { init(connection: EngineConnection?, store: Store, clock: AwakeClock); var onChange: (Set<Topic>, _ epochChanged: Bool) async -> Void; func start(); func stop() }`. It follows the service stream when one is connected, else polls `store.changeSeqs()` every 2 s, and always runs a full refresh every 60 s.

- [ ] **Step 1: Write the tests** (`FakeEngineClient` and `ManualClock`):
  - `onlyChangedPartsReload`: a `work` bump reloads `.work` only (a spy counts `SnapshotParts.load` calls per part).
  - `eventsTopicAdvancesActivityCursor`.
  - `messagesTopicRefreshesChat`.
  - `epochChangeReloadsAll`, which also re-seeds the cursor.
  - `fallbackPollsWithoutService`: no connection, the clock advances 2 s, a topic read happens.
  - `safetyRefreshEvery60s`.
  - `noticesDeliveredOnInboxTopic`.
  - `pollingModeUnchanged`: `.polling` runs today's tick every 500 ms.
- [ ] **Step 2:** Run them. Expected: FAIL. Implement. Run again. Expected: PASS.
- [ ] **Step 3:** Measure with the app against a demo home (`scripts/seed-demo.sh`): count `Snapshot` part loads per minute while idle, and the change-to-screen latency for `brahma approve` from Terminal, read from a timestamped log line. Record both in the commit body. Expected: ≤ 1 full load per minute idle, ≤ 250 ms.
- [ ] **Step 4:** Run the full suite and `scripts/smoke-app.sh`. Expected: green, `SMOKE OK`.
- [ ] **Step 5: Commit.**

### Task 8: CLI tree freeze, help text and examples

**Files:**
- Create: `Tests/BrahmaCLITests/{CLITreeFrozenTests,CLIHelpTests}.swift`, `Tests/BrahmaCLITests/Fixtures/cli-tree.tsv`, `scripts/cli-tree.sh` (walks `--help` recursively and prints `path<TAB>options<TAB>arguments`, with no prose)
- Modify: `Sources/brahma/*.swift`, changing `abstract:`, `discussion:` and `help:` strings **only**

**Interfaces:**
- Produces: `enum CommandTree { static func all() -> [(path: [String], type: ParsableCommand.Type)] }`, a test helper that walks `Brahma.configuration` including hidden commands.

- [ ] **Step 1:** Run `scripts/cli-tree.sh` on merged `main` and write `cli-tree.tsv`. Record the counts (top-level entries, leaves, abstracts, discussions, option help) in the commit body.
- [ ] **Step 2: Write the tests:**
  - `CLITreeFrozenTests.treeMatchesFixture`: `CommandTree.all()` plus each command's option and argument names equal the fixture.
  - `CLIHelpTests.everyCommandHasAbstract`: non-empty, ≤ 80 characters, first word is an imperative verb from a fixed list (Show, List, Set, Add, Remove, Create, Approve, Answer, Run, Stop, Resume, Hire, Kill, Pause, Wake, Move, …; extend the list when a real abstract needs it).
  - `everyLeafHasExamples`: the `discussion` contains `EXAMPLES:` followed by 1–3 lines starting with `brahma `.
  - `examplesParse`: every example line parses with `Brahma.parseAsRoot`.
  - `destructiveCommandsWarn`: `kill`, `stop`, `restore`, `grants revoke`, `secret rm`, `resource purge` and `memory` delete each say what cannot be undone.
  - `optionHelpStatesUnits`: options whose names end in `-minutes`, `-seconds`, `timeout`, `cap`, `share` or `weight` mention a unit or range.
- [ ] **Step 3:** Run them. Expected: `treeMatchesFixture` PASS, the others FAIL with a list.
- [ ] **Step 4:** Rewrite the strings. Add the root `discussion` "Start here: brahma status · brahma inbox · brahma why <company> · brahma doctor". Keep the root's flat list and order. Use seeded demo names in examples (`acme`, `@eng-1`, `A-3`).
- [ ] **Step 5:** Run the tests and the full suite. Tests that snapshot `--help` text get the same string updates, counted in the commit body. Expected: green, and `treeMatchesFixture` still PASS.
- [ ] **Step 6: Commit.**

### Task 9: CLI error messages and hint strings

**Files:**
- Create: `Tests/BrahmaCLITests/{CLIErrorStyleTests,CLIHintTests}.swift`, `Fixtures/cli-error-allowlist.tsv`
- Modify: `fail(`/`ValidationError(` literals in `Sources/brahma` (204 + 34 on `planC-collab`); `description`s of `StoreError`, `WorkError` and `RestoreError` printed verbatim by the CLI; stale hint strings found in Step 3; `README.md` (CLI section: the stale "This is Plan 3a" header, a "Start here" block, and examples)

**Interfaces:**
- Consumes: Task 8 `CommandTree`.

- [ ] **Step 1: Write `CLIErrorStyleTests`.**
  - `everyErrorSaysWhatToDo`: each literal argument of `fail(`/`ValidationError(` ends with a sentence that starts with Run/Open/Use/Check/Try/Set/Ask/Wait or contains a quoted `'brahma …'`, unless it is listed in `cli-error-allowlist.tsv` with a reason. The allowlist is shrink-only.
  - `causeKept`: for 10 representative errors (doctor fail, owner key missing, engine running, database check failed, not found, forbidden, invalid timezone, no such company, secret held, merge refused), the new message still contains the original cause text. Use golden strings.
  - `agentTextStillSafe`: an error built from an agent-controlled name containing `\u{1b}[31m` and `\n` prints escaped.
  - Exit codes are unchanged for the same 10 cases.
- [ ] **Step 2: Write `CLIHintTests.everyHintResolves`.** Scan string literals in `Sources/**/*.swift` and `README.md` for `brahma ([a-z][a-z-]*)( [a-z][a-z-]*)*( --[a-z-]+)*`. The longest command prefix must exist in `CommandTree`, and each `--option` must exist on it. `mcp` and `hook` are excepted.
- [ ] **Step 3:** Run them. Expected: FAIL with lists.
- [ ] **Step 4:** Rewrite the messages to the spec §5.2 shape: `brahma: <what failed>: <why>. <what to do>`. Fix stale hints. Update the README's CLI section. Tests asserting stderr text get the same updates, listed in the commit body.
- [ ] **Step 5:** Run the tests and the full suite. Expected: green, and `CLITreeFrozenTests` still PASS.
- [ ] **Step 6: Commit.**

### Task 10: UI audit and the frozen screen inventory

**Files:**
- Modify: `Sources/BrahmaApp/Harness.swift`. Add `--ui-inventory <out.json>`, which walks the key window's accessibility tree and writes role, identifier, label and order, with no values, then quits. Add the states `--ui-state=empty|loading|error|long` (it seeds or injects through the existing harness: a fresh home, a slowed store, a failing store, generated long content).
- Create: `scripts/ui-inventory.sh` (every screen × state, through the existing `--select` targets), `Tests/Fixtures/ui-inventory/*.json`, `Tests/BrahmaAppTests/ScreenInventoryTests.swift` (`.processTier`; it launches the built app), `docs/superpowers/audits/2026-11-planP-ui-audit.md`

**Interfaces:**
- Produces:
  - the frozen inventory baseline;
  - the audit sheet, whose rows have the columns screen, state, finding, rule, class (Polish/Usability/Perf) and screenshot path.

- [ ] **Step 1:** `scripts/make-app.sh debug`, then `scripts/ui-inventory.sh --write-baseline`. Commit the baseline **before any visual change**.
- [ ] **Step 2: Write `ScreenInventoryTests.inventoryUnchanged`.** It runs the script without `--write-baseline` and diffs the result. Allowed: added labels, help and identifiers. Anything else fails, and the diff is printed. Run it. Expected: PASS.
- [ ] **Step 3:** Run `scripts/ui-snapshot.sh` for every screen × state of spec §5.1.1, and read every PNG. Fill the audit sheet against spec §5.1.2–§5.1.5 and the visual-design spec lines. Add the review's 12 "Quick polish" items, plus the drawing-only parts of review #8 and #12, as Polish rows citing `review QP-n` / `review #8`. Classify each finding. A finding that changes content, location or flow is **Usability**, never Polish.
- [ ] **Step 4: Commit** the audit sheet, its screenshots (`docs/superpowers/audits/img/`) and the harness flags.

### Task 11: Usability write-up for the owner (owner-gated)

**Files:**
- Create: `docs/superpowers/audits/2026-11-planP-usability-findings.md`

**Interfaces:**
- Consumes: Task 10's audit rows classed **Usability**.
- Produces: the owner-facing file in the spec §5.1.6 format.

- [ ] **Step 0:** Seed the file from `2026-11-21-usability-review-input.md`.
  - Entries U-1…U-5 have status `approved (owner 2026-11-21 01:25)`, each linked to Task 12a, 12b or 12c.
  - Review #6, #7, #9, #10, #11 and the held parts of #8 and #12 have status `proposed` (*held at 01:25*), with the review's own screen, problem, why, fix and effort.
- [ ] **Step 1:** For each new Usability row from Task 10's audit, write one entry:
  - **Screen:** the view and state, plus a snapshot path.
  - **Problem:** one sentence.
  - **Why:** the evidence, such as clicks or steps counted, a misleading label, a hidden state, an error without a next step, or a citation to the analysis.
  - **Proposed fix:** the smallest change, with an ASCII before/after sketch.
  - **Effort:** S, M or L.
  - **Status:** `proposed`.

  Order the entries by impact on the dogfood week, highest first. Leave out any navigation restructure (decision 01:13).
- [ ] **Step 2:** Check that no polish task touches a screen element named in a `proposed` entry's fix. List those elements at the top of the file under "Hold: do not polish". Tasks 13–15 skip them.
- [ ] **Step 3: Commit**, then tell the controller that the file is ready for the owner. **Do not build any entry.** If an entry is marked `approved` before Task 15 ends, the controller appends a task for it. Later approvals become a follow-up plan.

### Task 12: Theme tokens, contrast, shared states, theme lint

**Files:**
- Modify: `Sources/BrahmaApp/Theme/BrahmaTheme.swift` and `ThemeHex` (wherever 4b put the single source). Add the type and spacing scale tokens of spec §5.1.2. Set `text2` = #84919E, add `accentText` = #609FF3, and add `killedName` (= `text2` + strikethrough modifier).
- Create: `Sources/BrahmaApp/Theme/States.swift`, `Tests/BrahmaAppModelTests/ThemeContrastTests.swift` (tests `ThemeHex` in the model target), `Tests/BrahmaGuardTests/ThemeLintTests.swift`, `Fixtures/theme-lint-baseline.json`, `Tests/BrahmaAppModelTests/TruncationTests.swift`

**Interfaces:**
- Produces:
  - `BrahmaTheme.Font.{label, panelTitle, body, bodyStrong, mono, monoSmall, companyName}`
  - `BrahmaTheme.space{XXS=2, XS=4, S=8, M=12, L=16}`, keeping existing names as aliases where the values match
  - `struct EmptyState: View { init(_ text: String) }`
  - `struct LoadingState: View { static let delay: Duration = .milliseconds(300) }`
  - `struct ErrorState: View { init(_ message: String, retry: (() -> Void)?) }`
  - `enum ThemeContrast { static func ratio(_ a: String, _ b: String) -> Double; static let allowedPairs: [(text: String, background: String, kind: Kind)] }`
  - `enum TruncatedText { static func cell(_ s: String) -> (shown: String, help: String) }`. This is the model-side helper for one-line cells. The help always carries the full verbatim text.

- [ ] **Step 1: Write the tests:**
  - `ThemeContrastTests.textPairsMeetAA` (≥ 4.5) and `componentPairsMeet3to1`.
  - `disallowedPairsListed`: `text2` on `bg4` is not in `allowedPairs`.
  - `measuredValues`: `ratio("84919E","1A2129")` is between 5.03 and 5.05, and `ratio("609FF3","2A3540")` is between 4.60 and 4.62.
  - `ThemeLintTests.baselineOnlyShrinks` and `noNewFileHits`.
  - `TruncationTests.fullTextInHelp`.
- [ ] **Step 2:** Run them. Expected: the contrast tests FAIL (old `text2`). Generate the lint baseline. It is expected to be non-empty.
- [ ] **Step 3:** Change the token values. Add the states and tokens. Replace every `accent` used as a text colour with `accentText`, which `grep` lists. On `bg4` rows use `text1` for tertiary text.
- [ ] **Step 4:** Run the tests and `ScreenInventoryTests`. Take before/after snapshots of Mission Control, Backlog and Inbox for the owner. Expected: PASS, with the inventory unchanged.
- [ ] **Step 5: Commit**, with the before/after PNG paths in the body. This is the one commit to revert if the owner vetoes the lighter `text2`.

### Task 12a: Approved fixes U-1, U-2, U-5 — map, goal, weekly share, Inbox at the top

**Files:**
- Modify:
  - `Sources/BrahmaApp/Views/MissionControlView.swift` (U-1)
  - `Sources/BrahmaApp/BrahmaApp.swift` (the Window › Agent Map item, if needed)
  - `Views/TopBar.swift` (U-2 goal)
  - `Views/BudgetView.swift` and `Sources/BrahmaAppModel/Budget/BudgetModel.swift` (U-2 weekly share)
  - `Views/Sidebar.swift` (U-5)
  - `Tests/Fixtures/ui-inventory/*.json`: the baseline update is tagged `approved U-1`, `U-2` or `U-5` in the commit body
- Create: `Tests/BrahmaAppModelTests/{WeeklySharePanelTests,SidebarOrderTests}.swift`

**Interfaces:**
- Consumes: `store.weeklyShare()` and `store.setWeeklyShare(_:)` (the same calls as `brahma settings share`), and `AgentMapPanel(model:)` with its `windowId`.
- Produces:
  - `BudgetModel.weeklyShare: Double { get }` and `func setWeeklyShare(percent: Int) async`. It clamps to 10…100 in steps of 5, with the same validation as the CLI. On error it sets `errorMessage` with the CLI's message text.
  - `SidebarLayout.fixedRows: [SidebarItem]`, the model-side order used by the view and by ⌘1…⌘9: `[.inbox, .inboxGrants, .inboxDigest, .missionControl, .activity, .agents, .backlog, .board, .releases, .handbook, .resources, .budget, .companySettings, .settingsBackups]`.

- [ ] **Step 1: Check what 4b's leftovers did.** If `MissionControlView` already hosts `AgentMapPanel`, U-1 is the **Open map** header button plus **Window › Agent Map** (⌘⇧M). Otherwise mount `AgentMapPanel(model:)` in the AGENT MAP slot and delete the placeholder and its "MAP VIEW COMING SOON" text. Record which case applied in the commit body.
- [ ] **Step 2: Write the tests:**
  - `WeeklySharePanelTests.readsStoreValue`.
  - `setWritesSameAsCLI`: after `setWeeklyShare(percent: 40)`, `store.weeklyShare() == 0.40` and the activity line equals the CLI's.
  - `clampsAndSteps` (7 → 10, 43 → 45).
  - `SidebarOrderTests.inboxFirstOthersUnchanged`: `SidebarLayout.fixedRows` minus Inbox, Grants and Digest equals today's 11-row order.
  - `goalLineIsVerbatimAndTruncated` (the top-bar model string; `.help` carries the full goal).
- [ ] **Step 3:** Run them. Expected: FAIL. Implement:
  - the GOAL key-value in top bar row 2, read-only, `Text(verbatim:)`;
  - the WEEKLY SHARE panel first on Budget, with the spec §5.1.7 help line;
  - the sidebar renders from `SidebarLayout.fixedRows`.
- [ ] **Step 4:** Run `scripts/ui-inventory.sh` and diff. Expected: only the U-1, U-2 and U-5 changes. Update the baseline. Take UI snapshots of Mission Control, Budget and the sidebar, then read them.
- [ ] **Step 5:** Run the full suite and `ScreenInventoryTests`. Expected: green.
- [ ] **Step 6: Commit** (`approved U-1, U-2, U-5`).

### Task 12b: Approved fix U-3 — keyboard and VoiceOver

**Files:**
- Modify:
  - `Sources/BrahmaApp/BrahmaApp.swift`, adding a `Commands` scene
  - `Views/TopBar.swift`, adding a search-field focus binding
  - `Views/{AgentsView,BacklogView,GrantsView,InboxView}.swift`, `Views/Handbook/{HandbookView,MemoryBrowserView}.swift`, `Views/Resources/ResourcesView.swift`: rows become `Button(.plain)`, the containers get `.onMoveCommand`, and focus rings are added
  - icon-only buttons across `Views/**`: `.isButton` traits and labels
- Create: `Sources/BrahmaAppModel/Presentation/AppCommands.swift`, `Tests/BrahmaAppModelTests/AppCommandsTests.swift`

**Interfaces:**
- Produces:
  - `enum AppCommand: CaseIterable { newCompany, newItem, hire, find, inbox, section(Int), stopEverything }`, with `shortcut` (⌘N, ⌘⇧N, ⌘⇧H, ⌘F, ⌘I, ⌘1…⌘9, ⌃⌥⌘.) and `func perform(on: AppModel)`.
  - `AppModel.moveSelection(_ direction: MoveDirection, in list: SelectableList)`, for the Agents, Backlog, Memory, Resources, Handbook, Grants and Inbox lists.

- [ ] **Step 1: Write the tests:**
  - `AppCommandsTests.shortcutsUniqueAndMatchSpec`.
  - `sectionNumbersFollowSidebarLayout`: ⌘1 is Inbox and ⌘4 is Mission Control, following `SidebarLayout.fixedRows`.
  - `findFocusesSearch`.
  - `moveSelectionStepsAndClamps`.
  - `inboxCommandSelectsInbox`.
  - `noShortcutCollidesWithComposer`: ↩, ⇧↩ and ⇥ are untouched.
- [ ] **Step 2:** Run them. Expected: FAIL. Implement.
- [ ] **Step 3:** VoiceOver check: run `--ui-inventory`, then confirm every row and icon button has the `button` role and a non-empty label. Encode this as `ScreenInventoryTests.everyInteractiveElementLabelled`. Expected: PASS, and the inventory diff shows only labels, traits and identifiers.
- [ ] **Step 4:** Manual keyboard pass. For each table: Tab into it, ↑/↓, Return opens, Esc closes the inspector or sheet. Record a one-line result per screen in the commit body.
- [ ] **Step 5:** Run the full suite. Commit (`approved U-3`).

### Task 12c: Approved fix U-4 — stuck agents, Inbox wording, WHY chip

**Files:**
- Modify:
  - `Sources/BrahmaAppModel/Presentation/Formatting.swift` (`BlockerText.describe`)
  - `Sources/BrahmaAppModel/Agents/AgentDetail.swift` (failure class, actions)
  - `Views/AgentsView.swift` (the inspector actions under LAST TURN)
  - `Views/InboxView.swift:137` (the internal line in `text1`)
  - `Sources/BrahmaAppModel/Inbox/InboxPresentation.swift` (`internalLine` text)
  - `Views/TopBar.swift` (WHY chip and popover)
  - `Sources/BrahmaDomain/Lifecycle/Store+Control.swift` or wherever R put the agent lifecycle Store extension (`ownerRetryNow`)
- Create: `Tests/BrahmaAppModelTests/{BlockerTextTests,StuckAgentActionsTests,InboxWordingTests}.swift`, `Tests/BrahmaDomainTests/OwnerRetryNowTests.swift`

**Interfaces:**
- Produces:
  - `BlockerText.describe(_:handles:timeZone:lastFailure:)`. The new `lastFailure: String?` defaults to nil. For `.retry` with a failure it returns `"Turn failed: \(flat(lastFailure)) — retrying at HH:mm"`, and otherwise today's text unchanged.
  - `enum FailureClass { sandboxScope, permissions, usage, network, other }` with `static func classify(_ failure: String) -> FailureClass`. It matches the engine's own fixed prefixes (`"sandbox scope:"`, …), listed from the merged code in Step 1.
  - `AgentDetail.actions: [StuckAction]`, where `StuckAction` is `retryNow` or `openPermissions`.
  - `extension Store { public func ownerRetryNow(agentId: String, now: Date) throws -> Bool }`. It is owner-only like `setPaused`, moves `blocked(.retry)` → `ready` conditionally, appends the activity line `"owner: retry now for @<handle>"`, and returns false for any other state.
  - `InboxRow.internalLine`, which becomes `"C-suite OK: @\(handle)"`.
  - `TopBarModel.whyAction`, which is `.openInbox` when the first stall reason is pending asks, else `.popover`.

- [ ] **Step 1:** Using the merged engine code, list the exact failure-line prefixes that `FailureClass.classify` maps. Write them into the test fixture.
- [ ] **Step 2: Write the tests:**
  - `BlockerTextTests.retryLeadsWithCause`, `otherBlockersUnchanged`, `causeFlattenedAndVerbatim` (a newline and an ANSI escape in the cause are flattened).
  - `StuckAgentActionsTests.sandboxScopeOffersRetryAndPermissions`, `unknownOffersRetryOnly`, `openPermissionsSelectsSettings`.
  - `OwnerRetryNowTests.retryBlockedBecomesReady`, `otherStatesRefused`, `agentCannotCall`: the `CompanyTools` surface has no path to it, and a static scan confirms it is called only from `BrahmaAppModel`.
  - `InboxWordingTests.pendingInternalLineNotGreenText` (the text and the colour token `text1`) and `recentlyDecidedStaysGreen`.
  - `whyChipOpensInboxWhenAsks`.
- [ ] **Step 3:** Run them. Expected: FAIL. Implement.
- [ ] **Step 4:** Run `--ui-inventory` and diff. Expected: only the two inspector buttons and the popover's **Open Inbox** button. Update the baseline. Take UI snapshots of an agent with a sandbox-scope failure (seed one, as the review's scratch run did) and of the Inbox, then read them.
- [ ] **Step 5:** Run the full suite. Commit (`approved U-4`).

### Task 13: Polish A — shell, Mission Control, Activity, Agents, chat

**Files:**
- Modify: `Sources/BrahmaApp/Views/{CompanyRail,Sidebar,TopBar,MenuBarContent,EngineBanner,StartupErrorView,MissionControlView,ActivityFeedView,AgentsView,ReplayView,ChatView,Composer,NewDMPicker,HireSheet,OrgPreview}.swift`, `Views/Map/{AgentMapPanel,MapHeader,MapHoverCardView,FillVacancySheet}.swift`, `Views/Preview/*`

**Interfaces:**
- Consumes: Task 12's tokens, states and `TruncatedText`. Task 11's "Hold" list.

- [ ] **Step 1:** For every audit row classed Polish on these screens, apply the fix: spacing, alignment, type scale, hairlines, chips, states, hover (`bg3`, 120 ms), focus ring, keyboard (Tab order, arrows in lists, Return opens, Esc closes), `.help` and accessibility labels on icon-only buttons, truncation per spec §5.1.4, the top-bar collapse order, and Reduce Motion. Mark each audit row `done` with its commit.
- [ ] **Step 2:** Micro-interactions per the brief:
  - activity lines flash `bg3` for 600 ms;
  - a status chip pulses only for `running`;
  - list insert and remove animate in 120–200 ms;
  - copy actions confirm inline for 1.5 s.

  All of these are off under Reduce Motion.
- [ ] **Step 3:** Run `ThemeLintTests` (its baseline must shrink, so update it down), `ScreenInventoryTests` and the full suite. Take UI snapshots of each screen and read them. Expected: green, with the inventory unchanged.
- [ ] **Step 4: Commit.**

### Task 14: Polish B — Work screens

**Files:**
- Modify: `Views/{BacklogView,BoardView,WorkComponents,ItemEditorSheet,ReleasesView,DeployCardView,HostingPanel,BudgetView,StoragePanel,SearchResultsView}.swift`, `Views/Handbook/*`, `Views/Resources/*`, `Views/Changes/*` (C), `Views/Refs/*` (C)

- [ ] **Step 1:** Run the same cycle as Task 13, Steps 1–3, for these screens.
- [ ] **Step 2: Commit.**

### Task 15: Polish C — Inbox, Grants, Digest, Settings, Backups, sheets

**Files:**
- Modify: `Views/{InboxView,AccessCardView,HumanTaskCardView,LiveCardFallbackView,GrantsView,DigestView,CompanySettingsView,BackupsView,SecretSheet,NewCompanySheet}.swift`, plus any sheet not covered by Tasks 13–14

- [ ] **Step 1:** Run the same cycle as Task 13, Steps 1–3, for these screens.
- [ ] **Step 2:** Confirm every audit row classed Polish is `done`, or moved to Usability with a reason.
- [ ] **Step 3: Commit.**

### Task 16: Heavy-view performance

**Files:**
- Modify: `Sources/BrahmaApp/Harness.swift` (`--perf-bench=<view>`: seeds spec §5.1.5's load into a temp home, opens the view, scrolls with a synthetic scroll for 5 s, and prints JSON `{firstRenderMs, p95FrameMs}` measured with `os_signpost` and 4b's `FrameStats`). Also modify the presentation builders and views that miss their budget.
- Create: `Sources/BrahmaAppModel/Presentation/PerfBudgets.swift`, `Tests/BrahmaAppModelTests/PresentationPerfTests.swift` (`BRAHMA_PERF=1`, existing `PerfGate`), `scripts/perf-bench.sh`

**Interfaces:**
- Produces: `enum PerfBudgets { static let firstRenderMs: [PerfView: Double]; static let p95FrameMs = 16.7 }`, where `PerfView` is `backlog`, `board`, `activity`, `chat`, `inbox`, `handbookPage`, `changesDiff` or `search`.

- [ ] **Step 1:** Run `scripts/perf-bench.sh` for every view and record the "before" table in the commit body.
- [ ] **Step 2: Write `PresentationPerfTests`.** For each view's presentation builder (for example `WorkPresentation.rows` for 500 items), time it with `ContinuousClock` over 20 runs. The median must be ≤ 25 % of the view's `firstRenderMs` budget.
- [ ] **Step 3:** Fix the misses using only the spec §5.1.5 allowed fixes:
  - lazy containers with stable ids;
  - presentation rows precomputed off the main actor;
  - `Equatable` views;
  - no DB read on the main actor;
  - shared cached formatters.

  **Never page or truncate what the screen shows.**
- [ ] **Step 4:** Run `scripts/perf-bench.sh` again (the "after" table), then `ScreenInventoryTests` and the full suite. Expected: every view within budget, or listed in the commit body with the reason and remaining gap. Inventory unchanged.
- [ ] **Step 5: Commit.**

### Task 17: Golden path, in process

**Files:**
- Create: `Sources/BrahmaEngine/Testing/ScriptedTurnRunner.swift` (`package`, compiled into the engine target so tests can share it), `Tests/BrahmaEngineTests/GoldenPathTests.swift`

**Interfaces:**
- Consumes: R's in-process `EngineService` (or `Orchestrator` directly), the real `CompanyTools` dispatch used by `brahma mcp`, `FakeSandbox`, `FakeHTTPProbe` or S's helper fake for loopback probes, `TestClock`, and `TemplateRepo`.
- Produces: `package final class ScriptedTurnRunner: TurnRunning { init(script: [RoleKey: [TurnScript]], tools: (Agent) -> CompanyToolDispatch) }`. A `TurnScript` is a list of `ToolCall(name: String, arguments: JSONValue)`, plus optional file writes and commits in the agent's worktree. The runner emits the stream-json result lines `StreamParser` reads.

- [ ] **Step 1: Write `GoldenPathTests.goalToPreviewAndDeployAsk`.** It is `@Test(.timeLimit(.minutes(1)))`, drives `orchestrator.tick()` up to `maxTicks = 400`, and advances `TestClock` 1 s per tick. It asserts these phases in order:
  1. The company exists with the software pack, and the org has a CEO, a lead, `@eng-1` and a reviewer.
  2. The brief exists, and the backlog has A-1 with a check spec.
  3. A-1 is leased to `@eng-1` with a worktree.
  4. A-1 is `inReview` after submit.
  5. A verification run `passed`.
  6. The review was approved.
  7. `main` contains the engineer's commit (real git `rev-parse`).
  8. The web preview is `running` at that commit.
  9. `WorkSnapshot.load(...).inbox` contains a `deploy` ask.
  10. After `store.ownerDecide(.approve)`, the release reaches `deployed` against the dev host (fake adapter).

  Each phase failure message names the phase and the last 20 activity lines.
- [ ] **Step 2: Write `goldenPathIsDeterministic`.** It runs the scenario twice in one process and asserts the same tick count per phase.
- [ ] **Step 3:** Run them. Expected: FAIL (no runner). Implement `ScriptedTurnRunner` with the role scripts inline in the test.
- [ ] **Step 4:** Run them, then `scripts/test.sh unit --report`. Expected: PASS, golden path < 30 s.
- [ ] **Step 5: Commit.**

### Task 18: Golden path, black box

**Files:**
- Create: `scripts/golden-path.sh`, `scripts/fake-claude-roles/{ceo,lead,eng,reviewer}.sh`
- Modify: `scripts/fake-claude.sh`. It dispatches to a role script by the agent's role, read through `brahma mcp`'s tools like a real agent. Its existing doctor and canary answers stay.

**Interfaces:**
- Consumes: R's `brahma engine serve --unmanaged` and today's CLI commands (unchanged).
- Produces: `scripts/golden-path.sh [--keep]`, which exits 0 on success. It prints `PHASE n OK <name>` lines, and on failure the last 50 lines of `engine.log`.

- [ ] **Step 1:** Write the script.
  - Create a temp home under a short root (`/tmp/bgp-XXXX`) with `BRAHMA_OWNER_KEY_STORE=file` and `BRAHMA_SECRET_STORE=memory`, then run `brahma owner init`.
  - Run `brahma company create … --pack software` with the Workspace profile, as `goalToLiveURL` does, because a temp home has no canary probes.
  - Start `brahma engine serve --unmanaged` with `BRAHMA_CLAUDE=scripts/fake-claude.sh`.
  - Poll `brahma items list --json` and `brahma preview list` every 1 s, for up to 240 s.
  - Check the preview with `curl -sf` (expect 200). Check that `brahma inbox` lists the deploy ask, run `brahma approve`, and check that the release is `deployed`.
  - Run `brahma engine stop`, and remove the home unless `--keep`.
  - Never kill anything but the service pid the script started.
- [ ] **Step 2:** Run `scripts/golden-path.sh`. Expected: `PHASE 10 OK release deployed` and exit 0, in about 2–4 minutes.
- [ ] **Step 3:** Add one line to the README's "Before merging a plan" section: run `scripts/golden-path.sh`.
- [ ] **Step 4: Commit.**

### Task 19: Heavy suites to budget

**Files:**
- Modify: the suites that `scripts/test.sh unit --report` lists above 10 s after Tasks 1–4. From the C2a log, expect ReviewTests, BackupTargetTests, MergeBatchTests, MergeQueueTests, SecretWireTests, SeatbeltRunnerTests, VerificationTests, MergeRecoveryTests, SessionTests and OrchestratorTests.

**Interfaces:**
- Consumes: Task 1 `TemplateRepo` and `.processTier`.

- [ ] **Step 1:** Run `scripts/test.sh unit --report` and save the slowest-15 list in the commit body.
- [ ] **Step 2:** For each listed suite:
  - git fixtures use `TemplateRepo.clone`;
  - tests that spawn real processes or `sandbox-exec` move to `.processTier`, each with a unit sibling on fakes, named `<original>_logic`;
  - commit once per suite, with the test count unchanged across tiers (`--report` prints counts per tier).
- [ ] **Step 3:** Run `scripts/test.sh unit --report` 3 times on an idle machine. Expected: each run < 90 s. Record the times. If a run is over 90 s, list the top 5 remaining suites in the commit body and continue Step 2 on them.
- [ ] **Step 4:** Cross-worktree check: run `scripts/test.sh unit` in this worktree and in a scratch clone at the same time. Expected: both green. This is the only deliberate concurrent run. Do it only when no other lane is testing.
- [ ] **Step 5: Commit.**

### Task 20: Final docs and review

**Files:**
- Modify: `README.md` (test tiers and `scripts/test.sh`, golden path, theme token notes). Append an "After Plan P" note to v2 §4.12.1 (tokens: `text2`, `accentText`) without rewriting the original.

- [ ] **Step 1:** Run the full verification:
  - `scripts/test.sh all` (with `BRAHMA_LIVE` unset);
  - `scripts/golden-path.sh`;
  - `scripts/make-app.sh debug && scripts/smoke-app.sh`;
  - `ScreenInventoryTests`;
  - `scripts/perf-bench.sh`;
  - UI snapshots of every screen, read one by one.

  Expected: all green, every budget met or explained, and the inventory unchanged.
- [ ] **Step 2:** Hand the usability file (Task 11) to the controller for the owner, with each entry's status.
- [ ] **Step 3:** Final review (Opus, per the owner's model policy) of the branch against spec §4 anti-goals, the owner decisions and the Review Focus.
- [ ] **Step 4: Commit.**

---

## Self-review notes (done inline)

- **Spec coverage:**
  - §5.1 polish: Task 10 (audit and inventory), Task 12 (tokens and contrast), Tasks 13–15 (screens), Task 16 (performance), Task 11 (usability).
  - §5.1.7 approved fixes: Task 12a (U-1, U-2, U-5), Task 12b (U-3), Task 12c (U-4).
  - §5.2 CLI: Tasks 8–9.
  - §5.3 golden path: Tasks 17–18.
  - §5.4 determinism and speed: Tasks 1–4 and 19.
  - §5.5 notifications: Tasks 5–7.
  - §6 migration: Tasks 1, 5, 8–10 and 12.
  - Owner decisions: 01:13 is covered by Tasks 10–16 with the frozen inventory. 01:16 CLI is covered by Tasks 8–9 with the frozen tree. 01:16 engine is in Plan R.
- **Execution order:** 1 → 12, then 12a, 12b, 12c, then 13 → 20. Determinism comes first, so every later task runs on a fast, stable suite. The usability write-up (Task 11) goes to the owner early, so approvals can land while polish runs.
- **Name consistency:** `Topic`, `ChangeTopics`, `ChangedEvent`, `ChangeFeed`, `ChangeSubscription`, `SnapshotPart`, `CommandTree`, `PortAllocating`, `ProcessInspecting`, `Signal`, `TemplateRepo`, `TestTier`, `EmptyState`/`LoadingState`/`ErrorState`, `ThemeContrast`, `TruncatedText`, `PerfBudgets`, `ScriptedTurnRunner`, `SidebarLayout`, `AppCommand`, `FailureClass`, `StuckAction`, `Store.ownerRetryNow`.
- **Estimated build effort:** 23 tasks (1–20 plus 12a–12c). Tasks 1, 5–7, 12, 12a–12c, 16 and 17 carry most of the design risk. Tasks 8–9 and 13–15 are long but mechanical. Roughly 12–14 implementer-days, or about 2.5 calendar weeks with review rounds.
