# Brahma — the consolidated plan (2026-12-15)

This is the **one plan** for everything left to build. It replaces the ordering in the master roadmap (`plans/2026-10-21-master-roadmap.md` §1), in spec §13.3 (`specs/2026-11-21-any-product-and-hedges-design.md`) and in each plan's own "Sequencing" section. The written plans stay the source for *how* to build each piece; this document says *what*, *in which order*, *with which IDs*, and *what the owner must do*.

Inputs: the inventory (`/private/tmp/claude-501/s/086086430932/scratchpad/plan-inventory.md`, "inv"), the owner's answers in the ledger (`/Users/chandra/brahma/.superpowers/status-2026-12-13.md` lines 196–217, "ledger :n"), and the plans and specs cited per unit. Paths are relative to the repo unless absolute. `main` = `6b012634` (Plan O squash; tree identical to `7ba8e199`).

---

## 1. Summary (one screen)

**Goal.** Brahma is a **public product**: a local-first, governed Mac app + CLI that runs a company of AI agents. Agents propose, the engine verifies and lands, the owner approves (ledger :208).

**First public release (version 0.3.0) = the cut line.** It ships when all of these are merged, reviewed and red-teamed:
1. **SVC**: Plan R's engine *service* only (launchd service, `brahma engine …`, upgrade drain, app as client) plus the *light* module split the service needs (Foundation + Model + the two new client/service targets). R's codebase-wide split is cut.
2. **VM + TOOLS + PROF**: the Linux micro-VM backend (spec X8a) as the default isolation, the one **engine-side company-tools endpoint** (DB-3, so no turn opens the database), and the rule that **Workspace and Full profiles require a VM** (Sandboxed may fall back to Seatbelt, labelled).
3. **REL**: release engineering — signed + notarized DMG, Sparkle 2 auto-update (install only on the owner's click, engine drained first), Homebrew cask, opt-in redacted crash reports, release checklist. Hosted on `08chandra/brahma` itself (GitHub Releases + Pages).
4. **POL**: all of Plan P (change feed, CLI help/errors, UI polish, U-1…U-5, golden-path tests, flakes).
5. **LEAK-1…4 (release gate)**: Cmd-C through the strict copy check; remove handbook "Export anyway"; store the approver's verdict (migration); `open_ref` hashes and serves the same bytes.

**Order.** Phase 1 SVC → Phase 2 VM ∥ REL (max 2 code lanes while the BrahmaSafety kernel is edited) → Phase 3 POL → **GATE: first public release** → **dogfood #1** (software company, ~8 agents, 1 week, 72 h soak inside) → CHAN (email + GitHub channels, with PR-text gating) → PR mode live → CONT (content pack, spec X3a) → **dogfood #2** (cited report + a PR-mode software company) → the rest: macOS VM + Docker, more providers, Codex, the other product packs + full-stack templates, more channels, published bench, walkthroughs, Reach (lid closed, runner, Slack push, phone approvals), then ops, connectors, browser tool, generator.

**Size.** About 57–72 implementer-days to the first release, ~31–40 more to dogfood #2, ~125–160 after it. Realistic wall clock: **first release in about 2–4 weeks** of running agents from restart, **the whole plan in about 8–16 weeks** (section 8). Estimates in this repo have run low before (Plan R went from 9–12 to 22–27 days).

**Restart from.** Three paused, unreviewed WIP commits: `planR d1186ff6`, `planX4-vm fb13d3e5`, `release-eng d754fdfb`. Each is reviewed first, then kept as described in section 9.

---

## 2. One ID scheme

Every unit has a fresh ID `PREFIX-n`. Old names appear only in the mapping table (2.2).

### 2.1 Prefixes

| Prefix | Area | Phase |
|---|---|---|
| HOUSE | housekeeping before restart | 0 |
| SVC | engine service + light split (from Plan R) | 1 |
| VM | Linux micro-VM isolation (spec X8a, from "Plan X4") | 2 |
| TOOLS | one engine-side company-tools endpoint (DB-3, first half) | 2 |
| PROF | Workspace/Full require a VM | 2 |
| REL | release engineering | 2 |
| POL | polish (Plan P Tasks 5–20) | 3 |
| LEAK | the four leak gaps (release gate) | 2–3 |
| HARD | small safety residuals riding with LEAK | 3 |
| GATE | first public release gate | 4 |
| DOG | dogfood runs | 5, 9 |
| CHAN | Approved channels core: email, GitHub (spec X4) | 6 |
| PR | PR mode live (spec X5 = "planX8", already built, dormant) | 7 |
| CONT | content pack and pack schema v2 (spec X3a) | 8 |
| VMX | macOS VM + Docker backends (spec X8b) | 10 |
| PROV | more providers + local models (spec X1b) | 10 |
| CODEX | Codex runtime (spec X2) | 10 |
| PROD | media, physical, business packs (spec X3b) + streaming big-file scan | 10 |
| TPL | deployable full-stack templates (spec X11) | 10 |
| CHAN2 | more channels: Stripe, Slack, Cloudflare DNS, Shopify (spec X10) | 10 |
| BENCH | `brahma bench`, published benchmark (spec X6b) | 10 |
| WALK | recorded walkthroughs (spec X9) | 10 |
| REACH | lid closed, remote runner, Slack push, phone approvals (spec X7) | 10 |
| OPS | ops (roadmap §2.10) | 11 |
| CONN | MCP connector gateway + catalog (spec "X-gateway", roadmap Plan 11 connectors) | 11 |
| BROWSER | browser tool (roadmap Plan 11 browser) | 11 |
| GEN | role/pack generator (roadmap §2.12 "Plan G") | 11 |
| DATA | DB-2: short write transactions, retention | 11 |
| PRE | owner/agent pre-work reports (outlines' pre-work table) | any |

### 2.2 Old name → new ID

**Plan R** (`/Users/chandra/brahma-wt/planR/docs/superpowers/plans/2026-11-21-planR-restructure-service.md`, rev 3.2)

| Old | New | Note |
|---|---|---|
| R Task 0, 0b | done | `5f55b207`, `4a7f559e` (inventory delta on 7ba8e199) |
| R Task 1 | SVC-1 | trimmed (see SVC-1) |
| R Task 1b | SVC-2 | only the Foundation→Domain (1) and Model→Domain (7) cuts + `JSONValue` |
| R Task 2 | SVC-2 | BrahmaFoundation + BrahmaModel |
| R Task 3 | SVC-2 | the BrahmaSafety boundary check |
| R Tasks 4, 5, 6, 7, 8, 10, 11, 12, 13 | **CUT** | codebase-wide split, `CompanyScope`, `AskService`, tick participants, test-target split |
| R Task 9 | SVC-3 (part) | only `TaskRegistry` (16 slots), `setServiceHold`, and the ruled shutdown fix; no `TickParticipant` |
| R Task 14 | SVC-4 | |
| R Task 15 | SVC-5 | |
| R Task 16 | SVC-6 | + `HoldForUpgrade`/`ReleaseHold` for REL |
| R Task 17 | SVC-7 | |
| R Task 18 (ruling R-R1) | SVC-8 | |
| R Task 19 | SVC-9 | |
| R Task 20 | SVC-10 | |

**Plan P** (`plans/2026-11-21-planP-polish.md`)

| Old | New |
|---|---|
| P Tasks 1–4 | done (`3280ed1a`) |
| P 5, 6, 7 | POL-1, POL-2, POL-3 |
| P 8, 9 | POL-4, POL-5 |
| P 10, 11 | POL-6, POL-7 |
| P 12, 12a, 12b, 12c | POL-8, POL-9, POL-10, POL-11 |
| P 13, 14, 15 | POL-12, POL-13, POL-14 |
| P 16 | POL-15 |
| P 17, 18, 19, 20 | POL-16, POL-17, POL-18, POL-19 |

**VM isolation** ("Plan X4", `/Users/chandra/brahma-wt/planX4-vm/docs/superpowers/plans/2026-11-27-planX4-vm-isolation.md`; spec X8a + X8b)

| Old | New |
|---|---|
| planX4 T0 | done (`04879d72`) |
| planX4 T1–T8 | VM-1 … VM-8 |
| planX4 T9 | VM-9 (layout) + TOOLS-1 (the `/t/mcp/` route grows into the endpoint) |
| planX4 T10–T14 | VM-10 … VM-14 |
| planX4 T15, T16 (spec X8b) | VMX-1, VMX-2 |
| planX4 T17, T18 | VM-15, VM-16 |
| spec X8a | VM-* + TOOLS-* + PROF-1 |
| spec X8b | VMX-* |

**Release engineering** (`/Users/chandra/brahma-wt/release-eng/docs/superpowers/plans/2026-11-27-release-engineering.md`)

| Old | New |
|---|---|
| T0 | done (`b2e1b999`) |
| T1–T8 | REL-1 … REL-8 |
| 2026-12-04 owner release decisions (`origin/plan-x-next 6c0c531e`) | section 5.3 of this plan |

**Spec X sub-plans** (outlines: `plans/2026-11-21-planX-outlines.md`)

| Old | New |
|---|---|
| X1 (runtime, gateway, billing, pacing) | done (`a56d2301`) |
| X1b | PROV |
| X2 | CODEX |
| X3a | CONT |
| X3b | PROD |
| X4 (Approved channels) | CHAN |
| X5 = "planX8" (`plans/2026-11-27-planX8-pr-mode-import.md`, built `3615e8b5`, dormant) | PR |
| X6a | done (`108fb802`) |
| X6b | BENCH |
| X7 | REACH |
| X8a / X8b | VM (+TOOLS, PROF) / VMX |
| X9 | WALK |
| X10 | CHAN2 (no Bluesky) |
| X11 | TPL |
| "X-gateway" / "X-connectors" | CONN |
| Pre-work table rows 1–13 | PRE-1 … PRE-13 (row 1 is done) |

**Database plans** (`specs/2026-11-27-db-redesign-design.md` §8)

| Old | New |
|---|---|
| DB-1 | done (`3fcaa4ce`) |
| DB-2 | DATA-1 |
| DB-3 first half (engine-side company tools for all runtimes) | TOOLS-1, TOOLS-2 |
| DB-3 second half (runner read model on the socket) | **CUT** by DB owner decision 3 (2026-12-04): the socket carries control and owner commands only; each runner keeps its own engine + DB. REACH-4 uses an owner-command channel only. |

**Old roadmap** (`plans/2026-10-21-master-roadmap.md` §2.9–2.20)

| Old | New |
|---|---|
| §2.9 dogfood week | DOG-1 |
| §2.10 Ops | OPS |
| §2.11 Plan M (marketing) | **after dogfood #2** (owner, section 10 Q1) |
| §2.12 "Plan G" (profile/pack generator) | GEN |
| §2.13 ML-2 (memory v2) | PARKED |
| §2.14 3b (performance and people) | PARKED |
| §2.15 4c skins (and the built `origin/plan4c-office` branch) | PARKED |
| §2.16 Plan 7 (external comms) | absorbed into CHAN + CHAN2 |
| §2.17 Plan 11 | connectors → CONN; browser → BROWSER; funds → CHAN's `money` class |
| §2.18 Plan 9 (labs, memory v2) | PARKED |
| §2.19 Plan 8 (headless server) | REACH-5 (Linux runner) |
| §2.20 Plan 10 (Steward) | PARKED |
| COLLAB-2 (collab v2) | PARKED |

**Follow-ups** (inv §1d) — each rides with the unit that touches its area (owner, ledger :216).

| Old | New home | Gate? |
|---|---|---|
| F-copy (~75 `.textSelection` views bypass the strict copy check) | LEAK-1 | **yes** |
| F-export (handbook "Export anyway") | LEAK-2 (remove it) | **yes** |
| F-verdict (approver's verdict on the ask) | LEAK-3 (migration, with POL-1) | **yes** |
| F-openref (`open_ref` check→read window) | LEAK-4 (hash and serve the same bytes, with TOOLS-2) | **yes** |
| G-F5 / F-pr-text (PR titles and bodies ungated) | CHAN-5 (outbound DLP), precondition for PR-1 | before any send |
| F-mirror (files > 50 MiB withheld from the mirror) | PROD-2 (streaming values-only scan) | no |
| F-onscreen | closed: on-screen gate stays lenient (owner, ledger :214) | — |
| F-activity (red-team Activity proof) | GATE-1 | harness |
| G-open (`modelStringsAreOnlyNotDrawn` test missing) | POL-8 | no |
| G-F1 / O-F6 (`Shown`-typed CLI printer) | POL-4 | no |
| G-F2 (OCR of images) | PROD-1 | no |
| G-F3 (re-splice redacted edits) | PARKED (only if the owner asks after dogfood) | — |
| G-F4, F7, F8, F11 (gate edge cases) | HARD-1 | no |
| G-F6 (`.rtf`/`.step` scanned as binary), G-F9 (decoded PDF/image parts in the mirror) | PROD-2 | no |
| G-F10 (`plugin validate` output cut before gating) | CONN-1 | no |
| O-F1 (measure notification rubber-stamping) | BENCH-1 | no |
| O-F2 (model for "What next") | GEN-1 | no |
| O-F3 (spend-capped grant) | CHAN-3 (needs a spec section) | no |
| O-F4 (phone companion phase 2) | REACH-3 (merged with X7's phone approvals) | no |
| O-F5 (owner MCP over HTTP) | REACH-3, only if a client needs it | no |
| O-plan (sprints w/o planner read clean; preview ref path; escalation reason taint) | HARD-1 | no |
| S-F9 (Git LFS in diffs), spec F-X3 (blob export in PR mode) | PROD-3 | no |
| S-F10 (whole submit in the engine), S-F11 (root staging in the helper) | TOOLS-2 (evaluate; build only if the endpoint makes it cheap) | no |
| DB1-carry (lock pid via `proc_pidpath`; pre-DB-1 fixture) | SVC-6 | no |
| X1-carry (gateway bench at the release perf pass; canary re-run after the key change) | REL-8 (bench), VM-13 (canary) | no |
| P-flakes (4 open flakes, 90 s unit budget, orphan `~/.brahma-test-*`, `swift test -c release` build) | POL-18; release build check in REL-8 | the release build check: yes |
| P1-minors: sidebar arrow keys/⌘F; bidi in `TerminalText.sanitize`; lock fd `O_CLOEXEC`; Linux XDG paths | POL-10; POL-4; SVC-6; REACH-5 | no |
| SPEC-F: F-X1 Admin API cost reconciliation | PROV-1 | no |
| SPEC-F: F-X4 CaMeL-style quarantined reader | PARKED (research) | — |
| HOUSE items (12/04 decisions on main, `repoURL`, "Fable" lines) | HOUSE-1, HOUSE-2 | no |
| TELL-OWNER list (inv §1d) | GATE-1 release notes + owner summary | — |

### 2.3 Cut or parked

| Item | Status | Owner's reason (ledger line) |
|---|---|---|
| R's codebase-wide module split (R Tasks 4–8, 10–13; graph B beyond Foundation/Model) | **CUT** | "Service only + light module split (only what the service needs); drop the codebase-wide restructure" (:209). Inventory rationale: no visible change, and it is the main source of rebase conflicts for every lane (inv §3 D). |
| DB-3 runner read model | **CUT** | DB decision 3 (2026-12-04): socket = control + owner commands only. |
| 4c office skin (`origin/plan4c-office`, 19 commits) | **PARKED until after the first release** | Round 5 (:213). Inventory: an easter egg that predates Plan G's display gates; ~9k lines to re-audit. |
| Bluesky channel | **CUT from CHAN2** | Round 5: X10 = Slack, Stripe, Cloudflare DNS, Shopify (:213). No reason recorded. |
| 3b performance and people | PARKED | Round 4 (:212). Was always "rewrite on dogfood data". |
| Plan 9 (labs, embeddings, procedural memory) | PARKED | Round 4. |
| Plan 10 (Steward) | PARKED | Round 4. |
| Collab v2 | PARKED | Round 4. |
| Memory v2 (ML-2) | PARKED | Round 4. |
| Extra map skins (Hive/Village) | PARKED | Round 4. |
| G-F3 re-splice, F-X4 quarantined reader | PARKED | Only on owner request / research. |
| Plan M marketing | **after dogfood #2** | Owner ruling 2026-12-15 (section 10, Q1). |

---

## 3. Phases, lanes and hard dependencies

```
Phase 0  HOUSE (same day)
Phase 1  SVC-0 … SVC-10                              one code lane (moves + two kernel edits)
Phase 2  lane A: VM-0 … VM-16 + PROF-1 + TOOLS-1/2 + LEAK-4
         lane B: REL-0 … REL-8                       max 2 code lanes while BrahmaSafety is edited
Phase 3  lane B (after REL merges): POL-0 … POL-19 + LEAK-1/2/3 + HARD-1
         lane A continues VM until done
Phase 4  GATE-1 … GATE-3   → FIRST PUBLIC RELEASE 0.3.0
Phase 5  DOG-1 (on the released build)
Phase 6  CHAN-0 … CHAN-16                            runs alone (highest-risk subsystem)
           optional lane B: CONT-0 … (section 3.2)
Phase 7  PR-0 … PR-3                                 PR mode live
Phase 8  CONT-0 … CONT-13 (if not already run beside CHAN)
Phase 9  DOG-2
Phase 10 lanes (start priority = owner's listing): VMX, PROV, CODEX, PROD (+TPL plan), CHAN2, BENCH, WALK, TPL build, REACH
Phase 11 OPS, CONN, BROWSER, GEN, DATA
```

### 3.1 Hard dependencies (must hold)

| Unit | Needs, merged first | Why |
|---|---|---|
| SVC-4 … SVC-10 | SVC-2 (Foundation/Model exist) | `BrahmaEngineClient` depends only on Safety/Foundation/Model and sits below BrahmaCore (R Task 14 "Files"). |
| VM-5 | owner X8a-0 boot probes (OWN-3) | stop rules (i)/(ii) are unprobed (VM inventory §3). |
| VM-5 | SVC-8 merged | both edit BrahmaSafety; kernel edits are serialized (inv §2 item 4). |
| VM-* rebase | SVC-10 merged | `EngineServiceDeps.isolationBackends` exists only after SVC (VM inventory §1). |
| REL-1 (BuildInfo half), REL-2 (doctor half), REL-5, REL-6 (doctor half), REL-7 | SVC-10 | release inventory (a), (e). |
| REL-5 | SVC-6's `HoldForUpgrade`/`ReleaseHold` | the update must drain the engine first. |
| POL-1 … POL-3 | SVC-10 | the change feed lives in the service. |
| TOOLS-1 | VM-9 | the `/t/mcp/` route is the endpoint's first client. |
| PROF-1 | VM-11 | needs `auto` selection and the labelled fallback. |
| LEAK-3 | POL-1 | one migration window. |
| GATE-1 | every unit in Phases 1–3 and LEAK-1…4 | release gate. |
| DOG-1 | GATE-3 | dogfood runs the released build. |
| CHAN | DOG-1 done | spec §13.3: channels land on an engine proven in a week of real use. |
| PR-1 | CHAN-5 (PR text gating as DLP) and CHAN-7 (executor) | owner, ledger :214; gated-display spec §13 F5. |
| CONT | X1 (done), S (done) | model classes, helper ops. |
| DOG-2 | PR-3, CONT-13 | spec decision 19; dogfood #2 includes a PR-mode company. |
| VMX | VM | shared interface. |
| CODEX | TOOLS (endpoint), VM | X2 T3 becomes "use TOOLS"; VM legs. |
| PROD | CONT | pack schema v2, toolchain registry, blob store. |
| CHAN2 (all types) | DOG-2 proves CHAN | X10 outline "Depends on". |
| TPL build | CHAN2-1 (Stripe), WALK, CHAN email | X11 outline; **Stripe before TPL**. |
| WALK | CONT (toolchain registry), PR live | X9 outline. |
| BENCH | CODEX | runtime comparison (X6b outline). |
| REACH-3 (phone money approvals) | CHAN (money cards), CHAN2-1 if Stripe actions are approved from the phone | **channels before phone money approvals**. |
| REACH-1/2/4 | SVC | service + IPC. |
| CONN | CHAN | reuses CHAN's policy and audit (spec §13.3). |
| GEN | CONT | pack schema v2. |
| DATA-1 | POL-1 … POL-3 | polling changes (DB spec §8). |

### 3.2 Lane rules

- **At most 2 code lanes while any lane edits `Sources/BrahmaSafety` or moves code** (owner, ledger :216). Applies in Phase 1 (one lane: moves + LocalSocket + SeatbeltProfile), Phase 2 (VM-5's `Purpose.vmHost`/`ToolPaths`; PROF-1's `PermissionProfile` is in `Sources/BrahmaSafety/Sandbox/PermissionProfile.swift`), and any later unit that edits the kernel (VMX-2 `ToolPaths` docker, BROWSER, REACH phone listener if it lands in the kernel). Outside those windows: up to 4 lanes.
- **Kernel edits merge one at a time**, each with its own Opus security review at high effort.
- **POL starts in lane B when REL merges**, while VM continues in lane A. This keeps the owner's order (P after the service and after release engineering) and the 2-lane cap. If the owner wants P strictly after VM too, add ~1–2 weeks (section 8).
- **CONT beside CHAN (optional).** The owner's listing puts CONT after PR mode live. CONT touches packs, kits and the helper; CHAN touches policy, executor, accounts. Running CONT as lane B during CHAN saves ~1–2 weeks; the owner approved it (section 10, Q3): CONT runs as lane B during CHAN.

---

## 4. Work units

Column key: **Gets** = what the owner gets, in plain English. **From** = the plan section to execute (or "needs a full plan", with the plan-writing task as the unit's `-0`). **Size** = implementer-days (S ≤ 0.5, M ≈ 1, L ≈ 2–3). **Deps** = hard deps beyond the previous unit in the same lane. **Owner** = owner-only steps (detail in section 7). **Gate** = release gate. **Rides** = follow-ups that attach here.

### Phase 0 — HOUSE

| ID | Gets | From | Size | Deps | Owner | Gate | Rides |
|---|---|---|---|---|---|---|---|
| HOUSE-1 | This plan on `main`; the 2026-12-04 release decisions recorded on `main` (section 5.3, this file); every plan file read as "Opus for all" (this plan overrides the Fable/Sonnet lines; each `-0` re-plan task edits its plan's model line). | this file | S | — | — | no | HOUSE items |
| HOUSE-2 | The website links to the public repo: `site/site.config.ts:9` `repoURL: 'https://github.com/08chandra/brahma'`. Deploy waits for GATE-3. | `plans/2026-11-19-website-docs.md` Task 1 notes | S | — | — | no | — |
| HOUSE-3 | Rebase the three paused branches onto `main` (`git rebase --onto main 7ba8e199 <branch>`; trees are identical, so no conflicts expected) and fresh backup bundle (`~/brahma-backups/`). | ledger :211 | S | — | — | no | — |

### Phase 1 — SVC: the engine service + light split

**Source:** Plan R rev 3.2 on branch `planR` (path in 2.2), spec `specs/2026-11-21-restructure-service-design.md`, inventory `.superpowers/sdd/planR/inventory.md` (incl. the Task 0b delta). Owner decisions RQ1–RQ4, O-3, spikes 2 and 3 are done (ledger :96–97). **SVC-0 writes Plan R rev 4 (service only)** in place in that file before any code.

**The light split, defined.** `BrahmaEngineClient` must not import BrahmaCore (BrahmaCore's lock sites depend on it for `EngineSuspension`), so it needs `BrahmaPaths`, `OwnerKey`, `EngineLock`, `JSONValue` and the model values below BrahmaCore. The split is therefore exactly:

```
BrahmaSafety → BrahmaFoundation → BrahmaModel → BrahmaCore (everything else stays here, unsplit)
BrahmaEngineClient → Safety, Foundation, Model;  BrahmaCore → BrahmaEngineClient
BrahmaService → BrahmaCore, BrahmaEngineClient;  brahma, BrahmaAppModel → + EngineClient, Service
```

That is the 1 Foundation→Domain and 7 Model→Domain cuts from R's graph-B scan (R plan "Target graph"), not 26. Git, Domain, AgentTools and Engine stay inside BrahmaCore.

| ID | Gets | From | Size | Deps | Owner | Gate | Rides |
|---|---|---|---|---|---|---|---|
| SVC-0 | Plan R rev 4: Tasks 4–8 and 10–13 marked cut; Task 9 reduced; every `Sources/BrahmaDomain|BrahmaEngine|BrahmaGit|BrahmaAgentTools/…` path in Tasks 14–20 re-pointed to `Sources/BrahmaCore/…`; `allowedEdges` = the light graph; test targets: keep `BrahmaTestSupport` (MovedPaths only) + `BrahmaServiceTests` (Task 14) + `BrahmaCLITests` (Task 17); no `BrahmaGuardTests` split; ruling on the `HoldForUpgrade`/`ReleaseHold` pair (recommend: lease of 10 min, renewed by the app; release inventory (e)). Independent Opus plan review. | R plan, R inventory | S–M | HOUSE-3 | — | yes | — |
| SVC-1 | Guard rails: `ModuleGraphTests`, `PublicSurfaceTests`, `MovedPaths`, `GuardAllowlistTests`, `SafetyLintRootsTests` (computed `scanned`), **CLI goldens** captured before any move. | R Task 1 (Task 0b counts) | L | SVC-0 | — | yes | — |
| SVC-2 | `BrahmaFoundation` and `BrahmaModel` targets; the 8 type cuts + `JSONValue`, `TurnEnvironment`, `StoppedByOwner`, `OrchestratorLock`→`EngineLock`; the Safety boundary check. No behaviour change; test count unchanged. | R Tasks 1b (subset), 2, 3 | L | SVC-1 | — | yes | — |
| SVC-3 | The engine's task slots become one `TaskRegistry` (16 slots, Task 0b), `Orchestrator.setServiceHold(_:)`, and the ruled fix: `shutdown` cancels and awaits `gateTask` and `taintRetryTask` before the Store closes. Inline tick order unchanged (no `TickParticipant`). | R Task 9 (registry, hold, shutdown parts only) | M | SVC-2 | — | yes | — |
| SVC-4 | `BrahmaEngineClient` (wire protocol, client, `EngineStatusReport`, `BuildStamp`, `OwnerProof`) and **kernel** `Net/LocalSocket.swift` (Opus high review). `make-app.sh` writes `BuildInfo`. | R Task 14 | M–L | SVC-3 | — | yes | — |
| SVC-5 | `BrahmaService`: host, locks, IPC server, peer auth, crash loop, logs; absolute `claude` path for launchd (spike 2). | R Task 15 | L | SVC-4 | — | yes | — |
| SVC-6 | Suspend/resume, upgrade drain (exit 75), schema mapping, kill switch with a wedged service; the 10 lock sites wrapped. **Plus** `HoldForUpgrade`/`ReleaseHold` (owner-proof HMAC, leased) for REL-5. | R Task 16 | L | SVC-5 | — | yes | DB1-carry (`proc_pidpath` on the lock pid; pre-DB-1 fixture); lock fd `O_CLOEXEC` |
| SVC-7 | `brahma engine install|uninstall|status|start|stop|serve|run|logs`; LaunchAgent; `brahma run` stays an alias; `doctor`/`status` frozen (O-3). | R Task 17 | M | SVC-6 | — | yes | — |
| SVC-8 | Seatbelt denies the service socket to sandboxed turns; canary probe `engine-socket` (**kernel**, ruling R-R1 accepted by the controller, ledger :87). | R Task 18 | S | SVC-7 | — | yes | — |
| SVC-9 | The app is a client: the engine keeps running when the app quits; Settings › Engine; reconnect; interactive `LoadSecrets` kept (spike 3). | R Task 19 | L | SVC-8 | live check (OWN-1) | yes | — |
| SVC-10 | Docs ("Running the engine"), measurements, cleanup; full suite + red team; squash to `main`; push. | R Task 20 | S | SVC-9 | — | yes | — |

Phase 1 total: **about 12–16 implementer-days.**

### Phase 2, lane A — VM, PROF, TOOLS

**Source:** VM plan + its inventory (`/Users/chandra/brahma-wt/planX4-vm/.superpowers/sdd/planX4/inventory.md`), spec §8.8, decisions 11 and 21. **VM-0 revises the VM plan** onto post-SVC `main` and adds PROF-1, TOOLS-1/2 and LEAK-4 as full tasks.

VM-0 must settle (from the inventory and the owner's answers):
- **Platform floor:** `Packages/BrahmaVMHost` at `.macOS("15")` (Containerization's real floor, VM inventory §4); `linux-vm` available on macOS 15+ **if the owner's boot probe on 15 passes**, else a runtime check for 26; `macos-vm` runtime-gated to macOS 26 (owner 12/04, confirmed round 7). One package, two runtime floors.
- **Hooks:** `backend.prepare` in `RuntimeProcessRunner.execute` (`Turns/TurnRunner.swift:277`); backends injected through SVC's `EngineServiceDeps`; tick work as inline slots in `Orchestrator.schedule` (VM inventory §5), not `TickParticipant`s.
- **P artefacts that do not exist yet** (`cli-tree.tsv`, `ChangeTopics.map`, `ScreenInventoryTests`, `ScriptedTurnRunner`): VM tasks list the rows; POL-1/POL-4/POL-6/POL-16 add them.
- **Model line:** Opus for every implementer and reviewer; Opus high for T5, T7, T8, T10, T12, T13, T18, PROF-1, TOOLS-2.

| ID | Gets | From | Size | Deps | Owner | Gate | Rides |
|---|---|---|---|---|---|---|---|
| VM-0 | VM plan rev 2 (above) + full task text for PROF-1, TOOLS-1, TOOLS-2, LEAK-4. Plan review. | VM plan, VM inventory, DB spec §8, this plan | M | SVC-10 | OWN-3 can start now | yes | — |
| VM-1 | `IsolationBackend` and its value types; `TurnShape` gains `backend`, `layout` (key unchanged for today's shapes). | VM T1; WIP `fb13d3e5` | S | VM-0 | — | yes | — |
| VM-2 | Today's Seatbelt launch behind the interface, byte-identical. | VM T2 | S | VM-1 | — | yes | — |
| VM-3 | Migration `"vX8-isolation"`, host facts, RAM/disk admission. | VM T3 | M | VM-2 | — | yes | — |
| VM-4 | Linux image registry, reproducible build, sha256 pin, verify at boot, `brahma isolation images`. | VM T4 | M | VM-3 | OWN-4 (first image build) | yes | — |
| VM-5 | `brahma-vmhost` package, protocol, **kernel** `Purpose.vmHost` + `ToolPaths` entries, signing with the virtualization entitlement. | VM T5 | L | VM-4, SVC-8, OWN-3 | OWN-3 | yes | — |
| VM-6 | `LinuxVMBackend`: one VM per turn from a pre-booted spare, per-agent home volume. | VM T6 | L | VM-5 | OWN-4 | yes | — |
| VM-7 | vsock relays: gateway and egress proxy only. | VM T7 | L | VM-6 | — | yes | — |
| VM-8 | Worktree-only mount + read-only history snapshot; link escapes refused on read-back. | VM T8 | L | VM-7 | — | yes | — |
| VM-9 | Whole-turn layout for gateway turns; company tools over the gateway's `/t/mcp/` route. | VM T9 | L | VM-8 | — | yes | — |
| VM-10 | Split layout for subscription turns, labelled **VM (commands)**; the prefix refuses when the VM is gone. | VM T10 | M | VM-9 | — | yes | — |
| VM-11 | `auto` selection, the labelled **WEAKER ISOLATION** fallback, `measure`'s isolation row. | VM T11 | M | VM-10 | — | yes | — |
| PROF-1 | **Workspace and Full profiles require a VM backend.** Sandboxed may fall back to Seatbelt, labelled. Explicit Seatbelt with Workspace/Full is refused; existing companies on those profiles on a Mac with no VM get a clear notice and an ask to switch to Sandboxed (nothing silently changes). The `workspaceCaveat` (`SettingsModel.swift:13,79`) and the docs shrink to match. **Kernel** if `PermissionProfile` (`BrahmaSafety/Sandbox/PermissionProfile.swift`) changes. See section 10, Q4 and Q5. | needs a full task (VM-0) | M | VM-11 | — | yes | — |
| VM-12 | Emergency stop and orphan recovery for VMs. | VM T12 | M | VM-11 | — | yes | — |
| VM-13 | Canary backend layer: probes per (runtime, backend, layout). | VM T13 | L | VM-12 | live canary (OWN-5) | yes | X1-carry: canary re-run after the key change |
| VM-14 | `company isolation`, `agent isolation`, `settings isolation-overflow`; ISOLATION panel and badges. | VM T14 | S | VM-13 | — | yes | — |
| TOOLS-1 | **One engine-side company-tools endpoint** serving every runtime: whole-turn VM turns (VM-9's route), split-layout and Seatbelt host turns (`brahma mcp` becomes a thin stdio client of the engine endpoint, holding only the turn token). No agent process opens the database. | needs a full task (VM-0); DB spec §8 "DB-3"; VM T9; X2 outline T3 | L | VM-9 | — | yes | — |
| TOOLS-2 | Retire what TOOLS-1 makes redundant as a *boundary*: agent-process `MigrationPolicy.refuseIfPending`, the hook's `PendingTaint` file path, DB-side owner-shell checks become defence in depth (inv §3 B). Taint marking and company scoping unchanged (same handlers). Opus high review. | needs a full task (VM-0) | L | TOOLS-1, PROF-1 | — | yes | S-F10, S-F11 (evaluate only) |
| LEAK-4 | `open_ref` reads the file once, hashes those bytes, and serves exactly those bytes (no check→read window; no planted `.tmp-UUID` read as clean). | needs a full task (VM-0); ledger :183, :195, :203 | M | TOOLS-1 | — | **yes** | — |
| VM-15 | Memory soak with 2/4/8 concurrent VMs. | VM T17 | M | VM-14 | OWN-6 (soak run) | yes | — |
| VM-16 | Red team, `docs/runtimes/isolation.md`, final review; full suite; squash to `main`. | VM T18 | M | all lane A units | — | yes | — |

Lane A total: **about 21–26 implementer-days.**

### Phase 2, lane B — REL

**Source:** release plan + its inventory (`/Users/chandra/brahma-wt/release-eng/.superpowers/sdd/release/inventory.md`). REL-0 re-takes every "re-check after R" line against post-SVC `main`, and edits the plan for: hosting on `08chandra/brahma` (GitHub Releases for DMGs + `SHASUMS256.txt`; GitHub Pages for `appcast.xml`), the owner's existing Developer ID, Opus for all, and folding `render-plist.sh`/`sign.sh` into `make-app.sh` now that `BuildInfo` exists.

| ID | Gets | From | Size | Deps | Owner | Gate | Rides |
|---|---|---|---|---|---|---|---|
| REL-0 | Release plan rev (above); review of WIP `d754fdfb`. | release plan T0, inventory | S | SVC-10 | — | yes | — |
| REL-1 | `VERSION` (0.3.0), `BuildInfo.semver`, `Info.plist` template, `brahma --version`. | T1 | S | REL-0 | — | yes | — |
| REL-2 | Inside-out signing with hardened runtime and per-binary entitlements (incl. `brahma-vmhost`); ad hoc when no identity; `secrets-trust` doctor line; key-material scan. | T2 | M | REL-1 | — | yes | — |
| REL-3 | `dmg.sh`, `notarize.sh` (owner runs), `checksums.sh`. | T3 | M | REL-2 | OWN-8 | yes | — |
| REL-4 | Homebrew cask rendered from the stapled DMG's sha256. | T4 | S | REL-3 | OWN-9 | yes | — |
| REL-5 | Sparkle 2: daily check, **no automatic install**, owner approves each update; app-side EdDSA pre-check; engine held and drained first (SVC-6's leased hold); service restarted on the new build. Opus high. | T5 | L | REL-4, SVC-6 | OWN-10 | yes | — |
| REL-6 | Opt-in crash reports: local, redacted with `TextGate`, shown, sent only by the owner (prefilled GitHub issue). No network path. | T6 | M | REL-5 | — | yes | — |
| REL-7 | `SMAppService` for Developer-ID builds in `/Applications` on the default home; one-time LaunchAgent migration; translocation refused. Opus high. | T7 | M | REL-6 | — | yes | — |
| REL-8 | `release.sh`, `dry-run.sh`, `docs/release/CHECKLIST.md`, `OWNER-SETUP.md`, README; site installer values printed. **`swift test -c release` builds** (it did not at planS-next, ledger :39). Final review; squash to `main`. | T8 | M | REL-7 | — | yes | X1-carry: gateway bench at the release perf pass |

Lane B (REL) total: **about 7–9 implementer-days.**

### Phase 3 — POL (Plan P Tasks 5–20), lane B after REL

**Source:** `plans/2026-11-21-planP-polish.md` (spec `specs/2026-11-21-polish-design.md`, decisions 01:13, 01:16, 01:25). **POL-0 re-paths P onto the real layout** — R's full split is dropped, so P's paths are wrong (inv §2 item 2):

| P's path | Real path after SVC |
|---|---|
| `Sources/BrahmaStore/ChangeTopics.swift`, `Sources/BrahmaStore/Migrations.swift` | `Sources/BrahmaCore/Store/ChangeTopics.swift`, `Sources/BrahmaCore/Store/Migrations.swift` (register `"vP-change-topics"` after the last registration, incl. `vX8-isolation` and LEAK-3's) |
| `Tests/BrahmaStoreTests/…` | `Tests/BrahmaCoreTests/Store/…` |
| `Sources/BrahmaDomain/<Dir>/…` | `Sources/BrahmaCore/<Dir>/…` |
| `Sources/BrahmaEngine/Turns/TurnRegistry.swift` | `Sources/BrahmaCore/Turns/TurnProcess.swift` (as implemented in P 1–4) |
| `Sources/BrahmaEngine/Testing/ScriptedTurnRunner.swift`, `Tests/BrahmaEngineTests/GoldenPathTests.swift` | `Sources/BrahmaCore/Testing/ScriptedTurnRunner.swift`, `Tests/BrahmaCoreTests/GoldenPathTests.swift` |
| `Tests/BrahmaGuardTests/{UnitTierHygiene,ThemeLint,…}Tests.swift` | `Tests/BrahmaCoreTests/…` (P 1–4 precedent) or `Tests/BrahmaAppModelTests/…` for app lints |
| `Sources/BrahmaService/ChangeFeed.swift`, `Sources/BrahmaEngineClient/Wire/Messages.swift` | unchanged (SVC creates these targets) |
| `FakeEngineClient` | `Tests/BrahmaTestSupport/` or `BrahmaServiceTests` (SVC-0 decides) |

POL-0 also regenerates P's counts on `main`, sets the toolchain to Swift 6.4.2, and replaces the model line with Opus.

| ID | Gets | From | Size | Deps | Owner | Gate | Rides |
|---|---|---|---|---|---|---|---|
| POL-0 | P re-pathed (table above), counts, VM/REL rows queued for POL-1/4/6. | P | S | REL-8 merged | — | yes | — |
| POL-1 | Change topics (SQLite triggers) + migration; maps VM's tables. | P 5 | M | POL-0, SVC-10 | — | yes | — |
| LEAK-3 | The approver's verdict is stored on the ask; the Inbox card shows "Reviewed by". Migration in the same window as POL-1. | ledger :200 | M | POL-1 | — | **yes** | — |
| POL-2 | `ChangeFeed` in the service pushes topic ids (control messages only, DB decision 3). | P 6 | M | POL-1 | — | yes | — |
| POL-3 | The app reloads on change notifications instead of a 500 ms poll. | P 7 | M | POL-2 | — | yes | `boardReloadsOffTheTick` flake (clock seam) |
| POL-4 | CLI tree frozen (incl. `engine`, `isolation`, release rows); help text with examples for every command. | P 8 | M | POL-3 | — | yes | G-F1/O-F6 `Shown`-typed CLI printer; bidi in `TerminalText.sanitize` |
| POL-5 | One shape for CLI errors; hints that resolve. | P 9 | M | POL-4 | — | yes | — |
| POL-6 | UI audit and a frozen screen inventory (incl. the ISOLATION panel, Settings › Engine, Updates). | P 10 | M | POL-5 | OWN-11 (baselines) | yes | — |
| POL-7 | Usability write-up for the owner; nothing changes until approved. | P 11 | S | POL-6 | OWN-12 (ruling) | yes | — |
| POL-8 | Theme tokens, contrast fixes, shared empty/loading/error states, theme lint. | P 12 | M | POL-7 | — | yes | G-open: `modelStringsAreOnlyNotDrawn` test |
| POL-9 | U-1 map reachable, U-2 goal + weekly share, U-5 Inbox at the sidebar top. | P 12a | M | POL-8 | — | yes | — |
| POL-10 | U-3 keyboard and VoiceOver. | P 12b | M | POL-9 | — | yes | sidebar arrow keys, ⌘F |
| POL-11 | U-4 stuck-agent wording, Inbox wording, WHY chip. | P 12c | M | POL-10 | — | yes | — |
| POL-12 | Polish A: shell, Mission Control, Activity, Agents, chat. | P 13 | M | POL-11 | — | yes | — |
| POL-13 | Polish B: Work screens. | P 14 | S–M | POL-12 | — | yes | — |
| POL-14 | Polish C: Inbox, Grants, Digest, Settings, Backups, sheets. | P 15 | M | POL-13 | — | yes | — |
| LEAK-1 | **Cmd-C**: every copy from the ~75 `.textSelection` views goes through the strict all-companies copy check (`Theme/Gated.swift`); refused = nothing copied. | ledger :185 | M | POL-14 | — | **yes** | — |
| LEAK-2 | **Remove** the handbook "Export anyway" after a hold. | ledger :185 | S | POL-14 | — | **yes** | — |
| HARD-1 | Small gate residuals: G-F4, F7, F8, F11; O-plan (sprints without a recorded planner read clean; a preview ref holding a path its setter wrote; escalation reason quoted without the approver's taint). Not a gate item. | gated-display spec §13; `plans/2026-12-12-planO-owner-outcomes.md:373` | M | LEAK-1 | — | no | — |
| POL-15 | Heavy-view performance with `--perf-bench`. | P 16 | M | HARD-1 | — | yes | — |
| POL-16 | Golden path in process (`ScriptedTurnRunner`). | P 17 | M | POL-15 | — | yes | — |
| POL-17 | Golden path black box. | P 18 | M | POL-16 | — | yes | — |
| POL-18 | Heavy suites to budget; the 90 s unit tier. | P 19 | M | POL-17 | — | yes | P-flakes: `smokeGoesThroughHelperOnce`, `poolLimitsConcurrency`, `boardReloadsOffTheTick`, `helperIsBuilt`; orphan `~/.brahma-test-*` dirs |
| POL-19 | Final docs and review; squash to `main`. | P 20 | S | POL-18 | — | yes | — |

Phase 3 total: **about 17–21 implementer-days** (P ~13–15, LEAK-1/2/3 ~2–3, HARD-1 ~1, re-path ~0.5).

### Phase 4 — GATE: first public release

| ID | Gets | From | Size | Deps | Owner | Gate | Rides |
|---|---|---|---|---|---|---|---|
| GATE-1 | Release candidate on `main`: full suite (`scripts/test.sh all`) on a quiet Mac; SafetyLint + display lints at baseline; **full red team incl. screens** (Mac unlocked); `LiveCanary/escapeSuite` DENIED on `linux-vm` (both layouts) and `seatbelt`; PROF-1 refusal; LEAK-1…4 each with a test that leaked before; `swift test -c release` builds; release dry run. | this plan; REL plan §10 row 13; VM plan §10 rows | M | Phases 1–3 | OWN-13 (screens) | **yes** | F-activity harness fix (Activity proof requires the seeded lines on screen) |
| GATE-2 | Owner legs: notarized DMG passes `spctl` on a fresh user; Homebrew install; live update N→N+1 with the engine drained and 0 interrupted turns; `linux-vm` boots on the owner's Mac (and on macOS 15 if a 15 machine is available); 0.3.0 tagged. | REL plan §10 row 13 (2), (3) | S + owner | GATE-1 | OWN-8, -10, -14, -15 | **yes** | — |
| GATE-3 | Publish: GitHub Release with DMG + `SHASUMS256.txt`, appcast on Pages, cask pushed to the tap, site deployed with the Installer tab live, release notes incl. the TELL-OWNER items. | REL-8 checklist; site README | S + owner | GATE-2 | OWN-16 | **yes** | — |

### Phase 5 — DOG-1

| ID | Gets | From | Size | Deps | Owner | Gate |
|---|---|---|---|---|---|---|
| DOG-1 | Dogfood #1 on the released 0.3.0: one software company, ~8 agents, one week, measured (`brahma measure`), a 72 h soak inside it, default isolation (`linux-vm`), conservative pacing. Protocol: pause 2 days and resume, kill the CEO, pull the network, hit the usage limit, owner away 24 h, mid-sprint reorg, a flaky test. Exit: fixes filed as units in their areas; CHAN, CONT plans finalized from the data. | roadmap §2.9; spec §13.3; X6a soak (`run-72h.sh`) | 1–2 calendar weeks | GATE-3 | OWN-17 (entry checklist), OWN-18 | no |

### Phase 6 — CHAN: Approved channels (email, GitHub)

Runs alone (highest-risk subsystem). **CHAN-0 writes the full plan** from the X4 outline (`planX-outlines.md` "X4") using DOG-1 data. Re-path notes: R's tick participants were cut, so the executor is an inline tick slot in `TaskRegistry` (SVC-3); P's notifications exist (POL).

| ID | Gets | From | Size | Deps | Owner | Rides |
|---|---|---|---|---|---|---|
| CHAN-0 | Full plan (+ PRE-12 provider notes). | needs a full plan | M | DOG-1 | plan approval | — |
| CHAN-1 … CHAN-16 | Owner-connected email and GitHub accounts; grants; `ChannelPolicy` (refuse → ask → auto; tainted input never auto; outside-content asks always wait for the owner); outbound DLP; exactly-once executor; agent tools; Inbox cards; kill switches (CHANNELS OFF); email (SMTP/IMAP, disclosure, opt-outs); GitHub (repo-scoped token; `.github/` always asks); inbound quarantine; `brahma accounts`; hash-chained audit with `--verify`; red team. Outline tasks 1–15 map to CHAN-1…CHAN-15; CHAN-16 = final review + merge. | X4 outline tasks 1–15 | ~16–20 total | CHAN-0 | OWN-19 | **CHAN-5 = G-F5 PR text gating**, built as the general "no stored value leaves through any channel" DLP rule, not a PR special case (inv §3 C); **CHAN-3 = O-F3** spend-capped grant if the owner wants it; Plan 7 guardrails; Plan 11 funds as the `money` class |

### Phase 7 — PR: PR mode live

| ID | Gets | From | Size | Deps | Owner |
|---|---|---|---|---|---|
| PR-0 | Re-read `plans/2026-11-27-planX8-pr-mode-import.md` and `.superpowers/sdd/planX8/redteam.md` against CHAN as merged. | X8 plan | S | CHAN-16 | — |
| PR-1 | `NoChannelGate` replaced by CHAN's policy + executor; every push/PR/comment is a channel action; PR text gated by CHAN-5. | X8 plan; X4 outline | M | PR-0 | — |
| PR-2 | Residual R1 (push token reachable by a same-uid agent) re-assessed: closed for Workspace/Full by PROF-1 (Q4 ruled: host harness Sandboxed); tests prove it. | X8 redteam R1–R4 | S–M | PR-1 | — |
| PR-3 | Live tests on the owner's test repo with branch protection; red team; merge. | `docs/runtimes/pr-mode.md` | M | PR-2 | OWN-20 |

Confirmed decisions (round 8): squash-only; merge title `<KEY>: <title> (PR n)`; any `.github/` change asks; a restart gets a fresh `-<n>` branch.

### Phase 8 — CONT: content pack (spec X3a)

| ID | Gets | From | Size | Deps | Owner |
|---|---|---|---|---|---|
| CONT-0 | Full plan from the X3a outline; PRE-7 licences; PRE-8 `docs/packs/content.json` reviewed. | needs a full plan | M | DOG-1 (data); CHAN optional (section 3.2) | OWN-21 |
| CONT-1 … CONT-13 | Pack schema v2 and model classes; `brahma-check` kits (words, style, structure, spell, links, cite, build); toolchain registry (pandoc, Hunspell) with first install as an owner ask; blob store; owner sign-off land gate + rubrics; editions (PDF, EPUB, site); EPUB preview; PDF diff; the content pack; recurring items that cost 0 turns when idle; software pack gains `family`. | X3a outline tasks 1–13 | ~12–15 total | CONT-0 | OWN-22 (toolchain asks) |

### Phase 9 — DOG-2

| ID | Gets | From | Size | Deps | Owner |
|---|---|---|---|---|---|
| DOG-2 | Dogfood #2: the content pack's 15–25-page cited research report to PDF + EPUB, with owner sign-off on outline and manuscript; plus one software company in PR mode; channels dry-run, then live. | decision 19; spec §13.3 | 1–2 calendar weeks | PR-3, CONT-13 | OWN-23 |

### Phase 10 — after dogfood #2

Start priority follows the owner's listing. Suggested lanes (≤ 4; ≤ 2 during a kernel edit):
- **Lane A:** VMX → CODEX → BENCH
- **Lane B:** PROV → CHAN2 (Stripe first) → REACH
- **Lane C:** PROD (+ TPL-0 plan written with it) → WALK → TPL build
- **Lane D (Phase 11):** GEN → CONN → BROWSER → OPS → DATA

Every outline unit starts with `-0`: write the full plan (R-style "re-read what merged, record the drift"), independent plan review, owner approval where the outline names owner choices.

| ID | Gets | From | Size | Deps | Owner | Rides |
|---|---|---|---|---|---|---|
| VMX-0 | VM plan T15/T16 re-read on merged VM. | VM plan | S | DOG-2 | OWN-24 (X8b-0 probes) | — |
| VMX-1 | Xcode work in a macOS VM (IPSW image, Xcode from `.xip`, APFS clones, 2-VM licence limit, canary layer); macOS 26 only. | VM T15 | L (~3) | VMX-0 | OWN-24 | — |
| VMX-2 | Docker as an optional backend (detected, never required; `--network none` + relay socket). Kernel: `ToolPaths` docker. | VM T16 | M (~1.5) | VMX-1 | — | — |
| PROV-0…8 | Gemini, Bedrock, Vertex, Azure OpenAI, local models (Ollama, LM Studio, llama.cpp, vLLM); offline mode; per-provider caps; capability probe. | X1b outline (needs a full plan) | ~7–9 | DOG-2 | OWN-25 | F-X1 Admin API cost reconciliation (PROV-1) |
| CODEX-0…10 | Codex CLI as a second runtime, API-key mode only, same guarantees or unavailable; uses TOOLS for company tools (X2 T3 shrinks). Stops at a probe report if any gate C-1…C-9 fails. | X2 outline (needs a full plan) | ~8–10 | VM, TOOLS, DOG-2 | OWN-26 | — |
| PROD-0…8 | Media, physical, business packs; ffmpeg, OpenSCAD, STEP→glTF; audio/STEP previews, image diff, contact sheets. | X3b outline (needs a full plan) | ~8–10 | CONT | OWN-27 | PROD-1: G-F2 OCR of images |
| PROD-2 | **Streaming values-only scan** so files over 50 MiB (video) are scanned, not withheld, from the mirror; decoded PDF/image parts scanned; `.rtf`/`.step` read as text. | ledger :174; gated-display spec §13 F6, F9 | M (~2) | PROD-1 | — | G-F6, G-F9 |
| PROD-3 | Blob/LFS: Git LFS in diffs; blob export in PR mode. | Plan S :1377; spec F-X3 | M | PROD-2, PR | — | S-F9, F-X3 |
| TPL-0 | Full plan for templates, written with PROD (same pack schema), built later. | X11 outline | S | PROD-0 | PRE-10 template repos | — |
| CHAN2-0 | Full plan for four channel types. | X10 outline (needs a full plan) | S | DOG-2 | — | — |
| CHAN2-1 | **Stripe** (restricted key; products/prices `modify`; refunds/payouts `money`; live mode an owner decision). First, because TPL needs it. | X10 outline | ~3 | CHAN2-0 | OWN-28 | — |
| CHAN2-2 | **Slack** bridge (Socket Mode; owner-only private channel as owner chat; never approvals). | X10 outline | ~3 | CHAN2-1 | OWN-28 | — |
| CHAN2-3 | **Cloudflare DNS** (one zone, record allowlist, publish asks). | X10 outline | ~3 | CHAN2-2 | OWN-28 | — |
| CHAN2-4 | **Shopify** (products, drafts; publish and price changes ask). | X10 outline | ~3 | CHAN2-3 | OWN-28 | — |
| WALK-0…7 | Engine-recorded walkthroughs of the candidate build that gate landing; attached to digest, Inbox and PR body; RECORD WALKTHROUGH button. | X9 outline (needs a full plan); PRE-13 | ~6–8 | CONT, PR | — | — |
| TPL-1…8 | `cf-fullstack` and `vercel-fullstack` templates with login, DB, Stripe; local smoke on every `main`; deploy only with approval; "LIVE PAYMENTS" card. | X11 outline | ~7–9 | CHAN2-1, WALK, CHAN email | OWN-29 | — |
| BENCH-0…9 | `brahma bench`, `bench-result.json`, verify; adaptive merge batch (not in PR mode); backlog mirror; Codex comparison probes; **results published** (decision 5). | X6b outline (needs a full plan); PRE-9 | ~8–9 | CODEX | OWN-30 | BENCH-1: O-F1 notification rubber-stamping metric |
| REACH-0…10 | Lid closed on power (and drain + sleep on battery); remote runner over SSH stream-local forwarding (each runner its own engine + DB; owner commands only); Slack push (counts, not content); phone approvals with passkeys over Tailscale Serve, per-action, money within Mac-set caps, bounded limit raises; Mac-only list. | X7 outline (needs a full plan); PRE-11 | ~13–16 | SVC, CHAN, CHAN2-1 (money from the phone), CHAN2-2 (Slack push may reuse the connection) | OWN-31 | REACH-3: O-F4 phone companion (one spec, one threat model), O-F5 only if needed; REACH-5: Plan 8 Linux runner + Linux XDG paths |

### Phase 11 — kept old-roadmap items

| ID | Gets | From | Size | Deps | Owner | Rides |
|---|---|---|---|---|---|---|
| GEN-0… | Role/pack generator: `propose_role`, versioned packs with diffs, hire from a description, save a company as a pack. | roadmap §2.12 (needs a full plan) | ~8–12 | CONT | plan approval | GEN-1: O-F2 model for "What next" |
| CONN-0… | MCP connector gateway, sandboxed connectors, sign-in asks, connector catalog; reuses CHAN policy and audit. | roadmap §2.17; spec §13.3 "X-gateway" (needs a full plan) | ~8 | CHAN | plan approval | CONN-1: G-F10 |
| BROWSER-0… | Browser tool (Playwright MCP, isolated profiles, quarantine), registered with the emergency stop. | roadmap §2.17 (needs a full plan) | ~8–10 | CONN, VM | plan approval | — |
| OPS-0… | Incidents and uptime, launch gate, change freeze, lifecycle stages (archive/delete), away mode, resume brief, secret-leak playbook, weekly board memo. | roadmap §2.10 (needs a full plan) | ~10–14 | SVC, CHAN | plan approval | — |
| DATA-0… | DB-2: short write transactions; retention 90 d tool-use / 180 d delivered inbox + notices / 30 d ended quota → warm tier (never safety/taint/trust/principal/purge/audit); column-targeted `company` writes. Per-module lints become per-directory lints (no module split). | DB spec §8 (needs a full plan) | ~4–6 | POL-1…3 | — | — |

### Pre-work — PRE (any time; reports only, no product Swift)

From the outlines' pre-work table (`planX-outlines.md` "Pre-work"). An agent may write the parts that need no credential; owner legs are marked.

| ID | Output | Feeds | Owner leg |
|---|---|---|---|
| PRE-1 | X1-0 probes | — | done (`docs/research/x1-0-probes.md`) |
| PRE-2 | X1 price seed `docs/research/x1-prices.md` | PROV, BENCH | — |
| PRE-3 | X1b-0 probes | PROV-0 | keys (OWN-25) |
| PRE-4 | X2-0 Codex probes | CODEX-0 | key (OWN-26) |
| PRE-5 | X8a-0 probes `docs/research/x8a-0-probes.md` | VM-5, VM-6 | **OWN-3 (now)** |
| PRE-6 | X8b-0 probes | VMX-0 | OWN-24 |
| PRE-7 | X3-0 licence report | CONT-0, PROD-0 | review (OWN-21) |
| PRE-8 | `docs/packs/{content,media,physical,business}.json` | CONT-0, PROD-0 | review (OWN-21) |
| PRE-9 | `docs/bench/DESIGN.md` | BENCH-0 | review (OWN-30) |
| PRE-10 | X11 template repos (outside Brahma) | TPL-0 | owner creates repos (OWN-29) |
| PRE-11 | X7-0 lid-close facts | REACH-0 | — |
| PRE-12 | X4/X5 provider notes `docs/research/x4-x5-providers.md` | CHAN-0 | owner test repo |
| PRE-13 | X9-0 browser toolchain choice | WALK-0 | — |

---

## 5. Binding decisions

### 5.1 Owner, 2026-12-15 consolidation (ledger :208–217)

| # | Decision |
|---|---|
| C1 | Audience: **public product**. |
| C2 | Products: anything (full X3 + X11). Providers: several (X1b + X2). |
| C3 | Plan R = **service only + light module split** (only what the service needs). |
| C4 | Plan P = **keep all**. |
| C5 | VM isolation = X8a + X8b, moved earlier; **first release includes the Linux VM (X8a)**; X8b comes after dogfood #2 (see section 11, contradiction 2). |
| C6 | Release engineering = all four: notarized signed DMG, auto-update, Homebrew cask, opt-in crash reports. |
| C7 | X4 + X10 channels kept; X7 all four parts; X6b bench and X9 walkthroughs kept. |
| C8 | **First public release = R-svc + all of P + Linux VM (incl. the engine-side company-tools endpoint) + release engineering**, with the four leak gaps as a gate. |
| C9 | Two dogfoods (spec): #1 after the first release; #2 after channels + PR mode. **X3a before dogfood #2; X3b + X11 after.** |
| C10 | Old roadmap: **keep** ops, connectors, browser tool, generator, runner → X7; **park** 3b, P9, P10, collab v2, memory v2, extra skins. |
| C11 | 4c office skin **parked until after the first release**. |
| C12 | X10 = Slack, Stripe, Cloudflare DNS, Shopify (**no Bluesky**). |
| C13 | **Isolation: Workspace/Full profiles require a VM; Sandboxed may fall back to Seatbelt, labelled.** |
| C14 | **One engine-side company-tools endpoint (DB-3), built with the Linux VM.** |
| C15 | Before the first release, close all four leak gaps: Cmd-C via the strict copy check; **remove** handbook "Export anyway"; store the approver's verdict (migration); `open_ref` hashes and serves the same bytes. |
| C16 | Streaming big-file scan **with X3b**. |
| C17 | **On-screen gate stays lenient** (per company); leaving Brahma stays strict across all companies. |
| C18 | **PR mode live only after X4 channels + PR text gating (F5).** |
| C19 | Releases on the **same repo**: GitHub Releases + Pages on `08chandra/brahma`. |
| C20 | The owner **already has a Developer ID**. |
| C21 | 2026-12-04 release terms confirmed (5.3). |
| C22 | **Linux VM floor macOS 15 if it boots** (else 26 by runtime check). |
| C23 | Order: R-svc → (Linux VM ∥ release eng) → P; **max 2 code lanes while kernel edits or code moves**. |
| C24 | Follow-ups ride with the plan in their area; the leak gaps are a release gate. |
| C25 | **PR-mode provisional decisions confirmed**: squash-only; merge title `<KEY>: <title> (PR n)`; any `.github/` change asks; restart → fresh `-<n>` branch. |
| C26 | Website: set `repoURL` now; deploy with the first release. |
| C27 | One fresh ID scheme with a mapping; **Opus for all agents**; paused WIP commits kept as starting points after review. |

### 5.2 Other owner rulings still in force

- **2026-12-15:** an ask that comes from outside content (carries taint) **always waits for the owner**, whatever the preset; an agent approver only recommends (note attached, marked); no access preset decides it (`fa46581a`, `7ba8e199`; ledger :196, :202).
- **2026-12-15, push rule:** standing approval to push finished, reviewed work to `origin/main` (ledger :201).
- **2026-12-14:** stored values gated in the older CLI commands (done in Plan O).
- **2026-12-13:** "just use Opus" for every agent, reviewers included; reviewer separate from implementer (ledger :112).
- **O-3:** service lines only in the new `brahma engine status`; `doctor`/`status` output frozen (ledger :96).
- **R RQ1–RQ4:** engine keeps running on app quit; autostart; upgrade policy = drain; foreground `brahma run` allowed.
- **R-R1** (controller, accepted in principle): a deny-only unix-socket line in `SeatbeltProfile.render`, applied in SVC-8.
- **Plan O approval (2026-12-12):** the thesis stays (agents propose, engine verifies and lands, owner approves); O spec decisions 1–12 as recommended (stdio-only owner MCP; tainted bodies withheld; client proposals unverified until confirmed; notification actions opt-in, `other` only, N2 allowlist).
- **Plan G:** withhold whole files, logs line by line; company text hidden while values are unreadable; refuse a save that holds a placeholder; hand-offs gated; `// engine-text:` escapes capped (gated-display spec :12).
- **Plan P:** keep every layout, polish only; usability changes need approval (01:13); CLI keeps every command/path/option/output, only help/examples/errors improve (01:16); U-1…U-5 approved, review items #6, #7, #9–#11 and parts of #8/#12 held (01:25).
- **DB (2026-12-04):** DB-1 before release (done); retention 90/180/30 days to the warm tier; never archive safety/taint/trust/principal/purge/audit records; the service socket carries control + owner commands only; each runner keeps its own engine + DB.
- **Spec decisions 1–21** (`specs/2026-11-21-any-product-and-hedges-design.md:11-94`), all still valid:
  1. API key a first-class alternative to the subscription; no OAuth tokens read; keys in the Keychain; agents never see them.
  2. Conservative pacing by default.
  3. Codex behind a runtime interface; Claude first-class; same guarantees or unavailable.
  4. PR mode under branch protection; GitHub/Linear issue import.
  5. Publish measured results (owner step after dogfood).
  6. Positioning: "the governed local AI org" — never "zero-human company", never "software org".
  7. Any product type (documents/content, design/media, physical design, business/ops).
  8. Outside actions only through owner-connected Approved channels, fail closed (grants, taint → per-action approval, first use and irreversible acts approved, kill switches, audit, dry-run, money only with approval or a cap).
  9. Runtime interface ready for other CLIs.
  10. Always-on: lid closed on power; optional runner on a second Mac/Linux box.
  11. Container/VM isolation alongside Seatbelt.
  12. Integrations: GitHub/Linear import, PR mode, Slack, phone Inbox approvals.
  13. A measurement tool and a public benchmark.
  14. "Better than every existing solution" per §10 row, never by weakening the safety model.
  15. Deployable app templates with login, DB, payments; nothing deploys without approval.
  16. Codex v1 in API-key mode only.
  17. Phone can approve money and limit raises (passkey per action, Mac-set caps, bounded raises); a Mac-only list.
  18. PR-mode trust list, owner-controlled, starting with the connecting account.
  19. Dogfood #2 = the content pack's 15–25-page cited report (PDF/EPUB).
  20. Any LLM API through the gateway; subscription login Claude-only; capability probe; per-provider caps; local models allow offline work.
  21. VMs by default (Linux micro-VM; macOS VM for Xcode; Docker optional; Seatbelt labelled as the fallback); one isolation interface; canary per backend. **Refined by C13**: Workspace/Full never fall back.
- **Standing constraints:** the owner never pastes tokens in chat; agents never handle secrets; nothing deploys without approval; Apache-2.0; existing CLI commands stay as they are (add only); the app keeps its ops-console layout; no telemetry sent home.

### 5.3 Release decisions of 2026-12-04, copied here (from `origin/plan-x-next` `6c0c531e`), as amended

1. Auto-update: **Sparkle 2** (MIT), automatic install **off**; app-side EdDSA pre-check; hold and drain the engine before install.
2. ~~Separate public repo `08chandra/brahma-releases`~~ → **superseded by C19**: GitHub Releases + Pages on `08chandra/brahma` (the source repo is public now).
3. **Apple silicon (arm64) only** for v1.
4. `macos-vm`: **macOS 26 floor** in v1 (single `brahma-vmhost` package; with C22 the package floor is 15 and `macos-vm` is runtime-gated to 26).
5. First release **0.3.0**; Homebrew tap **`08chandra/homebrew-brahma`**.

---

## 6. Process

- **Models:** Opus for every agent — implementer, planner, spec reviewer, code reviewer, security reviewer, red team. Kernel and security reviews at high effort. Never Sonnet or Haiku.
- **Loop per task:** implementer (Opus) → **independent** review by a different Opus agent (given the code, not the implementer's conclusions) → fix rounds → scoped re-review until PASS or PASS WITH MINORS → minors fixed. Controller rulings recorded in the plan file and the ledger.
- **Per phase/plan, before merging to `main`:** whole-branch final review; **full suite** (`scripts/test.sh all --report`) on a quiet Mac, known flakes re-run by name before calling a failure real; **red team** (the O19 script `redteam-outcomes.sh`; screens part needs the Mac unlocked, awake, windows uncovered — notify the owner); squash onto local `main`; push (standing approval, 5.2).
- **One full suite at a time** across worktrees (`scratchpad/fullsuite.lock`). Never `pkill`; never kill a process you did not start.
- **Safety rules for every agent:**
  - Never use or default the workspaces root `~/Brahma`: on this case-insensitive disk it is the repo `~/brahma` (the 2026-12-12 loss). The startup guard refuses it; tests and scripts use their own `BRAHMA_HOME`/`BRAHMA_WORKSPACES` under scratch, and snapshot scripts check the home first.
  - No `rm -rf` outside the session scratchpad; product code removes through `BoundedRemoval`/`pathRemove`.
  - Revert incidental `Package.resolved` changes before every commit unless the task adds a dependency (Sparkle, Containerization in its own package).
  - Never touch the real Keychain, launchd or network in tests; owner-only scripts are marked and run by the owner.
  - Backup bundle of all branches before each merge to `main` (`~/brahma-backups/`).
  - Commit trailer: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- **Lanes:** section 3.2. Each lane gets its own worktree under `~/brahma-wt/`; any lane rebases onto `main` after another lane merges.
- **Ledger:** `/Users/chandra/brahma/.superpowers/status-2026-12-13.md`, one line per event, using the new IDs.

---

## 7. Owner checklist

Every owner-only step, in the order needed. "OWN-n" is referenced from the unit tables.

| # | Step | Needed by | When |
|---|---|---|---|
| OWN-0 | ~~Answer section 10's open questions (Q1–Q5).~~ Done 2026-12-15. | — | done |
| OWN-1 | SVC-9 live check: quit the app, the engine keeps running; answer the Keychain dialog from the service with **Allow** (Always Allow is never needed); then the Keychain section of `docs/owner-checks/quit-and-logout.md`, with a rebuild. | SVC-9 | end of Phase 1 |
| OWN-2 | Confirm or override the controller's lease ruling for `HoldForUpgrade` (default: 10 min lease). | SVC-6 | Phase 1 (optional) |
| OWN-3 | **X8a-0 boot probes** (VM inventory §6): download the Containerization kernel (`kata-static-3.17.0-arm64.tar.xz`, record sha256) and build `vminitd`, or run Apple's `container` CLI once; boot the scratch spike; run it under `sandbox-exec` (decides stop rule ii); `claude -p` in the guest through a vsock relay (stop rule i); virtiofs on a 10k-file repo; ext4 home volume. Write `docs/research/x8a-0-probes.md`. | VM-5, VM-6 | **can start now**, during Phase 1 |
| OWN-4 | Approve the first Linux image build (download + disk size shown). | VM-4/VM-6 | Phase 2 |
| OWN-5 | Run the live canary escape suite (`BRAHMA_LIVE=1`) on `linux-vm` and `seatbelt`. | VM-13, GATE-1 | Phase 2 |
| OWN-6 | Run the VM memory soak (`scripts/soak/vm-memory.sh` / `brahma isolation bench`). | VM-15 | Phase 2 |
| OWN-7 | Developer ID Application certificate in the login Keychain (already held, C20) — confirm it is present and valid. | REL-2 | Phase 2 |
| OWN-8 | `xcrun notarytool store-credentials "<profile>"` once, interactively (never `--password` on a command line); run `scripts/release/notarize.sh`. | REL-3, GATE-2 | Phase 2 / gate |
| OWN-9 | Create the public tap repo `08chandra/homebrew-brahma`. | REL-4 | Phase 2 |
| OWN-10 | Sparkle `generate_keys --account brahma` once; paste the **public** key into `Resources/sparkle-public-key.txt`; enable GitHub Pages on `08chandra/brahma` for `appcast.xml`; run `appcast.sh`. | REL-5, GATE-2 | Phase 2 / gate |
| OWN-11 | Approve the frozen screen-inventory baselines. | POL-6 | Phase 3 |
| OWN-12 | Rule on the usability write-up (nothing changes until approved). | POL-7 | Phase 3 |
| OWN-13 | Screen red-team session: Mac unlocked, awake, windows uncovered, owner away from the keyboard. | GATE-1 | gate |
| OWN-14 | `spctl --assess` on the notarized DMG on a fresh user/Mac; Homebrew install; live update N→N+1 (`LiveUpdate/appcastRoundTrip`). Signing prompts: **Allow, never Always Allow**. The first signed build re-prompts each Keychain item once. | GATE-2 | gate |
| OWN-15 | **Boot test on macOS 15** (needs a Mac or VM on macOS 15; this Mac runs 27.2). If none is available, the `linux-vm` floor stays 26 by runtime check. | GATE-2 (C22) | gate |
| OWN-16 | Go for 0.3.0; deploy the site (`wrangler pages deploy site/dist --project-name brahma`, per `site/README.md`) with the Installer tab; push the cask. | GATE-3 | gate |
| OWN-17 | Dogfood entry checklist: subscription terms for sustained automated use; AI-disclosure rules for anything posted; hosting ToS. | DOG-1 | before DOG-1 |
| OWN-18 | Run dogfood #1 (pick the company; the 72 h soak `run-72h.sh` is owner-only); exit decisions. | DOG-1 | Phase 5 |
| OWN-19 | Connect accounts for CHAN: email app password, GitHub fine-grained token (via `--secret-stdin` or the app sheet; never in chat); sandbox accounts for the live tests. | CHAN | Phase 6 |
| OWN-20 | PR live tests on an owner test repo with branch protection; the earlier pending X8/X1 live tests. | PR-3 | Phase 7 |
| OWN-21 | Review `docs/packs/content.json` and the X3-0 licence report. | CONT-0 | Phase 8 (can start earlier) |
| OWN-22 | Approve toolchain installs (pandoc, Hunspell). | CONT | Phase 8 |
| OWN-23 | Run dogfood #2; sign off outline and manuscript; switch channels from dry-run to live. | DOG-2 | Phase 9 |
| OWN-24 | X8b-0: macOS IPSW image build (30–60 GB), Xcode from `.xip` without an Apple ID, two concurrent macOS VMs; Docker `--network none` probes on Colima. | VMX | Phase 10 |
| OWN-25 | Provider keys for live probes (Gemini, Bedrock, Vertex, Azure); install a local model server. | PROV | Phase 10 |
| OWN-26 | OpenAI key; X2-0 Codex probes. | CODEX | Phase 10 |
| OWN-27 | Toolchain licence asks (ffmpeg LGPL/GPL, OpenSCAD, STEP converter). | PROD | Phase 10 |
| OWN-28 | Stripe restricted key (test mode first; live mode is an owner decision); Slack app; Cloudflare token; Shopify. | CHAN2 | Phase 10 |
| OWN-29 | Template repos (outside Brahma); Cloudflare, Vercel, Neon, Stripe test accounts. | TPL | Phase 10 |
| OWN-30 | Review `docs/bench/DESIGN.md`; run the Codex comparison probes; **publish** results. | BENCH | Phase 10 |
| OWN-31 | Tailscale setup, passkey registration, the one-line `sudo pmset` command, a second Mac for the runner. | REACH | Phase 10 |
| OWN-32 | Approve each Phase 11 plan (GEN, CONN, BROWSER, OPS, DATA). | Phase 11 | Phase 11 |

Items to tell the owner at the first release (TELL-OWNER, inv §1d): the approver-exemption ruling; agent shells see "(held)"; editing a client item clears its confirmation; the handbook mirror is rewritten once after the upgrade; files over 50 MiB are withheld from the mirror until PROD-2.

---

## 8. Calendar estimate

**Assumptions.** About 1.5–3 h of wall clock per reviewed task (implement + independent review + one fix round), L tasks counted as 2 reviewed tasks. Multiply by **1.5–2** for extra fix rounds, merges, one-at-a-time full suites and red-team runs. About 12 active hours a day. Owner waits are on top. Repo history says estimates run low.

| Phase | Implementer-days | Reviewed tasks | Lanes | Agent hours (tasks × 1.5–3 h ÷ lanes) | Realistic wall clock |
|---|---|---|---|---|---|
| 0 HOUSE | 0.5 | 3 | 1 | 2–5 h | same day |
| 1 SVC | 12–16 | 16 | 1 | 24–48 h | 3–8 days |
| 2+3 VM ∥ (REL → POL) | 21–26 ∥ (7–9 + 17–21) | 29 ∥ 34 | 2 | 50–100 h | 6–17 days |
| 4 GATE | 2–3 | 4 | 1–2 | 6–12 h | 2–4 days + owner sessions |
| **To first public release** | **57–72** | **~86** | | **~80–165 h** | **~2–4 weeks** |
| 5 DOG-1 | — | — | — | — | 1–2 weeks (fixed) |
| 6–8 CHAN, PR, CONT | 31–40 | ~38 | 1 (2 if CONT beside CHAN) | 57–114 h (1 lane) | 1.5–3 weeks (1–2 with CONT beside) |
| 9 DOG-2 | — | — | — | — | 1–2 weeks (fixed) |
| 10–11 the rest | ~125–160 | ~150 incl. plan-writing | 3–4 (2 in kernel windows) | 56–150 h | 3–6 weeks |
| **Whole plan** | **~215–270** | | | | **~8–16 weeks** |

If POL waits for VM to finish (strict reading of the order), add ~1–2 weeks before the release. If REL's pre-service tasks (REL-1…REL-4, which need no service) ran beside SVC, the release could come ~3–5 days earlier; that changes the owner's order, so it is not the default.

---

## 9. Starting points: the three paused WIP commits

All three are unreviewed. Each gets an independent Opus review as the first task of its lane, after HOUSE-3's rebase.

| Branch / commit | What is in it | Keep after review | Drop / change |
|---|---|---|---|
| `planR` `d1186ff6` (+ docs `1f8a77e6…4a7f559e`) | `ModuleGraphTests` (+`+Process`), `PublicSurfaceTests`, `Tests/BrahmaTestSupport/MovedPaths.swift`, `Fixtures/module-graph.json`, `Package.swift` (`BrahmaTestSupport`); plan rev 3.2; inventory + Task 0b delta; scan scripts `.superpowers/sdd/planR/scripts/`. | All of it, as SVC-1's start: the guard tests, `MovedPaths`, the test-support target, the inventory and scripts. | `module-graph.json`/`allowedEdges` trimmed to the light graph (SVC-0); the plan file becomes rev 4 (service only). |
| `planX4-vm` `fb13d3e5` (+ inventory `04879d72`) | `IsolationBackendId`, `ImageRecord`, `IsolationBackend` protocol, `TurnShape` changes in `AgentRuntime.swift`, `IsolationTypesTests`. | All of it, as VM-1's start; the inventory as VM-0's input. Review must check `TurnShape.key` is unchanged for today's shapes (canary key goldens). | Paths stay in `Sources/BrahmaCore/{Runtime,Model}/Isolation/` (no `BrahmaRuntime`/`BrahmaModel` target for runtime code, except what SVC-2 moved). |
| `release-eng` `d754fdfb` (+ inventory `b2e1b999`) | `VERSION` (0.3.0), `Resources/Info.plist.in`, app + vmhost entitlements, `Resources/sparkle-public-key.txt` (comment only, no key), `ReleaseScriptSupport` + `VersionScriptTests` (in `BrahmaAppModelTests/Release/`), `release-guard.sh`, `render-plist.sh`, `sign.sh`, `version.sh`. | All of it, as REL-1/REL-2's start; the inventory as REL-0's input. | Fold `render-plist.sh` + `sign.sh` into `make-app.sh` after SVC's `BuildInfo` (inventory (b) TODO(R)); move the tests to a release test target if SVC-0 makes `BrahmaTestSupport` hold `TestScratch`. |

---

## 10. Owner rulings on the open points (2026-12-15)

| # | Point | Owner ruling |
|---|---|---|
| Q1 | Plan M (marketing) | **After dogfood #2** (it uses CHAN2 and the media pack). |
| Q2 | DATA-1 (DB-2) | **Late (Phase 11)**; pulled before DOG-1 only if dogfood data shows DB growth or busy waits. |
| Q3 | CONT beside CHAN | **Yes, two lanes in parallel.** |
| Q4 | Split layout under C13 | **The host-side `claude` harness always runs under the Sandboxed profile; Workspace/Full rights apply only inside the VM.** Ruled in VM-0/PROF-1. |
| Q5 | Existing Workspace/Full companies on a Mac with no VM | **Turns wait with a clear notice and an ask to switch to Sandboxed; nothing changes silently.** |

### 10.1 Pre-work rulings (2026-12-17, delegated by the owner: "do what is best")

The owner delegated these points from the PRE reports to the controller. Each is the default its lane starts from; the lane's design review may revisit it with a reason.

| # | Point | Ruling | Feeds |
|---|---|---|---|
| Q6 | Running with the lid closed (`docs/research/x7-0-lid.md`) | **Offer the clamshell route (AC power + external display) as the supported way; it needs no root.** Brahma never sets or asks the owner to set `pmset disablesleep`: it is global and blocks every sleep, battery included. If Brahma detects `SleepDisabled` already set, it shows a standing notice that the Mac cannot sleep on battery and must not be bagged while running. No privileged helper in REACH v1. Re-run probes P1–P4 on a macOS 26 Mac before REACH ships. | REACH-0 |
| Q7 | Pack v2 fields (`docs/packs/README.md`) | **Accept `functions`, `access.webRead`, `kitDefaults` and `recurring`.** Replace the hard-coded `rolesCovering("ceo"/"cto")` lookups and `Grants.engineeringRoles` web read with `functions` and `access.webRead` (CONT-1 does it, software pack unchanged in behaviour). Content pack: only the outline and the final manuscript are owner-gated; citations are pandoc `[@key]` with a CSL YAML of sources and verbatim quotes; reading level 12 by default; auto-merge only for `research/` and `notes/`. | CONT-0/1, PROD-0 |
| Q8 | Document and media tools (`docs/research/x3-0-licences.md`) | **Nothing bundled, nothing re-hosted; tools run as separate processes.** PDF: pandoc with **typst** as the default engine (no LaTeX; BasicTeX needs admin). Hunspell and dictionaries: owner installs via Homebrew; the engine never builds from source. ffmpeg: use an owner-installed one; otherwise offer the upstream signed arm64 build on an owner ask (GPL as a separate process is fine). OpenSCAD and STEP→glTF (CadQuery-OCP): **run in the Linux VM** (the macOS stable OpenSCAD is Intel-only and its cask is disabled); not offered on hosts without the VM. Unverified sizes/signing rows are checked before any pin. | CONT, PROD |
| Q9 | Benchmark (`docs/bench/DESIGN.md`) | **Budgets as proposed: $25 / 4 h per code run, $15 / 3 h per non-code run.** Published runs use API billing only (reproducible, cost reportable). The scripted ask policy answers asks; no owner input during runs. Code is scored by hidden upstream tests; non-code by **two blinded graders (the owner plus one outside reviewer)**, and a non-code result is not published until both have graded. Hold back 20% of issues per edition. The repo list is fixed at BENCH-0 and pre-registered by hash. | BENCH-0 |
| Q10 | OpenAI model prices (`docs/research/x1-prices.md`) | **Ruling 36 stands: OpenAI-compatible models are not pinned; the owner prices them.** The X1 plan's Task 6 is superseded on this point. The dated seed may be shown as a *suggested* price the owner confirms with one action; an unconfirmed model has no price and its turns stay blocked under a dollar cap. Anthropic pins stay upper bounds; refresh them (Sonnet 5.5 cache read, `ModePolicy.cacheWritePerMTokLE`) in PROV's price task, never lowering below the official page of the day. | PROV |

### 10.2 Pace rulings (2026-12-17, controller, under the owner's delegation and "turn up usage … finish everything as fast as possible")

| # | Point | Ruling |
|---|---|---|
| P1 | Code-lane cap | **Up to 4 code lanes** (was 2 while BrahmaSafety is edited). **Kernel edits stay strictly serialised**: one kernel commit in flight at a time, each in its own commit with a Fable high-effort security review, merged before the next starts. A lane may not split into sub-lanes during another lane's kernel window. |
| P2 | SVC-8 | Runs in parallel with SVC-7 on branch `planR-svc8`, merged into `planR` after review. |
| P3 | VM-5 kernel edits K1–K4 | Wait for the **reviewed SVC-8 kernel commit**, not for SVC-8 on `main`. |
| P4 | REL | Resumes before SVC-10 (REL-1/2/3/4/6 on a branch that merges `planR`); REL-5 and REL-7 wait for SVC-7. |
| P5 | Later-phase plans | CHAN-0 and CONT-0 full plans are written now and revisited after DOG-1 (each has a DOG-1 revisit list). |
| P6 | Models | Opus for implementers; Fable for kernel/security and plan reviews. |
| P7 | Tests | Every `swift test` run by an agent is wrapped in `scripts/deadline.sh <secs> -- …` (focused runs `scripts/deadline.sh 900 -- swift test --filter …`), not `timeout`: swift test ignores SIGTERM when busy and its helper runs in a process group of its own, out of `timeout`'s reach, with `-k` too; `scripts/test.sh` runs under it already (`--deadline`); service suites carry `.timeLimit`. `ScriptDeadlineLintTests` fails on a script `timeout` without `-k`. |

## 11. Contradictions found in the owner's answers

1. **X3b + X11 "together" vs X11's dependencies.** X11 needs Stripe (X10) and walkthroughs (X9), both listed after it. Resolution here: TPL's plan is written with PROD; TPL is built after CHAN2-1 (Stripe) and WALK.
2. **X8b "moved earlier, right after the service" (round 2) vs the later cut line and order (round 4, this brief)**, which put only X8a in the first release and X8b after dogfood #2. This plan follows the later answer.
3. **Round 3 "X3a + X3b + X11 all at once after the core" vs round 4 "X3a before dogfood #2".** Round 4 is later; followed.
4. **Round 1 "dogfood after the full roadmap" vs round 4 "two dogfoods as in the spec".** Round 4 followed.
5. **2026-12-04 "separate `brahma-releases` repo" vs round 7 "same repo".** Round 7 followed (the reason for the old one, a private source repo, no longer holds).
6. **"Linux VM floor macOS 15 if it boots" cannot be proven on the owner's Mac** (macOS 27.2). It needs a macOS 15 machine (or a macOS 15 VM with nested virtualization, which needs M3 or later). Without one, the floor stays 26 by runtime check.
7. **C13 vs decision 1 + spec §8.8.3**: not a contradiction if Q4 is ruled as recommended; otherwise Workspace/Full under the split layout still run an unconfined harness on the host and the residuals stay open.
8. **Spec X4's dependency on "R (participants)"** no longer exists (C3). CHAN's executor becomes an inline tick slot; not a blocker.
