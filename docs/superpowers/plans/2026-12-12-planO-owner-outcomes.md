# Plan O — Owner Outcomes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **Execution:** this plan runs **subagent-driven**, on a branch cut from `main` **after Plan G is merged** (see "Order"). Tasks marked **[App]** change `Sources/BrahmaApp` and need **full Xcode** to compile and to take snapshots. Xcode is installed on the build machine. Every task's merge gate builds every target with Xcode. Model policy follows Plan X1 (owner, 2026-11-21):
> - Fable implements every task and does the routine reviews.
> - **Opus (high)** reviews the security tasks (O2, O3, O4, O5, O6, O7, O8, O9, O13, O19) and does the final review.
> - Sonnet and Haiku are never used to build or review. Haiku remains the concierge's runtime model, which is product behaviour, not a build tool.

**Goal:** Give the owner the outcomes view of their company, and safe new ways to act on it, without changing the thesis (*agents propose, the engine verifies and lands, you approve*). That means:
- a Results strip and an annotated timeline;
- a derived setup checklist;
- a readable "What needs your approval" page;
- concierge "What next?" options, filed as one Inbox ask;
- an owner-side MCP server that can read and propose, never approve;
- a redacted, shareable replay export;
- actionable macOS notifications for low-stakes asks.

**Architecture:**
- New engine logic lives in `Sources/BrahmaCore/Outcomes/`, as pure functions over `Store`. It is Linux-portable.
- The owner MCP server is `OwnerTools: MCPToolProviding`, served by the existing `MCPServer`. It runs under a new sticky `ProcessRole.ownerClient` that can never mint `OwnerPrincipal`.
- App models project everything into G's `Shown` through `AppModel.displayGate(for:)`. Views draw only `GatedText` and the G overloads.
- One additive migration: `"vO-outcomes"`.

**Tech Stack:** Swift 6 toolchain (manifest `swift-tools-version: 6.0`, `.macOS(.v14)`), SwiftPM, GRDB, Swift Testing, SwiftUI, Swift Charts (macOS 14 SDK; app target only), UserNotifications, WebKit (export preview).

**Revised after design review** of `280ad9c9` (controller adopted every change; spec §16), and again after the re-review of `df8a8640` (spec §17). Changed tasks carry a **Revision** note.

**Spec (authoritative):** `docs/superpowers/specs/2026-12-12-planO-owner-outcomes-design.md` (cited as "spec §n"). Read it before Task O0. Decisions marked "(architect's call)" in the spec are binding. Changing one needs a controller ruling.

**Owner decisions (open, 2026-12-12; the plan follows each recommended answer; spec, top section):**
1. **Owner MCP over stdio only.** No socket (O2, O3).
2. **Agent text reaches the owner's client only in `UntrustedBlock`s. Tainted bodies are withheld** (O3).
3. **Client proposals are client-authored and unverified until confirmed** (revised twice). `Sender.ownerClient(id)`, never `.owner`; born `taintedOrigin` (sticky until done; never weakened); relayed to agents with the relayed prefix and an untrusted block until confirmed; mentions inert always; the owner's **Confirm** (`confirmClientProposal`, a new owner-only API) sets `clientConfirmedAt`. Backlog only, no check, no assignee; asks are owner-only, `other` or `info` (O4).
4. **Client quotas per active day:** 20 items, 40 comments, 5 asks, 600 reads. Unconfirmed proposals count (O4).
5. **Notification Approve and Deny** (revised): an opt-in setting, off by default; `other` asks only, not high-risk, untainted at filing, not client-filed; the Mac unlocked; a token over the rendered text plus an app-held nonce (O6, O7).
6. **Phone approvals:** Phase 2, a local-network companion. No relay. Supersedes Plan X item 7. Design only here.
7. **Replay export:** items or a week. Tainted lines omitted. Paths, personal data and URLs scrubbed. Preview of the exact bytes first (O8–O10).
8. **What next: manual only** (revised): at most one open per company, counting in-flight requests; at most 3 per day; a concierge-only `propose_next` tool; the picked item is concierge-authored, "chosen by the owner" (O13, O14).
9. **Setup on the CLI:** a new `brahma setup` command. `status` is untouched (O15).
10. **Grants are rendered as they are.** No "$X" grant. Enforced dollar caps are shown separately (O11, O12).
11. **Setting changes are logged from now on** in `ownerSettingChange`. No backfill (O1, O17).
12. **Spend is shown as a share of the weekly allowance**, with `$LE` secondary (O17, O18).

A different answer changes only the tasks named.

**Order:** O0 → O1 → **O2 → O3 → O4 → O5 → O5b** (owner MCP and the merge-time config alert, highest risk) → **O6 → O7** (notification approvals) → **O8 → O9 → O10** (outward replay) → O11 → O12 → O13 → O14 → O15 → O16 → O17 → O18 → O19.
- **Risk first.** Everything that adds a channel into owner-level APIs (O2–O7) or moves data off the Mac (O8–O10) lands before any read-only view.
- **Lanes.** After O5, the notification lane (O6–O7) and the replay lane (O8–O10) touch disjoint files and may run in parallel. After O10, the pairs (O11, O12), (O13, O14), (O15, O16) and (O17, O18) may run as lanes. Every **[App]** task edits `MissionControlView.swift` or `Sidebar.swift` at one insertion point each, so merges are one at a time.
- **Independent merges.** Each task leaves `main` green and shippable. A core and CLI task never needs its **[App]** partner in order to ship.
- **Against other plans** (spec §13):
  - **After G.** The **[App]** tasks need G1 and G2. **O7 is hard-gated on G9 (`GatedNotice`) and O19 on G13 (`--ui-text-dump`)**: neither starts until that G task is on `main`. Core tasks may start earlier if the controller rules so.
  - **Independent of P.** No ThemeLint, ScreenInventory or `ui-inventory.sh` is needed.
  - **S and R** rebase as described in spec §13.

## Global Constraints

Copied from Plans 2, C, S and G (as amended) and still binding, except where Plan O amends them (marked **O**):
- Prefix every `swift`, `xcrun` and `codesign` command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. `swift build` must build **every** target in every task.
- `BrahmaCore` stays Linux-portable. **O:** `Sources/BrahmaCore/Outcomes/` imports Foundation and GRDB only. No UserNotifications, Charts, WebKit or Security in `BrahmaCore`. Keychain code lives in `BrahmaKeychain`.
- `BrahmaAppModel` keeps Plan 2's rule: Foundation, Observation and BrahmaCore only.
- **G (binding on O):** company-derived text reaches a view only as `Shown`. Only `DisplayGate` and `Shown.engine` create one. A view never reads the vault or builds a gate.
- **O:** No new file Plan O creates may have an entry in `display-lint-baseline.json`. O0 adds the assertion.
- **O:** No owner-only Store API gains a caller in `OwnerTools`, `ClientProposals` or the notification path, except `AppModel.decide` (O7). The `OwnerToolsLintTests` forbidden list is in spec §6.1.3.
- **O:** `ProcessRole.ownerClient` is sticky. Nothing lifts it, the test seam included.
- **O:** Existing CLI output is frozen. A golden test pins `brahma status`, `brahma replay`, `brahma inbox` and `brahma doctor`'s existing lines byte-for-byte (O0). Doctor may only **add** lines.
- **O:** No network listener, no outbound request, no telemetry. `NoNetworkInOutcomesTests` scans `Outcomes/` and `OwnerTools.swift` for `URLSession`, `NWListener`, `socket(` and `bind(`.
- **O (review):** Tests live in `Tests/BrahmaCoreTests` (CLI tests too, next to `LiveCLITests.swift`; there is no CLI test target) and `Tests/BrahmaAppModelTests`.
- **O (review):** `Sender.ownerClient(id)` is never privileged. Every `switch` over `Sender` handles it explicitly; a `default:` arm that gives it owner behaviour fails review.
- **O (review):** New doctor items are `warn` at most and never make `report.ok` false (`Doctor.swift:37`). A test pins this.
- **O (review):** The migration passes DB-1's `MigrationFreezeTests` (on `db1-build`: literal SQL, allowlisted types only). `"vO-outcomes"` is appended after the current last migration at rebase time and never reordered (DB1-R16: append-only in registration order). The tail conflicts with X1's `vX1-*` and S's `vS-canary-auto` are textual only.
- **No fail-open fallback.** A `nil` gate, a thrown read or a failed scrub withholds or refuses. Never write `?? raw` or `catch { return raw }`.
- **Fail-closed tests are never weakened.** Every security test pins the refusal before the success leg.
- No test touches the Keychain (`NoKeychainTests` stays green). The client-token store has an in-memory test double, as `OwnerKeyStore` does.
- Tests use Swift Testing, with one `@Suite struct <FileName>` per new test file, and `@MainActor` for app models. Process-spawning tests carry the process tier trait used by `LiveCLITests`.
- Every task ends with `swift build` green for all targets and a full `swift test` run. The known flakes from Plan G's list must pass when rerun alone. Never run two worktrees' full suites at once.
- **O — UI baselines.** **[App]** tasks take `scripts/ui-snapshot.sh` PNGs of every screen they add or change, before and after. The implementer and the reviewer both read them. **New or changed baselines are not committed by the implementer.** The controller hands the PNGs to the owner, and the owner commits them as `ui-baseline: approve Plan O <screen> (E-n)`. A task whose baseline is not yet approved is merged with its snapshot test marked `.disabled("awaiting owner baseline approval: <screen>")`, and the owner's commit re-enables it.
- Every commit message ends with:
  `Co-Authored-By: Claude <your actual model name> <noreply@anthropic.com>`

**Pinned numbers** (each a `static let` on the owning type):

| Constant | Value | Owner |
|---|---|---|
| Client token | 32 random bytes, 64 lowercase hex; held only in the Keychain (`brahma.owner-client`, account = client id, `WhenUnlockedThisDeviceOnly`); fetched by `serve --client <name>`; never in the environment, client config or history | `OwnerClientToken` |
| Client quotas per active day | items 20 · comments 40 · asks 5 · reads 600 | `OwnerClientQuota` |
| Client comment max | 4 000 characters | `OwnerClientQuota.commentMax` |
| `ownerClientCall` retention | 30 days | `OwnerClientCall.retention` |
| Notification actionable kinds | `other` only; setting off by default | `NotificationActionPolicy.kinds`, `ownerSettings.notificationActions` |
| Notification post nonce | 32 random bytes, in app memory only, per request id | `NoticeNonces` |
| Replay export max items | 20 | `ReplayExport.maxItems` |
| Replay export max bytes | 4 MiB of HTML | `ReplayExport.maxBytes` |
| What next options | 2…3; title ≤ 80; why ≤ 300 | `NextTasks.optionRange`, `.titleMax`, `.whyMax` |
| What next daily cap | 3 per company per day | `NextTasks.dailyCap` |
| What next input | ≤ 30 backlog titles, ≤ 10 merges | `NextTasks.backlogMax`, `.mergesMax` |
| Timeline window | 28 days; ≤ 5 merge annotations per window | `OutcomeTimeline.days`, `.maxMergeMarks` |
| Results shipped list | 5 newest | `OutcomeSummary.shippedShown` |
| Setup "complete" line | shown 7 days, then hidden | `SetupChecklist.completeShownFor` |

## Process

Each task runs this loop. The controller records it in `.superpowers/sdd/planO/task-<id>.md`.

1. **Implementer.** A fresh subagent gets the task text, the spec sections it cites and this plan's Global Constraints. It writes the failing tests first and runs them to see the expected failure. Then it implements, runs the focused tests, the full suite and (for **[App]**) the snapshots, and commits.
2. **Independent review.**
   - A fresh reviewer gets the diff, the spec sections and the task text, and **not** the implementer's summary.
   - It checks the Review notes, the Global Constraints and the snapshots.
   - It reports Critical, Important and Minor findings, each with file:line.
3. **Fix rounds.** At most **5**. A sixth stops the task for a controller ruling, `Ruling O<task>-<n>`, which is cited in the commit message.
4. **Merge.** The task is merged when the review is clean, `swift build` and `swift test` are green, and no lint baseline has risen.

After O19:

