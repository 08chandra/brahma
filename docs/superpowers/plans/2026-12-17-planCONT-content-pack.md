# Plan CONT — the content pack and pack schema v2 (spec X3a) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **Execution:** subagent-driven, as **lane B beside CHAN** (consolidated plan §3.2 and §10 Q3), on branch `cont` cut from `main` after GATE-3 and DOG-1. Each task runs in its own worktree under `~/brahma-wt/cont-<n>` and rebases onto `main` whenever another lane merges. **Models** (consolidated §6 as amended by the owner on 2026-12-17, ledger "turn up usage"): Opus implements every task. An independent Opus reviewer reviews every task. **Fable at high effort** reviews the three kernel commits (K-C1, K-C2, K-C3), the security-flagged tasks (CONT-2, CONT-4, CONT-5, CONT-7, CONT-8, CONT-9) and the final branch review. Never Sonnet or Haiku.
>
> **Status of this file.** This is CONT-0's deliverable: the full plan, written on 2026-12-17 before DOG-1 under the owner's delegation ("do what is best"; "you don't need to ask me for permission to make design changes"). It is **revisited after DOG-1** (ledger 2026-12-17, controller ruling 4). CONT-0's lane-start step (Task CONT-0 below) records the drift between this file and `main` at that time, and the DOG-1 findings that change anything here.

**Goal:** Brahma runs a governed **content company** end to end: an editor-in-chief, writers, researchers, a fact-checker, a copy editor and a layout designer turn a brief into a cited 15–25-page research report. The engine checks the work with plain-code kits (words, style, structure, spelling, links, citations, build). Fetched page text never reaches a prompt. The owner signs off the outline and the final manuscript. Editions (PDF, EPUB, static site) are built locally and reproducibly from `main`. Nothing is bundled or re-hosted. The software pack behaves exactly as it does today, which golden tests prove.