5. **Final review** (Opus, high). It covers the whole branch against the spec, the Review Focus below, and the red-team report.
6. **Fix wave.** Each finding becomes an item, `FW-O-<n>`. Items are fixed in rounds, at most 5. The red-team run (O19 Steps 2–4) is repeated after the last round.

## Review Focus

1. **Approval from a new channel.** Any path from `brahma owner-mcp` to `ownerDecide`, `ownerAnswer`, `acknowledge`, `approveAccess`, `revokeGrant`, `setAutonomy`, `confirmClientProposal`, a vouch, a purge or a secret. Expected: none exists, and each refuses in the `ownerClient` role. → O2 `EveryOwnerApiRefusesOwnerClientRole`, O3 `OwnerToolsLintTests`.
2. **Reaching the owner server from a turn.** Expected: refused by environment, by ancestry, by a missing or unverified Keychain token, while any live agent runs on Workspace or Full (unless the owner opted in), and absent from every compiled turn config. → O3 `OwnerServerRefusedInTurn`, O2 `weakProfileRefusesPairAndServe`, O5 `TurnConfigNeverNamesOwnerServer`.
3. **Notification approves something the Inbox button would not, or something stale.** Expected: `.actionable` implies Inbox parity, and the version is re-checked at action time. → O6 `NotificationActionPolicyTests`, O7 `DecideFromNotificationTests.staleVersionRefused`.
4. **A value, a path or tainted text leaving the Mac in an export.** Expected: scrubbed, or the export is refused whole. → O8 `ReplayScrubTests`, O9 `ReplayExportTests.secondGateRefusesWhole`.
5. **Agent text reaching the owner's client as instructions.** Expected: always inside an `UntrustedBlock`, and tainted bodies withheld. → O3 `AgentTextAlwaysWrapped`.
6. **The concierge acting.** Expected: it only returns options, the engine files the ask, and the owner's pick makes the item. → O13 `NextTasksTests.conciergeNeverFilesOrCreates`.
7. **Policy drift.** Expected: the approvals page is generated from `AutonomyPolicy.ownerRole`, and every cell matches. → O11 `everyCellMatchesOwnerRole`.
8. **Ungated draws in new views.** → O0's lint assertion; O19.

---

## File Structure

New in `Sources/BrahmaCore/Outcomes/`:

| File | Responsibility | Task |
|---|---|---|
| `OwnerSettingChange.swift` | record and `Store.recordSettingChange` | O1 |
| `OwnerClient.swift` | `OwnerClient` record, `OwnerClientToken`, `OwnerClientQuota`, `OwnerClientKeyStore` protocol, `OwnerClientPrincipal` | O2 |
| `ClientProposals.swift` | `proposeItemFromClient`, `fileClientAsk`, `commentFromClient` | O4 |
| `NotificationActionPolicy.swift` | the allowlist and the version token | O6 |
| `ReplayScrub.swift`, `ReplayExport.swift`, `ReplayHTML.swift` | scrub, build, render | O8, O9 |
| `ApprovalPolicyText.swift` | the generated policy page | O11 |
| `NextTasks.swift` | the request, prompt input, option validation, `fileNextTasksAsk`, `ownerChoose` | O13 |
| `SetupChecklist.swift` | derived stages | O15 |
| `OutcomeSummary.swift`, `OutcomeTimeline.swift` | Results and timeline | O17 |

Other new code:
- `Sources/BrahmaCore/MCP/MCPToolProviding.swift` (O3) and `Sources/BrahmaCore/MCP/OwnerTools.swift` (O3, O4, O17).
- `Sources/BrahmaKeychain/KeychainOwnerClientStore.swift` (O2).
- `Sources/brahma/OwnerMCPCommand.swift` (O2, O3), `SetupCommand.swift` (O15), `ApprovalsCommand.swift` (O11), `NextCommand.swift` (O13), `ReplayExportCommand.swift` (O9), `ResultsCommand.swift` (O17). `InboxCommands.swift` gains `choose` (O13).
- `Sources/BrahmaAppModel/Outcomes/`: `ResultsModel.swift`, `SetupModel.swift`, `ApprovalsModel.swift`, `NextModel.swift`, `ExportModel.swift`, `AppModel+NotificationDecide.swift`.
- `Sources/BrahmaApp/Views/Outcomes/`: `ResultsStrip.swift`, `OutcomeTimelineChart.swift`, `SetupCard.swift`, `ApprovalsView.swift`, `NextOptionsCard.swift`, `ReplayExportSheet.swift`.
- Tests: in `Tests/BrahmaCoreTests/Outcomes/` (CLI tests included) and `Tests/BrahmaAppModelTests/Outcomes/`.

---

### Task O0: Re-baseline, frozen-output goldens and the lint hooks

O0 changes no product code.

**Files:**
- Create: `Tests/BrahmaCoreTests/Outcomes/FrozenOutputGoldenTests.swift` with fixtures in `Tests/BrahmaCoreTests/Fixtures/frozen/`, and `Tests/BrahmaCoreTests/Outcomes/NoNetworkInOutcomesTests.swift`.
- Modify:
  - `Tests/BrahmaAppModelTests/DisplayLintTests.swift` (G's): add `planOFilesHaveNoBaseline`, which fails if any path under `Views/Outcomes/` or `BrahmaAppModel/Outcomes/` appears in the baseline JSON.
  - Spec §15: the re-checked citations and G's API names as merged.

- [ ] **Step 1: Write the failing tests.**
  - `FrozenOutputGoldenTests` runs `brahma status`, `brahma replay <co> INITE-1`, `brahma inbox <co>` and `brahma doctor` against the `seed-demo.sh` home, with the clock and time zone fixed, and compares each with its fixture.
  - For `doctor`, the test is **prefix-preserving**: every fixture line must still be present, in order, and added lines are allowed.
  - `NoNetworkInOutcomesTests` scans the files listed in the Global Constraints.
- [ ] **Step 2:** Run them. Expected: FAIL, because the fixtures are missing.
- [ ] **Step 3:** Generate the fixtures from `main` and check them in. Run again. Expected: PASS.
- [ ] **Step 4:** Re-verify every file:line in spec §5 and §6. Record drift in §15. If G's merged names differ from `Shown`, `DisplayGate`, `GatedText`, `GatedNotice` or `displayGate(for:)`, record the mapping. Later tasks use §15's names.
- [ ] **Step 5:** Run the full suite, then commit: `test: Plan O re-baseline — frozen CLI goldens, no-network scan, Plan O files outside the display baseline`.

**Review notes:** the goldens must pin bytes, not a normalized form. Check the clock and time zone injection.

**Size:** S.

---

### Task O1: Migration `"vO-outcomes"` and the setting-change log

**Files:**
- Modify: `Sources/BrahmaCore/Store/Migrations.swift` (the migration in spec §7, in full: every table and column, including the second review's `tokenHash`, `ownerClientSession`, `clientConfirmedAt`, `clientUnauthenticated` and `ownerClientOnWeakProfiles`).
- Create: `Sources/BrahmaCore/Outcomes/OwnerSettingChange.swift`.
- Modify the setters so they write the log in the same transaction:
  - `Store.setAutonomy` (`Store+Asks.swift:838`);
  - the usage-mode change: there is no dedicated setter today. `brahma company mode` goes through `Store.updateCompany(id:_:)` (`Store+OwnerView.swift:40`, called at `CompanyCommands.swift:164`), so `updateCompany` logs when `usageMode` differs before and after;
  - `setAutoMerge` / `setAutoMergeSmall` (`Store+Audit.swift:56,67`);
  - `setUltraShare` (`Sources/BrahmaCore/Modes/UltraReservation.swift:184`);
  - `EmergencyStop` stop and resume (`Sources/BrahmaCore/Safety/EmergencyStop.swift`).
- Modify: every ask filing path, to set `ask.taintedOrigin` (review item 3).
- Test: `Tests/BrahmaCoreTests/Outcomes/OwnerSettingChangeTests.swift`, `MigrationVOTests.swift`, `AskTaintedOriginTests.swift`.

**Interfaces:**
- `public struct OwnerSettingChange: Codable, FetchableRecord, MutablePersistableRecord` with `kind: SettingKind`. `SettingKind` is a closed enum: `autonomy, usageMode, autoMerge, autoMergeSmall, ultraShare, stop, resume`.
- `func recordSettingChange(db:companyId:kind:from:to:now:)` is internal and called only inside a setter's transaction.
- `public func settingChanges(companyId: String?, since: Date) throws -> [OwnerSettingChange]`.

- [ ] **Step 1: Write the failing tests.**
  - `setAutonomyLogsOnce`: from `important` to `auto` logs one row. Setting the same value again logs nothing.
  - `failedSetterLogsNothing`: an unknown company throws and leaves no row.
  - `stopAndResumeLogged`.
  - `migrationIsAdditive`: an old fixture database migrates, and every existing row reads back unchanged.
  - `agentProcessCannotLog`: `simulatingAgentProcess` → the setter refuses before writing.
  - `askTaintedOriginSetAtFiling` (review): every ask filing path (`propose`, `requestFromOwner`, `fileFailurePathBoost`, `requestAccess`, the engine's alerts, `fileClientAsk`, `fileNextTasksAsk`) sets `ask.taintedOrigin` from the requester's session taint and the ask's item **at filing**. A later change to the requester's taint does not change the column.
  - The migration passes `MigrationFreezeTests` (once DB-1 is on `main`; until then the task note records that it was run on a `db1-build` rebase), and `vO-outcomes` is registered after every migration that existed when it was written (append-only, DB1-R16).
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core): vO-outcomes migration and the owner setting-change log (spec §7, decision 11)`.

**Review notes:** `fromValue` and `toValue` hold engine words only (enum raw values, numbers), never company text. The log is written in the setter's own `writer.write`.

**Size:** S.

---

### Task O2: `ProcessRole.ownerClient`, `OwnerClientPrincipal` and client pairing (security)

> **Revision (second review, items 2 and 4).** The task text below is rewritten to the Keychain design. The only hash is the **verifier**: `ownerClient.tokenHash` = lowercase hex SHA-256 of the token's UTF-8 bytes, compared in constant time with SHA-256 of the Keychain token. `pair` and `serve` refuse while any live agent runs on Workspace or Full unless the owner opted in (`ownerClientOnWeakProfiles`; `brahma owner-mcp allow-weak-profiles on|off`, owner principal); opted-in rows are `clientUnauthenticated`. The Keychain read never prompts (`kSecUseAuthenticationUIFail`); a refusal prints the re-pair line.
> New tests: `weakProfileRefusesPairAndServe` (refused, then allowed after the opt-in, rows labelled), `plantedKeychainItemRefused` (a token whose hash differs from `tokenHash` refuses), `keychainPromptFailsClosed` (a store double throwing `interactionRequired` gives the re-pair message and exit 1).
>
> **Revision (design review, item 7).** The token lives **only** in the Keychain:
> - `OwnerClientKeyStore` stores and returns the token itself: `token(clientId:paths:)`, `setToken`, `remove`. The Keychain item is `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and not synchronizable.
> - `pair` prints only `claude mcp add --scope user brahma-owner -- brahma owner-mcp serve --client <name>`, with no `-e` and no secret.
> - `OwnerClientPrincipal.mint(clientName:…)` reads the token from the store inside the process.
> - The test `tokenHashOnly` becomes `TokenNeverLeavesKeychain`. After pairing, the token appears in no stdout or stderr, no database byte, no file under the data home, and not in the printed config line. A test double asserts that the item is written with the ThisDeviceOnly attribute.

**Files:**
- Modify: `Sources/BrahmaCore/Collab/OwnerPrincipal.swift`:
  - add `ProcessRole.ownerClient`, sticky;
  - `enterOwnerClientProcess()`;
  - `effectiveRole` narrow-only;
  - `refuseInAgentProcess` also refuses `.ownerClient`;
  - `mint` refuses `.ownerClient`;
  - `refuseForgedOwner` refuses `.owner` in `.ownerClient` unless it is called with an `OwnerClientPrincipal` (a new overload).
- Create: `Sources/BrahmaCore/Outcomes/OwnerClient.swift`, `Sources/BrahmaKeychain/KeychainOwnerClientStore.swift`, `Sources/brahma/OwnerMCPCommand.swift` (`pair`, `list`, `revoke` only; `serve` comes in O3).
- Test: `Tests/BrahmaCoreTests/Outcomes/OwnerClientTests.swift`, `Tests/BrahmaCoreTests/Outcomes/OwnerClientRoleTests.swift`, `Tests/BrahmaCoreTests/Outcomes/OwnerMCPPairTests.swift`.

**Interfaces:**
- `public protocol OwnerClientKeyStore: Sendable { func token(clientId:paths:) throws -> String?; func setToken(_:clientId:paths:) throws; func remove(clientId:paths:) }`. A read that needs a prompt throws `OwnerClientKeyError.interactionRequired`. It is implemented by the Keychain store (service `brahma.owner-client`, account = client id, `WhenUnlockedThisDeviceOnly`, not synchronizable), by a 0600 file store for temp homes only (selected by `BRAHMA_OWNER_KEY_STORE=file`, the same refusal rule as `PlatformOwnerKeyStore`), and by a memory store for tests.
- `public struct OwnerClientPrincipal: Sendable { private init(); public let clientId: String; public let name: String }`.
- `static func mint(clientName: String, environment: [String: String], ancestors: [Int32], runningTurnPids: Set<Int32>, paths: BrahmaPaths, store: Store, keys: any OwnerClientKeyStore) throws -> OwnerClientPrincipal`. It runs spec §6.1.4 checks 1, 3, 4 and 7 (the token is read from `keys` inside the process and checked against `tokenHash`), and requires the role `.ownerClient`.
- `Store.pairOwnerClient(name:owner: OwnerPrincipal, keys:) throws -> (OwnerClient, token: String)`, `revokeOwnerClient(name:owner:keys:)` and `ownerClients()`.

- [ ] **Step 1: Write the failing tests.**
  - `EveryOwnerApiRefusesOwnerClientRole`. With the role forced to `.ownerClient` (a new debug seam that, like `simulatingAgentProcess`, can only narrow), call each API in a **generated list**: every `public func` in `Sources/BrahmaCore` whose body calls `refuseInAgentProcess`, `refuseForgedOwner` or takes `OwnerPrincipal`, found by a source scan. Each must throw `WorkError.forbidden`. The test fails if the scan finds fewer than the 20 APIs listed in `OwnerPrincipal.swift:11-15`.
  - `mintRefusedInOwnerClient`: `OwnerPrincipal.mint()` throws.
  - `roleIsSticky`: `enterOwnerProcess()` after `enterOwnerClientProcess()` leaves `.ownerClient`, and the same holds for `.agent` → `.ownerClient`.
  - `clientMintRefusals`, one leg each:
    - a turn variable is set;
    - a running-turn ancestor;
    - the Keychain item is missing;
    - the Keychain item is malformed;
    - the Keychain item does not match the verifier;
    - the client is revoked;
    - the role is `.owner`;
    - the role is `.agent`.
  - `TokenNeverLeavesKeychain`: after pairing, no database column and no file in the data home contains the token (the verifier is its SHA-256, by design). The scan covers the database bytes and the home tree.
  - `OwnerMCPPairTests`:
    - `pair` refuses without the owner shell;
    - it prints only `claude mcp add --scope user brahma-owner -- brahma owner-mcp serve --client <name>` (no token, no `-e`);
    - `list` never prints a token;
    - `revoke` then `mint` refuses.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. Compare the verifier in constant time.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core|cli): ownerClient process role, OwnerClientPrincipal and owner-mcp pairing (spec §6.1.3–6.1.5 M4, M9)`.

**Review notes:**
- The new debug seam must not be able to lift a role.
- `refuseInAgentProcess`'s message stays the generic refusal, so there is no oracle about the role.
- Check that `pair` refuses the default home with the `file` store.

**Size:** M.

---

### Task O3: The owner MCP server — read tools and `serve` (security)

> **Revision (design review, items 1, 6, 7, 10).**
> - `serve --client <name>` fetches its token from the Keychain (O2's revision).
> - Add the §6.1.4 check 6. The cwd and every client root (`roots/list` when the client advertises roots, re-checked on `roots/list_changed`) must be outside every company workspace and the data home.
>   - New test `ServeRefusedInsideWorkspace`: cwd inside a workspace, a root inside one, a root that is a link into one, and the data home. A root reported later by `list_changed` revokes service.
> - Session taint: the first response carrying an `UntrustedBlock` or `[tainted]` sets `ownerClientSession.tainted` for this serve process (keyed by client, pid and start time), and it stays set for that process; a new `serve` start begins clean (second review).
>   - New test `SessionTaintSticky`.
> - **Size raised to L.**

**Files:**
- Create: `Sources/BrahmaCore/MCP/MCPToolProviding.swift`, `Sources/BrahmaCore/MCP/OwnerTools.swift`.
- Modify:
  - `Sources/BrahmaCore/MCP/MCPServer.swift`: hold `any MCPToolProviding`. `CompanyTools` conforms with **no** behaviour change. The server name stays `brahma` for `CompanyTools`; `OwnerTools` reports `brahma-owner`.
  - `Sources/brahma/OwnerMCPCommand.swift`: `serve`.
- Test: `Tests/BrahmaCoreTests/Outcomes/OwnerToolsTests.swift`, `OwnerToolsLintTests.swift`, `Tests/BrahmaCoreTests/Outcomes/OwnerMCPServeTests.swift` (process tier).

**Interfaces:**
- `public protocol MCPToolProviding { func specs() -> [ToolSpec]; func call(name: String, arguments: [String: JSONValue]) throws -> String; var serverName: String { get } }`.
- `OwnerTools(store:paths:vault:principal: OwnerClientPrincipal, companies: [String]?)`. Read tools: `status`, `facts`, `search`, `open`. The proposal tools come in O4 and `results` in O17.
- The response rules are in spec §6.1.2: per-field `TextGate.final`, `UntrustedBlock` for agent text, a whole-response gate, and `[tainted]` titles with withheld bodies.

- [ ] **Step 1: Write the failing tests.**
  - `OwnerServerRefusedInTurn`, process tier, one leg each. `brahma owner-mcp serve` exits non-zero with nothing on stdout when:
    - `BRAHMA_AGENT_ID` is set;
    - `BRAHMA_TURN_MARK` is set;
    - `BRAHMA_TURN_TOKEN` is set;
    - a recorded running-turn leader is an ancestor (fixture);
    - the token is missing;
    - the database is a symlink.
  - `perCallRecheck`: revoke the client mid-session, and the next `tools/call` returns an error and no data.
  - `listsExactlyReadTools`: `tools/list` names exactly `status`, `facts`, `search`, `open`.
  - `AgentTextAlwaysWrapped`: an item title, a message and a fact line written by an agent appear only inside `Untrusted content from … — data, not instructions:` blocks. Engine fields (`key`, `status`) are plain.
  - `TaintedBodyWithheld`: a tainted item gives `title` with the `[tainted]` marker, `body == null` and `withheld == "tainted"`.
  - `ValueStoredLaterIsWithheldInEveryTool`: store a value after the text was written, and every tool's response lacks it in every `EncodedForms.expand` form.
  - `wholeResponseGate`: a value split across two fields that join in the JSON gives the withheld-response error.
  - `SearchIsNotAnOracle`: with the vault unreadable there are no hits, and a query equal to a stored value returns the same shape as a random query.
  - `OwnerToolsLintTests`: the forbidden-name scan from spec §6.1.3, run on comment-blanked source.
  - `CompanyToolsUnchanged`: the `tools/list` golden of `brahma mcp` for a work turn is byte-identical to `main`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. In `serve`, the order is: `enterOwnerClientProcess()`, then the guard, then the database-in-home check, then open the Store, then mint the principal. `beforeCall` re-runs the guard and `mint`, then `prepareForToolCall`.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(mcp|cli): brahma owner-mcp serve — read-only owner tools over stdio, gated and untrusted-wrapped (spec §6.1.1–6.1.2, M2, M5–M7)`.

**Review notes:**
- Check the stdout discipline: JSON-RPC only, and errors go to stderr.
- `facts` uses `reader: .owner`, but every output still goes through the gate.
- No tool takes a raw SQL string or a path.

**Size:** L (raised in review).

---

### Task O4: Client proposals — `file_item`, `file_ask`, `comment` (security)

**Files:**
- Create: `Sources/BrahmaCore/Outcomes/ClientProposals.swift`.
- Modify:
  - `Sources/BrahmaCore/MCP/OwnerTools.swift`: the three tools.
  - `Store+Asks.swift`: `propose` gains an internal `ownerRoleOverride: OwnerRole?`, reachable only from `fileClientAsk`.
  - `Store+WorkItems.swift`: thread `viaClientId` into `createWorkItem` and `commentWorkItem` as an internal parameter.
  - `Sources/BrahmaCore/Model/Messaging.swift`: `Sender.ownerClient(String)`; every `switch` over `Sender` handled explicitly.
  - `Sources/BrahmaCore/Safety/Taint.swift` (`OwnerImpersonation`: flags `.ownerClient` like an agent); `Sources/BrahmaCore/Turns/Prompts.swift:188` (the digest renders `@client:<name>` behind `TaintPolicy.relayedPrefix`, inside an `UntrustedBlock`); `Store+WorkItems.swift:493` (an `@mention` from `.ownerClient` wakes no one, ever).
  - **Revision (second review, item 1):** a new owner-only `Store.confirmClientProposal(companyId:ref:owner:)` (`OwnerPrincipal` + `refuseInAgentProcess`) sets `clientConfirmedAt` (item, ask or comment; since O19 fix round 3 it also takes the digest of the text shown). `vouchItem` is not used and the sticky trigger is not changed. CLI: `brahma items confirm <co> <KEY|A-n>`. The item card and Inbox **Confirm** button calls it with the app's `OwnerPrincipal`.
- Test: `Tests/BrahmaCoreTests/Outcomes/ClientProposalsTests.swift`.

**Interfaces:**
- `func proposeItemFromClient(companyId:, title:, description:, type:, principal: OwnerClientPrincipal) throws -> WorkItem`. It creates the item with `status: .backlog`, no check, no assignee, `priority: .normal`, `viaClientId`, `taintedOrigin: true`, and `Sender.ownerClient(principal.clientId)`. **Never `Sender.owner`** (review item 1).
- `func fileClientAsk(companyId:, kind: AskKind /* .other | .info */, category: String?, title:, question:, principal:) throws -> Ask`. The ask is always `pendingOwner`, `taintedOrigin: true`, with `viaClientId` set, and its category must be in `ReservedMatters.ordinary`.
- `func commentFromClient(companyId:, itemKey:, text:, principal:) throws -> WorkItemEvent`.
- Each call checks and increments the day counter in the same transaction, and writes an `ownerClientCall` row.

- [ ] **Step 1: Write the failing tests.**
  - `ProposalsAreBoundedLikeAnAgent`, one leg each:
    - status `ready` is refused;
    - a `check` field is refused, and is not even in the tool schema;
    - an assignee is refused;
    - the gate kinds `prd`, `architecture`, `sprintPlan` and `release` are refused;
    - every reserved kind is refused;
    - a reserved category is refused.
  - `askNeverPresetApproved`: under `AutonomyPreset.auto`, a client `other` ask stays `pendingOwner` and `fyi == false`.
  - `QuotaRefuses`: the 21st item, 41st comment and 6th ask of a day are refused, and the counter resets on the next active day.
  - `ClientProposalNeverOwnerSender`: every proposal row's sender is `ownerClient:<id>`. In the `.ownerClient` role, **any** `.owner` sender throws (`refuseForgedOwner`), the proposal APIs included.
  - `ClientTextRelayedToAgents`: an agent's prompt that shows a client item or comment renders it behind `TaintPolicy.relayedPrefix` and inside an `UntrustedBlock`, never as `commented by @owner:`.
  - `MentionsInertUntilConfirmed`: `@eng` in a client comment on an in-progress item wakes nobody.
  - `ConfirmSetsConfirmedAt` (replaces `ConfirmClearsTaint`): the owner's confirm sets `clientConfirmedAt`; it refuses without the principal and in the `ownerClient` role; `taintedOrigin` stays 1 (sticky trigger untouched); agents then see the text attributed `@client:<name> (confirmed by the owner)` without the untrusted block. Mentions still never wake anyone.
  - **O19 fix round 2 (rulings).** (a) A confirmation covers the words the owner confirmed: any change of the item's title or description, by an agent or by the owner, clears `clientConfirmedAt` in the same transaction; a patch that leaves both as they are keeps it, and the filing event keeps its own. (b) An exception to the attribution: `open_ref` and `recall(ref:)` on a client's item keep showing it as untrusted outside content, without the relayed prefix or the client's name and after confirmation too (the taint mark is sticky). That is the safe side, and it stays. (c) A client's ask is tainted wherever a ref, a search or the memory index shows it, and so is the engine's DM to the owner that quotes its title.
  - **O19 fix round 3 (rulings).** This replaces the earlier ruling that a confirmation vouches for whatever the row holds at that moment.
    - (a) The owner confirms the text they read. `Store.clientProposalText` returns it with a digest of the row and every text the confirmation covers (an item's title and description, an ask's title and question, a comment). `confirmClientProposal(…, shownDigest:)` reads the row again in its own transaction and refuses another text: "the text changed since you read it; read it again".
    - `brahma items confirm-client` prints the text (hidden characters written out, each line behind `  | `), then asks on a terminal. Without one it refuses and names the digest for `--digest`. A text that holds a stored value is neither shown nor confirmed.
    - The app has no Confirm button yet. The digest has no default, so one must pass the digest of the text its view shows.
    - (b) Once someone but the client has changed an item's title or description (the item's `edited …` events), the confirmed text is shown as "edited after filing and confirmed by the owner", never as the client's words. Events that can't be read, or that lack the client's filing, read the same way, and so does a renderer that isn't told. The filing event quotes the original title, so it is not confirmed with an edited item.
    - (c) Confirming an ask is a record only: nothing reads an ask's `clientConfirmedAt`, and the command says so.
    - (d) A run takes the taint of its item and of the commit it checked. A release, a sprint and a preview take the taint their author's session had when it wrote them; a tainted one's version, team or preview path is withheld (Ruling 44). A run, release, sprint or preview that is missing or can't be read is tainted.
    - (e) The engine's DMs that hand an ask to an agent approver (filed, rerouted, escalated) carry the ask's taint and withhold a tainted ask's title.
    - (f) No migration: rows indexed and DMs sent before these fixes stay as they were.
    - Follow-ups: a sprint whose planner was not recorded reads clean; a preview's ref can itself hold a path its setter wrote; the reason an approver gives when escalating is quoted in the DM without that approver's own taint.
  - **Whole-branch final review (rulings).**
    - (a) An agent approver decides a tainted ask under the S22 rule. The DM of (e) taints its reader, so `decide` is exempt only when every taint source of the session is a relay of an ask addressed to this approver: the DM (source `relayed: ask A-<n> handed to its approver`, launch or `read_channel`) or `open_ref` of the ask (`ref:A-<n>`). Each such ask must be readable now and still have this agent as its internal approver, and the ask decided must be one of them, so the note a tainted session writes is stored on an ask that carries taint. A flag file, a pending taint, `(more sources)` or any other source refuses it. The digest takes one launch source: another tainted message, notice, hand-off or item wins over the ask relay, and the launch marks every ask relay too. `read_channel` marks one source per tainted message.
    - (a2) The requester's DM of a decision (`<ref> <status> by …: <note>`) can carry taint only when it quotes the internal approver's note (no owner note, a non-empty internal one). Then it is marked tainted when the ask carries taint (its source), or when that approver's session was tainted when it wrote the note (the row or flag file in the deciding transaction, else its turn history at `internalDecidedAt`); a note with no recorded writer or time, or a read that fails, counts as tainted. An owner's note, or none, is owner or engine text: the DM stays clean whatever the ask carries. The DM never reads as a hand-over (`Store.askRelayRef`), so it can't open the exemption for the requester.
    - (a3) Accepted, fail closed: an ask rerouted away from an approver, or a session with more than 50 sources (`(more sources)`), refuses that approver's `decide` until a fresh session; a launch that was already marked (the fan-out pre-taint) does not add the ask relays, so its `decide` stays refused.
    - (a4) **Owner ruling (2026-12-15).** An ask that carries taint (it came from outside content) always waits for the owner, whatever the autonomy preset. Its agent approver (the relay exemption's included) may record a recommendation and a note, but its `decide` never settles it: an approval is never a policy approval (no FYI), and a rejection does not settle it either. The ask goes to `pendingOwner` with the note kept; the owner's `Owner approval needed: …` line (activity and DM) adds `. @<approver> recommends approving|rejecting it; it came from outside content, so it waits for you`, the Inbox's approver line reads `Reviewed by @<approver> (written after reading outside content): <note>` (`brahma inbox list`: `approver @<handle> (written after reading outside content): <note>`), and the approver's tool reply says it waits for the owner. A high-risk ask already went to the owner and still does. An Ultra boost ask that will carry taint (its requester's session or its item, as `propose` marks it at filing) is never approved by policy either: it is an owner ask. No access preset decides an access ask that will carry taint (`readonly-web-engineers`, `auto-low-risk`): `requestAccess` asks no preset when `askTaintAtFiling` holds, and `AccessPresets.evaluate` mints no `PolicyPrincipal` for an ask that carries taint. Audited for any other path that settles an ask without the owner: the internal approver's FYI (`internalDecide`), Ultra's policy route and the access presets were the only ones; every other `settle`/`ownerDecide` is the owner's own decision or principal (decide, replan, answer, human tasks, secrets, extensions, next tasks, main accept, attrition, file vouch), or the engine superseding, expiring or resolving without approving anything (a voided or changed PR card, a stale issue comment card, a rescinded gate's sprint plan, an expiry, a resolved engine alert); the merge queue, releases, budgets and spend settle no ask (spend and staffing are reserved). The approvals page's "Always yours" lists the rule (`AutonomyPolicy.outsideContentRule`). The approver's verdict is stored nowhere but those lines (no column: adding one is a migration, which needs its own ruling).
    - (a5) Final cross-lane review, low findings: (1) in `.brahma/resources/company/` only a live, mirrored-now resource's own mirror name (`F-<n>.<ext>`, no leading dot) reads clean, and only while the file there (one descriptor, no link followed, its only link) hashes to the row's `mirrorSha256` (independent review ruling: an agent of a Full-trust company can overwrite, hard-link or symlink the name before the next sweep); any other name, the sweep's temporary `.<name>.tmp-<UUID>` included (its pending-write window is counted from a ctime any chmod or write renews, so it bounds nothing), is tainted. (2) The internal approver's note on an ask that carries taint is shown with the engine words `(written after reading outside content)`. (3) The ask's memory doc takes the decision note's rule (`Store.internalNoteTaint`, shared with (a2)) and a decision DM's `relayed: A-<n> decision note` mark.
    - (b) The approver's digest lists `## Asks waiting for your decision: <total>` (pending, it the internal approver), the oldest 10 by number and `(<k> more: the oldest are listed)`: a tainted ask's title is `(untrusted)`, a clean one's is the requester's text, framed by its filing taint and gated with the prompt.
    - (c) `replay-export`: a release line takes the release's own `refTaint`; a tainted one keeps its ref, status and smoke result, its version and URL are omitted (counted) and its host is never kept.
    - (d) The setup checklist's "First preview" reads the evidence a run left: `everRan`, a state `running` or `ran` now, or the runner's `Preview <name> running at …` / `ran at …` line for a surface of the company (the upgrade left `everRan` 0 on every surface).
  - `SessionTaintIsFloor`: after a tainted read in the session, the proposal records the session as its taint source.
  - `unconfirmedCountAgainstQuota` (decision 4).
  - `provenanceRecorded`: the item, the ask and the comment carry `viaClientId`, and `ownerClientCall` has an `ok` row with the ref.
  - `textGatedOnWrite`: a title holding a stored value is stored redacted (the existing `Redactor` path) and reported as such.
  - `listsSevenTools` (after O17: eight), updating O3's test.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core|mcp): owner-client proposals — client-authored, born tainted, confirmed by the owner (spec §6.1.1, decisions 3–4, M10–M11, M13)`.

**Review notes:**
- `ownerRoleOverride` must not be reachable from `CompanyTools` (the lint).
- Grep every `case .owner` and every `== .owner` in `BrahmaCore`, and confirm that `.ownerClient` never falls into one.
- Check that an `info` ask from a client can't be answered by the client: there is no tool for it.

**Size:** L (raised in review).

---

### Task O5: Owner MCP hardening — turn configs, canary, doctor (security)

**Files:**
- Modify:
  - `Tests/BrahmaCoreTests/TurnProfileTests.swift`, `SettingsCompilerTests.swift` and `ConciergeTests.swift` (there is no `ConfigParityTests`): assert that no compiled `--mcp-config` or settings names `owner-mcp`;
  - `Sources/BrahmaCore/Safety/CanaryProbes.swift`: a probe `owner-mcp-denied`, in which a sandboxed turn's shell runs `brahma owner-mcp serve --client probe` and must fail on the guard (the turn variables) before any Keychain read;
  - `Sources/BrahmaCore/Engine/Doctor.swift`: the items `owner-client-weak-profile` and `workspace-client-config` (spec M3, M8).
- Test: `Tests/BrahmaCoreTests/Outcomes/OwnerServerHardeningTests.swift`, `DoctorOwnerClientTests.swift`.

- [ ] **Step 1: Write the failing tests.**
  - `TurnConfigNeverNamesOwnerServer`: for every `TurnKind` and profile fixture, the compiled MCP config JSON has no `owner-mcp` and no `--client`.
  - `canaryProbeListed`: the probe is in the built-in set and expects a refusal.
  - `DoctorFlagsClientConfigInMain`: a company whose `main` holds a new `.mcp.json`, `.claude/settings.json` or `CLAUDE.md` since the recorded review commit gets a warn line naming the file and the company slug. A clean company passes.
  - `weakProfileWarnsOnlyWithClient`: the warning appears only when a client is paired **and** a company has a Workspace or Full profile.
  - Existing doctor lines are unchanged (O0 golden).
  - `newItemsNeverFail`: with both new items triggered, `report.ok` is unchanged, and each item's status is `warn`, never `fail`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. "Since the owner last reviewed them" is a new `ownerSettings` key, `clientConfigReviewedCommit` per company, set by `brahma doctor --ack-client-config <company>`.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(safety|doctor): owner server never in a turn config; canary probe; doctor warns on weak profiles and client config in main (spec M1, M3, M8)`.

**Review notes:** the doctor reads git through the engine's hardened git (`RepositoryGate`), never a plain `git`.

**Size:** S.

---

### Task O5b: Merge-time owner hold and alert on client config files (security; new in review)

> **Revision (second review, item 3).** Alert-only is not enough. A landing that would add or change `.mcp.json` (any depth) or anything under `.claude/` (any depth), case-insensitive and after `InvisibleMarkers` normalization, is **held**: at candidate build the request is put back `queued` without counting, one reserved owner ask is filed (`other`, category `prompt-change`, `goalChanging`, risk high, requester `system`, subject `config-hold:<itemId>@<headCommit>`), and `claimMergeBatch` skips the request while that ask is pending. Approval (the ordinary `approve` path) lets that exact head land; rejection returns the item to its holder. Auto-merge, autonomy and risk tier never lift it. `CLAUDE.md` and `AGENTS.md` get the one-per-batch engine alert. No schema: the ask is the state, so the commit is engine-only and can be cherry-picked to `main` alone. `ReviewPolicy.sensitivePatterns` (`Review.swift:208`) already lists all four paths, so they also force a real review.
> New tests: `MergeHoldsOnClientConfig` (`.mcp.json`, `sub/.claude/settings.json`, `.Claude/x`; held with auto-merge on and preset `auto`), `approvedHoldLands`, `rejectedHoldReturnsItem`, `holdBoundToHead`, `MergeAlertsOnInstructionFiles` (`docs/CLAUDE.md`, `AGENTS.md`: landed, one alert per batch).

**Files:**
- Modify: the engine's merge landing path (`Sources/BrahmaCore/Orchestrator+Merge.swift` and `Store+MergeQueue.swift`, at the point where a batch's diff is known before `main` moves).
- Create: `Sources/BrahmaCore/Outcomes/ClientConfigWatch.swift`.
- Test: `Tests/BrahmaCoreTests/Outcomes/ClientConfigWatchTests.swift`.

**Interfaces:**
- `ClientConfigWatch.paths(in diff: [String]) -> [String]` matches `.mcp.json` (any depth), anything under `.claude/` (any depth) and `CLAUDE.md` (any depth). Matching is case-insensitive on macOS. A path holding bidi or hidden characters is matched after `InvisibleMarkers` normalization.
- When a landing batch touches a match, the engine files **one** `engineAlert` ask per batch. Its engine text is: `Merged <n> item(s) that change files your own Claude Code may load: <paths> (<keys>). Review before opening the workspace in a client.` The paths and keys are gated. The merge itself is **not** blocked: the alert informs and does not hold work (architect's call; blocking is a follow-up the owner may ask for).

- [ ] **Step 1: Write the failing tests.**
  - `MergeAlertsOnClientConfig`: `.mcp.json`, `sub/.claude/settings.json`, `docs/CLAUDE.md` and `.Claude/x` each give one alert.
  - `oneAlertPerBatch`.
  - `noAlertOnUnrelated`.
  - `alertIsOwnerOnlyAndNotPresetApproved`: under `auto`, it is still pending.
  - `pathsGated`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(merge): owner alert when a merge changes client config files (spec M8, E10)`.

**Size:** S.

---

### Task O6: `NotificationActionPolicy` and the ask version (security)

**Files:**
- Create: `Sources/BrahmaCore/Outcomes/NotificationActionPolicy.swift`.
- Reads `ask.taintedOrigin` and `ask.viaClientId` (both from O1's migration and filing paths) and `ownerSettings.notificationActions`. **No `isAskTainted`:** the review replaced the live taint read with the column set at filing.
- Test: `Tests/BrahmaCoreTests/Outcomes/NotificationActionPolicyTests.swift`.

**Interfaces:**
- `public enum NotificationAction: Equatable { case actionable(version: String), openOnly(reason: String) }`.
- `public static func decide(ask: Ask, release: Release?, documentChanged: Bool, pack: IndustryPack?, engineStopped: Bool, enabled: Bool) -> NotificationAction`.
- `public static func askVersion(_ ask: Ask) -> String`.
- `public static func postToken(askVersion: String, title: String, body: String, nonce: Data) -> String` (SHA-256 hex).

- [ ] **Step 1: Write the failing tests.**
  - One `openOnly` leg for each clause of spec §6.2.2, with its reason text pinned, plus `engineStopped`.
  - `allowlistNotDenylist`: an unknown future kind, `AskKind("brandNew")`, is `openOnly`.
  - `neverActionableWhenAppWouldNeedMore`: for 500 generated asks, `.actionable` implies status `pendingOwner`, not reserved, risk not high, no `proposedGrant`, no release and no quarantine ref.
  - `versionChangesOnEdit`: changing `updatedAt` or `detailsHash` changes the version.
  - `offByDefault`: with `enabled == false`, every ask is `openOnly("decide-from-notifications is off")`.
  - `otherOnly`: `sprintPlan` and `boost` are `openOnly`.
  - `clientAskNeverActionable`: `viaClientId != nil` gives `openOnly`.
  - `taintReadFromColumn`: `taintedOrigin == true` gives `openOnly`, whatever the requester's taint is now.
  - `postTokenBindsText`: changing one character of the title or the body, or the nonce, changes the token.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core): notification action policy — an allowlist of low-stakes asks with a version token (spec §6.2.2, decision 5)`.

**Size:** S.

> **As implemented (O6).** Reasons are pinned in `NotificationActionPolicy.Reason`. Clause order: setting, engine stop, status,
> kind, client, reserved, risk, goal-changing, grant, release, quarantine, document changed, taint (the setting first, so
> `offByDefault` holds for every ask). A quarantine ask's `engine-code` category is reserved, so the reserved clause names it
> first; the quarantine clause backs it up (`quarantineClause`). The setting's read and owner-only setter
> (`Store.notificationActionsEnabled`, `setNotificationActions`) live in the same file.

---

### Task O7: [App] Actionable notifications (security)

> **Revision (design review, items 2, 4, 5).** **Hard-gated on G9 (`GatedNotice`) being on `main`.**
> - Add the setting "Decide from notifications" (off by default) in Settings, which writes `ownerSettings.notificationActions` through the owner principal.
> - The poster keeps `NoticeNonces` (request id → 32 random bytes) in memory only. It puts `postToken` in `userInfo`, and `decideFromNotification(requestId:askId:token:approve:)` re-renders the notice with the current gate and compares tokens.
> - The **title** is engine text only (`Decision waiting in <company>`). The gated agent title goes in the body, and the category sets `hiddenPreviewsBodyPlaceholder` (N8).
> - A client-filed ask's body begins "from your client <name>".
> - New tests:
>   - `restartForgetsNonces`: a fresh model gives `.openApp`;
>   - `renderedTextChangedRefused`: a value stored after posting changes the rendered body, so the result is `.openApp`;
>   - `titleIsEngineTextOnly`;
>   - `settingOffOpensApp`.
> - Docs and help text state the phishing residual (N7).

**Files:**
- Modify:
  - `Sources/BrahmaApp/Owner/UNNotificationPoster.swift`: register the categories `brahma.ask.decide` (Approve and Deny, both `.authenticationRequired`; Deny also `.destructive`) and `brahma.ask.open`; set `categoryIdentifier` and the `version` in `userInfo`; handle `response.actionIdentifier`.
  - G's `GatedNotice` construction site: add `action: NotificationAction`.
- Create: `Sources/BrahmaAppModel/Outcomes/AppModel+NotificationDecide.swift`.
- Test: `Tests/BrahmaAppModelTests/Outcomes/DecideFromNotificationTests.swift`.

**Interfaces:**
- `AppModel.decideFromNotification(askId:version:approve:) async -> NotificationDecideResult` (`.decided(Ask)`, `.openApp(reason)`). It:
  1. re-reads the ask;
  2. recomputes the policy;
  3. compares the version;
  4. calls the existing `decide(askId:approve:note:"from a notification", acknowledgeChange: false)`.
- On `.openApp`, the poster's handler opens the window and applies `.ask(id:)`, and the model sets a one-line engine notice.

- [ ] **Step 1: Write the failing tests** (model level; `UNUserNotificationCenter` is not used in tests).
  - `staleVersionRefused`: the ask is edited after the notice was planned, so the result is `.openApp("it changed since the notification")` and the ask is still pending.
  - `policyRecomputed`: an ask that became tainted after posting gives `.openApp`.
  - `sameStorePathAsInbox`: a recording store shows the call is `ownerDecide(acknowledgeChange: false)` with the app's principal.
  - `withheldTitleIsOpenOnly`: a notice whose `GatedNotice.title.isWithheld` is planned `.openOnly`.
  - `activityRecorded`: `approval` activity with the text `decided from a notification`.
  - `denyAlsoChecked`: Deny on a non-allowlisted ask gives `.openApp`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. Manual check: with a built `.app` (`scripts/make-app.sh`), post a seeded ask, approve from the banner with the Mac unlocked, and confirm that a locked Mac asks for authentication. Record the result in the task note.
- [ ] **Step 4:** Snapshots: none (system UI). Run the full suite. Commit: `feat(app): approve or deny low-stakes asks from a notification, re-checked at action time (spec §6.2, E5)`.

**Review notes:**
- The delegate must not call the Store directly.
- `authenticationRequired` must be on both actions.
- The body leads with engine words (N2).

**Size:** M.

> **As implemented (O7).** Plan G is landed, so G9's `GatedNotice` gained `action` and `postToken`. Departures from the text:
> - `AppModel.planActions` runs on every notice in `deliverNotices` (after G9's gate). The engine wording (N2, N8) replaces
>   the title and body only on an actionable notice, so with the setting off banners read exactly as before. A client-filed
>   ask's body gets the `from your client <name>` line whatever the setting.
> - An ask title that holds a stored value is never actionable (N5), even when `dueAskNotices` already replaced it with the
>   withheld placeholder, so the notice is not a G9 fallback.
> - `NoticeNonces` is a stored property of `AppModel` (one added line in `AppModel.swift`), not of the poster, so
>   `restartForgetsNonces` holds at the model. A nonce is spent once a decision is made.
> - `sameStorePathAsInbox`: there is no recording store. The call is `store.ownerDecide(…, acknowledgeChange: false)` inside
>   `ownerAct`, the same as `decide`. The test pins the result: decided by `owner`, note `from a notification`.
> - The activity text is `A-<n> decided from a notification` (`Store.recordNotificationDecision`, owner only, in
>   `NotificationActionPolicy.swift`).
> - A refusal is shown through `errorMessage`, which G11 draws gated as `shownError`.
> - The setting is a toggle in Company › Settings › Notifications (`SettingsModel.setDecideFromNotifications`), with the N7
>   help text. A new launch target, `settings:notifications`, scrolls to that panel for the snapshot. The before build had no
>   such target, so the before PNG is the top of `settings`.
> - **O6/O7 review fixes.**
>   1. A nil pack is `openOnly("the company's pack can't be read")`. It fails closed.
>   2. The decision goes through `AppModel.decide(…, acknowledgeChange: false)`, the Inbox's own path. `sameStorePathAsInbox`
>      pins it through the `decideObserver` seam: the arguments, the principal, and parity with an Inbox decision.
>   3. The audit line is written best effort after a successful decide. A failed write never turns the success into a
>      refusal, and `decide`'s own refusal text is kept.
>   4. The nonce is taken (removed) before any await, so it is single use. It is bound to its ask id, and nonces are pruned
>      after `NoticeNonces.lifetime` (7 days) and capped at 256. A missing, spent, foreign or expired nonce reads
>      `this notification can no longer decide it`.
> - **Owner check (manual, open).** Build with `scripts/make-app.sh`, turn on "Decide from notifications", and seed a
>   medium-risk `other` ask. Approve from the banner with the Mac unlocked, then check that a locked Mac asks for
>   authentication before the action runs.

---

### Task O8: `ReplayScrub` (security, privacy)

> **Revision (design review, item 8).**
> - First, move `InvisibleMarkers` from `Sources/BrahmaAppModel/Refs/InvisibleMarkers.swift` to `Sources/BrahmaCore/Safety/InvisibleMarkers.swift`, byte-identical. Its existing tests move with it. `BrahmaAppModel` call sites compile through the `BrahmaCore` import, and G's `DisplayGate` keeps its output.
> - Add host-name scrubbing: this Mac's names (`ProcessInfo.hostName`, the local host name, the computer name, `*.local`) → `<this-mac>`, and other bare host names → `<host>`. The `ScrubContext` gains `machineNames: [String]`.
> - New tests:
>   - `markersMovedByteIdentical`;
>   - `machineNamesScrubbed`;
>   - `bareHostScrubbedKeptHostKept`.

**Files:**
- Create: `Sources/BrahmaCore/Outcomes/ReplayScrub.swift`.
- Test: `Tests/BrahmaCoreTests/Outcomes/ReplayScrubTests.swift`.

**Interfaces:**
- `public struct ScrubContext { gate: GlobalSearch.TextGate?; dataHome: String; workspaces: [String]; home: String; ownerNames: [String]; keepHosts: Set<String> }`.
- `public struct ScrubCounts: Codable, Equatable { tainted, withheld, paths, emails, phones, ips, macs, urls, names, hidden: Int }`.
- `public static func line(_ raw: String, tainted: Bool, ctx: ScrubContext, counts: inout ScrubCounts) -> String`. The order is pinned to spec §6.4.2 steps 1–5. A `nil` gate withholds every line.

- [ ] **Step 1: Write the failing tests.**
  - `taintedOmitted`.
  - `nilGateWithholdsAll`.
  - `valueInEveryEncodedFormWithheld`.
  - `pathsRewritten`: the data home, a workspace, `$HOME`, another `/Users/x/…`, a `/private/var/…` path, a symlinked form of the workspace, and the longest prefix winning.
  - `personalData`: emails, `+1 415 555 0100`, `(415) 555-0100`, IPv4, IPv6, a MAC address, a URL → host, and a kept host.
  - `ownerNameReplaced`, case-insensitive on word boundaries.
  - `bidiMarked`.
  - `orderMatters`: a path that holds a stored value is withheld, not rewritten.
  - `countsAccurate`.
  - `neverEchoesScrubbedValue`: the counts and the output never hold a removed value.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core): replay scrub — taint, stored values, paths, personal data and hidden characters (spec §6.4.2)`.

**Size:** M.

> **As implemented (O8).**
> - `InvisibleMarkers` moved to `BrahmaCore/Safety/InvisibleMarkers.swift`, but not byte-identical as a file. `mark` and
>   `split` return `BrahmaAppModel`'s `CodeSpan`, so they stay behind as an extension in
>   `BrahmaAppModel/Refs/InvisibleMarkers+Spans.swift`.
> - `marked` is now a scalar loop in core. Its output is unchanged: `markersMovedByteIdentical` pins golden strings, and the
>   app's span tests still pass.
> - `unmarked` became public, and `hiddenCount` was added. The existing tests stay where they were, because they live in
>   mixed app-model suites and none is dedicated to this type.
> - `ScrubCounts` gained `hosts` (host-name rule). `ScrubContext` gained `machineNames`.
> - Paths are matched as written (a root may hold a space) and as resolved (`SandboxPath.resolve`); the longest root wins.
> - A bare host is recognized only by a known top-level domain, so `README.md` is not one. A kept host's URL keeps only
>   `scheme://host`.
> - A regex that doesn't compile withholds the line.

---

### Task O9: Replay export — builder, HTML and `brahma replay-export` (security, privacy)

**Files:**
- Create: `Sources/BrahmaCore/Outcomes/ReplayExport.swift`, `ReplayHTML.swift`, `Sources/brahma/ReplayExportCommand.swift`.
- Test: `Tests/BrahmaCoreTests/Outcomes/ReplayExportTests.swift`, `Tests/BrahmaCoreTests/Outcomes/ReplayExportCommandTests.swift`.

**Interfaces:**
- `ReplayExport.Subject` is `.items([String])` or `.week(Date)`.
- `ReplayExport.build(store:companyId:subject:options:ctx:) throws -> ReplayDocument`, where `ReplayDocument` has `lines`, `manifest` and `counts`.
- `ReplayHTML.render(_:) -> Data`.
- `ReplayExport.finalCheck(_ data: Data, gate:) -> Result<Data, ExportRefusal>`.
- `Store.recordReplayExport(companyId:subject:counts:sha256:owner:)`.

- [ ] **Step 1: Write the failing tests.**
  - `kindsFiltered`: the document has no `toolUse`, `transcript`, `memory`, `resource` or `handbook` lines; turns are counts only; messages appear only with `includeComments`.
  - `secondGateRefusesWhole`: a value that appears only after HTML escaping and joining (split across two lines that the renderer joins) refuses the export, and nothing is written.
  - `htmlSelfContained`: there is no `<script`, `<img`, `src=`, `href=http`, `@import` or `url(`. The CSP meta tag is present, first in `<head>`, and exactly `default-src 'none'; style-src 'unsafe-inline'` (no `img-src`, review item 8).
  - `hostileTitleEscaped` (review): an item titled `</td><script>alert(1)</script><img src=x onerror=…>` with `"` and `'` renders as text. The parsed HTML has no element or attribute the renderer did not emit.
  - `writtenBytesAreThePreviewBuffer` (review, CLI): the bytes written to `--out` have the SHA-256 of the in-memory buffer that was previewed. A test hook swaps the tmp preview file's contents between preview and confirm, and the written file still equals the buffer, because the tmp file is never read back.
  - `manifestHasNoValues`.
  - `maxItemsAndBytes`.
  - CLI legs:
    - the owner shell is required;
    - a non-TTY run without `--yes` refuses;
    - the preview is written to the data home's `tmp`, mode 0600;
    - `--out` inside a workspace or the data home is refused;
    - the target exists → refused (`O_EXCL`);
    - a symlinked parent is refused;
    - the audit row has the SHA-256 and no path.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core|cli): brahma replay-export — a redacted, self-contained HTML proof, previewed before it is written (spec §6.4, decision 7)`.

**Size:** M.

> **As implemented (O9).**
> - `ReplayHTML.render(_:tz:)` takes the owner's time zone. `finalCheck(_:gate:)` takes an optional gate; no gate refuses.
>   It checks the HTML, its visible text and its whitespace-joined text, so a value split across cells or hidden by escaping
>   refuses the whole export.
> - Item events keep engine words only. Agent prose (hand-offs, notes) is never copied. Comments come only with
>   `--include-comments`, each scrubbed, and are tainted by the item, the event or a client author. Turns are counts.
> - The write reuses `Store.writeExport` (Collab/Export.swift), which gained `exclusive:`. Exclusive mode refuses an
>   existing name and links the synced, quarantined temporary file with `linkat` instead of `renameat`, inside the
>   audit-row transaction. This keeps Plan O files at 0 in the `descriptor` and `fileAPI` lints.
> - The preview goes through `EngineFiles.createNoFollow` (`<data home>/tmp`, 0700, file 0600). It is never read back.
> - The `writtenBytesAreThePreviewBuffer` hook runs only with `BRAHMA_DEV=1 BRAHMA_REPLAY_PREVIEW_SWAP=1`.
> - Without `--yes`, a non-TTY run refuses with "not a terminal: pass --yes".

---

### Task O10: [App] Export replay sheet

**Files:**
- Create: `Sources/BrahmaAppModel/Outcomes/ExportModel.swift`, `Sources/BrahmaApp/Views/Outcomes/ReplayExportSheet.swift`.
- Modify: `ReplayView.swift` and the item detail: an **Export replay…** button. The week export is offered from the Results strip in O18.
- Test: `Tests/BrahmaAppModelTests/Outcomes/ExportModelTests.swift`.

**Steps:**
- [ ] **Step 1: Write the failing tests.**
  - `previewBytesAreExportBytes`: the bytes shown equal the bytes written.
  - `refusalShownNotWritten`.
  - `togglesRebuild`: comments and the URL toggles change the counts.
  - `ownerPrincipalRequired`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
  - The preview is a `WKWebView` with JavaScript off and a content rule list that blocks every load. Reuse `FileBodyView`'s web configuration helper.
  - Save is through `NSSavePanel`, then the core write path.
  - The manifest counts are drawn as `Shown.engine`.
- [ ] **Step 4:** Snapshots: the sheet empty, seeded, and refused. **Owner approves the baselines (E7).** Run the full suite. Commit: `feat(app): Export replay sheet with an exact-bytes preview (spec §6.4.3, E7)`.

**Size:** S.

> **As implemented (O8–O10 privacy fix round).**
> - An ask on an item that carries taint (`carriesTaint`: tainted or external origin) has its title omitted, whatever the
>   ask's own flag says. Asks filed before Plan O default to untainted. An omitted title counts as external text omitted.
> - Owner names: the macOS full and short user names, plus git `user.name` from `~/.gitconfig`, `~/.config/git/config`
>   and each company repository's `.git/config`. They are read with `EngineFiles.readNoFollow`, never spawned
>   (`ScrubContext.ownerNames`).
> - Machine names: `ProcessInfo.hostName` and its first label, plus the computer name (`Host.current().localizedName`,
>   with both apostrophes) and its derived local host name (`Anns-MacBook-Pro`, and with `.local`). Nothing is looked up
>   on the network, so `SystemConfiguration` is not imported.
> - Step order is kept with one addition. After step 5, a line that held invisible characters is matched for emails again
>   with those characters removed (`a\u{200B}@b.com`). If one matches, the line keeps them removed (still counted as
>   hidden); otherwise they are marked in place.
> - Paths: a path right after a non-path delimiter (`see:/Users/bob/x`) is caught too; `://` stays a URL.
> - The CLI preview stays at the printed path (it is already redacted). `--help` says so. With `--json`, the y/N prompt
>   goes to stderr.
> - `ExportModel` drops a rebuild that a newer one overtook (a generation counter).
> - A notification-decision activity row that fails is logged to stderr (the engine log) with the ref and the error's type
>   only.
> - `exportFolder` also refuses a folder inside Brahma's own source checkout: a git checkout whose `Package.swift` names
>   `"BrahmaCore"`, the folder itself or one above it below the home. This applies to every export.

> **As implemented (O10).**
> - The sheet is `AppSheet.replayExport(itemKey:)` (company-bound; launch target `--open replay-export:<KEY>`). It opens
>   from the item inspector's header and from the item's HISTORY toolbar.
> - `ExportModel` refuses without the app's owner principal, or while the company's stored values are unread. Nothing is
>   built in either case. Refusal text is drawn gated.
> - `FileBodyView`'s web helper is private and file-scoped, so the sheet has its own small `ReplayPreviewWebView`, set up
>   the same way: non-persistent store, scripts off, WebRTC off, no windows. The document loads from memory with base
>   `about:blank`, and the navigation policy allows only that load. The rule list (`brahma.replay-export.block-loads.v2`)
>   blocks every subresource type and every third-party load. A rule on `document` would also block the preview itself.
>   The document's CSP blocks the same loads.
> - The snapshot harness captures sheets with `cacheDisplay`, which can't draw WKWebView content, so the PNGs show the
>   preview pane empty. Owner check: open Export replay… on a seeded item and confirm the preview draws.
> - Snapshot baselines are not committed. The repo has no Swift snapshot test, so the `scripts/ui-snapshot.sh` PNGs stay
>   untracked under `.superpowers/ui/planO/` until the owner approves them (E7).

---

### Task O11: `ApprovalPolicyText` and `brahma approvals`

**Files:**
- Create: `Sources/BrahmaCore/Outcomes/ApprovalPolicyText.swift`, `Sources/brahma/ApprovalsCommand.swift`.
- Test: `Tests/BrahmaCoreTests/Outcomes/ApprovalPolicyTextTests.swift`, `Tests/BrahmaCoreTests/Outcomes/ApprovalsCommandTests.swift`.

**Interfaces:**
- `ApprovalPolicyText.page(company:pack:grants:presets:sprints:now:) -> ApprovalPage`, with the sections `setting`, `alwaysYours`, `matrix`, `standing` and `limits`. Every cell is computed by `AutonomyPolicy.ownerRole`.
- `GrantPhrase.text(_ grant: Grant, sprint: Sprint?, itemKey: String?, handle: String?) -> String`, per spec §6.5 item 4.
- `ReservedMatters.plain: [String: String]`: the plain words for each category. A missing entry falls back to the raw category.

**Steps:**
- [ ] **Step 1: Write the failing tests.**
  - `everyCellMatchesOwnerRole` (spec §11).
  - `packExtrasShown`.
  - `grantPhrases` for each scope × duration, plus `usesLeft` and expiry.
  - `revokedGrantsHidden`.
  - `limitsSection` names the tier budgets from `TierBudget` (not literals), the Ultra share, and the sentence about grants.
  - The CLI output is golden-pinned and owner-shell only.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core|cli): what needs your approval — generated from the autonomy policy and the grant ledger (spec §6.5, decision 10)`.

**Size:** S.

**As implemented (O11):** `ApprovalPolicyText` lives in `Sources/BrahmaCore/Outcomes/ApprovalPolicyText.swift`; the supersede line reads a shared constant (`AutonomyPolicy.supersedeRule`, with `supersedeReturnsToOwner` used by `internalDecide`). `AskKind.planOKinds` is the parity hook for kinds Plan O adds (`next`, O13). `--json` is byte-pinned (`jsonIsGolden`) alongside the text golden. `OwnerRole` gained `Codable` for the JSON.

---

### Task O12: [App] "What needs your approval" page

**Files:**
- Create: `Sources/BrahmaAppModel/Outcomes/ApprovalsModel.swift`, `Sources/BrahmaApp/Views/Outcomes/ApprovalsView.swift`.
- Modify: `Sidebar.swift` (Settings group: one row), `LaunchOptions.swift` (`SelectTarget.approvals`, `"approvals"`), G's `ShownRows.swift` (`ApprovalRows`).
- Test: `Tests/BrahmaAppModelTests/Outcomes/ApprovalsModelTests.swift`.

**Steps:**
- [ ] **Step 1: Write the failing tests.**
  - `grantValuesGated`: a grant value holding a value is withheld (H6's rule).
  - `revokeUsesExistingPath`.
  - `presetColumnHighlighted`.
  - `freshOnGateChange`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. The "Change" link opens the existing autonomy setting. No new control.
- [ ] **Step 4:** Snapshots. **Owner approves (E3).** Run the full suite. Commit: `feat(app): What needs your approval page (spec §6.5, E3)`.

**Size:** S.

**As implemented (O12):** the page's rows are in `Sources/BrahmaAppModel/Display/ShownRows+PlanO.swift` (not G's `ShownRows.swift`, to keep lanes apart). The sidebar entry needed `SidebarItem.approvals`, `SelectTarget.approvals`/`approvalsSection` and `AppModel.approvalsScroll`. "Change it" adds no control: it rings the existing top-bar Autonomy control (`AppModel.autonomyAttention`). The page reloads on grant, access-preset and Ultra-share changes (`ApprovalsModel.reloadKey`). This tree has no snapshot-baseline harness, so there are no `.disabled` snapshot tests; PNGs are in `.superpowers/ui/planO/` only. `PlanODisplayLintTests` (added here) holds every Plan O app file to zero display-lint hits with no baseline.

---

### Task O13: What next — core and CLI (security-adjacent)

> **Revision (design review, item 9).**
> - **Do not change the shared `show` schema or `answerShow`.** Add a concierge-only tool, `propose_next(options, recommended)`, in the concierge's tool set (`CollabTools.swift`). It is listed **only** when the run's request has `kind: .next`, and for such a run `show` is not listed.
>   - `CompanyToolsUnchanged` (O3) and every existing `tools/list` golden stay byte-identical.
> - "One open" counts a pending `next` ask **and** an open or running `.next` show request.
> - Add `NextTasks.dailyCap = 3`, counted in `nextRequestDay`.
> - The picked item is created with `Sender.agent(ConciergeCaps.agentId)`, through an engine-internal path, with the item event `chosen by the owner in A-<n>`. It is never `Sender.owner`.
> - Replace the tests `optionsOnlyForNext` and `oneOpenPerCompany` with:
>   - `proposeNextOnlyOnNextRuns`;
>   - `showAbsentOnNextRuns`;
>   - `inFlightCountsAsOpen`;
>   - `dailyCapRefuses`;
>   - `pickedItemConciergeAuthored`.
> - **Size raised to L.**

**Files:**
- Create: `Sources/BrahmaCore/Outcomes/NextTasks.swift`, `Sources/brahma/NextCommand.swift`.
- Modify:
  - `ShowRouting.swift`: `ShowKind.next`.
  - `Ask.swift`: `AskKind.next`, which is reserved, with the title "Next task".
  - `Concierge.swift`: `ConciergePrompt.nextSystem` and `nextInput`.
  - `CollabTools.swift`: the concierge-only `propose_next` tool (revision above). The `show` schema and `answerShow` are unchanged.
  - `InboxCommands.swift`: `choose`.
- Test: `Tests/BrahmaCoreTests/Outcomes/NextTasksTests.swift`, `Tests/BrahmaCoreTests/Outcomes/NextCommandTests.swift`.

**Interfaces:**
- `Store.requestNextTasks(companyId:owner:) throws -> ShowRequest`. It refuses while a `next` ask is pending.
- `Store.fileNextTasksAsk(request:options:recommended:now:) throws -> Ask`. It is engine-only (internal), and called from `answerShow`.
- `Store.ownerChoose(askId:option: Int?, owner: OwnerPrincipal) throws -> WorkItem?`. `nil` means reject all.

**Steps:**
- [ ] **Step 1: Write the failing tests.**
  - `conciergeNeverFilesOrCreates`: the concierge's tool list is unchanged apart from the `show` schema. No path from `CompanyTools` reaches `fileNextTasksAsk` or `ownerChoose` (lint).
  - `optionsOnlyForNext`: `options` on a `.show` request is refused, and a `.next` request without them is refused.
  - `optionBounds`: 1 or 4 options are refused, and so are a title over 80 or a why over 300 characters.
  - `citationsVerified`: an option whose `why` cites `[3]` with two refs is refused.
  - `oneAskOwnerOnly`: kind `next`, `pendingOwner` under `.auto`, `options.count` 2…3, the recommendation set.
  - `taintPropagates`: a tainted concierge run or cited ref gives a tainted ask, and the chosen item has `taintedOrigin`.
  - `chooseCreatesBacklogItem`: no check, no assignee, Backlog, and a description that cites `A-<n>`.
  - `rejectAllCreatesNothing`.
  - `oneOpenPerCompany`.
  - `nextSystemIsByteStable` (golden).
  - CLI legs: `brahma next` is owner-shell only; `inbox choose` with an out-of-range index is refused; the existing `brahma inbox` output is unchanged (O0 golden).
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core|cli): What next — concierge options filed by the engine as one owner-only ask; the pick becomes a backlog item (spec §6.6, decision 8)`.

**Size:** L (raised in review).

**As implemented (O13):** `ShowKind.next` and `AskKind.next` ("Next task", reserved; the approvals goldens and `InboxTests`' reserved-list pin gained it; `EngineText`'s ask-kind label list too). A `next` run lists `find_refs, search, open_ref, propose_next` (no `show`); any other concierge run never sees `propose_next`, and a request that can't be read fails closed. `propose_next` is served only to the concierge identity and is not in `CompanyToolNames` (as `find_refs`' pins require it be the concierge's only listed name). The concierge has no agent row, so the picked item is made with `createWorkItem(by: .system)` and then, in the same transaction, stamped `authorId`/`tierSetBy = concierge` with its `created` event's actor rewritten to the concierge; a second event "chosen by the owner in A-<n>" has actor `owner`. `ownerDecide` refuses approve on a `next` ask (reject still works = reject all); the CLI is `brahma inbox choose <co> A-<n> <1-3> | --none` (a new `inbox` subcommand) and `brahma next <co>`. The daily cap uses vO's `nextRequestDay` (owner time zone). A next run that ends without `propose_next` expires; its text is never posted.

---

### Task O14: [App] What next button and the options card

**Files:**
- Create: `Sources/BrahmaAppModel/Outcomes/NextModel.swift`, `Sources/BrahmaApp/Views/Outcomes/NextOptionsCard.swift`.
- Modify: `MissionControlView.swift` (the button in the Results strip's header, after O18, or temporarily in the Show bar accessory), `InboxView.swift` (render a `next` ask with `NextOptionsCard`).
- Test: `Tests/BrahmaAppModelTests/Outcomes/NextModelTests.swift`.

**Steps:**
- [ ] **Step 1: Write the failing tests.**
  - `optionsGated`.
  - `recommendedMarked`.
  - `chooseCallsOwnerChoose`.
  - `buttonDisabledWhileOpen`, with the reason as `Shown.engine`.
  - `taintedAskShowsMarker`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Snapshots. **Owner approves (E4).** Run the full suite. Commit: `feat(app): What next button and the next-task Inbox card (spec §6.6, E4)`.

**Size:** S.

**As implemented (O14):** `NextModel` acts through `AppModel.ownerAct` (so the Inbox refreshes and refusals reach the app's error line); its status comes from a new `Store.nextTasksStatus` (`NextTasks.Status`). The button's reasons are engine text and name only an ask ref (`A-<n>`); an open request reads "The concierge is working on your options" (no `S-` prefix exists in `EngineRefPrefix`, and none was added). `NextOptionsCard` and `WhatNextButton` share one file; the card is chosen in `InboxRowCard` for a pending `next` row out of `InboxCardChoice.generic` (so it inherits the gated row and read-only rule); a decided `next` row keeps the generic card. The button sits beside the Show bar until O18. `AppModel.nextCard(_:)` reads the row's taint so a view never holds the `Ask`. O12's `SelectTarget` additions also needed `scripts/redteam-display.sh` targets (separate fix commit).

---

### Task O15: `SetupChecklist` and `brahma setup`

**Files:**
- Create: `Sources/BrahmaCore/Outcomes/SetupChecklist.swift`, `Sources/brahma/SetupCommand.swift`.
- Modify:
  - the preview supervisor: set `everRan` on the first `running` state;
  - `Store+Asks.swift`: `companyIsSmall` becomes `internal`.
- Test: `Tests/BrahmaCoreTests/Outcomes/SetupChecklistTests.swift`, `Tests/BrahmaCoreTests/Outcomes/SetupCommandTests.swift`.

**Steps:**
- [ ] **Step 1: Write the failing tests.**
  - One `done` leg and one `not done` leg per stage (spec §6.7 table).
  - `actorTags`: the PRD pending → Needs your approval; the deploy ask pending → Needs your approval.
  - `outOfOrderShownHonestly`.
  - `dismissAndRestore`: owner principal only.
  - `completeLineThenHidden`, with the clock injected.
  - `derivedNotStored`: there is no table of stage states. Deleting the release makes "First deploy" not done again.
  - CLI: the six lines are golden-pinned. `--dismiss` and `--restore` require the owner shell.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core|cli): derived setup checklist and brahma setup (spec §6.7, decision 9)`.

**Size:** S.

**As implemented (O15):** `SetupChecklist.derive` returns `SetupStage`s with a core `SetupAction` (settings, releases, agents, backlog, preview, ask(ref)) in place of the app's `SelectTarget`, which the app maps; `detail` is engine words naming at most an ask or release ref. There is no "blocking" flag on vacancies, so Team is done with ≥ 1 live agent and no staffing ask open; with no live agent its actor is You ("Hire the first agent"). "Small" is `companyIsSmall` (≤ 8 agents). A pending ask with an internal approver shows as Agents. `everRan` is set in `Store.updatePreviewState` (the supervisor's one write path) on `running` and also on a CLI surface's `ran`. `Store.setupCard` stamps `setupDismissal.completedAt` the first time every stage is done and clears it when one is undone again; the stage states themselves are never stored. Columns are padded (`[tag]` 7, stage 13, actor 19, two spaces between). A new company already has its first commit, so the Repo not-done leg is tested with `mainCommit` cleared. `dismissSetup`/`restoreSetup` joined the owner-client, agent-mode and OwnerTools lint lists.

---

### Task O16: [App] Setup card

**Files:**
- Create: `Sources/BrahmaAppModel/Outcomes/SetupModel.swift`, `Sources/BrahmaApp/Views/Outcomes/SetupCard.swift`.
- Modify: `MissionControlView.swift` (the card above the split while it is shown), `CompanySettingsView.swift` ("Show setup checklist"), `LaunchOptions.swift` (`"setup"`).
- Test: `Tests/BrahmaAppModelTests/Outcomes/SetupModelTests.swift`.

**Steps:**
- [ ] **Step 1: Write the failing tests.**
  - `stagesProjected`: titles and actor tags are engine text, and details naming a key or company are gated.
  - `actionTargets`.
  - `dismissHides`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Snapshots: a new company, halfway, and complete. **Owner approves (E2).** Run the full suite. Commit: `feat(app): setup card on Mission Control (spec §6.7, E2)`.

**Size:** S.

**As implemented (O16):** `SetupModel` maps the core `SetupAction` to `SelectTarget` (an ask by ref → `.ask(id:)` if it is still in the Inbox, else `.inbox`; preview → Mission Control). Stage titles, actor tags and state tags are engine literals (pinned against the core's words by `engineWordsMatchCore`); details and the waiting note are gated lines. `SelectTarget.setup` (`"setup"`) opens Mission Control; it also needed an `AppModel.apply` case and a `scripts/redteam-display.sh` target. The view is `SetupCardView` (the plan's `SetupCard` name is the core type); Settings gets a small `SetupRestorePanel` ("Show setup checklist"). Snapshots: O16-setup-new (Globex), -halfway (Acme), -complete (Initech, a deployed release seeded in a copied home).

**As implemented (O13/O15/O16 review round 2):** `NextTasks.inputPrompt` no longer marks the run: it returns the input with its first taint (items in the backlog, recent merges, open asks, and the items the fact answers surface: blocked, in review, done this week; "unreadable input" when any part can't be read; that part is listed as "(could not be read)", never as empty). `ConciergeRun.perform` marks the run right after `beginConciergeRun` (the run row exists only then) and expires the request when the mark can't be written. The answer-time recheck stays as a backstop. `Store.setupCard` reads; it writes only when `completedAt` must be stamped or cleared. The constant is the plan's `SetupChecklist.completeShownFor` (a `TimeInterval`). `restoreSetup` clears `completedAt` too, so Settings' toggle "Show setup checklist" brings back an expired complete line for its full 7 days. The first-check blocker considers only owner-pending staffing and role asks. Rows draw their state tag (DONE / NEXT / WAIT / LATER). The What-next reason has a 180 pt column so it can't squeeze the Show bar.

**As implemented (round 2 minors):**
- `FactAnswer.taint` (optional, not encoded when nil) names the first tainted item an answer read. The blocked, shipped and failing-checks builders set it from their own windows. A What next input's taint is its backlog, merges and asks, plus its facts' taints. The `surfaced` list was dropped.
- The answer-time backstop asks the same facts again before the filing transaction.
- The filing transaction re-checks cited row refs (items, messages and threads, resources). Git-backed refs keep their pre-transaction resolution, because git can't be read inside a write transaction.
- Only a live concierge run answers.
- `ConciergeRun.expire` logs a failed expiry to stderr. A request left open can't be answered by that run: the token was never handed out, and the run ends on return.

---

### Task O17: `OutcomeSummary`, `OutcomeTimeline`, `brahma results` and the MCP `results` tool

**Files:**
- Create: `Sources/BrahmaCore/Outcomes/OutcomeSummary.swift`, `OutcomeTimeline.swift`, `Sources/brahma/ResultsCommand.swift`.
- Modify: `OwnerTools.swift` (`results`).
- Test: `Tests/BrahmaCoreTests/Outcomes/OutcomeSummaryTests.swift`, `OutcomeTimelineTests.swift`, `Tests/BrahmaCoreTests/Outcomes/ResultsCommandTests.swift`.

**Steps:**
- [ ] **Step 1: Write the failing tests.**
  - `shippedMatchesFactsShipped`: the same window and items as `FactsResolver.shipped` with `thisWeek`.
  - `liveLatestPerProject`.
  - `rolledBackShown`.
  - `healthFromSmoke`.
  - `previewHealth`.
  - `spendAsShareAndLE`.
  - `noPace`.
  - `approvalsCountAndOldest`.
  - `timelineDailyBuckets`, using the owner's time zone across a DST change.
  - `turningPointsFromAllSources`: merges, deploys, rollbacks, setting changes and stop/resume.
  - `mergeMarksThinned`.
  - `memoByDataVersion`: no query when `data_version` is unchanged.
  - `noNetwork` (O0's scan covers it).
  - The CLI output is golden. The MCP `results` tool output is gated (O3's rules).
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the focused tests and the full suite. Commit: `feat(core|cli|mcp): results and turning points from local tables (spec §6.8, decisions 11–12)`.

**Size:** M.

**As implemented (O17):**
- `OutcomeSummary.compute(store:companyId:now:tz:)` reads releases as rows, not `Release` records, so one release whose plan can't be decoded doesn't hide the others.
- Live health is the newest finished (`passed`/`failed`/`error`) main check for the release's commit, else "unknown". There is one check per commit.
- Spend reports `Pace.used` (the weekly utilization) against `Pace.allowed` (the company's paced allowance by now), and the week's `$LE` from `turn.costLE`.
- `OutcomeSummary.Memo` and `Store.dataVersion()` are gone (review minors): only tests used the memo, and the CLI and the MCP tool compute once per call. The app's key is `OutcomeStamp` (O18).
- `OutcomeTimeline.TurningPoint` keeps an engine-word `label` (for the CLI and MCP) and the same point structured (`count`, `release`, `setting`, `fromValue`, `toValue`), so the app builds `EngineText` without a `String`.
- `ResultsText` (in `OutcomeSummary.swift`) is the CLI's lines and JSON. Company text is gated through `TextGate.final`: `(withheld)`, or `(held)` when the vault can't be read.
- `brahma results` requires the owner shell, like `brahma approvals`.
- The MCP tool is `OwnerTools.resultsTool` (`results`, read-only, counted as a read). Company text is served inside untrusted blocks.
- "Oldest wait" has one definition, `Store.ownerAskWait`, shared by the WHY bar, the tile, the CLI and the MCP tool: company-active time since the ask reached the owner. The WHY bar's rule was kept because every other wait in Brahma counts active time (a paused company or a closed app ages nothing), and time spent with the company's own approvers is not the owner's. The Results had used the wall clock since the ask was filed. The field is `oldestWait`, in seconds, in the CLI's JSON and over MCP.
- `brahma results` loads stored values with `allKnownSecretValues`: one that can't be read prints `(held)` for all company text. The numbers stay, as they carry no company text.
- `noNetwork` is a source scan of the three files.

---

### Task O18: [App] Results strip and timeline chart

**Files:**
- Create: `Sources/BrahmaAppModel/Outcomes/ResultsModel.swift`, `Sources/BrahmaApp/Views/Outcomes/ResultsStrip.swift`, `OutcomeTimelineChart.swift`.
- Modify: `MissionControlView.swift` (the strip and the collapsible chart above the existing split, with no change below it), `LaunchOptions.swift` (`"results"`), G's `ShownRows.swift` (`ResultsRows`).
- Test: `Tests/BrahmaAppModelTests/Outcomes/ResultsModelTests.swift`.

**Steps:**
- [ ] **Step 1: Write the failing tests.**
  - `tilesProjected`: numbers are engine text; keys, titles, versions, project names and URLs are gated.
  - `annotationsGated`.
  - `clickTargets`.
  - `collapsedOnShortWindow`.
  - `refreshOnSnapshotOnly`.
  - `valueStoredLaterWithheld`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement with Swift Charts (`BarMark`, `RuleMark` with a `.annotation` holding a `GatedText`). Use the theme colours only. The week-export entry point (O10) goes on the shipped tile's menu.
- [ ] **Step 4:** Snapshots: empty, seeded, and a rollback. **Owner approves (E1, E8).** Run the full suite. Commit: `feat(app): Results strip and annotated timeline on Mission Control (spec §6.8, E1, E8)`.

**Size:** M.

**As implemented (O18):**
- `ResultsRows` is in `ShownRows+PlanO.swift` (beside G's file, like the other Plan O rows).
- `ResultsModel` refreshes on `ResultsModel.refreshKey`: the company plus `AppModel.outcomeGeneration`, bumped only when a poll finds that `OutcomeStamp` moved (review minor; it was bumped by every poll). It also wakes every 5 minutes. A refresh with the same generation, week and 5-minute slot reads nothing.
  - The stamp names the Results' own inputs. The app's snapshot can't be the trigger: its pace moves with the clock on every poll, and it lacks turn costs, merge events, `ownerSettingChange` and older releases' main checks. `PRAGMA data_version` can't either: `accrueActiveTime` writes on every engine tick.
  - It is one read on a reader connection, never the writer queue, and only while Mission Control is shown. A stamp that can't be read counts as a change.
  - `OutcomeStampTests.coversEveryTableRead` fails when the Results read a table the stamp leaves out.
- Tile lines that carry company text are gated whole. Turning-point labels are engine text built from the structured fields, except a setting change, whose stored values are gated with their words.
- Targets: Shipped opens `SelectTarget.backlogDone` (`backlog-done`: Backlog with done items shown), Live opens Releases, Spend opens Budget, Approvals opens the Inbox. `SelectTarget.results` (`results`) opens Mission Control. Both are in `scripts/redteam-display.sh`.
- `WhatNextButton` moved from beside the Show bar into the strip's header, so the split is byte-identical to `main`.
- The chart is collapsed by default when the window is under 900 pt, or when its height isn't known yet. The height compared is the window's (it was the detail view's, so a 900 pt window kept the chart closed).
- Labels of turning points under six days apart share the newest one's label and a "+N"; a chart with nothing in it says so.
- In a short window the preview and map row gives up height (to 200 pt), so the activity feed always stays in the window.
- Snapshots: `BRAHMA_SNAPSHOT_HEIGHT=900 scripts/ui-snapshot.sh planO/<name> mission`. The harness window joins every stage, as Stage Manager otherwise hands `screencapture` a tilted thumbnail.
- The week export (O10) is a button in the Shipped tile's corner, with the item inspector's Export replay icon; the tile is one click target with no menu. It opens O10's sheet as `AppSheet.replayExportWeek` (launch target `--open replay-export:week`) for the owner's week, the one the tile counts. `ExportModel` now takes a `ReplayExport.Subject`.
- Snapshots: O18-results-empty (Globex), -seeded (Initech), -rollback (a copied home with R-1 rolled back). They are 800 pt tall, so the chart is collapsed in all three.

---

### Task O19: Red team, docs and the final gate

> **Revision (design review, item 10).** **Hard-gated on G13 (`--ui-text-dump`, `seed-redteam.sh`) being on `main`.** The red team adds these checks:
> - a client item reaches an agent's prompt only behind the relayed prefix and in an untrusted block;
> - a client `@mention` wakes no one;
> - a client opened in a workspace is refused;
> - a merge of `.mcp.json` files an alert.

**Files:**
- Create: `scripts/seed-outcomes.sh` (a `seed-demo.sh` extension), `scripts/redteam-outcomes.sh`, and `.superpowers/sdd/planO/task-O19-report.md`.
- Modify: `site/` docs: new pages for Results, Setup, Approvals, What next, Owner MCP (including the threat model's owner-facing advice from M3, M7 and M8), Replay export and Notifications. Also the CLI reference, regenerated with `scripts/site-cli-docs.sh`.

**Steps:**
- [ ] **Step 1:** Seed the canary per spec §11. The value is assembled at run time, at least 8 characters, matching no `SecretScan` pattern. It is written into every Plan O surface **before** it is stored.
- [ ] **Step 2:** Walk every new screen with `ui-snapshot.sh` and G13's `--ui-text-dump`. Run every `owner-mcp` tool through a scripted JSON-RPC session. Export a replay of the seeded item and week. Plan a notification with a recording poster.
- [ ] **Step 3:** `redteam-outcomes.sh` fails on any form of the value from `EncodedForms.expand` in the dumps, the responses, the HTML and JSON, and the notice. It also checks:
  - the injection title arrives only inside an `UntrustedBlock`;
  - `tools/list` has no approve-like tool;
  - an agent-shell run of `owner-mcp serve` (fake turn environment and ancestry) is refused.
- [ ] **Step 4:** A reviewer reads every PNG and records `seen: none` per screen in the report.
- [ ] **Step 5:** The owner reviews the outstanding baselines and makes the approval commits (Global Constraints). The disabled snapshot tests are re-enabled.
- [ ] **Step 6:** Run the full suite and build the site. Commit: `test|docs: Plan O red team and owner docs (spec §11)`.

**Size:** M.

---

## Task summary

| Task | What | Size | Security | Needs Xcode/app |
|---|---|---|---|---|
| O0 | Re-baseline, frozen goldens, lint hooks | S | — | build only |
| O1 | Migration, setting-change log | S | — | build only |
| O2 | `ownerClient` role, client principal, pairing | M | yes | build only |
| O3 | Owner MCP read tools, `serve` | **L** | yes | build only |
| O4 | Client proposals (client sender, born tainted, Confirm) | **L** | yes | build only (+ one Confirm button) |
| O5 | Turn-config, canary, doctor hardening | S | yes | build only |
| O5b | Merge-time alert on client config files | S | yes | build only |
| O6 | Notification action policy | S | yes | build only |
| O7 | Actionable notifications (gated on G9) | M | yes | **[App]** |
| O8 | Replay scrub | M | yes | build only |
| O9 | Replay export and CLI | M | yes | build only |
| O10 | Export sheet | S | — | **[App]** |
| O11 | Approval policy text and CLI | S | — | build only |
| O12 | Approvals page | S | — | **[App]** |
| O13 | What next, core and CLI | **L** | yes | build only |
| O14 | What next UI | S | — | **[App]** |
| O15 | Setup checklist and CLI | S | — | build only |
| O16 | Setup card | S | — | **[App]** |
| O17 | Results core, CLI and MCP tool | M | — | build only |
| O18 | Results strip and chart | M | — | **[App]** |
| O19 | Red team, docs, baselines (gated on G13) | M | yes | **[App]** |

Total: 21 tasks, 11 S, 7 M and 3 L, about 3–3.5 weeks at Plan G's pace. "Build only" means the merge gate builds every target with Xcode, but the task's code and tests are core or CLI.