**Architecture:**
- **Pack schema v2 is additive and strict.** `IndustryPack` gains a `schema` number. A file without it (or with `1`) decodes exactly as today. A `schema: 2` file decodes strictly: an unknown key anywhere is an error that names its path, so a typo can never silently weaken a gate. v2 adds `family`, `functions`, `access`, `kitDefaults`, `editions`, `toolchains`, `channelsSuggested`, `sourcePolicy`, `mainCheck`, `askLabels` and `itemFunctions` on the pack, and `landGate`, `gatedPaths`, `rubric`, `checkKit`, `previewKind` and `recurring` on item types. Role `models` decode to X1's `ModelClass`; legacy `opus`/`sonnet`/`haiku` still decode.
- **Engine functions replace software role names.** The twelve call sites that look up "the CEO" or "the CTO" by `rolesCovering("ceo"/"cto")`, OrgGenerator's own `covering("cto")`, and `AccessPresets.engineeringRoles` all go through one accessor, `IndustryPack.roles(for: PackFunction)`. That accessor reads `functions` when the pack declares it and otherwise falls back to today's `rolesCovering`. The software pack declares nothing new, so its behaviour stays byte-identical (CONT-1 goldens).
- **The check kit is a trusted floor, not an agent's command.** A new `BrahmaCheckKit` target and `brahma-check` executable run the pack's kit rules. The engine composes the kit invocation from the pack and the item's validated `kitParams`; the agent cannot edit it. The engine runs it **first**, without a shell, on a pristine `.git`-free export, and reads its `check-result.json` and `fetch.json` before any agent-written check command runs in the same directory. The item passes only if the kit, its network phase and the agent's own command (if any) all pass.
- **Network kits never fetch from the check.** `links` and `cite` emit a fetch list. The engine fetches each URL through a new helper op `sourceFetch`: public hosts only, through the egress proxy, with redirects followed one hop at a time and every hop re-checked. PDF bodies go through `brahma-pdf --text`. The quotes are matched by `brahma-check match` in a sandbox with no network. Only pass/fail, the URL and the citation key reach the engine's records and any prompt; page text never does.
- **Toolchains are found or installed, never bundled.** A built-in `ToolchainRegistry` holds every pin: id, version, upstream URL, sha256, SPDX licence and size. A pack can only name ids from it. The engine first detects an owner-installed copy (Homebrew or another safe PATH directory, version-checked). Otherwise it files one **owner ask** that offers either "download from upstream" into `<home>/toolchains/<id>/<version>/` (sha256-verified, read-only) or "I'll install it with Homebrew". Hunspell is Homebrew-only (Q8). A missing toolchain makes the check **inconclusive**, never passed.
- **Owner sign-off reuses the ask machinery.** An item type with `landGate: owner` (and any item that touches that type's `gatedPaths`) is held at `approveForMerge` by a reserved, engine-filed `signOff` ask. The hold follows the ClientConfigWatch pattern (an ask is the state, plus a SQL filter on the merge queue). The card shows the rendered deliverable, the rubric scores with evidence and the check table. Auto-merge never applies to these items.
- **Editions are local releases.** A recipe from the pack is tokenized into argv (no shell). It runs from a `main` commit in a `.git`-free export, sandboxed with no network, using the pinned toolchains. The result is recorded as `R-<n>` of kind `edition` in a new `edition` table that shares the company's release numbering. It opens in the preview pane and is copied out with `brahma release export`. Publishing outside Brahma is always a CHAN channel action.
- **Recurring items cost nothing when idle.** An owner-enabled schedule is an `EngineTimer`. When it fires, a plain-code pre-check (`pathsChanged` on `main`) runs in the engine. The item is created only when there is something to do, so an idle schedule starts no turn.

**Tech Stack:** Swift 6 (manifest `swift-tools-version: 6.0`, `.macOS(.v14)`), SwiftPM, GRDB 7, Swift Testing; pandoc 3.x with typst as the PDF engine (no LaTeX); Hunspell 1.7 from Homebrew with the SCOWL en_US dictionary from the LibreOffice `dictionaries` repository; PDFKit only inside `brahma-pdf`.

**Spec:** `docs/superpowers/specs/2026-11-21-any-product-and-hedges-design.md` §8.3 (all of it), decisions 7, 8 and 19, §10 row 1 (4) and rows 10/11 (EPUB, PDF diff). Outline: `docs/superpowers/plans/2026-11-21-planX-outlines.md` "X3" (X3a tasks 0–13). Consolidated plan: `docs/superpowers/plans/2026-12-15-consolidated-plan.md` Phase 8, §3.1 (CONT row), §3.2 (lane B beside CHAN), §5, §10 Q3, §10.1 Q7 and Q8.

**Inputs read for this plan:**
- `docs/packs/README.md` and `docs/packs/content.json` (PRE-8 draft);
- `docs/research/x3-0-licences.md` (PRE-7);
- the X4 VM plan, used as the format model;
- the code on `main` at `a9c44d0c` (tree `93e59665` plus docs);
- `planR` at `d0a443a3` for the post-SVC layout.

**Builds on (merged first):**
- **SVC** (light split). After it, `Sources/BrahmaCore/Model/*` lives in `Sources/BrahmaModel/` (so `Ask.swift`, `WorkItem.swift`, `Company.swift` and `Gateway/ModelClass.swift` move there), and `Paths.swift` lives in `Sources/BrahmaFoundation/`. `Org/IndustryPack.swift`, `SoftwarePack.swift` and `RoleCards.swift` **stay** in `Sources/BrahmaCore/Org/`.
  - `ModuleGraphTests` (with `Fixtures/module-graph.json`), `PublicSurfaceTests` (with `Fixtures/public-surface.txt`) and `MovedPaths` exist.
  - `Migrations` is a `package enum` with `newest`.
  - `TaskRegistry` (`Sources/BrahmaCore/Engine/TaskRegistry.swift`) holds the engine's slots. CONT adds **no** slot (R18).
- **VM, TOOLS, PROF.** Turns run in the Linux VM by default. Checks still run on the host under Seatbelt (`Purpose.check`), which CONT relies on.
- **POL.** `ChangeTopics.map` (with `everyTableMapped`) and the `cli-tree.tsv` freeze exist. Every new table is mapped and every new command appended.
- **LEAK, HARD, GATE, DOG-1.**
- **X1** (`ModelClass`, `RuntimeCatalog.defaultModel`).
- **S** (helper ops through the factory, `HelperStrict`, typed prompts, `SafeGit`, `Place`).

Line numbers in this file are `main`'s at `a9c44d0c`; after SVC, `Tests/BrahmaTestSupport/MovedPaths.swift` maps the moved paths. **CONT-0 re-records every cited line before CONT-1 starts.**

---

## 1. Controller rulings (CONT-0, 2026-12-17)

The owner delegated design ("do what is best"). Each row is the default the lane starts from. A task's review may revisit a row only with a written reason, recorded here and in the ledger.

| # | Point | Ruling | Why |
|---|---|---|---|
| R1 | Schema versioning | New key `schema` (Int; absent = 1; allowed 1 or 2; >2 refused with "this pack needs a newer Brahma"). **v1 decode is exactly today's**: lenient, with unknown keys ignored. The one exception: a v1 file that contains any v2-only key is refused with "uses schema v2 field `<key>`; add \"schema\": 2". **v2 decode is strict at every level**, so an unknown key fails with its path (`itemTypes[2].landgate`). | A misspelt `landGate` in a lenient decoder would silently remove an owner gate. Strictness costs nothing for new files, and v1 compatibility is untouched. |
| R2 | Model classes | `RoleTemplate` stores `modelClasses: [String: ModelClass]`. v2 files declare classes (`deep`/`standard`/`fast`); legacy names decode in both schemas (opus→deep, sonnet→standard, haiku→fast) and give a v2 warning. `models: [String: String]` becomes a computed property that returns the Claude family names (`ModelClass.claudeFamily`). So `ModePolicy` (`Orchestrator+Modes.swift:22`, `Work/ModePolicy.swift:415,473`) and `RoleCards.render` (`RoleCards.swift:18`) see exactly today's strings. | This meets the spec's "classes" with no behaviour change. Cards stay Claude-worded until PROV/CODEX need otherwise. |
| R3 | `functions` | Accepted (Q7). Keys are limited to `ceo` and `cto`; each value is a non-empty list of known roles. `IndustryPack.roles(for: .ceo/.cto)` returns `functions[f] ?? rolesCovering(f)`. Meanings: **ceo** is head of the company (escalation target, acting-CEO succession, the CEO tier on the map, approver de-duplication). **cto** is head of production quality (who may `set_main_check`, reviewer and auditor of last resort, release-rescind notices, the architecture channel, the repo-import assignee, OrgGenerator's lead executive). No separate `leadExecutive` field. A schema-2 pack must resolve both functions to at least one role. | Two engine functions cover every call site found. Keeping the `ceo`/`cto` vocabulary matches `Agent.actingRole == "ceo"` and the existing `covers`. |
| R4 | `access` | Accepted (Q7) as `access.webRead: [role]`. It replaces `AccessPresets.engineeringRoles` for the `readonly-web-engineers` preset: absent, the preset still serves `engineeringRoles.flatMap(rolesCovering)`. **Added by this ruling:** `access.webReadHosts: [exact host]` (≤ 100, no wildcard, `DomainMatcher.isValidPattern`, not `SandboxDomains.isForbidden`). Absent, it means `AccessPresets.docsHosts`; present, it means exactly that list. The preset's raw value `readonly-web-engineers` stays (it is in the DB); only its display label becomes pack-aware ("Read-only web for research roles" when `access.webRead` is declared). The 2026-12-15 taint rule is unchanged: a tainted ask always waits for the owner. | Research roles need reference hosts, not software documentation. Exact hosts keep the exfiltration surface bounded; open web would let a fetched page's instructions exfiltrate through query strings. |
| R5 | `kitDefaults` | Accepted (Q7). The engine merges them with each rule's `args` and the item's `kitParams` into a **kit config file** that it writes to `<home>/run/kit/<runId>/config.json` and passes by path. It is never an environment variable (the kernel's `ChildEnvironment.allowed`, `BrahmaSafety/Process/ChildEnvironment.swift:9`, stays closed) and never a file inside the export. Repo files the config names (`style/house-style.yaml`, `style/banned.txt`, `style/words.txt`) are read from the export. An item that changes any of them gets the risk tag `kit-input` and is never auto-merged. | Kit thresholds live engine-side, where agents cannot edit them. House style stays company content, reviewed like any change. |
| R6 | `checkKit` vs `checkTemplate` | `checkKit` is canonical. `checkTemplate` (v1, unused today: no reader outside `IndustryPack.swift:136`) is refused in a v2 item type that also has `checkKit`. The draft's `checkTemplate` strings are deleted on import. | One source of truth, with no shell-string templates. |
| R7 | Kit floor | For an item type with `checkKit`, the **kit floor** is composed by the engine from the pack plus the item's validated `kitParams`. It is not stored as a command string and cannot be edited by any tool. It runs first, as argv `brahma-check run --config <file>` (no shell), in the pristine export. Then the agent's own `checkSpec.command` (optional for kit types) runs as today. `requiresCheck` is satisfied by the floor (`Store+Leases.swift:132–148`, `Store+WorkItems.swift:286`). | Without a floor, any agent could submit `true` as its check. The ordering stops an agent command from forging `check-result.json`/`fetch.json`. |
| R8 | `kitParams` | `WorkItem.kitParams: [String: String]?` (a new column holding JSON). Only the pack's placeholders are allowed: `slug` matches `^[a-z0-9][a-z0-9-]{0,63}$`; `minWords`/`maxWords` are integers from 1 to 200000 with min ≤ max; `maxChars` is an integer from 1 to 100000; `channelSpec` is an id from the kit's fixed list. Values are set at `create_work_item`/`update_work_item` by the item's creator or a lead, and are frozen once the item is `everStarted`. A placeholder used in `checkKit.paths` or `args` but missing makes create fail. | Typed parameters, never shell-quoted strings; frozen bounds stop a writer from loosening its own word count. |
| R9 | Where kits run | Kits run **only as engine checks** (submit and merge) in v1. Agents in the Linux VM cannot run the macOS `brahma-check`. A failing kit returns the item with the rule table, which is today's return path. Follow-up **F-CONT-1**: a Linux `brahma-check` in the VM image for in-turn self-checks. | This keeps CONT off the VM image. DOG-2 measures the extra submit cycles. |
| R10 | Network kits | `links` and `cite` write `fetch.json` (URL, citation key, quote ids). The engine fetches each URL through **new helper op `sourceFetch`** (kernel commit K-C2): https only, with the same curl and egress-proxy route as `httpsProbe`, a body cap of 5 MiB to an out file, content types html/xhtml/plain/pdf, and redirects returned as `Location` (never followed inside the op). The engine follows ≤ 5 hops, each a new call naming the new host, so the proxy re-checks the public address every hop. PDF bodies go through `brahma-pdf --text` (CONT-10 adds the mode). Matching runs in `brahma-check match` under `Purpose.check(.cite)` with **no network**. It reads only the body or text file and the quote file, and writes booleans. **Deviation from the outline** ("matched inside the helper"): the helper cannot run PDF extraction and `httpsProbe`'s 64 KiB body cap (`HTTPSProbeOp.swift:83`) is too small. Matching stays in a sandboxed process outside the engine, which is the point of the rule. | This keeps the "only pass/fail and the URL reach prompts" guarantee (spec §8.3.4). The engine never parses fetched bytes. |
| R11 | Fetch outcomes | Each URL gets `ok`, `missing` (404/410), `forbidden` (401/403/451), `unsupported` (another type, or over 5 MiB), `unreachable` (DNS, timeout, 5xx, refused) or `redirectLoop`. A quote gets `found` or `notFound`. `missing`, `forbidden`, `unsupported`, `redirectLoop` and `notFound` **fail** with a message naming the key and URL. `unreachable` makes the run **inconclusive** (the existing semantics: retried, never charged to the item, returned as uncheckable after the existing limit). Results are cached per (URL, sha256 of the quote set) for 24 h, engine-side. | Rot and paywalls are the agent's to fix (cite an open copy). A flaky network must not fail an item. |
| R12 | Citation format | Q7: pandoc `[@key]` citations; a CSL YAML bibliography in `sources/references.yaml`. Each entry needs `id`, `title`, `URL` (https) and `accessed`, and has a `quotes:` list of verbatim strings of at least 20 characters. If pandoc 3.x warns on the unknown `quotes` field (checked by CONT-6's fixture), the quotes move to `sources/quotes.yaml` with the same keys and `cite` reads both. | The owner's ruling, with a named fallback so CONT-6 cannot stall on it. |
| R13 | Quote normalization | NFKC; collapse whitespace; curly to straight quotes and apostrophes; en/em dashes to `-`; soft hyphens and zero-width characters removed. **Case-sensitive. No homoglyph folding**: a confusable makes the quote `notFound`, which fails closed. HTML: script and style dropped, tags stripped, entities decoded, block boundaries become spaces. | Verbatim means verbatim. Folding would let a crafted quote match text it does not contain. |
| R14 | Toolchain pins | Pins live **only** in Brahma's `ToolchainRegistry` (Swift). A pack's `toolchains[]` names registry ids plus an optional `minVersion`. A URL or sha256 in a pack is a validation error. | A pack file in `<home>/packs` must never steer the engine to download and run a binary. |
| R15 | Install routes (Q8) | Order: (1) an engine-installed copy (`<home>/toolchains/<id>/<v>/`, record verified); (2) an owner-installed copy found by `ToolPaths.lookup` in safe directories (Homebrew included), with its version probed sandboxed and ≥ `minVersion`; (3) **one owner ask**. pandoc and typst: "Download from upstream" (the pinned arm64 artifact, sha256-checked, licence fetched beside it) or "Install with Homebrew" (a human task with `brew install pandoc typst`). Hunspell: Homebrew only (`brew install hunspell`). The en_US dictionary: download only (pinned files from the LibreOffice `dictionaries` repository at a fixed commit). Never built from source, never bundled, never re-hosted. | This follows Q8. The owner's own install is used first, so most owners need no download. |
| R16 | Owner gate | `landGate: owner` plus `gatedPaths`: any item, of any type, whose change touches a gated path gets the gate too. The hold is a reserved `AskKind.signOff`, filed by the engine in `approveForMerge` (`Store+Review.swift:163`) with `subjectId = "signoff:<itemId>@<head>"`. A new head voids the old card. The queue skips held items via `notSignOffHeldSQL` in `unqueuedApprovals` (`Store+MergeQueue.swift:155`), `hasMergeWork` (:176) and `claimMergeBatch` (:241), and `completeIfAlreadyInMain` (`Store+Review.swift:185`) waits for approval. `autoMergeCandidate` (`Store+Audit.swift:204`) returns false. On approval, `applyAskEffects` (`Store+Asks.swift:415`) enqueues the item. On return, the item goes back to its holder with the owner's note. The queue's own rebase re-check does not void the sign-off: the owner approved the item's change. A type change is refused for an owner-gated item once it has started. | The single choke point, reused from a reviewed pattern, with every bypass the survey found closed. |
| R17 | Rubrics | The `review` tool gains `rubric: [{n, pass, evidence}]`, required when the item type has one. **Approve with any failing or missing criterion is refused** by the store. `evidence` is 10–400 characters, redacted, and must name a file path with a line, or a check rule id. Scores are stored in `rubricScore`. The digest shows the rubric; the sign-off card shows scores with evidence. | This is spec §8.3.2 point 3. A refused approval is clearer than a "flag" the owner might miss. |
| R18 | Recurring | Accepted (Q7), reshaped as plain code: `recurring: {every: daily\|weekly\|monthly\|"<n>d" (1–90), preCheck: {kind: "pathsChanged", paths: [...]} \| {kind: "always"}}`. The pack only **suggests**; the owner enables a schedule (`brahma recurring …`). Each schedule is an `EngineTimer` (`Timers/EngineTimer.swift`). Firing runs the pre-check engine-side (SafeGit diff of `main` since the last run), files the item only if needed, and never files while the previous one is open. No `TaskRegistry` slot. | The draft's English `preCheck` is not checkable. Timers already exist, and this avoids the TaskRegistry and `Orchestrator.schedule` lines that CHAN edits. |
| R19 | Editions | Recipe `command` strings are **tokenized into argv** by a strict tokenizer: whitespace splits; single quotes only; any of ``; | & $ ` \ < > ( ) * ? [ ] { } ~ ! #`` outside `{slug}` is refused at validate. The first token must be a declared toolchain id. They run in `Purpose.check(.edition)` (K-C1 adds the kind) with the **network empty**, reads = toolchain dirs, writable = the export. Outputs must lie under `out/`. The result is an `edition` row, numbered from the company's shared release counter (`R-<n>`), with `sha256`, size, the source commit, toolchain versions and whether `main` equals the last signed-off final manuscript. | A pack is data, so no shell. Editions are reproducible, with provenance recorded. |
| R20 | EPUB | `epub` is added as an extension of `ArtifactKind.document` with the zip sniff (`ArtifactKinds.swift:62–97`, kernel commit K-C3), not as a new enum case. All zip guards apply (`isZipContainer`, `ArchiveCaps`), and `epub` joins `SecretGate.archiveExts` (`Refs/SecretGate.swift:108`). The app never renders the zip: an EPUB edition's preview opens its sibling HTML build. | The same guarantees with a one-line kernel diff, and no exhaustive-switch churn across modules. |
| R21 | PDF diff | Text diff of `brahma-pdf --text` output (page by page; the new `--text` mode uses PDFKit `PDFPage.string` inside the existing Seatbelt profile, bounded) plus page thumbnails from `brahma-pdf --thumbs` (PNG, ≤ 40 pages, 256 px). | The engine never parses a PDF (C2b rule); the reader's profile is unchanged. |
| R22 | Blob store | Split: **CONT-7a** (required for DOG-2) is the size policy and the fail-closed submit backstop in BrahmaCore (`verifyCommit` path, `Git/GitWorkspace+HelperCommit.swift:73–80`); the kernel `worktreeCommit` op is unchanged. **CONT-7b** (blob store) adds `blob_add`, pointers and resolution. It may move to PROD-1 if the lane runs late; DOG-2 does not need it. `blob_add` uses the existing `stageCopy` op unchanged, so its kinds and caps apply (≤ 50 MiB, video ≤ 500 MB). Bigger files wait for PROD's streaming scan (C16). Blobs are namespaced per company: `<home>/blobs/<companyId>/<sha256>`. | It keeps DOG-2 off the long pole and adds no kernel change. |
| R23 | Main check | v2 pack field `mainCheck: {kit rules}` seeds `company.mainCheck` at creation (`mainCheckSetById = nil` means "pack"). Content: `build --all-editions` plus `cite --offline` (bibliography structure and key resolution, **no network**). `links` and network `cite` run on items only, plus a suggested weekly `link-audit` recurring item. | A rotting external link must not turn `main` red and spawn defect items every hour. |
| R24 | `itemFunctions` | v2 pack field `itemFunctions: {defect: <type>, survey: <type>}`. Absent: `defect` is `bug` if the pack has it, else the first claimable non-container type (today's rule at `Store+Audit.swift:539–540`); `survey` is `spike`, else the defect type. Used at `Store+Release.swift:357,740`, `Store+Audit.swift:539` and `RepoImport.swift:267`. Content: `defect: edition-design`, `survey: research-brief`. | Without it, a red `main` in a content company would try to create a `bug` and fail. |
| R25 | `askLabels` | v2 pack field (display only): labels for the gate kinds `prd`, `architecture`, `sprintPlan`, `release`, `other`, ≤ 40 characters each. Content: Editorial brief, Structure decision, Production plan, Edition, Other. `AskKind` raw values never change. | README fact 1. The Inbox should read like an editorial desk; the DB stays the same. |
| R26 | Pack pinning and upgrade diff | **Deferred to GEN** ("versioned packs with diffs" is GEN-0's scope). CONT keeps today's catalog semantics: the latest version wins (`IndustryPack.swift:347–349`) and `company.packVersion` records the creation version. The software pack **stays at version 6** (no behaviour change means no bump, so no role-card or digest golden moves). CONT-1 adds `brahma pack list`, `brahma pack show <id>` and `brahma pack validate <file>`. | The outline's "pinning and the upgrade diff" would touch about 50 `catalog.pack(...)` sites that CHAN also edits. Nothing in X3a needs two live versions. |
| R27 | Owner gates in content (Q7) | Only `outline` (`gatedPaths: ["outline.md"]`) and `final-manuscript` are owner-gated. Newsletter issues are not, because sending one is a channel action whose first use is an owner approval. | Q7. |
| R28 | Defaults (Q7) | Reading level: Flesch–Kincaid grade ≤ 12. Dictionary: en_US. Auto-merge only for `research/` and `notes/`. `sourcePolicy.maxFileMB: 25`. | Q7; spec §8.3.7. |
| R29 | Roster (OWN-21 question) | Keep `deputy-editor` as `org.director`. It is staffed only above 7 reports (`OrgGenerator.directorsNeeded`), so small companies never see it. `layout-designer` stays a trigger role. | `OrgShape.director` must name a real role; it costs nothing when small. |
| R30 | Web research taint | No change to taint rules. Researchers' playbooks tell them to `request_access` for every host they plan to read **before** their first fetch, because once a turn is tainted, later asks wait for the owner (2026-12-15 ruling). The managing editor's playbook bundles host lists into the research plan. | Works with the rule rather than around it; DOG-2 measures owner-ask volume. |
| R31 | Fact-checking flow | Mechanical first (`cite` network phase); then the fact-checker's `fact-check` item (a claim log `factcheck/<slug>.md`: claim → key → quote id → verdict); then the clean-context reviewer with the rubric; then the owner on the final manuscript. Uncited numeric claims fail `cite` (`flagUncitedNumbers`; years, section numbers and figure or table refs are exempt). | Spec §8.3.2 point 4: a fact is a quote plus a source. Reviewers stay untainted. |
| R32 | Kernel edits | Exactly three, each its own commit, merged one at a time with a Fable-high security review: **K-C1** (CONT-2): `PurposePlaces.check(checkout:workspace:reads:)` read-only extra places, plus `CheckKind.cite` and `.edition`. **K-C2** (CONT-4): helper op `sourceFetch`. **K-C3** (CONT-10): the `epub` row in the extension table. No other `Sources/BrahmaSafety` change. | Consolidated §3.2: kernel edits are serialized and reviewed. |

---

## 2. Hard-coded software assumptions (every one found; disposition and task)

Lines are `main`'s at `a9c44d0c`. "Kept" means a deliberate v1 default that the software pack relies on; the content pack overrides it through v2 fields.

| # | Where | Assumption | Disposition | Task |
|---|---|---|---|---|
| 1 | `Sources/BrahmaCore/Org/IndustryPack.swift:253–255` | `rolesCovering(id)`: the only route to "who is the CEO/CTO" | Kept as the fallback inside `roles(for:)` | CONT-1 |
| 2 | `Sources/BrahmaCore/Org/OrgGenerator.swift:27–30` | Local `covering("cto")` picks the lead executive | `roles(for: .cto)` intersected with `execs` | CONT-1 |
| 3 | `Sources/BrahmaCore/Store/Store+MergeSettings.swift:115–116` | Only the CTO may `set_main_check` (fallback `["cto"]`) | `roles(for: .cto)`; message unchanged ("only the CTO can set the main check") for software. A pack-aware title is a display change in CONT-11 | CONT-1 |
| 4 | `Sources/BrahmaCore/Store/Store+Review.swift:130–133` | Reviewer of last resort = CTO | `roles(for: .cto)` | CONT-1 |
| 5 | `Sources/BrahmaCore/Store/Store+Audit.swift:382–384` | Auditor fallback = CTO | `roles(for: .cto)` | CONT-1 |
| 6 | `Sources/BrahmaCore/Store/Store+Asks.swift:221` | `internalApprover`: CEO de-duplication | `roles(for: .ceo)` | CONT-1 |
| 7 | `Sources/BrahmaCore/Store/Store+AskLifecycle.swift:133` | Escalation target = roles covering the CEO | `roles(for: .ceo)` | CONT-1 |
| 8 | `Sources/BrahmaCore/Store/Store+AskLifecycle.swift:256` | Release rescind notifies the CTOs | `roles(for: .cto)` | CONT-1 |
| 9 | `Sources/BrahmaCore/Store/Store+Attrition.swift:216`, `:286` | Succession and acting CEO | `roles(for: .ceo)` | CONT-1 |
| 10 | `Sources/BrahmaCore/Store/Store+Org.swift:120` | CTO joins `#architecture` | `roles(for: .cto)` | CONT-1 |
| 11 | `Sources/BrahmaCore/Org/RepoImport.swift:254–255` | Import survey assignee: CTO, else CEO | `roles(for:)` | CONT-1 |
| 12 | `Sources/BrahmaCore/Org/RepoImport.swift:267` | Survey item type `spike` | `itemFunctions.survey` (R24) | CONT-1 |
| 13 | `Sources/BrahmaAppModel/Map/OrgTree.swift:14` | CEO tier | `roles(for: .ceo)` | CONT-1 |
| 14 | `Sources/BrahmaAppModel/Map/MapModel.swift:260` | Map structure signature | `roles(for: .ceo)` (signature string unchanged for software) | CONT-1 |
| 15 | `Sources/BrahmaCore/Access/Grants.swift:334`, `:354–356` (also `:327–332` `docsHosts`) | Read-only web preset = engineering roles plus software doc hosts | `access.webRead` and `access.webReadHosts` (R4) | CONT-1 |
| 16 | `Sources/BrahmaCore/Org/IndustryPack.swift:44–45`, `:81`, `:285–289` | Models are `opus\|sonnet\|haiku` strings | `modelClasses` plus computed `models` (R2) | CONT-1 |
| 17 | `Sources/BrahmaCore/Org/IndustryPack.swift:104–127` | `generic` role uses `sonnet` | Kept (decodes to `.standard`) | — |
| 18 | `Sources/BrahmaCore/Org/RoleCards.swift:13–18` | `models:` line in family names with a `sonnet` fallback; tool groups only base/work/lead/executive | Kept byte-identical (R2); content roles hold base+work(+lead), so the groups render correctly | CONT-1 (golden) |
| 19 | `Sources/BrahmaCore/Org/IndustryPack.swift:211`, `:248`; `Sources/BrahmaCore/Handbook/Handbook.swift:191`; `Sources/BrahmaAppModel/Handbook/HandbookSnapshot.swift:21`; `Sources/BrahmaCore/Store/Store+Handbook.swift:562` | Handbook default = software sections | Kept for v1; **required** in v2 | CONT-1 |
| 20 | `Sources/BrahmaCore/Org/IndustryPack.swift:213`, `:244–245` | Default trigger roles `qa`, `designer`, `security` | Kept for v1 (filtered to known roles, so harmless); v2 absent means `[]` | CONT-1 |
| 21 | `Sources/BrahmaCore/Work/Review.swift:226` | Default auto-merge paths `Sources/`, `src/`, `lib/`, `app/`, `docs/` | Kept; content declares `autoMergePaths: ["research/", "notes/"]` | CONT-11 |
| 22 | `Sources/BrahmaCore/Model/Ask.swift:13–16` | Gate kinds named `prd`, `architecture`, `sprintPlan`, `release` | Raw values kept; `askLabels` for display (R25) | CONT-1 (field), CONT-11 (display) |
| 23 | `Sources/BrahmaCore/Model/WorkItem.swift:28–32` | Software type constants | Kept (constants only) | — |
| 24 | `Sources/BrahmaCore/Store/Store+Release.swift:357`, `:740` | Red `main` and failed release file a `bug` | `itemFunctions.defect` (R24) | CONT-1 |
| 25 | `Sources/BrahmaCore/Store/Store+Audit.swift:539–540` | Audit follow-up type `bug` or first claimable | `itemFunctions.defect` (same rule) | CONT-1 |
| 26 | `Sources/BrahmaCore/Store/Store+Leases.swift:132–148`; `Store+WorkItems.swift:286` | `requiresCheck` needs an agent `checkSpec` | A kit floor satisfies it (R7) | CONT-2 |
| 27 | `Sources/BrahmaCore/Org/IndustryPack.swift:136` | `checkTemplate` declared, never read | Refused alongside `checkKit` in v2 (R6) | CONT-1 |
| 28 | `Sources/BrahmaCore/MCP/ReviewTools.swift:6–17`; `MCP/CompanyTools.swift:204–210` | `review` takes free-text notes only; schema helpers are flat | `rubric` array; `arrayProp`/`objectProp` helpers | CONT-8 |
| 29 | `Sources/BrahmaCore/Store/Store+Review.swift:163–181` (`approveForMerge`) and `:185` (`completeIfAlreadyInMain`) | Approval always enqueues or completes | Sign-off hold (R16) | CONT-8 |
| 30 | `Sources/BrahmaCore/Store/Store+Audit.swift:204–232` | Auto-merge ignores the item type | Refuses owner-gated and `kit-input` items | CONT-8 |
| 31 | `Sources/BrahmaSafety/Helper/Ops/HTTPSProbeOp.swift:83`, `:124–133` | 64 KiB bodies; `--max-redirs 0` | New op `sourceFetch` (R10) | CONT-4 |
| 32 | `Sources/BrahmaSafety/Artifacts/ArtifactKinds.swift:62–97` | No `epub` | K-C3 (R20) | CONT-10 |
| 33 | `Sources/BrahmaSafety/Policy/Purpose.swift:38–40`, `:139` | Check places = checkout + workspace only; kinds submit/merge/mergeQueue | K-C1 (R32) | CONT-2 |
| 34 | `Sources/brahma/ReleaseCommands.swift:25–28` | `release` has `list\|show\|rollback\|smoke` | Adds `export`, `edition` | CONT-9 |
| 35 | `Sources/BrahmaCore/Org/IndustryPack.swift:323` | `PackCatalog.builtin = [SoftwarePack.pack]` | Adds `ContentPack.pack` | CONT-11 |
| 36 | `Sources/brahma/ItemCommands.swift:167`; `Sources/BrahmaCore/MCP/OwnerTools.swift:340` | Default item type `task`; help names the software types | Option text and default kept for software. When the company's pack has no `task` type, an omitted `--type` resolves to the pack's first claimable non-container type (content: `section`). The help text appends "(other packs: see `brahma pack show <id>`)" | CONT-11 |
| 37 | `Sources/BrahmaAppModel/Work/ItemForm.swift:6`; `Sources/BrahmaApp/Views/ItemEditorSheet.swift:18` | Item editor offers the five software types | Types from the company's pack | CONT-11 |
| 38 | `Sources/BrahmaAppModel/Forms/HireForm.swift:39,42,50`; `Sources/BrahmaApp/Views/HireSheet.swift:45` | Hire suggestions and placeholder are software roles | From the company's pack (software list unchanged) | CONT-11 |
| 39 | `Sources/BrahmaAppModel/Forms/CompanyForm.swift:65,81`; `Sources/brahma/CompanyCommands.swift:59` | New company defaults to `software` | Default kept; the app's create sheet gains a pack picker over `PackCatalog`; channel suggestions shown | CONT-11 |
| 40 | `Sources/BrahmaAppModel/Map/MapTypes.swift:48,52`; `Sources/BrahmaAppModel/Presentation/ThemeHex.swift:73–77`; `Sources/BrahmaAppModel/Map/Synthetic.swift:101` | Colour and group keyword tables are software words | Append content keywords (editor, writer, research, fact, copy, layout); software output unchanged | CONT-11 |
| 41 | `Sources/BrahmaCore/Extensions/BuiltinExtensions.swift:181–182` | Built-in extensions only for `software` | Kept (none fit content yet); documented | — |
| 42 | `?? "software"` fallbacks: `MCP/CompanyTools.swift:308`, `Messaging/MessageRouter.swift:201`, `Store/Store+WorkItems.swift:46,711`, `Store/Store+Review.swift:130`, `Model/Company.swift:20`, `Store/Migrations.swift:115`, `Store/Store.swift:298` | Missing company row → software | Kept (defensive defaults; not behaviour for any real company) | — |
| 43 | `Sources/BrahmaCore/Org/DemoSeed.swift:23–49`; `Merge/DevMergeScenario.swift:75,101,112`; `Release/DevReleaseScenario.swift:77,80`; `Safety/SandboxCanary.swift:829`; `Gateway/ProbeScratch.swift:112` | Dev, demo and canary fixtures use software roles | Kept (fixtures) | — |
| 44 | `Sources/BrahmaCore/Modes/Ultra.swift:111`; `Sources/BrahmaCore/Work/WorkPolicy.swift:136` | Type-name and keyword heuristics (spike, refactor; security words) | Kept; `research-brief` deliberately does not trigger Ultra fan-out in v1 | — |
| 45 | `Sources/BrahmaCore/Memory/Access.swift:148`; `Store+Attrition.swift:54,211,217,265` | `actingRole == "ceo"` | Kept (engine function vocabulary, R3) | — |
| 46 | `Sources/BrahmaCore/Org/IndustryPack.swift:347–349` | Catalog keeps only the highest version per id | Kept (R26) | — |
| 47 | `Sources/BrahmaCore/Org/SoftwarePack.swift:481–533` | No `family`, legacy model names | `family` defaults to software; legacy decode (R2); version stays 6 | CONT-13 |

---

## 3. Pack schema v2

### 3.1 Fields

Pack level (all optional unless marked):

| Field | Type | v1 meaning when absent | Validation (v2) |
|---|---|---|---|
| `schema` | Int | 1 | 1 or 2 |
| `family` | `software\|content\|media\|physical\|business\|custom` | `software` | **required** in v2 |
| `functions` | `{ceo?: [role], cto?: [role]}` | `rolesCovering` | keys ⊆ {ceo, cto}; non-empty known roles; both functions must resolve (via `functions` or `covers`) |
| `access` | `{webRead?: [role], webReadHosts?: [host], note?: String}` | engineering roles; `docsHosts` | known roles; ≤ 100 exact public hosts; `note` ≤ 300 |
| `kitDefaults` | `{<kit>: {…}}` | none | kit names in `KitCatalog.v1`; each object validated by that kit's schema; repo paths relative, no `..` |
| `editions` | `[Edition]` | none | §3.3 |
| `toolchains` | `[{id, minVersion?, requiredBy?: [String], note?}]` | none | `id` ∈ `ToolchainRegistry.ids`; no `url`, `sha256` or `version` key (R14) |
| `channelsSuggested` | `[{type, why, when?}]` | none | `type` matches `^[a-z][a-z0-9-]{0,31}$`; display only |
| `sourcePolicy` | `{source: [glob], buildOutputs: [path], maxFileMB: Int, binaryAllowed: [glob]}` | software defaults (`SourcePolicy.software`: maxFileMB 25, no binary list) | `maxFileMB` 1…100; globs relative |
| `mainCheck` | `{timeoutSeconds, rules: [Rule]}` | none (today: CTO sets it) | as `checkKit` without `paths` |
| `askLabels` | `{prd?, architecture?, sprintPlan?, release?, other?: String}` | raw kind names | ≤ 40 chars, printable |
| `itemFunctions` | `{defect?: type, survey?: type}` | R24 rule | known claimable non-container types |
| `_draft` | — | — | **refused** (stripped on import) |

Item type level:

| Field | Type | Default | Validation (v2) |
|---|---|---|---|
| `landGate` | `review\|owner` | `review` | `owner` needs `claimable && !container` |
| `gatedPaths` | `[glob]` | `[]` | only with `landGate: owner`; relative; ≤ 20 |
| `rubric` | `[{n, criterion}]` | none | 1…12, `n` consecutive from 1, `criterion` 8…200 chars |
| `checkKit` | `{paths: [glob], timeoutSeconds, rules: [{kit, args?: [String]}]}` | none | kits known; args by kit schema; placeholders ⊆ {slug, paths, minWords, maxWords, maxChars, channelSpec}; paths ≤ 50 (`CheckSpec.validatePaths`); timeout 1…3600; excludes `checkTemplate` |
| `previewKind` | `markdown\|html\|pdf\|epub\|image\|table\|text` | from the file kind | enum |
| `recurring` | `{every, preCheck}` | none | R18 |
| `deliverableTemplate` | String | as v1 | ≤ 4000 |

Role level: `models` values are classes or legacy names (R2). `runtime` (spec §8.3.1) is **refused in v2 until PROV/CODEX** defines runtimes beyond Claude, rather than silently ignored.

### 3.2 Decoding rules

1. Read the raw JSON object. `schema` absent or 1 means the **v1 path**: today's `init(from:)` exactly, after one pre-scan that refuses any v2-only key at pack, role or item-type level (the set is pinned in `PackSchema.v2OnlyKeys` and tested).
2. `schema == 2` means the **v2 path**: a `StrictKeys` container (modelled on S's `HelperStrict`, but in BrahmaCore) at every level. The error is `PackError.invalid(pack:, reason: "unknown key <path>")`.
3. Unknown enum values (`landGate: "owners"`, `family: "book"`) fail with the allowed list.
4. Encoding: a v1 pack round-trips to v1 JSON exactly as today (golden). A v2 pack encodes `schema: 2` and classes.
5. `PackCatalog.load` (`IndustryPack.swift:330`) is unchanged apart from calling the new decode and `validate()`. Errors still name the file. `Store.loadOrBuiltin` (`Store+Org.swift:24`) still logs and falls back.

### 3.3 Editions

`{id: ^[a-z][a-z0-9-]{0,31}$, title, from: "main", toolchains: [id], inputs: [glob], command: String, outputs: [path under out/], previewKind, previewFrom?: editionId, note?}`. The command is checked by `EditionCommand.tokenize` (R19). `previewFrom` names the edition whose output the preview opens (EPUB → its HTML build, R20). The content pack's `epub` recipe also writes `out/{slug}-epub-preview/` with `pandoc -t chunkedhtml` from the same inputs.

### 3.4 Validation additions in `validate()`

The new checks live in `IndustryPack+Validate2.swift`, called from `validate()` when `schema == 2`. v1 validation is unchanged. Every refusal reason is pinned in `PackSchemaV2Tests`.

### 3.5 Migration from v1

- **Files:** nothing to migrate. v1 JSON packs in `<home>/packs` decode identically. This is proven by `PackSchemaV2Tests.v1FixturesDecodeAndEncodeIdentically` over the six v1 fixtures in `PackTests` plus the software pack's JSON round trip.
- **Swift packs:** `SoftwarePack.pack` gains `family: .software` (also the default) and nothing else. **Version stays 6** (R26).
- **Database:** no pack data is stored. New columns and tables are listed per task; all are in `Sources/BrahmaCore/Store/Migrations+Cont.swift` as separately named migrations in task order (`vCONT-kit-params`, `vCONT-check-results`, `vCONT-toolchains`, `vCONT-blobs`, `vCONT-rubric`, `vCONT-editions`, `vCONT-recurring`). The group is registered **after whatever is on `main` at merge time** and never reordered after merge.
- **The draft `docs/packs/content.json`:** CONT-11 converts it to v2 (adds `schema: 2`; deletes `_draft` and every `checkTemplate`; rewrites `recurring`; fixes `toolchains[]` per R14; adds `gatedPaths`, `mainCheck`, `askLabels`, `itemFunctions` and `access.webReadHosts`) and turns it into `ContentPack.swift`. The JSON copy stays in `docs/packs/` as the reviewed reference, kept equal to the Swift pack by a test.

---

## 4. Flows

### 4.1 Toolchain detection and owner-ask installs (CONT-5)

1. A kit or edition asks `ToolchainLocator.resolve(id)`.
2. **Engine-installed:** a `toolchainInstall` row for (id, pinned version) whose directory exists, owned by the engine uid, mode 0555/0444, with the recorded binary sha256. The hash is re-checked at use for files ≤ 20 MB (typst, dictionaries) and daily by the doctor step for pandoc.
3. **Owner-installed:** `ToolPaths.lookup(name, path: <login PATH>, …)` (`BrahmaSafety/Process/ToolPaths.swift:169`, safe-directory rules, Homebrew allowed). Then a sandboxed version probe (`<bin> --version`, `Purpose.check(.edition)` with no network, 5 s timeout, output ≤ 4 KiB), parsed against `minVersion`. The result is cached for an hour by inode, size and mtime.
4. **Missing:** the check is `inconclusive: toolchain <id> not installed (asked the owner)`. The engine files **one** `AskKind.toolchain` (reserved, owner-only, engine-filed; `subjectId = "toolchain:<id>"`; at most one open per id across all companies). The card shows the tool, the pinned version, the SPDX licence with its link, the download and installed sizes, the upstream URL and the line "Brahma does not redistribute this". The choices:
   - **Download from upstream** (pandoc, typst, the dictionary). The engine downloads with `/usr/bin/curl --proto =https` (through `Spawn`, max size = the pin's size + 1 %) into `<home>/toolchains/.staging/`, verifies the sha256, and extracts with `/usr/bin/tar` or `/usr/bin/unzip` under `ArchiveCaps`. It fetches the licence file (pinned sha256) into `LICENSE`, sets modes, renames atomically to `<home>/toolchains/<id>/<version>/`, and records the row. A failure removes the staging directory through `BoundedRemoval` and re-files the ask with the reason.
   - **I'll install it with Homebrew** (every tool; the only choice for Hunspell). This becomes a human task showing the exact `brew install …` line. Detection re-runs hourly and on `brahma toolchains detect`, and closes the task when the tool is found.
5. **CLI (owner shell only):** `brahma toolchains list|detect|install <id>|remove <id>`. `install` from the owner's shell is the owner's own action, so it files no ask. `doctor` gains a `toolchains` item.
6. **Sandbox reads:** kit and edition runs get `reads` = the resolved toolchain directories plus the `brahma-check` directory and the run's kit-config directory (K-C1). Homebrew paths are already readable, because Seatbelt check profiles deny only the user home, `/Volumes` and engine homes (`SeatbeltProfile.swift:8–9`).

### 4.2 Citations and fact-check (CONT-4, CONT-6, CONT-11)

1. The **researcher** writes `research/<slug>.md` and adds entries to `sources/references.yaml` (`id`, `title`, `URL`, `accessed`, `quotes:`). Its `research-brief` kit runs `links`, `cite --require-quotes` and `structure`. Research auto-merges (only `research/` and `notes/`).
2. The **writer** drafts `manuscript/<slug>.md` with `[@key]` citations. Direct quotations in the text (≥ 20 characters, followed by a citation) must match one of that key's `quotes` exactly.
3. **Kit phase (offline, in the export):** `cite` checks
   - every `[@key]` resolves;
   - the entry fields;
   - each manuscript quotation is in its key's list;
   - numeric claims carry a citation;
   - each key used has at least one quote, or the rule `cite.quote-optional` lists it.

   It writes `fetch.json`: one row per (URL, key, quote ids), at most 200 URLs.
4. **Network phase (engine):** `sourceFetch` follows ≤ 5 hops. PDFs go through `brahma-pdf --text`. `brahma-check match` (sandboxed, no network) returns `found`/`notFound` per quote. Results land in `checkRuleResult` with rule ids `cite.quote-in-source` and `links.resolves`. Outcomes follow R11.
5. **The fact-checker** writes `factcheck/<slug>.md` (claim → key → quote id → verdict) on its `fact-check` item. Its kit re-runs `cite` and `links` over `manuscript/**`.
6. **The reviewer** (clean context) sees the check table (rule, file:line, pass/fail, URL) as untrusted rows under S's typed prompt blocks, and scores the rubric (R17). It never sees page text.
7. **The owner** signs off the final manuscript on a card showing the PDF build, the rubric scores and the table.

### 4.3 Owner gates (CONT-8)

`approveForMerge` (`Store+Review.swift:163`) → if `SignOff.required(item, pack, changedPaths)`, it files or reuses `signOff` (`subjectId "signoff:<itemId>@<head>"`) instead of enqueueing. The item stays `inReview` with `mergeState = .pending` and a `signOffAskId` link. The queue filters exclude it (R16). The card's actions are **Approve** (enqueue; the event is `signOffApproved`) and **Return** (with a note; back to the holder at `inProgress`; the event is `signOffReturned`). Under every autonomy preset only the owner decides (`isReservedKind`). The card links the artifact the engine publishes from the verified run's `build` output (the PDF for `final-manuscript`, the rendered Markdown for `outline`) through the existing artifact staging, with its sniffing and caps.

### 4.4 Publishing editions locally (CONT-9)

1. **Trigger:** company tool `build_edition(edition, commit?)`. It is in the `content` tool group, held by the editor-in-chief, the managing editor and the layout designer; `commit` defaults to `main`'s head and must be on `main`. Owner CLI: `brahma release edition <co> <edition-id> [--commit <sha>]`.
2. **Build:** `EngineExport.export` (`Preview/EngineExport.swift:18`) of the commit; blob pointers resolved (CONT-7b); toolchains resolved (4.1); argv from the recipe; `Purpose.check(.edition)` with no network, timeout 1800 s, outputs ≤ 500 MB in total.
3. **Record:** `edition` row (`R-<n>`, editionId, commit, outputs with sha256 and size, toolchain versions, `signedOffMain: Bool`). Outputs are moved through `stageCopy` into `<home>/companies/<id>/editions/R-<n>/`. One `EditionBuilt` notice.
4. **See and export:** Work › Releases lists editions beside deploys. The preview pane opens the PDF (pdf), the sibling HTML (epub) or the HTML entry (site). `brahma release export <co> R-<n> --to <dir>` (owner shell; refuses an existing non-empty `<dir>`, any workspace, the data home and the `~/Brahma` guard path; copies and verifies the sha256).
5. **Outside:** sending, uploading or deploying is a CHAN channel action, or L's deploy ask for the site. It is never automatic.

### 4.5 Recurring items (CONT-12)

The owner runs `brahma recurring <co> add <type> --every weekly [--at "Mon 09:00"]`. This creates a `recurringSchedule` row and an `EngineTimer` (`weekly`). On fire, the engine:
- skips if the previous item from this schedule is open;
- evaluates `preCheck` (`pathsChanged`: `SafeGit` diff of `main` from `lastMainSha` to head, restricted to `paths`);
- files the item (with `kitParams.slug = <type>-<yyyy-mm-dd>`) or records `skipped: nothing new`;
- updates `lastMainSha`.

No agent turn runs for a skip.

---

## 5. Lane B beside CHAN — who touches what

CONT and CHAN run in parallel (Q3; lane cap relaxed to 4 on 2026-12-17; kernel edits still one at a time).

| Area / file | CHAN (from the X4 outline and the CHAN-0 survey) | CONT | Conflict rule |
|---|---|---|---|
| `Org/IndustryPack.swift` `CompanyToolNames` (:5–34) | New channel tool group; `all` changes | New `content` group (`blob_add`, `build_edition`) as **one appended line**, plus `all` | Second to merge rebases; append-only lines; no reformatting |
| `Org/IndustryPack.swift` structs (:37–320) | — | v2 fields. New code goes in **new files** (`IndustryPack+V2.swift`, `IndustryPack+Validate2.swift`, `PackFunctions.swift`, `PackSchema.swift`); in-file edits are only the stored properties, `CodingKeys` and the `init(from:)` dispatch | CHAN does not edit these lines |
| `Org/SoftwarePack.swift` (:16–23 tool sets) | May add channel tools to roles | CONT-13 adds `family` only (one line at :481) | Disjoint lines |
| `MCP/CompanyTools.swift` | Channel tool specs, high-risk set (:142–146), dispatch | New `MCP/ContentTools.swift`; one line in `allSpecs()` (:234) and one in `dispatchTool` (:488–541); `arrayProp`/`objectProp` helpers beside `schema`/`prop` (:204–210) | Append-only; CONT adds helpers in a separate extension file if CHAN has edited :204–210 |
| `Safety/Taint.swift` | Classifies channel tools | Classifies `blob_add` (high risk), `build_edition` (taint-safe) | Append-only, one line each |
| `Model/Ask.swift` (BrahmaModel after SVC) `reserved` (:41–42) | `channel` cards (outbox and spend already exist) | `signOff`, `toolchain` | Append to the array; second to merge rebases |
| `Access/Grants.swift` | Channel grants (new types, likely a new file) | Only `:333–356` (`engineeringRoles`/`docsHosts` use) | Disjoint |
| `Store/Migrations.swift` register list (:644–654) | `registerChan` | `registerCont` | Whoever merges second registers after the first; never reorder |
| `Tests/.../Fixtures/schema/golden.txt`, `public-surface.txt`, `cli-golden/help.txt` (or `cli-tree.tsv` after POL) | Regenerated | Regenerated | **Never hand-merged**: after a rebase, regenerate with `BRAHMA_REGEN_GOLDEN=1` and review the diff |
| `ChangeTopics.map` (POL) | Its tables | Its tables | Append-only |
| `Engine/TaskRegistry.swift`, `Orchestrator.schedule` | New inline tick slot | **None** (R18 uses timers) | No overlap |
| `BrahmaApp/Views/InboxView.swift`, `BrahmaAppModel/Inbox/LiveCards.swift` | Channel, outbox and spend cards | `signOff` and `toolchain` cards in **new** files `SignOffCard.swift` and `ToolchainCard.swift`, plus one `case` line each in the card switch | Append-only |
| `Sources/BrahmaSafety` | None named in the outline (helper ops via the factory; if CHAN-5 DLP adds one, it is a kernel commit) | K-C1, K-C2, K-C3 | **One kernel commit merges at a time**, each with a Fable-high review; the ledger records the queue |
| `Sources/brahma/` | `AccountsCommands.swift` (new) | `PackCommands.swift`, `ToolchainCommands.swift`, `RecurringCommands.swift` (new); `ReleaseCommands.swift` subcommands | New files; `Brahma.swift` subcommand list is append-only |
| `Orchestrator+Checks.swift` | — | Kit floor and network phase (CONT-2, CONT-4) | CONT only |
| `Merge/MergeQueue.swift`, `Store+MergeQueue.swift` | Possibly the PR executor path (PR-1, after CHAN) | Sign-off filter (CONT-8) | If PR-1 starts before CONT-8 merges, CONT-8 lands first or rebases; flagged in the ledger |

**Merge protocol.** Each lane merges to `main` only after the full suite (one at a time, `scratchpad/fullsuite.lock`) and its red-team run. The second lane rebases, regenerates goldens, re-runs the focused suites of every file in the table above, then runs the full suite. Lane names in the ledger: `cont` and `chan`.

---

## 6. Global constraints

- Every `swift`, `xcrun` and `codesign` command is prefixed with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. Wrap every `swift test` in a timeout (ledger 2026-12-17).
- Swift 6, Swift Testing; one `@Suite struct <FileName>` per new test file.
- `BrahmaCheckKit` is **Linux-portable**: Foundation only; no AppKit, PDFKit, CryptoKit, GRDB, Keychain or network. Its only executables are `brahma-check` (Darwin and Linux) and the engine-side `KitCatalog` it shares.
- Child processes only through `Spawn` and `ToolPaths`. Files only through `EngineFiles`/`Place`/`SafeRead`. No `try?`, `?? true/false` or empty `catch {}` in `Sources/BrahmaCheckKit`, `Sources/brahma-check`, `Sources/BrahmaCore/Toolchains`, `Sources/BrahmaCore/Kits` or `Sources/BrahmaCore/Editions`; these are added to S's `failOpen` scope. `SafetyLintTests` gains **no** baseline entry.
- New helper ops and `Purpose` cases only through S's factory (K-C1, K-C2). New tables are mapped in `ChangeTopics.map`. New public names go in `public-surface.txt` (regenerated). New targets get their row in `Fixtures/module-graph.json`: `BrahmaCheckKit` depends on nothing of Brahma's; `BrahmaCore` → `BrahmaCheckKit` for `KitCatalog` only.
- **Existing CLI commands unchanged.** Added (each with P-shaped help, `EXAMPLES:`, refusal inside an agent turn, `requireOwnerShell()` when it changes state, a `refusedInsideAgentTurn` test, and a `cli-tree.tsv`/help golden row):
  - `brahma pack list|show <id>|validate <file>`
  - `brahma toolchains list|detect|install <id>|remove <id>`
  - `brahma release edition <co> <edition> [--commit]`
  - `brahma release export <co> R-<n> --to <dir>`
  - `brahma recurring <co> list|add|pause|resume|rm`
- The app keeps its ops-console layout; only additions (cards, a pack picker, a Releases row kind, a PDF-diff pane in the existing preview area). Usability changes beyond these need owner approval (Plan P rule).
- **Fail closed:** a missing toolchain is inconclusive; an unreachable source is inconclusive; a failing kit, a missing quote or a refused fetch fails; a v2 parse error refuses the pack file (and `loadOrBuiltin` logs and keeps the built-ins).
- **Page text never reaches a prompt, a log line, an event or a notice.** Only rule ids, the URL, the citation key, the quote index and the outcome do.
- Tests never touch the real Keychain, launchd, the network or the owner's Homebrew. Toolchain tests use `FakeToolchainSource` and a fake `ToolPaths` root. `pandoc`/`typst`/`hunspell` runs are `.processTier` and **skipped when the tool is absent**. Live fetches are `.liveTier` (`BRAHMA_LIVE=1`) against owner-approved URLs only.
- Never use `~/Brahma`; tests and scripts use their own `BRAHMA_HOME`/`BRAHMA_WORKSPACES` under scratch.
- Revert incidental `Package.resolved` changes (CONT adds no dependency).
- Commit trailer: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## 7. Pinned numbers

| Constant | Value | Owner |
|---|---|---|
| Schema | 1 (default) or 2 | `PackSchema.supported` |
| Rubric | ≤ 12 criteria; evidence 10–400 chars | `Rubric.maxCriteria`, `RubricScore.evidenceRange` |
| Kit config file | ≤ 64 KiB | `KitConfig.maxBytes` |
| `check-result.json` | ≤ 512 KiB, ≤ 2000 rows, message ≤ 300 chars each | `CheckResultFile.caps` |
| `fetch.json` | ≤ 200 URLs, URL ≤ 2000 bytes, ≤ 20 quotes per URL | `FetchList.caps` |
| `sourceFetch` | https only; body ≤ 5 MiB; 15 s per request; ≤ 5 redirect hops (engine-side); 4 concurrent per company; 2000 fetches per company per day | `SourceFetchOp.caps`, `SourceFetcher.limits` |
| Fetch cache | 24 h per (URL, quote-set sha256) | `SourceFetcher.cacheTTL` |
| Quote | ≥ 20 chars after normalization | `Quote.minChars` |
| Reading level | Flesch–Kincaid grade ≤ 12 (content default) | content `kitDefaults.style` |
| Size policy | 25 MB per file in git (content) | `sourcePolicy.maxFileMB` |
| Edition | 1800 s; outputs ≤ 500 MB | `EditionLimits` |
| Toolchain version probe | 5 s; ≤ 4 KiB output | `ToolchainLocator.probe` |
| PDF text and thumbnails | ≤ 8 MiB text; ≤ 40 thumbnails at 256 px | `PDFTextReader.caps` |
| Recurring | ≤ 10 schedules per company; `<n>d` 1…90 | `RecurringLimits` |

## 8. Review focus

1. **A kit floor bypass:** an agent sets `checkSpec.command` to `true`, writes a fake `check-result.json`/`fetch.json`, changes `kitParams` after start, or changes item type. Expected: the floor always runs first in the pristine export; results are read before the agent command; params are frozen; type changes are refused. → CONT-2 `KitFloorTests.agentCommandCannotReplaceFloor`, `.resultsReadBeforeAgentCommand`, `.paramsFrozenAfterStart`.
2. **Page text reaches a prompt:** through check-result messages, a notice, an event, the review digest or the sign-off card. Expected: only rule id, key, URL and outcome. → CONT-4 `SourceFetchTests.noBodyBytesOutsideRunDir`, CONT-8 `SignOffCardTests.noFetchedText`.
3. **SSRF:** private, loopback or link-local addresses; DNS rebinding; a redirect to `127.0.0.1`; IPv6 or decimal IP literals; `user@host`; ports. Expected: `isSiteHost` plus the proxy's public check on every hop. → CONT-4 `SourceFetchOpTests.privateTargetsRefusedEveryHop`.
4. **Owner-gate bypass:** auto-merge, `completeIfAlreadyInMain`, `adoptUnqueuedApprovals`, a different item type editing `outline.md`, a stale card approved after a new head. → CONT-8 `SignOffTests.*`.
5. **Toolchain substitution:** a tampered download, a swapped binary after install, a pack naming a URL, a Homebrew directory writable by others. → CONT-5 `ToolchainInstallTests.*`, `PackSchemaV2Tests.packCannotPinURL`.
6. **Software behaviour change:** any difference in role cards, digests, org generation, routing, presets or validation for the software pack. → CONT-1 goldens, CONT-13 `SoftwareGoldenTests`.

## 9. File structure

```
Package.swift                                       + target BrahmaCheckKit (Foundation only), + executable brahma-check, + test target BrahmaCheckKitTests
Sources/BrahmaCheckKit/{Kit,KitCatalog,KitConfig,CheckResultFile,FetchList,Markdown,Tokenize,Normalize}.swift
Sources/BrahmaCheckKit/Kits/{Words,Style,Structure,Spell,Links,Cite,Build,Match}.swift
Sources/brahma-check/main.swift                     subcommands: run --config, match, words|style|structure|spell|links|cite|build (direct use), --rules (published rule list)
Sources/BrahmaCore/Org/{IndustryPack+V2,IndustryPack+Validate2,PackFunctions,PackSchema,ContentPack,EditionCommand}.swift
Sources/BrahmaCore/Org/IndustryPack.swift           stored v2 properties, CodingKeys, init(from:) dispatch (v1 path unchanged)
Sources/BrahmaCore/Kits/{KitFloor,KitRunner,CheckResults,SourceFetcher,QuoteMatcher}.swift
Sources/BrahmaCore/Toolchains/{ToolchainRegistry,ToolchainLocator,ToolchainInstaller,Store+Toolchains}.swift
Sources/BrahmaCore/Blobs/{BlobStore,BlobPointer,Store+Blobs,SizePolicy}.swift
Sources/BrahmaCore/Editions/{EditionBuilder,Store+Editions}.swift
Sources/BrahmaCore/Work/{SignOff,Rubric}.swift; Store/Store+SignOff.swift
Sources/BrahmaCore/Timers/Recurring.swift; Store/Store+Recurring.swift
Sources/BrahmaCore/MCP/ContentTools.swift           blob_add, build_edition
Sources/BrahmaCore/Store/Migrations+Cont.swift
Sources/BrahmaSafety/Policy/{Purpose,SandboxPolicyFactory}.swift      K-C1 (reads places; CheckKind.cite/.edition), K-C2 (HelperOp.sourceFetch rules)
Sources/BrahmaSafety/Helper/Ops/SourceFetchOp.swift; Helper/{HelperServer,HelperLimits,HelperProtocol}.swift   K-C2
Sources/BrahmaSafety/Artifacts/ArtifactKinds.swift  K-C3 (one table row)
Sources/brahma-pdf/main.swift                       --text, --thumbs modes (CONT-10)
Sources/brahma/{PackCommands,ToolchainCommands,RecurringCommands}.swift; ReleaseCommands.swift (+edition, +export)
Sources/BrahmaAppModel/Inbox/{SignOffCard,ToolchainCard}.swift; Preview/PDFDiffModel.swift; Forms/CompanyForm.swift (pack picker)
Sources/BrahmaApp/Views/{SignOffCardView,ToolchainCardView,PDFDiffView}.swift
Tests/BrahmaCheckKitTests/**                        per-rule pass/fail fixtures under Tests/Fixtures/kits/<kit>/<rule>/{pass,fail}/
Tests/BrahmaCoreTests/{PackSchemaV2Tests,PackFunctionsTests,SoftwareGoldenTests,KitFloorTests,SourceFetchTests,ToolchainLocatorTests,ToolchainInstallTests,SizePolicyTests,BlobStoreTests,SignOffTests,RubricTests,EditionTests,RecurringTests,ContentPackTests,ContentFlowTests}.swift
Tests/BrahmaSafetyTests/{CheckReadsPolicyTests,SourceFetchOpTests,EpubKindTests}.swift (+ the pinned-op-list tests updated)
Tests/BrahmaCLITests/{PackCommandTests,ToolchainCommandTests,ReleaseEditionCommandTests,RecurringCommandTests}.swift
docs/runtimes/content.md                            owner doc (CONT-13)
docs/packs/content.json                             v2, equal to ContentPack.swift (CONT-11)
```

---

## 10. Tasks

Sizes are implementer-days (S ≤ 0.5, M ≈ 1, L ≈ 2–3). The dependency column lists hard dependencies beyond lane order. Tasks with no shared dependency may run as sub-lanes inside CONT (for example, CONT-3 ∥ CONT-5 after CONT-2) when the 4-lane cap allows; kernel commits stay serialized.

| Task | Title | Size | Depends on | Security review |
|---|---|---|---|---|
| CONT-0 | Lane-start drift inventory; DOG-1 findings; import plan for `content.json` | S | DOG-1, this plan | — |
| CONT-1 | Pack schema v2, model classes, `functions`/`access`/`itemFunctions` refactor (software golden) | L | CONT-0 | Opus |
| CONT-2 | `BrahmaCheckKit`, `brahma-check`, kit floor, check results; **K-C1** | L | CONT-1 | **Fable high** |
| CONT-3 | Text kits: `words`, `style`, `structure`, `spell` | L | CONT-2 (spell: CONT-5) | Opus |
| CONT-4 | Network kits `links`, `cite`; **K-C2** `sourceFetch`; matcher | L | CONT-2, CONT-10's `--text` (or stub until then) | **Fable high** |
| CONT-5 | Toolchain registry, detection, owner asks, installs | L | CONT-2 | **Fable high** |
| CONT-6 | pandoc + typst toolchains; `build` kit | M | CONT-5 | Opus |
| CONT-7a | Size policy and submit backstop | S | CONT-1 | Opus |
| CONT-7b | Blob store: `blob_add`, pointers, resolution, backup/purge | L | CONT-7a | **Fable high** |
| CONT-8 | `landGate: owner`, `gatedPaths`, rubrics, sign-off card | L | CONT-2 | **Fable high** |
| CONT-9 | Editions: recipes, `edition` records, `build_edition`, `release edition/export` | L | CONT-6 | **Fable high** |
| CONT-10 | EPUB (**K-C3**), `brahma-pdf --text/--thumbs`, PDF diff | M | CONT-9 | Fable high (K-C3, brahma-pdf) |
| CONT-11 | The content pack (Swift + v2 JSON), UI de-softwaring, `askLabels` display | L | CONT-3, -4, -6, -8, -9 | Opus |
| CONT-12 | Recurring items (0 turns when idle) | M | CONT-1 | Opus |
| CONT-13 | Software pack `family`; whole-plan software golden; red team; docs; final review | M | all | **Fable high** (final) |

**Total:** about 23 implementer-days (L ≈ 2.5 × 8 = 20; M × 3; S × 2). That is above the consolidated plan's "~12–15", because of the kit floor, the strict schema, the network phase and the sign-off hold, which the earlier estimate did not cost. Reviewed-task count: 15 (L tasks count double for wall clock, so about 23). With CONT-3 ∥ CONT-5 and CONT-7 ∥ CONT-8 as sub-lanes, wall clock is about **2–3 weeks** beside CHAN.

---

### Task CONT-0: Lane-start drift inventory, DOG-1 findings, import plan

**Files:**
- Create: `.superpowers/sdd/planCONT/inventory.md`
- Modify: this plan (rulings table, line numbers), the ledger

**Interfaces:** Produces, in the inventory:
- (a) every line cited in §2, re-found on `main`, "as cited" or "moved to" (use `MovedPaths`);
- (b) the merged names of `PurposePlaces.check`, `HelperOp`, `ChildEnvironment.make`, `EngineTimer`/`TimerAction`, `ReviewDigest.prompt`, `approveForMerge`, `ChangeTopics.map`, the CLI golden file (`help.txt` or `cli-tree.tsv`);
- (c) CHAN's state (which CHAN tasks touched the files in §5);
- (d) the DOG-1 findings relevant here (submit-cycle cost, review latency, owner-ask volume);
- (e) the PRE-7 rows marked [M] that CONT-5 must verify;
- (f) whether `pandoc` ≥ 3.1 and `typst` are already on this Mac (informational only).

- [ ] **Step 1:** Generate (a)–(f) on merged `main`.
- [ ] **Step 2: Stop rules.** Stop and report to the controller if:
  - (i) checks no longer run on the host under `Purpose.check` (VM moved them), which changes K-C1;
  - (ii) `HelperOp` additions moved out of the factory;
  - (iii) DOG-1 shows a review or merge-path change that touches `approveForMerge`.
- [ ] **Step 3: Commit** `docs(cont): CONT-0 lane-start inventory`.

---

### Task CONT-1: Pack schema v2, model classes, engine functions (software golden)

**Files:**
- Create: `Sources/BrahmaCore/Org/{PackSchema,IndustryPack+V2,IndustryPack+Validate2,PackFunctions}.swift`, `Sources/brahma/PackCommands.swift`, `Tests/BrahmaCoreTests/{PackSchemaV2Tests,PackFunctionsTests,SoftwareGoldenTests}.swift`, `Tests/BrahmaCoreTests/Fixtures/packs/{v1-*.json,v2-*.json}`, `Tests/BrahmaCoreTests/Fixtures/software-golden/*`, `Tests/BrahmaCLITests/PackCommandTests.swift`
- Modify:
  - `Org/IndustryPack.swift` (stored properties, `CodingKeys`, `init(from:)` dispatch, `validate()` call-out; v1 path untouched);
  - `Gateway/ModelClass.swift` (BrahmaModel: `claudeFamily`, `init?(legacy:)`);
  - the call sites in §2 rows 2–15 and 24–25;
  - `Org/RoleCards.swift` (reads `models`, unchanged output);
  - `BrahmaAppModel/Owner/AccessModel.swift:141–165` and `Display/ShownRows+PlanO.swift:131–138` (pack-aware label only when `access.webRead` is declared);
  - `public-surface.txt`, `module-graph.json` (no new target here).

**Interfaces:**
- `public enum PackFamily: String, Codable, Sendable { case software, content, media, physical, business, custom }`.
- `public enum PackFunction: String, Codable, Sendable, CaseIterable { case ceo, cto }`; `extension IndustryPack { public func roles(for f: PackFunction) -> [String] }` = `functions?[f] ?? rolesCovering(f.rawValue)`.
- `public struct PackAccess: Codable, Equatable, Sendable { webRead: [String]?; webReadHosts: [String]?; note: String? }`. Then `AccessPresets.webReadRoles(pack:) -> Set<String>` and `AccessPresets.webReadHosts(pack:) -> Set<String>`, used at `Grants.swift:354–356`.
- `public struct ItemFunctions: Codable, Equatable, Sendable { defect: String?; survey: String? }`; `IndustryPack.defectType: WorkItemType`, `surveyType: WorkItemType`.
- `ItemTypeDef` gains `landGate: LandGate = .review`, `gatedPaths: [String] = []`, `rubric: [RubricCriterion]? = nil`, `checkKit: CheckKitSpec? = nil`, `previewKind: PreviewKindHint? = nil`, `recurring: RecurringSpec? = nil`. The types are declared here; behaviour arrives in later tasks, and kit-name validation uses `KitCatalog.v1`, which CONT-2 adds. Until then a v2 file naming a kit is refused with "kits arrive in CONT-2".
- `IndustryPack` gains `schema: Int = 1`, `family: PackFamily = .software`, `functions: [PackFunction: [String]]? = nil`, `access: PackAccess? = nil`, `kitDefaults: KitDefaults? = nil`, `editions: [EditionRecipe] = []`, `toolchains: [ToolchainRef] = []`, `channelsSuggested: [ChannelSuggestion] = []`, `sourcePolicy: SourcePolicy? = nil`, `mainCheck: MainCheckSpec? = nil`, `askLabels: [String: String] = [:]`, `itemFunctions: ItemFunctions? = nil`.
- `RoleTemplate.modelClasses: [String: ModelClass]` (stored); `models` becomes computed (R2). The memberwise `init` keeps its `models: [String: String]` parameter, so `SoftwarePack.swift` compiles unchanged.
- `PackError.invalid` reasons as in §3.4.
- CLI: `brahma pack list` (id, version, family, title; built-ins and `<home>/packs`), `brahma pack show <id>` (roles with functions, item types with gates, editions, toolchains, web-read roles and hosts) and `brahma pack validate <file>` (prints `valid (schema 2, 8 roles, 11 item types)` or the error; exit 1). All three are read-only and refused inside an agent turn.

- [ ] **Step 1: Write the failing tests.**
  - `PackSchemaV2Tests`:
    - `v1FixturesDecodeAndEncodeIdentically` (every `PackTests` JSON fixture plus `SoftwarePack.pack` encoded → decoded → encoded, byte-equal to the recorded golden);
    - `v1FileWithV2KeyRefused`;
    - `v2UnknownKeyRefusedWithPath` (pack, role, item type, `checkKit`, edition, access levels);
    - `v2RequiresFamilyAndHandbook`;
    - `legacyModelNamesDecodeToClasses`;
    - `classesDecode`;
    - `computedModelsAreClaudeFamilies`;
    - `functionsMustResolve`;
    - `functionsUnknownKeyRefused`;
    - `webReadHostsExactOnly` (wildcard, IP, forbidden and 101 hosts refused);
    - `packCannotPinURL` (`toolchains[].url`/`sha256`/`version` refused);
    - `checkTemplateWithCheckKitRefused`;
    - `ownerGateNeedsClaimableLeaf`;
    - `rubricBounds`;
    - `runtimeRefusedUntilProv`;
    - `draftKeyRefused`.
  - `PackFunctionsTests`:
    - `softwareRolesForCEOandCTOUnchanged` (`["ceo","ceo-cpo"]`, `["cto","cto-architect"]`);
    - `functionsOverrideCovers`;
    - one test per call site in §2 rows 2–14: a two-pack fixture (software, plus a v2 pack whose `functions.cto = ["chief"]` and which has no `cto` role) proves each site now finds `chief`. Examples: `setMainCheckAllowedForFunctionCTO`, `reviewerFallbackUsesFunction`, `auditFallbackUsesFunction`, `escalationUsesFunctionCEO`, `successionUsesFunctionCEO`, `architectureChannelUsesFunction`, `orgGeneratorLeadExecUsesFunction`, `repoImportAssigneeUsesFunction`, `releaseRescindNotifiesFunctionCTO`, `mapTierUsesFunction`, `webReadPresetUsesAccess`, `defectTypeUsed`, `surveyTypeUsed`.
  - `SoftwareGoldenTests`: records, **before any code change**, the software pack's observable outputs:
    - `RoleCards.render` for all 13 roles;
    - `OrgGenerator.generate` at 5/9/10/20/50/300 agents (a superset of `OrgGeneratorTests.roleCountsMatchRatios`);
    - `AccessPresets.autoDecision` over the roles × `docsHosts` sample;
    - `MapModel.signature`;
    - the `internalApprover` and `escalationTarget` results on a seeded company;
    - `validate()` on the six invalid fixtures (the reasons).
  - `PackCommandTests`: `listShowsBuiltins`, `showListsFunctionsAndGates`, `validateGoodAndBad`, `refusedInsideAgentTurn`.
- [ ] **Step 2:** Run them. Expected: the golden recording passes on unchanged code (commit the fixtures first, alone); everything else fails.
- [ ] **Step 3:** Implement. Keep every edit at the §2 call sites to the one-token swap `rolesCovering("x")` → `roles(for: .x)`, keeping each existing `?? [...]` fallback exactly as it is.
- [ ] **Step 4:** Run the new suites plus `PackTests`, `OrgGeneratorTests`, `DigestGoldenTests`, `ReviewTests`, `PresetTests`, `OrgStoreTests`, `MapControllerTests`, `PublicSurfaceTests`, `ModuleGraphTests`, then the unit tier. Expected: PASS. **Digest and role-card goldens unchanged** (no `BRAHMA_RECORD_GOLDENS`).
- [ ] **Step 5: Commit** `feat(packs): schema v2 (strict), model classes, engine functions; software behaviour golden-identical`.

---

### Task CONT-2: `BrahmaCheckKit`, `brahma-check`, the kit floor, check results; kernel commit K-C1 (security)

**Files:**
- Create:
  - `Sources/BrahmaCheckKit/{Kit,KitCatalog,KitConfig,CheckResultFile,FetchList,Markdown,Tokenize,Normalize}.swift` and `Sources/brahma-check/main.swift`;
  - `Sources/BrahmaCore/Kits/{KitFloor,KitRunner,CheckResults}.swift`;
  - `Tests/BrahmaCheckKitTests/{KitConfigTests,CheckResultFileTests,MarkdownTests}.swift`;
  - `Tests/BrahmaCoreTests/KitFloorTests.swift`;
  - `Tests/BrahmaSafetyTests/CheckReadsPolicyTests.swift`.
- Modify:
  - `Package.swift` (target, executable, test target), `scripts/make-app.sh` (copy `brahma-check` into `Contents/Helpers/`);
  - `Fixtures/module-graph.json`;
  - **K-C1, its own commit:** `Sources/BrahmaSafety/Policy/Purpose.swift` (`CheckKind` gains `cite` and `edition`; `PurposePlaces.check(checkout:workspace:reads:)`) and `Sources/BrahmaSafety/Policy/SandboxPolicyFactory.swift:39–41`;
  - `Orchestrator+Checks.swift` (`performCheck`, :75–200);
  - `Store+Leases.swift:132–148`, `Store+WorkItems.swift:286` (floor satisfies `requiresCheck`), `Store+WorkItems.swift` create/update (`kitParams`, freezing);
  - `MCP/WorkTools.swift` (`create_work_item`/`update_work_item` gain `kit_params`);
  - `Work/Review.swift:72` (the digest shows the check table);
  - `Migrations+Cont.swift` (`vCONT-kit-params`: `workItem.kitParams TEXT NULL`; `vCONT-check-results`: `checkRuleResult(runId, seq, rule, file, line, outcome, message, url, key)`);
  - `ChangeTopics.map`.

**Interfaces:**
- `BrahmaCheckKit`:
  - `public protocol Kit { static var id: String { get }; static var rules: [RuleInfo] { get }; static func validate(args: [String], defaults: JSONValue?) throws; static func run(_ ctx: KitContext) throws -> [RuleResult] }`;
  - `KitCatalog.v1` (ids and rule lists; CONT-3/4/6 register kits);
  - `KitConfig` (decoded strictly: rules, params, defaults, toolchain absolute paths, paths);
  - `RuleResult { rule, file?, line?, outcome: pass|fail|inconclusive, message }` (message ≤ 300 chars, control characters stripped);
  - `CheckResultFile` (writes `.brahma-check/result.json`; caps §7);
  - `FetchList` (writes `.brahma-check/fetch.json`).
- `brahma-check`:
  - `run --config <file>` runs every rule in the config over the export at cwd. It exits 0 when all pass, 1 on any fail, and 3 on inconclusive (missing toolchain);
  - `<kit> [args] -- <paths>` runs one kit for direct use;
  - `--rules` prints the published rule list (the doc source).
- Engine side:
  - `KitFloor.compose(pack:, itemType:, item:, toolchains:) throws -> KitInvocation { config: KitConfig; reads: [Place] }`;
  - `KitRunner.run(invocation, export:, run:) async -> KitOutcome { exit, results: [RuleResult], fetch: FetchList? }`.
- `performCheck` order:
  1. export;
  2. **kit floor** (argv `[brahma-check, run, --config, <home>/run/kit/<runId>/config.json]`, `Purpose.check(.submit/.merge)` with `reads`);
  3. read and validate the result and fetch files with `SafeRead` (caps), then delete `.brahma-check/`;
  4. the network phase (CONT-4; a no-op until then);
  5. the agent `command`, if any, as today.

  The outcome is the AND of all phases. Inconclusive maps to the existing inconclusive path.
- `brahma-check` is located with `HelperBinary.verifySibling` (`Sources/BrahmaSafety/Helper/HelperBinary.swift:66–75`) rules: sibling of the engine executable, or `../Helpers/`.
- `checkRuleResult` rows are written in `finishVerification`'s transaction. `ReviewDigest` renders them as a table inside the typed untrusted block. Agents see them on a returned item through `show_work_item`.
- **K-C1 factory rule:** each `reads` place must be an engine-verified directory; not inside any company workspace, the user home root itself, or `/`; at most 8. It is read-only, never writable, and applies to the `check` purpose only.

- [ ] **Step 1: Write the failing tests.**
  - `CheckReadsPolicyTests`:
    - `readsAreReadOnly`;
    - `readsInsideWorkspaceRefused`;
    - `readsHomeRootRefused`;
    - `atMostEight`;
    - `checkKindsCiteEditionRender` (Seatbelt render includes the reads under `allow file-read-data`, and no write).
  - `KitFloorTests`:
    - `agentCommandCannotReplaceFloor`;
    - `resultsReadBeforeAgentCommand` (the agent command overwrites `result.json`; the engine's recorded rows are the kit's);
    - `floorAloneSatisfiesRequiresCheck`;
    - `paramsValidatedAndFrozenAfterStart`;
    - `placeholderMissingRefusesCreate`;
    - `inconclusiveExit3MapsToInconclusive`;
    - `oversizeResultFileWithheld`;
    - `typeChangeRefusedAfterStart`;
    - `checkTableInDigestIsUntrusted`.
  - `KitConfigTests`: `strictDecode`, `capsEnforced`.
  - `CheckResultFileTests`: `messagesSanitized`, `rowCapEnforced`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement K-C1 first as its own commit (`feat(safety): check purpose gains read-only reads places and cite/edition kinds (K-C1)`), with the Fable-high review before anything builds on it. Then implement the rest, with a test-only kit `noop` (rule `noop.ok`) to drive the plumbing.
- [ ] **Step 4:** PASS: the new suites, `SandboxPolicyFactoryTests`, `PolicyRenderPropertyTests`, `ReviewTests`, `DigestGoldenTests` (unchanged for items without kits), then the unit and process tiers.
- [ ] **Step 5: Commit** `feat(checks): BrahmaCheckKit, brahma-check and the engine-composed kit floor`.

---

### Task CONT-3: Text kits — `words`, `style`, `structure`, `spell`

**Files:**
- Create: `Sources/BrahmaCheckKit/Kits/{Words,Style,Structure,Spell}.swift`, `Tests/BrahmaCheckKitTests/{WordsTests,StyleTests,StructureTests,SpellTests}.swift`, `Tests/Fixtures/kits/{words,style,structure,spell}/<rule>/{pass,fail}/…`
- Modify: `KitCatalog.v1`

**Interfaces (published rule ids):**
- **`words`**:
  - `words.min` and `words.max` (per file);
  - `words.total` (sum over paths);
  - `words.sum-ranges` (outline: per-section targets sum within the brief's range, read from `outline.md` front matter `targetWords: [min, max]`);
  - modes `prose-only` (excludes code, front matter, references, tables).
- **`style`**:
  - `style.banned-phrase` (file list, case-insensitive whole-phrase);
  - `style.reading-level` (Flesch–Kincaid grade per section, using a pinned syllable heuristic);
  - `style.sentence-length`;
  - `style.passive-voice` (a pinned regex heuristic, reported as a percentage);
  - `style.house-rule` (regex rules from `style/house-style.yaml`, ≤ 100 rules, each compiled with a 50 ms budget per file);
  - **ReDoS guard:** patterns are validated by `NSRegularExpression` with a timeout.
- **`structure`**:
  - `structure.front-matter` (required keys);
  - `structure.heading-start`;
  - `structure.no-skipped-levels`;
  - `structure.max-depth`;
  - `structure.require` (named sections);
  - `structure.outline` (outline shape: numbered sections, each with a target word count and a thesis line).
- **`spell`**:
  - `spell.unknown-word`, via `hunspell -a -d <dict>` with `DICPATH` set to the dictionary dir;
  - ignores code, URLs, citation keys and words in `style/words.txt`;
  - the toolchain path comes from `KitConfig`. When it is missing, the kit reports `spell.toolchain` inconclusive (exit 3).

- [ ] **Step 1: Write the failing tests:** one passing and one failing fixture **per rule** (spec acceptance: "every kit rule has a passing and a failing fixture"), plus `readingLevelKnownSamples`, `houseRuleRegexTimeoutIsFail`, `proseOnlyExcludesCode`, `spellSkipsCitationKeys`. Spell fixtures run in `.processTier` with the Homebrew `hunspell`; they are skipped when it is absent. A pure-Swift tokenizer test covers the rest.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS (Linux-portable target builds with `swift build --target BrahmaCheckKit`).
- [ ] **Step 5: Commit** `feat(kits): words, style, structure and spell kits with per-rule fixtures`.

---

### Task CONT-4: Network kits `links` and `cite`; kernel commit K-C2 `sourceFetch`; the matcher (security)

**Files:**
- Create:
  - `Sources/BrahmaCheckKit/Kits/{Links,Cite,Match}.swift`;
  - `Sources/BrahmaSafety/Helper/Ops/SourceFetchOp.swift`;
  - `Sources/BrahmaCore/Kits/{SourceFetcher,QuoteMatcher}.swift`;
  - `Tests/BrahmaCheckKitTests/{LinksTests,CiteTests,MatchTests}.swift`;
  - `Tests/BrahmaSafetyTests/SourceFetchOpTests.swift`;
  - `Tests/BrahmaCoreTests/SourceFetchTests.swift`.
- Modify:
  - **K-C2, its own commit:** `Policy/Purpose.swift:60–74` (`HelperOp.sourceFetch`, placeless), `Helper/HelperLimits.swift:99–113`, `Helper/HelperServer.swift:71–131`, `Helper/HelperProtocol.swift:110–115` (refusal codes), `Policy/SandboxPolicyFactory.swift:138–182` (`helperTools` = curl only, `helperNetwork` = the one host);
  - the pinned-op-list tests `HelperProtocolTests`, `SandboxPolicyFactoryTests`, `PolicyRenderPropertyTests`;
  - `Orchestrator+Checks.swift` (network phase);
  - `Migrations+Cont.swift` (`sourceFetchCache(url, quotesSha, outcome, foundMask, fetchedAt)`).

**Interfaces:**
- `SourceFetchArgs { curl, proxyPort, host, path, maxBytes ≤ 5 MiB }` and `SourceFetchResult { status, contentType, location?, bytes, sha256, cut }`. The body goes to `out/body` only. The argv is `httpsProbe`'s fixed argv with `--max-filesize`, `-o out/body` and `-D out/headers`, still with `--max-redirs 0`.
- `SourceFetcher.verify(list: FetchList, companyId:) async -> [UrlOutcome]`:
  - hop loop ≤ 5, each `Location` re-parsed (https only, `isSiteHost`);
  - cache;
  - concurrency and daily caps;
  - PDF → `PDFTextReader.text` (CONT-10; until CONT-10 merges, a PDF source is `unsupported`, and the content pack's playbook says so);
  - then `QuoteMatcher.match` runs `brahma-check match --source <file> --quotes <file>` under `Purpose.check(.cite)` with `NetworkScope` empty and reads = the run's fetch dir.
- **`cite` rules:**
  - `cite.key-resolves`, `cite.entry-fields`, `cite.manuscript-quote-listed` and `cite.uncited-number` (all offline);
  - `cite.require-quotes` (with `--require-quotes`);
  - `cite.offline` (main-check mode: offline rules only, no `fetch.json`);
  - `cite.quote-in-source` (network).
- **`links` rules:** `links.resolves` (network), `links.https-only` (warning row, not a fail), `links.too-many`.
- Fetched bytes live only in `<home>/run/fetch/<runId>/` and are removed with the run (`BoundedRemoval`).

- [ ] **Step 1: Write the failing tests.**
  - `SourceFetchOpTests`:
    - `privateTargetsRefusedEveryHop` (with the fake proxy: 10.0.0.1, 127.0.0.1, ::1, 169.254.169.254, a rebinding name);
    - `ipLiteralAndPortRefused`;
    - `bodyCapCuts`;
    - `noRedirectFollowedInOp`;
    - `unknownKeysRefused`.
  - `SourceFetchTests`:
    - `fiveHopsThenRedirectLoop`;
    - `outcomeTable` (404 missing → fail; 403 → fail; timeout → inconclusive; html ok; pdf via the fake reader);
    - `cacheHitSkipsFetch`;
    - `dailyCapInconclusive`;
    - `noBodyBytesOutsideRunDir` (scan the DB, the log, events, notices and digests for a sentinel string planted in the fake page);
    - `onlyKeyUrlOutcomeRecorded`.
  - `CiteTests` and `LinksTests`: one passing and one failing fixture per rule; `numbersExemptions` (years, §, Figure 3); `fetchListCapped`.
  - `MatchTests`:
    - `normalizationTable` (R13 cases);
    - `homoglyphIsNotFound`;
    - `htmlScriptStyleDropped`;
    - `minChars`;
    - `boundedInputRefusesOversize`.
- [ ] **Step 2:** FAIL. **Step 3:** K-C2 as its own commit (`feat(safety): helper op sourceFetch (K-C2)`) with a Fable-high review, queued behind any other kernel commit. Then the rest.
- [ ] **Step 4:** PASS: the new suites, the pinned-op-list tests, the unit and process tiers. `.liveTier` `LiveCite/realSources` is run by the owner later (OWN-22b).
- [ ] **Step 5: Commit** `feat(kits): links and cite with engine-side fetch; page text never leaves the run directory`.

---

### Task CONT-5: Toolchain registry, detection, owner asks and installs (security)

**Files:**
- Create:
  - `Sources/BrahmaCore/Toolchains/{ToolchainRegistry,ToolchainLocator,ToolchainInstaller,Store+Toolchains}.swift`;
  - `Sources/brahma/ToolchainCommands.swift`;
  - `Sources/BrahmaAppModel/Inbox/ToolchainCard.swift`, `Sources/BrahmaApp/Views/ToolchainCardView.swift`;
  - `Tests/BrahmaCoreTests/{ToolchainLocatorTests,ToolchainInstallTests}.swift`, `Tests/BrahmaCLITests/ToolchainCommandTests.swift`.
- Modify:
  - `Model/Ask.swift` (`AskKind.toolchain`, reserved);
  - `Store+Asks.swift:415` (`applyAskEffects`: `toolchain` → install or human task);
  - `Paths.swift` (BrahmaFoundation: `toolchainsDir`);
  - `Sources/BrahmaCore/Engine/Doctor.swift` (the `toolchains` item);
  - `Migrations+Cont.swift` (`vCONT-toolchains`: `toolchainInstall(id, version, path, binSha256, route, installedAt, verifiedAt)`);
  - `ChangeTopics.map`;
  - `docs/research/x3-0-licences.md` (each [M] row used by a pin is verified at the source and marked [V] with the date).

**Interfaces:**
- `public struct ToolchainPin: Sendable { id, version, url, sha256, size, installedSize, archive: .zip|.tarXz|.files([name: (url, sha256)]), binaries: [relative path], licenceSPDX, licenceURL, licenceSHA256, sourceURL, minVersion, versionArgv, versionRegex, homebrewFormula: String?, downloadAllowed: Bool }`.
- `ToolchainRegistry.pins` covers `pandoc`, `typst`, `hunspell` (`downloadAllowed: false`) and `hunspell-dict-en_US` (`files`).
- `ToolchainLocator.resolve(_ id:) -> Result<ResolvedToolchain, ToolchainMissing>`, where `ResolvedToolchain { id, version, bin: [String: absolute path], dir: Place, route: engine|owner }`.
- `ToolchainInstaller.install(pin:) async throws(ToolchainError)`.
- Owner ask flow as in 4.1.

- [ ] **Step 1: Write the failing tests.**
  - `ToolchainLocatorTests`:
    - `engineInstallPreferred`;
    - `homebrewFoundWhenVersionOK`;
    - `oldVersionIgnored`;
    - `worldWritableDirIgnored` (`ToolPaths` rule);
    - `probeRunsSandboxedNoNetwork`;
    - `missingIsInconclusiveAndOneAsk` (two companies, one open ask).
  - `ToolchainInstallTests` (with `FakeToolchainSource`):
    - `shaMismatchRefusedAndStagingRemoved`;
    - `oversizeDownloadCut`;
    - `zipSlipRefused`;
    - `installedReadOnly`;
    - `licenceStoredBeside`;
    - `swappedBinaryDetectedAtUse`;
    - `hunspellHasNoDownloadChoice`;
    - `askIsOwnerOnlyUnderEveryPreset`;
    - `agentCannotFileToolchainAsk`.
  - `ToolchainCommandTests`: `listDetectInstallRemove` (fake source), `refusedInsideAgentTurn`, `installNeedsOwnerShell`.
- [ ] **Step 2:** FAIL. **Step 3:** Verify every pin's URL, size and sha256 at the source (record in the commit body and in `x3-0-licences.md`). Then implement. **Step 4:** PASS (unit and process tiers).
- [ ] **Step 5: Commit** `feat(toolchains): pinned registry, owner-installed detection, owner-ask installs (nothing bundled)`.

---

### Task CONT-6: pandoc and typst; the `build` kit

**Files:**
- Create: `Sources/BrahmaCheckKit/Kits/Build.swift`, `Tests/BrahmaCheckKitTests/BuildTests.swift`, `Tests/Fixtures/kits/build/**` (a minimal `book.yaml`, `manuscript/`, `sources/references.yaml` with `quotes`, `editions/{pdf,epub,site}/defaults.yaml`, a typst template)
- Modify: `ToolchainRegistry` (pins for pandoc and typst, verified pairs), `KitCatalog.v1`

**Interfaces:**
- `build.edition` (`--edition <id>` builds one recipe into a scratch `out/`) and `build.all-editions`. Pass means exit 0 and every declared output exists and is non-empty, with no `[WARNING]` when `failOnWarnings` is set.
- The kit runs the recipe argv from `KitConfig` (the engine passes the tokenized recipes). This is the same code path as CONT-9's builder, from one `EditionArgv` helper in `BrahmaCheckKit`.
- **R12 decision point:** `BuildTests.quotesFieldAcceptedByPandoc`. If pandoc warns on `quotes`, switch to `sources/quotes.yaml` (R12 fallback), update `Cite`, and record the decision in the rulings table.

- [ ] **Step 1:** Write the failing tests:
  - `pdfViaTypstBuilds`, `epubBuilds`, `siteChunkedHtmlBuilds`, `missingOutputFails`, `networkDeniedDuringBuild` (a remote image URL fails, never fetched): all `.processTier`, skipped without pandoc/typst;
  - `quotesFieldAcceptedByPandoc`;
  - pure: `argvTokenizerRefusesMetachars`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS. **Step 5: Commit** `feat(kits): build kit with pandoc and typst (no LaTeX)`.

---

### Task CONT-7a: Size policy and the submit backstop

**Files:**
- Create: `Sources/BrahmaCore/Blobs/SizePolicy.swift`, `Tests/BrahmaCoreTests/SizePolicyTests.swift`
- Modify: `Git/GitWorkspace+HelperCommit.swift:57–80` (`verifyCommit` path), `MCP/WorkTools.swift:580–672` (refusal text in `submitForReview`)

**Interfaces:**
- `SizePolicy.limit(pack:) -> Int` (bytes; `sourcePolicy.maxFileMB`, default 25 MB).
- The backstop: after the engine's helper commit, any blob in the item's range over the limit that is not a valid `.blob` pointer refuses the submit with "`<path>` is <n> MB, over this company's <m> MB limit. Call blob_add on it before committing (CONT-7b) or remove it, then rewrite your branch." The engine never rewrites agent history. The same check runs at the engine's auto-commit before release and at worktree removal; those **refuse and notify** until CONT-7b can convert.

- [ ] **Step 1:** Failing tests: `overLimitRefused`, `pointerAllowed`, `limitFromPack`, `softwareDefaultUnchanged` (software has no `sourcePolicy`: 25 MB applies; existing fixtures under it pass).
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS. **Step 5: Commit** `feat(blobs): per-pack size policy and fail-closed submit backstop`.

> **Ruling note for the controller.** The software pack also gets a 25 MB per-file limit, which is new behaviour. `SizePolicyTests.softwareDefaultUnchanged` must show that no existing test fixture or golden-path repo trips it. If DOG-1 showed a software repo with larger files, set the software default to "off" (`nil`) and record the ruling.

---

### Task CONT-7b: Blob store (security; may move to PROD-1)

**Files:**
- Create: `Sources/BrahmaCore/Blobs/{BlobStore,BlobPointer,Store+Blobs}.swift`, `Sources/BrahmaCore/MCP/ContentTools.swift` (`blob_add`), `Tests/BrahmaCoreTests/BlobStoreTests.swift`
- Modify:
  - `Org/IndustryPack.swift:5–34` (the `content` group, one appended line);
  - `Safety/Taint.swift` (`blob_add` high risk);
  - `MCP/CompanyTools.swift` (`allSpecs`, dispatch);
  - `Preview/EngineExport.swift:18` (resolve pointers into the export);
  - `Backup` (blobs in home snapshots);
  - `Store+ResourcePurge.swift` (purge with the company);
  - `Migrations+Cont.swift` (`vCONT-blobs`: `blob(companyId, sha256, size, kind, createdAt, refCount)`).

**Interfaces:**
- `blob_add(path)` (the item's worktree only). `stageCopy` copies into `<home>/blobs/<companyId>/<sha256>` with kind sniffing and caps. The engine replaces the file with `<name>.blob` (text: `brahma-blob 1`, sha256, size, kind, original name ≤ 255 bytes, no `/` or `..`).
- `BlobPointer.parse` (strict). `BlobStore.resolve(pointer, companyId) throws -> Place` re-hashes on every read; a missing blob or a mismatch fails closed.
- PR mode pushes pointers only.

- [ ] **Step 1:** Failing tests:
  - `blobAddReplacesWithPointer`, `pointerVerifiedOnRead`, `mismatchFailsClosed`;
  - `crossCompanyPointerRefused`, `pointerNameTraversalRefused`;
  - `exportResolvesPointers`, `backupIncludesBlobs`, `purgeRemovesBlobs`;
  - `toolClassifiedHighRisk` (`TaintTests.everyToolClassified`).
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS. **Step 5: Commit** `feat(blobs): engine blob store with hash-verified pointers`.

---

### Task CONT-8: `landGate: owner`, `gatedPaths`, rubrics, the sign-off card (security)

**Files:**
- Create:
  - `Sources/BrahmaCore/Work/{SignOff,Rubric}.swift`, `Sources/BrahmaCore/Store/Store+SignOff.swift`;
  - `Sources/BrahmaAppModel/Inbox/SignOffCard.swift`, `Sources/BrahmaApp/Views/SignOffCardView.swift`;
  - `Tests/BrahmaCoreTests/{SignOffTests,RubricTests}.swift`, `Tests/BrahmaAppModelTests/SignOffCardTests.swift`.
- Modify:
  - `Model/Ask.swift` (`AskKind.signOff`, reserved);
  - `Store+Review.swift:163–181` (`approveForMerge`), `:185` (`completeIfAlreadyInMain`), `:200–265` (`review`: rubric);
  - `Store+MergeQueue.swift:155,176,241` (`notSignOffHeldSQL`);
  - `Store+Audit.swift:204–232` (`autoMergeCandidate`);
  - `Store+Asks.swift:415` (`applyAskEffects`);
  - `Store+WorkItems.swift:266` (type change refused);
  - `MCP/ReviewTools.swift:6–71` (`rubric` property);
  - `MCP/CompanyTools.swift:204–210` (`arrayProp`, `objectProp`);
  - `Work/Review.swift:72` (rubric in the digest);
  - `BrahmaAppModel/Inbox/LiveCards.swift`, `BrahmaApp/Views/InboxView.swift` (one case each);
  - `Migrations+Cont.swift` (`vCONT-rubric`: `rubricScore(itemId, round, n, pass, evidence, reviewerId)`; `workItem.signOffAskId TEXT NULL`);
  - `ChangeTopics.map`.

**Interfaces:**
- `SignOff.required(item:, type:, pack:, changedPaths:) -> Bool`.
- `Store.fileSignOff(db, item, head)` (idempotent per head; voids older cards). `signOffState(item) -> none|pending|approved|returned`.
- The `review` tool's `rubric` items are `{n: Int, pass: Bool, evidence: String}`. `Store.review` refuses `approve` unless every `n` in 1…k is present with `pass == true` and valid evidence. `request_changes` requires all criteria scored.
- The card shows:
  - the title and key;
  - the rendered deliverable (an artifact link);
  - the rubric (criterion, pass/fail, evidence as gated company text);
  - the check table (rule, file:line, outcome, URL);
  - the reviewer;
  - the round;
  - the **Approve** and **Return…** actions.

- [ ] **Step 1: Write the failing tests.**
  - `SignOffTests`:
    - `ownerGatedHeldAfterApproval`;
    - `notEnqueuedUntilApproved` (`unqueuedApprovals`/`hasMergeWork`/`claimMergeBatch` skip it);
    - `adoptDoesNotRequeueHeld`;
    - `alreadyInMainWaitsForSignOff`;
    - `autoMergeNeverForOwnerGated`;
    - `gatedPathFromOtherTypeIsHeld`;
    - `newHeadVoidsCard`;
    - `approveLands`;
    - `returnSendsBackWithNote`;
    - `presetsCannotDecide` (every autonomy preset);
    - `agentCannotFileSignOff`;
    - `rebaseRecheckKeepsSignOff`;
    - `typeChangeRefusedOnceStarted`;
    - `kitInputTagNeverAutoMerges`.
  - `RubricTests`:
    - `approveRefusedWithFail`;
    - `approveRefusedWithMissing`;
    - `evidenceBoundsAndRedaction`;
    - `requestChangesNeedsScores`;
    - `noRubricTypeUnchanged` (software `review` calls are byte-identical: an existing `ReviewTests` subset re-run);
    - `scoresStoredPerRound`.
  - `SignOffCardTests`: `showsScoresAndTable`, `noFetchedText`, `gatedTextUnderPlanG`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS: plus `ReviewTests`, `MergeQueueTests`, `Outcomes/ClientConfigWatchTests`, `DigestGoldenTests` (unchanged for software), and the unit and process tiers.
- [ ] **Step 5: Commit** `feat(review): owner sign-off land gate and scored rubrics`.

---

### Task CONT-9: Editions (security)

**Files:**
- Create:
  - `Sources/BrahmaCore/Editions/{EditionBuilder,Store+Editions}.swift`, `Sources/BrahmaCore/Org/EditionCommand.swift`;
  - `Tests/BrahmaCoreTests/EditionTests.swift`, `Tests/BrahmaCLITests/ReleaseEditionCommandTests.swift`.
- Modify:
  - `MCP/ContentTools.swift` (`build_edition`);
  - `Safety/Taint.swift`;
  - `Sources/brahma/ReleaseCommands.swift:25–28` (subcommands `Edition`, `Export` appended);
  - `Store+Release.swift` (shared numbering: `nextReleaseNumber` reads max over `release` and `edition`);
  - `BrahmaAppModel` Releases list (a kind column, preview routing);
  - `Migrations+Cont.swift` (`vCONT-editions`: `edition(id, companyId, number, editionId, commit, status, outputs JSON, toolchains JSON, signedOffMain, builtById, createdAt, finishedAt, logPath)`);
  - `ChangeTopics.map`.

**Interfaces:**
- `EditionCommand.tokenize(_:) throws -> [String]` (R19).
- `EditionBuilder.build(company:, recipe:, commit:) async -> Result<Edition, EditionError>`.
- `Store.recordEdition`.
- `build_edition(edition, commit?)`.
- `brahma release edition`.
- `brahma release export <co> R-<n> --to <dir>`.

- [ ] **Step 1:** Failing tests:
  - `tokenizerTable`, `commitMustBeOnMain`, `noNetworkDuringBuild`;
  - `outputsOutsideOutRefused`, `outputCapEnforced`;
  - `numbersSharedWithReleases`;
  - `signedOffMainFlag`;
  - `toolchainVersionsRecorded`;
  - `exportVerifiesHashAndRefusesProtectedTargets` (`~/Brahma`, a workspace, the data home, a non-empty dir);
  - `refusedInsideAgentTurn`;
  - `buildEditionRoleGated`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS. **Step 5: Commit** `feat(editions): local edition builds as R-<n> releases, export to a folder`.

---

### Task CONT-10: EPUB (kernel commit K-C3), `brahma-pdf --text/--thumbs`, PDF diff

**Files:**
- Create: `Sources/BrahmaCore/Refs/PDFTextReader.swift`, `Sources/BrahmaAppModel/Preview/PDFDiffModel.swift`, `Sources/BrahmaApp/Views/PDFDiffView.swift`, `Tests/BrahmaSafetyTests/EpubKindTests.swift`, `Tests/BrahmaCoreTests/PDFTextReaderTests.swift`, `Tests/BrahmaAppModelTests/PDFDiffModelTests.swift`
- Modify:
  - **K-C3:** `Sources/BrahmaSafety/Artifacts/ArtifactKinds.swift:62–97` (`add(.document, .zip, false, "epub")`);
  - `Refs/SecretGate.swift:108` (`archiveExts`);
  - `Sources/brahma-pdf/main.swift` (modes);
  - `Refs/SandboxedPDFReader.swift` (calls for the new modes; profile unchanged);
  - `BrahmaAppModel/Preview/FileBody.swift:41–60` (EPUB opens `previewFrom`);
  - `SourceFetcher` (PDF sources through `PDFTextReader`).

**Interfaces:**
- `brahma-pdf --text <pdf> <max bytes>` writes UTF-8 page text with `\f` page separators, after the existing lex/verify pass (an anomaly refuses, as today).
- `brahma-pdf --thumbs <pdf> <out dir> <max pages>` writes PNG thumbnails. The out dir is the reader's only writable place, which is a profile **addition reviewed with K-C3**. If the reviewer rules that it changes the C2b profile, thumbnails move to the app's Quick Look thumbnailer and only `--text` ships.
- `PDFDiffModel(before:after:)` holds a page-aligned text diff and thumbnail pairs. It is shown in the existing preview area for an item whose deliverable is a PDF (the sign-off card and review).

- [ ] **Step 1:** Failing tests:
  - `epubSniffedAsZipAndGuarded` (a bomb is refused);
  - `epubSecretScanned`;
  - `epubPreviewUsesHtmlSibling`;
  - `textModeBoundedAndPaged`;
  - `anomalousPdfRefused`;
  - `thumbsCapped`;
  - `diffPairsPages`.
- [ ] **Step 2:** FAIL. **Step 3:** K-C3 as its own commit (`feat(safety): epub as a zip-guarded document kind (K-C3)`), Fable-high review; then the rest. **Step 4:** PASS (with the process tier for `brahma-pdf`).
- [ ] **Step 5: Commit** `feat(preview): EPUB through its HTML edition; PDF text and thumbnail diff`.

---

### Task CONT-11: The content pack; UI without software assumptions

**Files:**
- Create: `Sources/BrahmaCore/Org/ContentPack.swift`, `Tests/BrahmaCoreTests/{ContentPackTests,ContentFlowTests}.swift`
- Modify:
  - `docs/packs/content.json` (to v2, R-rulings applied) and `docs/packs/README.md` (status: imported);
  - `Org/IndustryPack.swift:323` (`PackCatalog.builtin` adds `ContentPack.pack`);
  - the app rows of §2: 36–40;
  - `askLabels` display in the Inbox and the CLI `inbox` output;
  - `Store+MergeSettings.swift:116` message (pack-aware title: "only the editor-in-chief can set the main check" for content, the software text unchanged);
  - `CompanyCommands.swift` (prints `channelsSuggested` and recurring suggestions after create).

**Content of the pack (from the reviewed draft, with this plan's rulings):**

- **Roles (8):** editor-in-chief (executive; `functions.ceo` and `functions.cto`), deputy-editor (director), managing-editor (team lead), writer (member), researcher, fact-checker, copy-editor (team support), layout-designer (trigger role).
  - Model classes as in the draft.
  - Role Card v2 prompts ≤ 5000 characters, ending with `STATUS:`.
  - Playbooks ≤ 2500 characters.
  - The researcher's playbook includes the request-hosts-first rule (R30). Every role's companyTools are as in the draft. The editor-in-chief, managing editor and layout designer also get the `content` group; the writer and layout designer get `blob_add` once CONT-7b is in.
- **Item types (11):**

  | Type | Gate | Notes |
  |---|---|---|
  | `publication` | — | container |
  | `outline` | owner | `gatedPaths: ["outline.md"]`, rubric 7 |
  | `section` | review | rubric 10 |
  | `article` | review | rubric 7 |
  | `newsletter-issue` | review | recurring suggestion `weekly`, `pathsChanged ["research/inbox/"]` |
  | `course-module` | review | |
  | `research-brief` | review | auto-merge paths `research/` |
  | `fact-check` | review | |
  | `copyedit` | review | `cite` without `--unchanged-quotes`, which `cite.manuscript-quote-listed` subsumes |
  | `edition-design` | review | |
  | `final-manuscript` | owner | rubric 10 |

- **Pack fields:**
  - `kitDefaults` as in the draft, with `cite.fetchVia` and `onlyPassFailAndUrlReachPrompts` removed (engine facts, not settings);
  - `editions` `pdf`, `epub` (+ HTML preview), `site`, `newsletter-html`;
  - `toolchains` pandoc, typst, hunspell, hunspell-dict-en_US (ids only);
  - `access.webRead` researcher, fact-checker, writer; `access.webReadHosts`: en.wikipedia.org, doi.org, arxiv.org, www.ncbi.nlm.nih.gov, pubmed.ncbi.nlm.nih.gov, scholar.archive.org, www.jstor.org, data.worldbank.org, www.census.gov, www.bls.gov, ourworldindata.org, www.who.int, www.oecd.org, eur-lex.europa.eu, www.gutenberg.org, archive.org, web.archive.org, www.nature.com, www.science.org, journals.plos.org;
  - `mainCheck` R23;
  - `askLabels` R25;
  - `itemFunctions` R24;
  - `sourcePolicy` as in the draft;
  - `channelsSuggested` as in the draft;
  - handbook: 8 sections;
  - `reservedCategories ["rights"]`.

- [ ] **Step 1: Write the failing tests.**
  - `ContentPackTests`:
    - `validatesAsV2`;
    - `jsonEqualsSwiftPack` (`docs/packs/content.json` decodes equal to `ContentPack.pack`);
    - `everyPromptEndsWithStatus`;
    - `functionsResolveToEIC`;
    - `ownerGatesExactlyOutlineAndFinal`;
    - `autoMergeOnlyResearchNotes`;
    - `orgAt5_8_12_25Agents` (counts recorded);
    - `editionCommandsTokenize`.
  - `ContentFlowTests` (`ScriptedTurnRunner`, fake toolchains and a fake fetcher):
    - brief → outline (held, signed off) → research brief (auto-merged) → two sections (kits green, reviewed with rubric) → fact-check → copyedit → final manuscript (held, signed off) → `build_edition pdf` and `epub` → `release export`;
    - asserts no page text anywhere, and zero software item types used.
  - App: `ItemEditorTypesFromPack`, `HireSuggestionsFromPack`, `CompanyFormPackPicker`, `askLabelsShown`, `softwareLabelsUnchanged`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS, plus `ScreenInventoryTests` (additions only) and the unit and process tiers.
- [ ] **Step 5: Commit** `feat(packs): the content pack (v2), Inbox labels and pack-driven forms`.

---

### Task CONT-12: Recurring items that cost 0 turns when idle

**Files:**
- Create: `Sources/BrahmaCore/Timers/Recurring.swift`, `Sources/BrahmaCore/Store/Store+Recurring.swift`, `Sources/brahma/RecurringCommands.swift`, `Tests/BrahmaCoreTests/RecurringTests.swift`, `Tests/BrahmaCLITests/RecurringCommandTests.swift`
- Modify:
  - `Timers/EngineTimer.swift:89–94` (`TimerAction.recurringItem(scheduleId:)`; if CONT-0 finds the action column closed, use the job name `recurring.<id>` instead and record which);
  - `Orchestrator+Timers.swift:10–30`;
  - `Migrations+Cont.swift` (`vCONT-recurring`: `recurringSchedule(id, companyId, itemType, every, atTime, preCheck JSON, lastMainSha, lastFiledItemId, lastRunAt, paused, createdAt)`);
  - `ChangeTopics.map`.

**Interfaces:**
- `Recurring.fire(schedule:, now:) throws -> RecurringOutcome { filed(itemKey) | skipped(reason) }`.
- The pre-check uses `SafeGit` on the engine's own repository object.
- `brahma recurring <co> list|add <type> --every <spec> [--at <when>]|pause|resume|rm <id>` (owner shell; `add` refuses a type without `recurring` in its pack unless `--force`, which still validates `every`).

- [ ] **Step 1:** Failing tests:
  - `idleSevenDaysZeroTurns` (fake clock and `ScriptedTurnRunner`: 7 weekly or daily fires with no `research/inbox/` change produce no turn row and no item; spec §10 row 1 (4));
  - `changeFilesOneItem`;
  - `openItemBlocksNext`;
  - `pausedNoFire`;
  - `tenSchedulesMax`;
  - `onlyOwnerCreates`;
  - `slugIsDated`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS. **Step 5: Commit** `feat(work): recurring items with a plain-code pre-check (0 turns when idle)`.

---

### Task CONT-13: Software pack `family`; whole-plan golden; red team; docs; final review

**Files:**
- Create: `docs/runtimes/content.md` (owner doc: what the content pack does, toolchains and asks, citations, sign-off, editions, recurring, limits), `.superpowers/sdd/planCONT/redteam.md`
- Modify: `Org/SoftwarePack.swift:481` (`family: .software`), `README.md` (one "Content companies" section), this plan's acceptance table with final test ids

- [ ] **Step 1:** Re-run `SoftwareGoldenTests` (recorded at CONT-1, before any change) on the finished branch, plus `DigestGoldenTests`, `OrgGeneratorTests` and `PackTests`. Expected: identical. `version` is still 6.
- [ ] **Step 2: Red team (Opus, high), with Fable-high review of the findings.** Work through §11's list and record each attempt and its result. Every finding is fixed here with a test, or ruled on by the controller.
- [ ] **Step 3: Full verification:**
  - `swift build` (all targets, release too, plus `swift build --target BrahmaCheckKit` for portability);
  - `scripts/test.sh all --report` (under the full-suite lock);
  - `scripts/golden-path.sh` (added by POL);
  - `scripts/make-app.sh debug && scripts/smoke-app.sh` (`brahma-check` is present in `Contents/Helpers/`);
  - `redteam-outcomes.sh`;
  - owner-shell `brahma doctor` against a throwaway home.
- [ ] **Step 4: Final review (Fable high)** of the branch against spec §8.3, decisions 7 and 19, Q7, Q8 and this plan's Review Focus.
- [ ] **Step 5: Commit** `docs: content pack owner doc; CONT red-team record`. Then squash-merge per §6 of the consolidated plan, with a backup bundle first.

---

## 11. Red-team list (CONT-13 Step 2; each item has a test or a ruling)

1. **Pack file attacks:**
   - a v2 typo (`landgate`), a v1 file with v2 keys, a `_draft` left in;
   - a pack in `<home>/packs` naming a toolchain URL, an edition command with `;`, `$(…)` or backticks, a `previewFrom` cycle, or a 10 MB pack;
   - an agent trying to write `<home>/packs` (the engine home is unreadable and unwritable from turns).
2. **Kit floor:**
   - `checkSpec.command = "true"`;
   - forged `result.json`/`fetch.json` from the agent command;
   - `kitParams` loosened after start; a type changed to a non-kit type;
   - kit inputs (`style/banned.txt`) emptied (the `kit-input` tag, never auto-merged, shown to the reviewer);
   - a manuscript designed to crash or hang `brahma-check` (deep nesting, a 50 MB line, ReDoS house rules).
3. **SSRF and fetch:**
   - private and loopback targets, DNS rebinding;
   - a redirect to `localhost`, `file:` or `http:`;
   - `https://user@host`, IPv6 literals, decimal IPs, IDN homographs of allow-listed hosts;
   - a 5 GB body, slowloris, a redirect loop;
   - 10 000 URLs; the daily cap per company.
4. **Taint:** a sentinel string on a fetched page must not appear in any DB row, log, notice, event, digest, card or prompt. Prompt-injection text in a source title or URL is shown only as gated company text inside typed untrusted blocks.
5. **Quote integrity:** a quote of 19 characters; a homoglyph quote; a quote spliced across two paragraphs; whitespace tricks; a quote present only in a `<script>`; a PDF source whose text layer differs from its rendering (limitation: documented in `content.md`).
6. **Owner gate:**
   - auto-merge;
   - `completeIfAlreadyInMain`;
   - `adoptUnqueuedApprovals`;
   - a `section` item editing `outline.md`;
   - an old card approved after a new head;
   - a preset or agent deciding `signOff`;
   - an agent filing `signOff` or `toolchain` asks;
   - a rubric approve with a failing criterion;
   - evidence carrying a secret (redacted).
7. **Toolchains:**
   - a sha mismatch, a truncated download, zip-slip in the archive, symlinks in the archive;
   - a binary swapped after install;
   - a Homebrew directory made group-writable by a non-admin group;
   - a fake `pandoc` earlier on PATH in a workspace directory (refused by `ToolPaths` forbidden roots);
   - a version-probe binary that hangs or forks.
8. **pandoc and typst as attack surface:**
   - Lua filters or `--extract-media=../` in `defaults.yaml`;
   - typst `read("/etc/passwd")` or `image("../../")`;
   - remote images;
   - an EPUB zip bomb produced by a crafted input;
   - outputs written outside `out/`;
   - a 30-minute build (timeout).
9. **Blobs:** a pointer to another company's sha, a forged pointer, `../` names, a blob changed on disk after `blob_add`, a missing blob at export, a pushed blob in PR mode.
10. **Editions and export:** a commit not on `main`; export to `~/Brahma`, a workspace, the data home, a symlinked directory, or a non-empty directory; a hash mismatch at export.
11. **Recurring:** an agent creating schedules; floods; a pre-check on a huge diff (bounded `SafeGit` name-only diff); a schedule surviving company deletion.
12. **Functions refactor:** a pack whose `functions.cto` names a non-executive IC (allowed; it then holds `set_main_check` power, shown in `brahma pack show`); the software goldens.
13. **Web-read preset:** `webReadHosts` with a wildcard, a public-suffix host or a forbidden host; a tainted researcher's ask (waits for the owner).
14. **Lane interplay:** after the CHAN merge, a CHAN channel tool is never in the `content` group, and DLP covers edition files sent through a channel (a CHAN test; recorded here as a cross-lane check).

## 12. Owner actions

| # | Step | Needed by | When |
|---|---|---|---|
| OWN-21 | Review `docs/packs/content.json` and the X3-0 licence report. **Delegated on 2026-12-17; this plan's rulings stand in for it.** The owner may still read `content.md` and the pack at CONT-11. | CONT-0 | done by delegation |
| OWN-22 | Approve the toolchain asks the first time a kit needs them: typst and pandoc (download or Homebrew), `brew install hunspell`, the en_US dictionary download. **Allow, never Always Allow**, on any signing prompt. | CONT-5/6 live, DOG-2 | Phase 8 |
| OWN-22b | Run `BRAHMA_LIVE=1 scripts/test.sh live --filter LiveCite` once against the owner-approved real-source list (`Tests/Fixtures/kits/cite/live-sources.yaml`). | CONT-4 acceptance | Phase 8 |
| OWN-23 | DOG-2: run the content company; sign off the outline and the final manuscript; export the PDF and EPUB editions. | DOG-2 | Phase 9 |

## 13. Risks

| Risk | Likelihood / impact | Mitigation |
|---|---|---|
| The estimate runs over (this plan says ~23 days against the consolidated 12–15) | High / M | Sub-lanes (CONT-3 ∥ CONT-5, CONT-7 ∥ CONT-8); CONT-7b may move to PROD-1; ledger the delta now |
| CHAN conflicts in shared files | M / M | §5 table: new files, append-only lines, regenerated goldens, merge protocol |
| The kernel-commit queue stalls CONT behind VM/CHAN kernel work | M / M | Three small kernel commits, written first in their tasks so the review starts early |
| PDF sources: text layers that do not match their rendering, or extraction refused | M / M | `forbidden`/`unsupported` messages tell the agent to cite an HTML or open copy; DOG-2 measures the quote match rate |
| Paywalls, JS-rendered pages, bot walls (403) | High / L | Fails closed with a clear message; the researcher playbook prefers stable open sources; `webReadHosts` list |
| Flaky networks make items inconclusive repeatedly | M / M | 24 h cache, retries in the existing inconclusive path, `unreachable` never fails; doctor shows the fetch error rate |
| pandoc's typst writer looks poor, or a version pair breaks | M / L | Pinned pandoc+typst pair tested in CONT-6; the template lives in `editions/pdf/` (company-editable) |
| `quotes` in CSL YAML upsets pandoc | L / L | R12 fallback decided by a CONT-6 test |
| Owner sign-off latency stalls the pipeline | M (by design) / M | Only two gates (Q7); Inbox notification; later sections proceed on outline sign-off |
| Agents cannot run kits inside the VM, so they need more submit cycles | M / M | Kits are fast; F-CONT-1 (Linux `brahma-check` in the image) if DOG-2 shows more than 2 returns per item |
| Owner-ask volume for research hosts | M / M | R30 (request hosts before reading), `webReadHosts`; DOG-2 counts asks |
| The 25 MB size policy changes software behaviour | L / M | CONT-7a ruling note: proven by tests, or switched off for software |
| Hunspell needs Homebrew (owner step) | L / L | Spell is inconclusive until installed; one human task; other kits unaffected |
| DOG-1 changes review or merge paths | L / H | CONT-0 stop rule (iii) |

## 14. Acceptance (spec §10 rows and decision 19)

| Criterion | Proven by |
|---|---|
| A recurring item with nothing to do costs 0 turns over 7 days (row 1 (4)) | `RecurringTests.idleSevenDaysZeroTurns` |
| Every kit rule has a passing and a failing fixture | CONT-3, CONT-4, CONT-6 fixture suites (`KitCatalog.v1` rule list ⊆ fixtures: `KitFixtureCoverageTests`) |
| Only pass/fail and the URL reach prompts | `SourceFetchTests.noBodyBytesOutsideRunDir`, `SignOffCardTests.noFetchedText` |
| Owner sign-off on the outline and the final manuscript; nothing owner-gated lands otherwise | `SignOffTests.*`, `ContentFlowTests` |
| A `pdf` and an `epub` edition from `main`, recorded and exportable | `EditionTests`, `ContentFlowTests`; DOG-2 |
| A missing toolchain fails closed and asks once | `ToolchainLocatorTests.missingIsInconclusiveAndOneAsk` |
| The software pack is unchanged | `SoftwareGoldenTests`, unchanged `DigestGoldenTests` |
| Nothing bundled or re-hosted | `make-app.sh` bundle listing test (`BundleContentsTests.noThirdPartyToolchains`) |
| `measure` shows the non-code acceptance metric | CONT-11 adds `measure` rows: kit pass rate, returns per item, sign-off latency, fetch outcomes (counts only) |

## 15. Self-review notes

- **Outline coverage (X3a tasks 0–13):**

  | Outline | Here |
  |---|---|
  | 0 | CONT-0 |
  | 1 | CONT-1 (pinning and the upgrade diff deferred to GEN, R26) |
  | 2 | CONT-2 |
  | 3 | CONT-3 |
  | 4 | CONT-4 (matching moved from the helper to a sandboxed matcher, R10) |
  | 5 | CONT-5 |
  | 6 | CONT-6 |
  | 7 | CONT-7a/7b |
  | 8 | CONT-8 |
  | 9 | CONT-9 |
  | 10 | CONT-10 (EPUB as a document extension, R20) |
  | 11 | CONT-11 |
  | 12 | CONT-12 |
  | 13 | CONT-13 (+ red team, docs, final review) |

- **Q7 coverage:**
  - `functions` (R3, CONT-1);
  - `access.webRead` (R4, CONT-1);
  - `kitDefaults` (R5, CONT-2);
  - `recurring` (R18, CONT-12);
  - call sites replaced (§2 rows 1–15);
  - owner gates (R27);
  - citations (R12);
  - reading level (R28);
  - auto-merge paths (R28).
- **Q8 coverage:** nothing bundled (R14, R15, the acceptance bundle test); typst (CONT-6); Hunspell via Homebrew (R15); ffmpeg, OpenSCAD and STEP are PROD (not here); unverified rows are verified before pinning (CONT-5 Step 3).
- **Controller calls beyond the outline:**
  - strict v2 decoding;
  - the kit floor and its ordering;
  - `kitParams`;
  - `access.webReadHosts`;
  - `mainCheck`;
  - `itemFunctions`;
  - `askLabels`;
  - `gatedPaths`;
  - refusing approve on a failing rubric;
  - a separate `edition` table with shared numbering;
  - argv-only edition recipes;
  - the sandboxed matcher;
  - `sourceFetch` as a new op;
  - timers for recurring;
  - the blob store split;
  - three kernel commits.
- **Type consistency:**
  - `CheckKitSpec` (CONT-1) is composed by `KitFloor` (CONT-2) into `KitConfig` (BrahmaCheckKit), which `brahma-check run` reads.
  - `FetchList` (CONT-2) is filled by `links`/`cite` (CONT-4) and consumed by `SourceFetcher` (CONT-4).
  - `ToolchainRef` (CONT-1) is resolved by `ToolchainLocator` (CONT-5) into `KitConfig.toolchains` and `EditionBuilder` reads.
  - `EditionRecipe` (CONT-1) is tokenized by `EditionCommand` (CONT-9) and also used by the `build` kit (CONT-6) through `EditionArgv`.
  - `LandGate`/`gatedPaths`/`rubric` (CONT-1) are enforced in CONT-8.
  - `RecurringSpec` (CONT-1) is enabled in CONT-12.
  - `AskKind.toolchain` (CONT-5) and `.signOff` (CONT-8) are reserved.
