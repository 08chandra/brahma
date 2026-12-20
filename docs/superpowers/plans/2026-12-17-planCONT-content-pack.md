# Plan CONT — the content pack and pack schema v2 (spec X3a) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **Execution:** subagent-driven, as **lane B beside CHAN** (consolidated plan §3.2, §10 Q3; the code-lane cap is 4 since the controller's 2026-12-17 ruling, recorded as consolidated §10.2 as amended and in the ledger), on branch `cont` cut from `main` after GATE-3 and DOG-1. Each task works in a worktree under `~/brahma-wt/cont-<n>` and rebases onto `main` when another lane merges. **Kernel edits stay strictly serialized** (controller ruling, 2026-12-17, for both CONT and CHAN): four kernel commits are queued across the two lanes, K-C1, K-C2 and K-C3 here and CHAN-6a's `EgressProxy(channelEndpoints:)`. **At most one is in flight across all lanes.** Each reviewed kernel commit lands on `main` **alone, right after its review**, ahead of its lane's squash, and every lane rebases onto it. **No CONT sub-lane runs during a kernel window** (any lane's kernel commit, from its first edit until it is on `main`). CHAN-10b's second implementer is barred during a kernel window too. **Models** (consolidated §6, amended by the owner on 2026-12-17): Opus implements and an independent Opus reviews every task. **Fable at high effort** reviews K-C1, K-C2 and K-C3, the security-flagged tasks (CONT-2, CONT-4, CONT-8, CONT-9) and the final branch review. Never Sonnet or Haiku.
>
> **Revision.** Rev 1 was `cd67de7b`. Rev 2 (`51bc649d`) folded in the Fable review of rev 1, which returned READY WITH EDITS (B1–B4, H1–H6, M1–M8, the lows) and the controller's cuts. **Rev 2.1 (this file)** folds in the Fable fix-check of rev 2:
> - the six ruling gaps F1–F6;
> - the should-fixes: deny-default reads, auto-merge stated off, the VM-image exception (R36), parked host asks, the re-sizing;
> - the kernel-merge ruling.
>
> The same commit edits the CHAN plan for the cross-lane points. The plan is CONT-0's deliverable, written on 2026-12-17 before DOG-1 under the owner's delegation ("do what is best"; "you don't need to ask me for permission to make design changes"). It is **revisited after DOG-1** (ledger 2026-12-17, controller ruling 4): Task CONT-0 records the drift and the DOG-1 findings before CONT-1 starts.

**Goal:** Brahma runs a governed **content company** end to end, from a brief to a cited 15–25-page research report.
- **Roles:** an editor-in-chief, writers, researchers, a fact-checker, a copy editor and a layout designer.
- **Checks:** plain-code kits (words, style, structure, spelling, links, citations, build). Pages are fetched only from hosts the owner approved, and fetched page text never reaches a prompt.
- **Owner gates:** the owner signs off the outline and the final manuscript. The sign-off is fail-closed.
- **Editions:** PDF and EPUB are built locally and reproducibly from `main`. An edition is marked `draft` unless its inputs equal what the owner signed off.
- **Toolchains:** nothing is bundled or re-hosted. Nothing is downloaded except:
  - two dictionary files;
  - inside the locally built VM image, pinned upstream pandoc and typst (R36).
- **Software pack:** it behaves exactly as today, proven by golden tests.

**Architecture:**
- **Pack schema v2 is additive and strict.**
  - A `schema` number is added. A file without it (or with `1`) decodes exactly as today. If such a file carries v2 keys, it gets a warning, not a refusal, and those keys are ignored.
  - A `schema: 2` file decodes strictly. Unknown or duplicate keys anywhere are errors that name the path, with "this file may need a newer Brahma".
  - One bad pack file never drops the others: errors are isolated per file and reported by `doctor` and `brahma pack validate`.
  - A later lane that adds pack fields bumps `schema`.
- **Engine functions replace software role names.**
  - Twelve call sites use `rolesCovering("ceo"/"cto")`. OrgGenerator has its own `covering("cto")`. `AccessPresets.engineeringRoles` is a third software assumption.
  - All of them go through `IndustryPack.roles(for:)`. It reads `functions` when the pack declares them, and today's `rolesCovering` otherwise.
  - The software pack declares nothing new, so its behaviour is byte-identical (CONT-1 goldens).
- **The kit floor is the engine's, on every path.** For an item type with `checkKit`, the engine composes the kit run from the pack, the item's validated `kitParams` and kit inputs read from `main`. It runs on every verification of the item:
  - submit, including items with no `checkSpec`;
  - the rebased re-check;
  - the merge-queue check.

  It runs as argv, with no shell, under new kernel purposes `kit`/`citeMatch`/`edition` that have no network and no agent commands. Results come back through an engine-only directory, never the writable tree. The kit config's hash, which covers tool ids and versions but not paths, is stored on the run and the item. A change to it re-verifies the item at the same round: never tamper, never charged to the item (R8). The agent's own check command, if any, runs afterwards under `.check`, unchanged.
- **`BrahmaCheckKit` is pure.** It parses and judges text and never starts a process. The engine orchestrates every tool run: `hunspell`, `pandoc` (with `typst`) and `brahma-pdf`. Each runs as a separate sandboxed process, and its output is handed back to the kit.
- **Network kits fetch only from approved hosts.**
  - `links` and `cite` emit a fetch list.
  - The engine fetches only hosts on the company's **owner-approved source-host list**, or covered by an owner-approved exact-host grant at company or role scope. Every other host gets `hostNotApproved`, goes into **one batched owner ask per run**, and the run is parked until the owner answers.
  - Fetching uses a new helper op `sourceFetch`: https on 443 only, through the egress proxy, with no redirects inside the op.
  - The engine follows up to 5 hops. Each hop's host must pass the same check. Of a redirect, only the hop's host is ever shown, and only in the host ask.
  - PDF bodies go through `brahma-pdf --text`. Quotes are matched by `brahma-check match` under `citeMatch`, with no network and no workspace read.
  - Only pass/fail, the original URL and the citation key reach any record or prompt.
- **Toolchains are the owner's.** pandoc, typst and Hunspell are detected in safe PATH directories (Homebrew included) and version-checked. When one is missing, the engine posts an **owner-level notice** (not a company ask) with the exact `brew install` line, and the check is **inconclusive**, never passed. The engine downloads only the en_US dictionary: two pinned, sha256-checked files plus their licence README, by an owner-shell command.
- **The owner sign-off is fail-closed at a single choke point.**
  - `enqueueApproved` (`Store+MergeQueue.swift:117`) refuses to queue an item whose persisted `signOffRequired` is true unless `signOffApproval` matches the item's current review round and its own change (`changeId`, a patch-id against the merge base). A rebase that leaves the change intact keeps the approval; one that alters it files a fresh ask.
  - The `signOff` ask is filed in `approveForMerge`. `completeIfAlreadyInMain` and auto-merge obey the same rule. PR mode hands off only through the queue, so no PR is opened before sign-off.
  - Gated paths are matched case-folded and NFC, with rename detection off and both sides of a change counted. When paths cannot be read, the item is held.
- **Editions are local releases.**
  - Recipes are argv with a flag allow-list. The engine sanitizes the pandoc defaults file and adds the absolute typst path itself.
  - Editions run under the `edition` purpose with no network. Each becomes `R-<n>` of kind `edition`, in its own table that shares the release numbering.
  - An edition is `draft` unless the tree of its input paths equals the tree of the same paths at the `main` commit where the signed-off final manuscript landed.
  - `brahma release export` copies an edition out. Anything that leaves Brahma is a CHAN channel action.

**Tech Stack:** Swift 6 (manifest `swift-tools-version: 6.0`, `.macOS(.v14)`), SwiftPM, GRDB 7, Swift Testing; owner-installed pandoc 3.x with typst as its PDF engine (no LaTeX); owner-installed Hunspell 1.7 with the SCOWL en_US dictionary (LibreOffice `dictionaries` repository, pinned commit); PDFKit only inside `brahma-pdf`.

**Spec:** `docs/superpowers/specs/2026-11-21-any-product-and-hedges-design.md` §8.3, decisions 7, 8 and 19, §10 row 1 (4) (it moves with CONT-12, see the cuts) and rows 10/11 (EPUB). Outline: `docs/superpowers/plans/2026-11-21-planX-outlines.md` "X3" (X3a tasks 0–13). Consolidated plan: `docs/superpowers/plans/2026-12-15-consolidated-plan.md` Phase 8, §3.1, §3.2, §5, §10 Q3, §10.1 Q7 and Q8.

**Inputs read:**
- `docs/packs/README.md` and `docs/packs/content.json` (PRE-8);
- `docs/research/x3-0-licences.md` (PRE-7);
- the X4 VM plan (format model);
- the CHAN plan, rev 2.1 at `9c922b2b` on `origin/main` (`docs/superpowers/plans/2026-12-17-planCHAN-approved-channels.md`; this commit also edits it, §5);
- the code on `main` at `a9c44d0c` (tree `93e59665` plus docs);
- `planR` at `d0a443a3` for the post-SVC layout.

**Builds on (merged first):**
- **SVC (light split).** After it:
  - `Sources/BrahmaCore/Model/*` lives in `Sources/BrahmaModel/` (`Ask.swift`, `WorkItem.swift`, `Company.swift`, `Gateway/ModelClass.swift`);
  - `Paths.swift` lives in `Sources/BrahmaFoundation/`;
  - `Org/IndustryPack.swift`, `SoftwarePack.swift` and `RoleCards.swift` **stay** in `Sources/BrahmaCore/Org/`;
  - `ModuleGraphTests` (`Fixtures/module-graph.json`), `PublicSurfaceTests` (`Fixtures/public-surface.txt`) and `MovedPaths` exist;
  - `Migrations` is a `package enum` with `newest`;
  - `TaskRegistry` holds the engine's slots, and CONT adds none.
- **VM, TOOLS, PROF.** Turns run in the Linux VM by default. Checks still run on the host under Seatbelt, which CONT relies on; CONT-0 confirms it.
- **POL.** `ChangeTopics.map`/`everyTableMapped`, the CLI freeze (`cli-tree.tsv`) and `scripts/golden-path.sh`.
- **LEAK, HARD, GATE, DOG-1.**
- **X1** (`ModelClass`).
- **S** (helper ops through the factory, `HelperStrict`, typed prompts, `SafeGit`, `Place`).

Line numbers are `main`'s at `a9c44d0c`; after SVC, `MovedPaths` maps them. **CONT-0 re-records every cited line.**

---

## 1. Controller rulings (CONT-0 rev 2, 2026-12-17)

The owner delegated design. Each row is the default the lane starts from; a task review may revisit a row only with a written reason recorded here and in the ledger.

| # | Point | Ruling | Why |
|---|---|---|---|
| R1 | Schema versioning (H3) | **`schema` key** (Int; absent = 1; allowed values 1 and 2).<br>**v1 path:** today's lenient decode, unchanged. If a v1 file carries any v2-only key (`PackSchema.v2OnlyKeys`), the pack still loads, the keys are **ignored**, and a **warning** appears in `doctor` and in `brahma pack validate`.<br>**v2 path:** strict at every level. An unknown key (`itemTypes[2].landgate`), a **duplicate JSON key** (a pre-scan, because `JSONDecoder` keeps the last one silently) or an unknown enum value is an error naming the path, followed by "this file may need a newer Brahma".<br>**Per-file isolation:** `PackCatalog.load` (`IndustryPack.swift:330–354`) collects errors per file and skips only the bad one. Today the first bad file throws, and `Store.loadOrBuiltin` (`Store+Org.swift:24`) then drops *every* file pack. Errors surface through `doctor` (a `packs` item) and `brahma pack validate`.<br>**Later fields:** any lane that adds pack fields after CONT bumps `schema`. | Refusing a v1 file would break packs that load today. Strict v2 stops a typo from silently removing a gate. Per-file isolation fixes an existing fail-wide. |
| R2 | Model classes | `RoleTemplate` stores `modelClasses: [String: ModelClass]`. v2 declares classes (`deep`/`standard`/`fast`). Legacy `opus`/`sonnet`/`haiku` decode in both schemas; in v2 they also give a warning. `models: [String: String]` becomes computed and returns the Claude family name (`ModelClass.claudeFamily`). `ModePolicy` (`Orchestrator+Modes.swift:22`; `Work/ModePolicy.swift:415,473`) and `RoleCards.render` (`RoleCards.swift:18`) therefore see today's strings. | Gives the spec its classes with no behaviour change. |
| R3 | `functions` | Accepted (Q7). Keys are `ceo` and `cto` only. `PackFunction` is `CodingKeyRepresentable`, so the dictionary encodes as a JSON object. `IndustryPack.roles(for:)` returns `functions[f] ?? rolesCovering(f.rawValue)`.<br>**ceo** = head of company: escalation, succession, the CEO map tier, approver de-duplication.<br>**cto** = head of production quality: `set_main_check`, last-resort reviewer and auditor, release-rescind notices, `#architecture`, the repo-import assignee, OrgGenerator's lead executive.<br>A schema-2 pack must resolve both. | Two functions cover every call site the inventory found. The vocabulary matches `actingRole == "ceo"` and `covers`. |
| R4 | Web read and source hosts (B1, H4) | **One field.** The pack's `access.sourceHosts` is a list of **suggested** exact hosts (≤ 100, no wildcard, `DomainMatcher.isValidPattern`, not `SandboxDomains.isForbidden`). The company's **owner-approved** list is a new column, `company.sourceHosts`. The owner sets it with `brahma sources <co> list\|add <host…>\|add --suggested\|rm <host>`, or by approving a batched `sourceHosts` ask.<br>**`access.webRead`** names the roles the `readonly-web-engineers` preset serves. Absent, it falls back to `engineeringRoles.flatMap(rolesCovering)`. For packs that declare `access`, the preset approves hosts in the **approved** `sourceHosts`; for software it keeps `docsHosts`, unchanged.<br>**Content:** `webRead = [researcher, fact-checker]`. `writer` is dropped: writers work from research briefs.<br>Taint rules are unchanged. The preset raw value `readonly-web-engineers` stays (it is stored in the DB); a pack-aware label is POL/GEN work. | One owner-controlled list drives both agent web reads and engine fetches. Exact hosts bound exfiltration. |
| R5 | Fetch rules (B1, M4; fix-check F3, F4) | **Which hosts count:** `sourceFetch` fetches a host only if it is in `company.sourceHosts`, or is covered by an **owner-approved exact-host** web grant: `GrantKind.webDomain`, `approvedBy == "owner"`, scope `company` or `role`, not revoked or expired, a value with no wildcard. **These do not count:** preset-approved grants (`approvedBy "preset:…"`), wildcard patterns, grants scoped to an agent, an item or `once`, and the pack's suggested hosts until the owner approves them.<br>**Unapproved hosts:** each one gets outcome `hostNotApproved`, and the run is **parked**: it waits without spending the inconclusive retry budget. Each run files **one** batched reserved `sourceHosts` ask that lists those hosts (≤ 50). It merges into an open one, if any. Approving adds every listed host and resumes the network phase. Declining makes those URLs **fail** with "the owner declined <host>". An ask that expires unanswered makes the run inconclusive once, under the existing semantics.<br>**Redirects:** the op never follows them (`--max-redirs 0`). The engine follows ≤ 5 hops, and every hop's host must pass the same check. `Location` is parsed with bounds: ≤ 2000 bytes, relative refs resolved against the current URL, https only, port 443 only, no userinfo, `isSiteHost` true. **A hop's host is the only part of a redirect that is ever recorded or shown**, and only in the `sourceHosts` ask. There it is validated by `isSiteHost`, rendered as gated text, and labelled "reached by a redirect from <original host>". The path, query and fragment of a redirect target are never recorded, shown or logged, and outcomes name only the original URL.<br>Body ≤ 5 MiB, enforced by curl `--max-filesize` **and** by the helper's FSIZE limit. **No fetch cache** (controller cut). | This is the review's B1. No host is fetched unless the owner approved it exactly. No redirect launders a host, and the owner sees which host a redirect needs without seeing where it pointed. |
| R6 | Kit config and kit inputs (H5; fix-check F6) | `kitDefaults`, each rule's `args`, the item's `kitParams` and the toolchain paths are merged by the engine into a config file in the **engine-only** kit directory (`<home>/run/kit/<runId>/config.json`). It is passed by path and never put in the environment or the export.<br>**Kit-input files** (`style/house-style.yaml`, `style/banned.txt`, `style/words.txt`) are read **from `main`'s tree** (copied read-only into the kit directory), not from the item.<br>**The style item:** the only exception is an item of the pack's designated `styleItemType` (content: `style-guide`). Its own files are used, and it **may change nothing but the kit-input paths**: a submit whose range touches any other path is refused, with the paths named.<br>**No style files on `main` yet:** each missing kit-input file counts as empty (no banned phrases, no extra words) and `kitDefaults` still apply. The table shows one info row, "no house style on main yet", which is not a failure. The first `style-guide` item creates the files.<br>Any other item that changes a kit-input path gets the review flag `kit-input` and is never auto-merged. | A writer cannot loosen its own checks by editing `banned.txt`, and a style item cannot carry manuscript changes past them. |
| R7 | `checkKit` vs `checkTemplate` | `checkKit` is canonical. A v2 item type that has both is refused. The draft's `checkTemplate` strings are deleted on import. | One source of truth, no shell templates. |
| R8 | Kit floor on every path (B3; fix-check F5) | For a type with `checkKit`, **every** verification run of the item includes the floor:<br>- submit (`Store+Verification.swift:191–255`): a kit type **always** gets a run, even with no `checkSpec`; today such an item is verified at once (:239–240);<br>- the merge re-check after a rebase (`.merge`);<br>- the merge-queue candidate check (`CheckKind.mergeQueue`).<br>**Config hash:** `kitConfigHash` covers the composed rules and args, the item's `kitParams`, the sha256 of each kit-input file, and each toolchain's **id and version**. It never covers absolute paths, so moving Homebrew changes nothing. It is stored on the run and on the item, separate from the agent check's snapshot.<br>**When the hash changes** (a pack update, a landed style guide, a toolchain upgrade), the engine re-verifies the item **at the same review round**:<br>- it is **not** tamper; `snapshotTamper` stays for agent-side spec changes;<br>- it is never charged to the item;<br>- it does not reset review.<br>A failing re-run returns the item to its holder with the rule table, outside the retry limits. A sign-off stays valid when the item's own change (R17) is unchanged and the re-run passes.<br>`requiresCheck` is satisfied by the floor (`Store+Leases.swift:132–148`, `Store+WorkItems.swift:286`). | Without the floor on every path, a rebase or queue check would land unchecked bytes. A pack or toolchain change must not punish items or the owner's sign-offs. |
| R9 | `kitParams` (M5, H5) | `WorkItem.kitParams` is JSON. Allowed keys are the pack's placeholders only:<br>- `slug` matches `^[a-z0-9][a-z0-9-]{0,63}$`. When absent at creation, the engine derives it from the title (ASCII-folded, lowercased, non-alphanumerics → `-`, trimmed, ≤ 64). An open item of the same type with the same slug is refused.<br>- `minWords`/`maxWords` are integers in 1…200000 with min ≤ max.<br>Params are **frozen once the item is `everStarted`**. Params set by an implementer (assignee, lease holder or submitter, per `autoMergeProvenanceHolds`' definition) give the item the review flag `kit-params-self-set` and rule out auto-merge. | Typed, frozen, provenance-checked; never shell-quoted. |
| R10 | Kernel purposes (B2) | **K-C1** adds three purposes with their own `PurposePlaces`. All three have **network `.none` hard-coded**, `runsAgentCommands == false`, and **deny-default reads** (`SandboxConfinement`, as `.pdfReader` and the helper use). Readable are only their own places, the tools, the system runtime listed by the CONT-0 spike (`/System`, `/usr/lib`, the dyld cache, `/Library/Fonts`), and an engine-owned cache place for fonts and packages. So typst `read("/etc/…")`, absolute image paths and anything under the user home are refused by the kernel, not only by argv rules.<br>- **`kit(checkout: Place /* read-only */, kitDir: Place /* rw, engine-only */, tools: [Place] /* ro */)`** runs `brahma-check` (pure text rules), `hunspell` and `pandoc`/`typst` for the `build` rule. Its writable place is `kitDir` only; the checkout is read-only.<br>- **`citeMatch(input: Place /* ro: the fetch dir */, out: Place /* rw */, matcher: Place /* the brahma-check binary */)`** has no workspace and no checkout read.<br>- **`edition(export: Place /* ro */, out: Place /* rw */, tools: [Place] /* ro */)`**.<br>Every `tools` place must be an engine-verified directory, not inside any company workspace, not the user home root, not `/`; ≤ 8. **`.check` is untouched.** One kernel commit. | The review's B2: a separate purpose cannot inherit the agent check's network, writable tree or reads. |
| R11 | Fetch outcomes | **Per URL:** `ok`, `missing` (404/410), `forbidden` (401/403/451), `unsupported` (another content type, a body over 5 MiB, or a charset other than UTF-8, ISO-8859-1 or Windows-1252), `unreachable` (DNS, timeout, 5xx), `redirectLimit`, `hostNotApproved`.<br>**Per quote:** `found` or `notFound`.<br>**Fail:** `missing`, `forbidden`, `unsupported`, `redirectLimit`, `notFound`, and a declined host.<br>**Inconclusive** (the existing semantics: retried, never charged to the item, returned as uncheckable after the existing limit): `unreachable`, and `hostNotApproved` when its ask expires unanswered.<br>**Parked** (no retry, no charge): `hostNotApproved` while its ask is open (R5). | Rot and paywalls are for the agent to fix. Flaky networks and pending owner answers must not fail an item, or burn its retries. |
| R12 | Citation format | Q7: pandoc `[@key]` citations and a CSL YAML bibliography at `sources/references.yaml`. Every entry needs `id`, `title`, `URL` (https) and `accessed`, plus `quotes:`, a list of verbatim strings of at least 20 characters. If pandoc 3.x warns on the unknown `quotes` field (CONT-0 spike, confirmed in CONT-6), quotes move to `sources/quotes.yaml` under the same keys, and `cite` reads both. | The owner's ruling, with a named fallback. |
| R13 | Quote normalization | NFKC; whitespace collapsed; curly quotes and apostrophes made straight; en and em dashes become `-`; soft hyphens and zero-width characters removed. **Case-sensitive. No homoglyph folding.** For HTML, script and style are dropped, tags stripped, entities decoded, and block boundaries turned into spaces. | Verbatim means verbatim; anything else fails closed. |
| R14 | Toolchains (Q8 + cuts) | **No pandoc or typst downloader** (controller cut). pandoc, typst and Hunspell are owner-installed only. They are detected by `ToolPaths.lookup` (`BrahmaSafety/Process/ToolPaths.swift:169`, safe-directory rules, Homebrew allowed) and version-probed under the `kit` purpose. The built-in `ToolchainRegistry` holds ids, `minVersion`, the version argv, the licence SPDX and the Homebrew formula. **A pack names ids only**: a URL, sha256 or version key in a pack is an error. | Q8, cut to what DOG-2 needs. |
| R15 | Dictionary download (M3: **amendment to Q8**) | Q8 says Hunspell and its dictionaries come from Homebrew. **Amended:** Homebrew's `hunspell` ships **no** dictionaries (PRE-7), so the engine downloads the en_US dictionary itself. It is two pinned files (`en_US.aff`, `en_US.dic`) plus `README_en_US.txt` (the licence), from the LibreOffice `dictionaries` repository at a pinned commit, each sha256-checked.<br>It runs only by the owner-shell command `brahma toolchains install hunspell-dict-en_US`. The command uses `/usr/bin/curl --proto =https --max-redirs 0 --max-filesize <pin+1%>` through an `EgressProxy` that allows only the one host on 443, and the runner caps output bytes. Files go to `<home>/toolchains/hunspell-dict-en_US/<commit>/`, read-only.<br>It is data, not a binary: no code runs from it. Recorded in the ledger as an amendment to Q8. | Spelling would otherwise be impossible without the owner hunting for dictionary files. |
| R16 | Where toolchain asks live (M4) | No company ask. A missing toolchain produces **one owner-level notice** (`notifyOwner(companyId: nil, …)`, `Store+Notices.swift:46`), deduplicated per tool. It gives the exact line (`brew install pandoc typst hunspell`, or `brahma toolchains install hunspell-dict-en_US`). Detection re-runs hourly and on `brahma toolchains detect`, and clears the notice. The check stays inconclusive until then. | Toolchains are machine-wide, not a company decision. |
| R17 | Owner sign-off (B4; fix-check F1, F5) | Each `WorkItem` persists `signOffRequired: Bool` and `signOffApproval: {round, changeId, askId}?`.<br>**Change identity:** `changeId` is `git patch-id --stable` over `git diff --no-renames --full-index <merge-base(main, commit)>..<commit>`. It names the item's **own change**, wherever `main` is, and is computed off the transaction and carried in `MergeEnqueueFacts`. If it cannot be computed, the item is held.<br>**Requirement:** `signOffRequired` is set in `approveForMerge` (`Store+Review.swift:163`) when the type is `landGate: owner`, or when the item's change touches any owner type's `gatedPaths`. Paths are matched case-folded and NFC on both sides; rename detection is off (`--no-renames`), and old and new paths both count. **If the changed paths cannot be computed, the item is held.**<br>**Single choke point:** `enqueueApproved` (`Store+MergeQueue.swift:117`) returns `nil` and records `signOffHeld` unless `signOffRequired ⇒ signOffApproval.round == item.reviewRound && signOffApproval.changeId == facts.changeId`. `adoptUnqueuedApprovals` (:200) and `completeIfAlreadyInMain` (`Store+Review.swift:185`) go through the same predicate. `autoMergeCandidate` (`Store+Audit.swift:204`) returns false for any `signOffRequired` item.<br>**Rebase:** the `.rebased(head)` merge path (`Store+Merge.swift:278–330`) sets `verifiedCommit = head` and queues a re-check. Beside `carryTaintThroughRebase` (`Refs/RefTaint.swift:988`), a new `carrySignOffThroughRebase(item:rebased:)` recomputes `changeId` for the new head:<br>- **equal:** the approval is carried unchanged; the re-check runs and, when it passes, the item re-enters the queue and lands;<br>- **different** (the rebase resolved a conflict inside the item's own change): the approval is voided. A fresh `signOff` ask is filed for the same round and the new change (`subjectId "signoff:<itemId>:r<round>:<changeId prefix>"`), and the owner is notified: "the rebase changed <KEY>; it needs your sign-off again". The item is never held silently.<br>**Kit re-verify:** a kit-config change (R8) re-runs the floor at the same round. The approval stands while `changeId` is unchanged and the re-run passes.<br>**Ask:** the reserved `signOff` ask is filed in `approveForMerge` with `subjectId "signoff:<itemId>:r<round>"`. A new round voids the old one. `applyAskEffects` (`Store+Asks.swift:415`): approve stores `signOffApproval` and calls `enqueueApproved`; return sends the item back to its holder with the note.<br>**PR mode:** the hand-off happens only from the queue (`markHandedToPR`, `Store+MergeQueue.swift:316`), so no PR exists before sign-off; tested.<br>**Rescind:** before landing, rescinding re-holds the item (`Store+AskLifecycle.swift`). After landing there is nothing to rescind.<br>A type change is refused for a started owner-gated item.<br>**On landing:** the main commit is recorded as `signOffLandedCommit`, which is used by R20. | The review's B4 and the fix-check's F1: one predicate, persisted, keyed to the change the owner saw rather than to a head that moves with `main`. |
| R18 | Rubrics | The `review` tool gains `rubric: [{n, pass, evidence}]`, which is required when the item type has a rubric. **An approve with any failing or missing criterion is refused.** `evidence` is 10–400 characters, redacted, and names a path with a line or a check rule id. Scores are stored per round. | Spec §8.3.2 point 3; refusing is clearer than a flag. |
| R19 | Edition recipes (B3, M5; fix-check F2) | `command` is tokenized to argv: whitespace splits, single quotes only, and any shell metacharacter is refused. The first token must be `pandoc`; the engine substitutes the absolute path.<br>**Flag allow-list:**<br>- `-f/--from` and `-t/--to` take only `markdown` (optionally with extensions, `^markdown([+-][a-z_]+)*$`), `typst`, `pdf`, `epub3` or `html`. A value containing `/` or `.lua`, which would name a custom reader or writer, is refused;<br>- `-o` (the path must be under `out/`);<br>- `--standalone`, `--toc`, `--toc-depth=<n>`, `--number-sections`, `--citeproc`;<br>- `--metadata=<k>:<v>` (k matches `^[a-z][a-z0-9-]{0,31}$`);<br>- `--defaults=<relative path under editions/>`;<br>- a single input list of relative paths.<br>Everything else is **refused at validate and at run**: `--filter`, `--lua-filter`, `-F`, `-L`, `--pdf-engine*`, `--extract-media`, `--data-dir`, `--resource-path`, `--template` and `--log`, as well as absolute or `..` paths.<br>**Defaults file:** the engine reads the repo `defaults.yaml` and keeps only an allow-list of keys: `from` and `to` (the same value list), `standalone`, `table-of-contents`, `toc-depth`, `number-sections`, `metadata`, `variables`, `template`, `css`, `bibliography`, `csl`, `citeproc`, `epub-cover-image`, `epub-metadata`, `top-level-division`, `reference-location`, `resource-path`. Every path must be relative under the repo, with no `..`. It refuses any `reader`, `writer`, `filters`, `lua-filters`, `pdf-engine`, `pdf-engine-opts`, `extract-media`, `data-dir` or `log` key. It writes the sanitized copy into the engine-only directory and passes that.<br>**PDF:** the engine adds `--pdf-engine=<absolute typst path>` itself.<br>pandoc's own `--sandbox` is **not** used, because it blocks local figures. The deny-default `edition`/`kit` purposes (R10) confine reads to the export, the tools and the system runtime. | The review's B3 and the fix-check's F2: neither a pack nor a repo file can name a program, a custom writer or a file outside the repo for pandoc to use. |
| R20 | Edition provenance (B4, M5) | An `edition` row is `signedOff` only when the git tree of the recipe's `inputs` paths at the edition commit **equals** the tree of the same paths at `signOffLandedCommit`, the `main` commit where the signed-off final manuscript landed (R17). Otherwise it is `draft`. `brahma release export` of a draft names the folder `R-<n>-DRAFT` and prints "draft: not what the owner signed off". CHAN shows `draft` on every channel send of a draft edition (CHAN rev 2.1 plus this lane's edit to it, §5). | Compare the inputs, not `main`, and compare them where the manuscript actually landed, after any rebase. |
| R21 | EPUB | `epub` becomes an extension of `ArtifactKind.document` with the zip sniff (`ArtifactKinds.swift:62–97`, **K-C3**, one row). All zip guards apply, and `epub` joins `SecretGate.archiveExts` (`Refs/SecretGate.swift:108`). **The app never renders the zip.** An EPUB edition shows as a file card (title, size, sha256, draft or signed-off). The owner reads the content in the PDF edition. The chunked-HTML preview is cut. | K-C3 stays a one-line kernel diff. |
| R22 | PDF text | `brahma-pdf --text <pdf> <max bytes>` (CONT-10) returns page text from PDFKit's `PDFPage.string` after the existing lex and verify pass; an anomaly refuses. It runs under the **unchanged** `.pdfReader` profile: `SandboxPolicyFactory.swift:107–108` already gives it an `out` place. `--thumbs` and the PDF-diff UI move to PROD (controller cut). | Needed for PDF sources in `cite`. |
| R23 | Size policy (H1) | **No `sourcePolicy`, no limit.** Only v2 packs opt in, and the software pack is unchanged. `sourcePolicy` has one key, `maxFileMB` (1…100). `source`, `buildOutputs` and `binaryAllowed` are dropped (they meant nothing without a blob store). Content sets 25. The submit backstop refuses a commit range adding a file over the limit (CONT-7). | The review's H1: software behaviour does not change. |
| R24 | Main check | The v2 pack field `mainCheck` (kit rules, no paths) seeds `company.mainCheck` at creation, with `mainCheckSetById = nil` meaning "pack". For content, it is `build` (pdf and epub) plus `cite --offline`, with **no network rule**. | A rotting link must not turn `main` red. |
| R25 | `itemFunctions` | v2 field `{defect, survey}`. Absent, `defect` = `bug` if the pack has it, otherwise the first claimable non-container type (today's rule at `Store+Audit.swift:539–540`). `survey` = `spike`, otherwise the defect type. Used at `Store+Release.swift:357,740`, `Store+Audit.swift:539` and `RepoImport.swift:267`. Content: `defect: edition-design`, `survey: research-brief`. | A red `main` in a content company must create a real item. |
| R26 | `askLabels` | Schema field accepted and validated: labels for `prd`, `architecture`, `sprintPlan`, `release` and `other`, ≤ 40 characters each. **Display moves to POL/GEN** (controller cut). Content declares Editorial brief, Structure decision, Production plan, Edition, Other. | A v2 pack with the field stays valid when the display lands. |
| R27 | Pinning | Deferred to GEN. Today the latest version of a pack wins (`IndustryPack.swift:347–349`), so **an update to the built-in content pack applies to running content companies at once**. `company.packVersion` only records the version at creation. `brahma pack validate` prints that note. The software pack stays at version 6. | No two-version need in X3a; GEN owns versioned packs with diffs. |
| R28 | Owner gates and defaults (Q7) | Only `outline` (`gatedPaths: ["outline.md"]`) and `final-manuscript` are owner-gated. Reading level: Flesch–Kincaid grade ≤ 12. Dictionary: en_US. | Q7. |
| R29 | Auto-merge in content (H4) | The pack sets `autoMergePaths: ["research/", "notes/"]` as Q7 asked. **In content v1, auto-merge is effectively off, and that is the fail-closed choice:**<br>- researchers read the web and are tainted, so research briefs are always reviewed (S21, `Store+Audit.swift:206–220`);<br>- owner-gated items never auto-merge;<br>- items with the `kit-input` or `kit-params-self-set` flag never auto-merge.<br>What is left is an untainted `notes/` change, which no v1 role is expected to make. No taint-safe bypass is invented. The pack doc says "auto-merge is off for content companies". | Honest about Q7's intent versus the taint model, without weakening taint. |
| R30 | Reviewer and taint (H4) | A reviewer reading a tainted-origin item is **not** tainted by it: the engine wraps marked content in its untrusted line (`Work/Review.swift:37`, "a review sees it, is not tainted by it"). `ContentFlowTests` asserts that the reviewer's turn after reviewing a researcher's brief is unmarked and that its later tool calls are not refused under taint. | The review's H4: stated and tested. |
| R31 | Web research asks | Researchers' playbooks say to list the hosts they need in the research plan. The managing editor sends them as one `brahma sources` request (`request_from_owner`) **before** any fetch, because after a tainted turn every ask waits for the owner (2026-12-15 ruling). | Works with the rule; DOG-2 counts asks. |
| R32 | Fact-check flow | Mechanical first (`cite` network phase), then the fact-checker's claim log, then the clean-context reviewer with the rubric, then the owner on the final manuscript. `cite.uncited-number` fails a numeric claim with no citation. Years, section numbers and figure or table references are exempt. | Spec §8.3.2 point 4. |
| R33 | Roster | `deputy-editor` stays as `org.director` (staffed only above 7 reports). `layout-designer` is a trigger role. Item types after the cuts: `publication` (container), `outline` (owner), `section`, `research-brief`, `fact-check`, `copyedit`, `style-guide` (R6), `edition-design` and `final-manuscript` (owner). `article`, `newsletter-issue` and `course-module` are cut. | Cut to DOG-2's report. |
| R34 | Kernel edits | **K-C1** (`kit`/`citeMatch`/`edition` purposes), **K-C2** (`sourceFetch`) and **K-C3** (`epub` row). CHAN adds one, **CHAN-6a** (`EgressProxy(channelEndpoints:)`), so there are four in total. **Controller ruling (2026-12-17, both plans):** at most one kernel commit is in flight across all lanes. Each one gets a Fable-high review and then lands on `main` **alone, right after that review**, ahead of its lane's squash. Every lane, CHAN included, then rebases onto it. | Consolidated §3.2, as ruled for CONT and CHAN. |
| R35 | Engine wording (CONT-0 sweep) | Agent-facing engine strings that name software roles or artefacts get a pack-aware form for non-software packs; **software strings stay byte-identical**. The function title is the title of the pack's first role for that function, for example "only the editor-in-chief can set the main check". CONT-0 lists the strings (§2 rows 48–60) and CONT-11 changes them. App labels are POL/GEN. | Agents in a content company should not be told about "the CTO". |
| R36 | Toolchains in the VM image (M7, should-fix) | **A stated exception to "nothing downloaded".**<br>- The VM lane's image build (`images/linux/Containerfile`, added by VM) installs **pinned upstream** pandoc and typst Linux arm64 release archives, each checked by sha256 (`ContainerfilePinTests`).<br>- The image is **built locally on the owner's Mac** and is never re-hosted or shipped in the app bundle.<br>- Licence rows go in `docs/research/x3-0-licences.md` and the image's licence manifest: pandoc GPL-2.0-or-later, typst Apache-2.0.<br>The macOS kits still use only the owner's Homebrew installs (R14). | Agents can preview a build inside their turn, so fewer submits are spent on layout; nothing is redistributed. |

### 1.1 Cuts applied (controller, 2026-12-17)

| Cut | Moves to |
|---|---|
| Blob store (CONT-7b, `blob_add`, pointers) | **PROD-1** (own migration group there) |
| Recurring items (CONT-12) | **After DOG-2** (schema field `recurring` kept and validated) |
| PDF diff, `brahma-pdf --thumbs`, PDF-diff UI | **PROD** (K-C3 and `--text` stay) |
| pandoc/typst downloader | Dropped (owner-installed only; dictionary download stays, R15) |
| `site` and `newsletter-html` editions; `newsletter-issue`, `course-module`, `article` types; chunked-HTML EPUB preview | Dropped from v1 of the pack |
| `style.passive-voice`, `style.house-rule`, `words.sum-ranges`, `links.too-many` | Dropped (the fetch-list cap stays as a `links.resolves` failure message) |
| App de-softwaring (rows 38–40), `askLabels` display, pack picker | **POL/GEN** (DOG-2 uses `brahma company create --pack content`; the app's item editor still lists the pack's types, row 37) |
| `brahma pack list/show` | Dropped (`brahma pack validate` stays) |
| Fetch cache | Dropped |
| Linux-portability of `BrahmaCheckKit` | Dropped |

---

## 2. Hard-coded software assumptions (file:line; disposition; task)

Lines are `main`'s at `a9c44d0c`. "Kept" means a deliberate v1 default the software pack relies on.

| # | Where | Assumption | Disposition | Task |
|---|---|---|---|---|
| 1 | `Sources/BrahmaCore/Org/IndustryPack.swift:253–255` | `rolesCovering(id)` is the only "who is the CEO/CTO" | Kept as the fallback in `roles(for:)` | CONT-1 |
| 2 | `Sources/BrahmaCore/Org/OrgGenerator.swift:27–30` | Local `covering("cto")` picks the lead executive | `roles(for: .cto)` ∩ `execs` | CONT-1 |
| 3 | `Sources/BrahmaCore/Store/Store+MergeSettings.swift:115–116` | Only the CTO may `set_main_check` | `roles(for: .cto)` (message: row 49) | CONT-1 |
| 4 | `Sources/BrahmaCore/Store/Store+Review.swift:130–133` | Reviewer of last resort = CTO | `roles(for: .cto)` | CONT-1 |
| 5 | `Sources/BrahmaCore/Store/Store+Audit.swift:382–384` | Auditor fallback = CTO | `roles(for: .cto)` | CONT-1 |
| 6 | `Sources/BrahmaCore/Store/Store+Asks.swift:221` | `internalApprover` CEO de-duplication | `roles(for: .ceo)` | CONT-1 |
| 7 | `Sources/BrahmaCore/Store/Store+AskLifecycle.swift:133` | Escalation target | `roles(for: .ceo)` | CONT-1 |
| 8 | `Sources/BrahmaCore/Store/Store+AskLifecycle.swift:256` | Release rescind notifies CTOs | `roles(for: .cto)` | CONT-1 |
| 9 | `Sources/BrahmaCore/Store/Store+Attrition.swift:216`, `:286` | Succession and acting CEO | `roles(for: .ceo)` | CONT-1 |
| 10 | `Sources/BrahmaCore/Store/Store+Org.swift:120` | CTO joins `#architecture` | `roles(for: .cto)` | CONT-1 |
| 11 | `Sources/BrahmaCore/Org/RepoImport.swift:254–255` | Import assignee CTO, else CEO | `roles(for:)` | CONT-1 |
| 12 | `Sources/BrahmaCore/Org/RepoImport.swift:267` | Survey type `spike` | `surveyType` (R25) | CONT-1 |
| 13 | `Sources/BrahmaAppModel/Map/OrgTree.swift:14` | CEO tier | `roles(for: .ceo)` | CONT-1 |
| 14 | `Sources/BrahmaAppModel/Map/MapModel.swift:260` | Map signature | `roles(for: .ceo)` (unchanged for software) | CONT-1 |
| 15 | `Sources/BrahmaCore/Access/Grants.swift:327–334`, `:354–356` | Read-only web preset = engineering roles + software doc hosts | `access.webRead` + approved `sourceHosts` (R4) | CONT-1 |
| 16 | `Sources/BrahmaCore/Org/IndustryPack.swift:44–45`, `:81`, `:285–289` | `opus\|sonnet\|haiku` strings | `modelClasses` + computed `models` (R2) | CONT-1 |
| 17 | `Sources/BrahmaCore/Org/IndustryPack.swift:104–127` | `generic` uses `sonnet` | Kept (decodes to `.standard`) | — |
| 18 | `Sources/BrahmaCore/Org/RoleCards.swift:13–18` | `models:` line; tool groups base/work/lead/executive | Byte-identical (R2). The content pack builds tool lists from `CompanyToolNames` groups, so CHAN's `work` additions flow in | CONT-1 (golden), CONT-11 |
| 19 | `IndustryPack.swift:211`, `:248`; `Handbook/Handbook.swift:191`; `BrahmaAppModel/Handbook/HandbookSnapshot.swift:21`; `Store/Store+Handbook.swift:562` | Handbook default = software sections | Kept for v1; required in v2 | CONT-1 |
| 20 | `IndustryPack.swift:213`, `:244–245` | Default trigger roles `qa`/`designer`/`security` | Kept for v1; v2 absent = `[]` | CONT-1 |
| 21 | `Sources/BrahmaCore/Work/Review.swift:226` | Default auto-merge paths are software directories | Kept; content declares its own (R29) | CONT-11 |
| 22 | `Sources/BrahmaCore/Model/Ask.swift:13–16`, `:54–55` | Gate kinds named prd/architecture/…; titles "Idea / PRD", "Architecture" | Raw values kept; `askLabels` field (display POL/GEN) | CONT-1 |
| 23 | `Sources/BrahmaCore/Model/WorkItem.swift:28–32` | Software type constants | Kept | — |
| 24 | `Sources/BrahmaCore/Store/Store+Release.swift:357`, `:740` | Red `main` and a failed release file a `bug` | `defectType` (R25) | CONT-1 |
| 25 | `Sources/BrahmaCore/Store/Store+Audit.swift:539–540` | Audit follow-up `bug` | `defectType` | CONT-1 |
| 26 | `Store/Store+Leases.swift:132–148`; `Store+WorkItems.swift:286`; `Store+Verification.swift:239–240` | `requiresCheck` needs an agent `checkSpec`; no check means verified at once | The floor satisfies it, and a kit type always gets a run (R8) | CONT-2 |
| 27 | `IndustryPack.swift:136` | `checkTemplate` declared, never read | Refused alongside `checkKit` (R7) | CONT-1 |
| 28 | `MCP/ReviewTools.swift:6–17`; `MCP/CompanyTools.swift:204–210` | `review` notes are free text; schema helpers are flat | `rubric` array; `arrayProp`/`objectProp` | CONT-8 |
| 29 | `Store+Review.swift:163–185`; `Store+MergeQueue.swift:117`, `:155`, `:200` | Approval always queues or completes | Sign-off predicate at `enqueueApproved` (R17) | CONT-8 |
| 30 | `Store+Audit.swift:204–232` | Auto-merge ignores the item type | Refuses `signOffRequired`, `kit-input`, `kit-params-self-set` | CONT-8 |
| 31 | `BrahmaSafety/Helper/Ops/HTTPSProbeOp.swift:83`, `:124–133` | 64 KiB bodies; one fixed host | New op `sourceFetch` (R5) | CONT-4 |
| 32 | `BrahmaSafety/Artifacts/ArtifactKinds.swift:62–97` | No `epub` | K-C3 (R21) | CONT-10 |
| 33 | `BrahmaSafety/Policy/Purpose.swift:38–40`, `:139` | Only `.check` runs checks | `kit`/`citeMatch`/`edition` (R10) | CONT-2 |
| 34 | `Sources/brahma/ReleaseCommands.swift:25–28` | `release` has `list\|show\|rollback\|smoke` | Adds `edition`, `export` | CONT-9 |
| 35 | `IndustryPack.swift:323` | `PackCatalog.builtin = [SoftwarePack.pack]` | Adds `ContentPack.pack` | CONT-11 |
| 36 | `Sources/brahma/ItemCommands.swift:167`; `Sources/BrahmaCore/MCP/OwnerTools.swift:340` | Default item type `task` | Kept for software. When the pack has no `task`, an omitted type resolves to the pack's first claimable non-container type (content: `section`) | CONT-11 |
| 37 | `Sources/BrahmaAppModel/Work/ItemForm.swift:6`; `Sources/BrahmaApp/Views/ItemEditorSheet.swift:18` | Item editor offers the five software types | Types from the company's pack | CONT-11 |
| 38 | `BrahmaAppModel/Forms/HireForm.swift:39,42,50`; `BrahmaApp/Views/HireSheet.swift:45` | Hire suggestions are software roles | **POL/GEN** (cut) | — |
| 39 | `BrahmaAppModel/Forms/CompanyForm.swift:65,81`; `Sources/brahma/CompanyCommands.swift:59` | Default pack `software` | Default kept; `--pack content` exists today (:15); app picker **POL/GEN** | — |
| 40 | `BrahmaAppModel/Map/MapTypes.swift:48,52`; `Presentation/ThemeHex.swift:73–77`; `Map/Synthetic.swift:101` | Colour and group keywords are software words | **POL/GEN** (cut) | — |
| 41 | `Extensions/BuiltinExtensions.swift:181–182` | Built-in extensions only for `software` | Kept | — |
| 42 | `?? "software"` fallbacks: `MCP/CompanyTools.swift:308`, `Messaging/MessageRouter.swift:201`, `Store+WorkItems.swift:46,711`, `Store+Review.swift:130`, `Model/Company.swift:20`, `Store/Migrations.swift:115`, `Store/Store.swift:298` | Missing row means software | Kept (defensive defaults) | — |
| 43 | `Org/DemoSeed.swift:23–49`; `Merge/DevMergeScenario.swift:75,101,112`; `Release/DevReleaseScenario.swift:77,80`; `Safety/SandboxCanary.swift:829`; `Gateway/ProbeScratch.swift:112` | Fixtures use software roles | Kept | — |
| 44 | `Modes/Ultra.swift:111`; `Work/WorkPolicy.swift:136` | Type-name and keyword heuristics | Kept | — |
| 45 | `Memory/Access.swift:148`; `Store+Attrition.swift:54,211,217,265` | `actingRole == "ceo"` | Kept (function vocabulary) | — |
| 46 | `IndustryPack.swift:347–349` | Highest version wins | Kept (R27) | — |
| 47 | `Org/SoftwarePack.swift:481–533` | No `family`; legacy model names | `family` defaults to software; version stays 6 | CONT-13 |
| 48 | `Store+Audit.swift:333` | "(its reviewer, a manager, the CTO or an executive)" | Function title (R35) | CONT-11 |
| 49 | `Store+MergeSettings.swift:116` | "only the CTO can set the main check" | Function title | CONT-11 |
| 50 | `Store+Attrition.swift:222,228,231,232,237,268,306,308` | "acting CEO" | Function title for non-software packs | CONT-11 |
| 51 | `Store+Asks.swift:125` | "Brief & architecture" | `askLabels`-aware engine text for non-software packs | CONT-11 |
| 52 | `Store+Sprints.swift:111` | Missing "PRD" | Same | CONT-11 |
| 53 | `Outcomes/SetupChecklist.swift:109,116` | "the PRD approved", "The agents write the PRD" | Same | CONT-11 |
| 54 | `Release/Milestones.swift:96–98,119–121` | Milestones PRD/ARCHITECTURE/FIRST MERGE | Same (labels only) | CONT-11 |
| 55 | `Work/ModePolicy.swift:450` | "PRD … decision" reason text | Same | CONT-11 |
| 56 | `Turns/Prompts.swift:72` | Agent rules mention "check" in code terms | Reviewed for pack-neutral wording; software text unchanged | CONT-11 |
| 57 | `MCP/LeadTools.swift:53` | `kind` help "prd, architecture or other" | Pack-aware description | CONT-11 |
| 58 | `MCP/ExtensionTools.swift:24` | "for example engineer" | Kept (an example) | — |
| 59 | `Sources/brahma/DevCommands.swift:112` | Dev help lists kinds | Kept (dev) | — |
| 60 | `Model/Ask.swift:54–55` (titles) | "Idea / PRD", "Architecture" | App display is POL/GEN; CLI `inbox` uses `askLabels` for non-software packs | CONT-11 |

---

## 3. Pack schema v2

### 3.1 Fields

Pack level (optional unless marked):

| Field | Type | v1 meaning when absent | Validation (v2) |
|---|---|---|---|
| `schema` | Int | 1 | 1 or 2 |
| `family` | `software\|content\|media\|physical\|business\|custom` | `software` | **required** in v2 |
| `functions` | `{ceo?: [role], cto?: [role]}` | `rolesCovering` | keys ⊆ {ceo, cto}; non-empty known roles; both resolve |
| `access` | `{webRead?: [role], sourceHosts?: [host], note?}` | engineering roles; `docsHosts` | known roles; ≤ 100 exact public hosts (suggestions only, R4) |
| `kitDefaults` | `{<kit>: {…}}` | none | kit names ∈ `KitCatalog.v1`; per-kit schema; relative paths |
| `styleItemType` | type id | none | a known claimable type (R6) |
| `editions` | `[Edition]` | none | §3.3 |
| `toolchains` | `[{id, minVersion?, requiredBy?, note?}]` | none | `id` ∈ `ToolchainRegistry.ids`; no `url`, `sha256` or `version` key |
| `channelsSuggested` | `[{type, why, when?}]` | none | display only |
| `sourcePolicy` | `{maxFileMB}` | **no limit** (R23) | 1…100 |
| `mainCheck` | `{timeoutSeconds, rules: [Rule]}` | none | as `checkKit` without `paths` |
| `askLabels` | `{prd?, architecture?, sprintPlan?, release?, other?}` | raw names | ≤ 40 chars |
| `itemFunctions` | `{defect?, survey?}` | R25 | known claimable non-container types |
| `_draft` | — | — | **refused** in v2 |

Item type level: `landGate` (`review\|owner`; owner needs `claimable && !container`), `gatedPaths` (owner only; ≤ 20 relative globs), `rubric` (1…12, `n` consecutive, 8…200 chars), `checkKit` (`{paths, timeoutSeconds, rules: [{kit, args?}]}`; placeholders ⊆ {slug, minWords, maxWords}; `CheckSpec.validatePaths`; 1…3600 s; excludes `checkTemplate`), `previewKind` (`markdown\|pdf\|epub\|text`), `recurring` (`{every, preCheck}`, validated; **inert until the post-DOG-2 recurring task**), `deliverableTemplate` (≤ 4000). Role level: `models` classes or legacy names; `runtime` refused until PROV/CODEX.

### 3.2 Decoding rules

1. Read the raw bytes. Run a **duplicate-key pre-scan** (a bounded JSON tokenizer, depth ≤ 32). It runs for every schema; for v1 it only warns, for v2 it refuses.
2. If `schema` is absent or 1, take the **v1 path**: today's `init(from:)` unchanged. v2-only keys found by the pre-scan become warnings (R1).
3. If `schema == 2`, take the **v2 path**: a `StrictKeys` keyed container at every level. Errors name the path and add "this file may need a newer Brahma".
4. Encoding: v1 packs round-trip to exactly today's JSON (golden). v2 encodes `schema: 2` and model classes.
5. `PackCatalog.load(directory:)` returns `(catalog, problems: [PackProblem])` and skips only bad files. `Store.loadOrBuiltin` keeps the good files and logs the problems. `doctor`'s `packs` item lists them. The old throwing signature is kept for callers that want it (`PackTests` still pass).

### 3.3 Editions

`{id, title, from: "main", toolchains, inputs: [relative glob], command, outputs: [under out/], previewKind}`. The command is checked by `EditionCommand.tokenize` against the flag allow-list (R19). The content pack ships `pdf` and `epub` only.

### 3.4 Migration from v1

- **Files:** nothing to do. `PackSchemaV2Tests.v1FixturesDecodeAndEncodeIdentically` covers the `PackTests` fixtures and `SoftwarePack.pack`.
- **Swift packs:** `SoftwarePack.pack` gains `family: .software` only; it stays at version 6.
- **Database:** CONT registers **one** migration group, `registerPlanCONT`, in `Sources/BrahmaCore/Store/Migrations+Cont.swift`, after whatever is on `main` at merge time, and never reordered. Its migrations, in task order: `vCONT-kit` (`workItem.kitParams`, `workItem.kitConfigHash`, `workItem.signOffRequired`, `workItem.signOffApproval`, `workItem.signOffLandedCommit`; `kitRunResult`), `vCONT-sources` (`company.sourceHosts`), `vCONT-toolchains`, `vCONT-rubric`, `vCONT-editions` (`edition`, `editionProducer`). Blobs (PROD-1) and recurring (post-DOG-2) get their own groups when they land.
- **The draft `docs/packs/content.json`:** CONT-11 converts it to v2, applying every ruling above and the cuts, and builds `ContentPack.swift` from it. Tool lists come from `CompanyToolNames` groups. A test keeps the JSON equal to the Swift pack; the test regenerates the JSON's tool lists after any CHAN group change.

---

## 4. Flows

### 4.1 Toolchains (CONT-5)

1. `ToolchainLocator.resolve(id)` → `ToolPaths.lookup` in the owner's login PATH (safe directories, Homebrew allowed) → a version probe (`<bin> --version`, `kit` purpose, no network, 5 s, ≤ 4 KiB) checked against `minVersion`. The result is cached for an hour by inode, size and mtime.
2. When a toolchain is missing, the run is `inconclusive: toolchain <id> not installed`, and one owner-level notice is posted per tool (R16).
3. The dictionary is resolved from `<home>/toolchains/hunspell-dict-en_US/<commit>/`. A missing one gives a notice naming `brahma toolchains install hunspell-dict-en_US`.
4. CLI (owner shell): `brahma toolchains list|detect|install hunspell-dict-en_US|remove hunspell-dict-en_US`.
5. `doctor` gains a `toolchains` item.

### 4.2 A kit run (CONT-2/3/4/6), in order, inside one verification run

1. **Checkout.** Submit checks run in a detached worktree (`addRunWorktree`); only merge checks use a `.git`-free export (`Orchestrator+Checks.swift:112–118`). The kit mounts whichever exists, **read-only**.
2. **Kit config.** The engine writes `config.json` and the `main`-sourced kit inputs into `<home>/run/kit/<runId>/` (engine-only). Its `kitConfigHash` (R8: tool ids and versions, never paths) is stored on the run and the item. A changed hash re-verifies the item at the same round.
3. **Text invocation.** `brahma-check run --config <file> --out <kitDir>/text.json` runs under `kit`. It covers `words`, `style`, `structure`, offline `cite`, and the `links`/`cite` fetch lists. It also writes `spell-input.txt`, one word or line per entry, every line prefixed `^` for Hunspell's pipe mode.
4. **Group kill, then read.** When the process exits, the engine **kills its process group** (`GroupRun`), then reads and validates `text.json` and the fetch list from `kitDir` with `SafeRead` and its caps.
5. **Spell.** The engine runs `hunspell -a -d <dict>` under `kit` (stdin = `spell-input.txt`, stdout to `kitDir`). It kills the group, then runs `brahma-check spell-report` to map misses to file:line.
6. **Build.** When a `build` rule is present, the engine runs pandoc per the recipe argv (R19) under `kit` with `kitDir/build/` writable. It kills the group, then checks that the outputs exist.
7. **Network phase.** `SourceFetcher` (CONT-4). Matching runs under `citeMatch`.
8. **Agent command.** If the item has `checkSpec.command`, it runs as today under `.check`, in the checkout.
9. **Outcome.** The run passes when every phase passes. Inconclusive maps to inconclusive. Rule rows go to `kitRunResult`.

### 4.3 Citations and fact-check (CONT-4, CONT-11)

- **Researcher.** Writes `research/<slug>.md` and the `sources/references.yaml` entries. The `research-brief` kit runs `links`, `cite --require-quotes` and `structure`. Research briefs are reviewed, never auto-merged, because researchers are tainted (R29).
- **Writer.** Writes `manuscript/<slug>.md` with `[@key]` citations. Each quotation of 20 or more characters followed by a citation must appear in that key's `quotes`.
- **Offline `cite`** checks:
  - every key resolves;
  - every entry has its required fields;
  - every manuscript quotation is listed for its key;
  - every number is cited;
  - with `--require-quotes`, every entry has quotes.
- **Network phase.**
  - Hosts are checked against the approved list, and unapproved hosts go into one batched ask (R5).
  - `sourceFetch` follows at most 5 hops, each re-checked.
  - PDFs go through `brahma-pdf --text`.
  - `brahma-check match` runs under `citeMatch`.
  - Outcomes follow R11.
- **Fact-checker.** Keeps a claim log in `factcheck/<slug>.md`. Its kit re-runs `cite` and `links` over `manuscript/**`.
- **Reviewer.** Works in a clean context. Sees the rule table inside an untrusted block, never page text, and scores the rubric (R18).
- **Owner.** Signs off the final manuscript on a card showing the PDF built by its run, the rubric scores and the table.

### 4.4 Owner gates (CONT-8)

The full rule is R17. The card shows:
- the key and title;
- the artifact the engine published from the run's `build` output (the PDF for the final manuscript, the rendered Markdown for the outline);
- the rubric scores with evidence, as gated company text;
- the rule table;
- the reviewer and the round;
- the actions **Approve** and **Return…**.

Under every autonomy preset only the owner decides (`isReservedKind`). The CLI `brahma approve <co> A-<n> [--reject]` works as for any ask, and `InboxCommands.swift` prints the same lines.

### 4.5 Editions (CONT-9)

1. **Trigger.** The company tool `build_edition(edition, commit?)` is in a new `content` group, held by the editor-in-chief, the managing editor and the layout designer. `commit` must be on `main`. The owner can also run `brahma release edition <co> <edition> [--commit]`.
2. **Build.** An `EngineExport.export` of the commit (`Preview/EngineExport.swift:18`). Toolchains are resolved; the recipe argv and the sanitized defaults are built; the engine adds `--pdf-engine=<abs typst>`. The build runs under `edition` with no network, a 1800 s limit and 500 MB of output at most.
3. **Record.** An `edition` row (`R-<n>` from the shared numbering, `signedOff`/`draft` per R20, outputs with sha256 and size, toolchain versions). Outputs are moved through `stageCopy` into `<home>/companies/<id>/editions/R-<n>/`.
4. **See and export.** Work › Releases lists editions; the PDF opens in the preview pane and the EPUB shows as a card. `brahma release export <co> R-<n> --to <dir>` copies the edition out. It refuses `~/Brahma`, any workspace, the data home, a symlink and a non-empty directory, and verifies the sha256. A draft export is named `R-<n>-DRAFT`.

---

## 5. Lane B beside CHAN — who touches what (refreshed against CHAN rev 2.1, `9c922b2b`)

| Area / file | CHAN (its plan) | CONT | Rule |
|---|---|---|---|
| `Package.swift` | `swift-nio`, `swift-nio-ssl`, target `BrahmaChannelNet`, test target | Target `BrahmaCheckKit`, executable `brahma-check`, test target | Append-only blocks; second to merge rebases |
| `Tests/.../Fixtures/module-graph.json` | `BrahmaChannelNet` row | `BrahmaCheckKit` row (depends on nothing of Brahma's), `BrahmaCore → BrahmaCheckKit` | Each adds its row in its own commit |
| `Org/IndustryPack.swift` `CompanyToolNames` (:5–34) | Three tools **added to `work`** | New `content` group (`build_edition`) as one appended line | Append-only |
| `Org/IndustryPack.swift` structs (:37–366) | — | v2 properties, `CodingKeys`, decode dispatch, `PackCatalog.load` isolation; everything else in new files | CHAN does not touch these lines |
| `Org/SoftwarePack.swift` | Role tool lists where roles sit outside `work` | `family` (one line at :481) in CONT-13 | Disjoint lines |
| `Org/RoleCards.swift` | Tool grouping, if needed for its tools | Reads computed `models`; output unchanged | If CHAN changes the groups, **re-record `SoftwareGoldenTests` on the new base before re-applying CONT** |
| `Turns/Prompts.swift` | Its tools in role text | Row 56 (wording; software text unchanged) | Second rebases; goldens regenerated |
| `MCP/CompanyTools.swift` | Specs, high-risk set, dispatch (TOOLS-1 registration point) | `ContentTools.swift` (new) plus one line each in `allSpecs` and dispatch; helpers `arrayProp`/`objectProp` in a new extension file | Append-only |
| `Safety/Taint.swift` | `request_action` high risk; two taint-safe | `build_edition` taint-safe | One line each |
| `Model/Ask.swift` `reserved` | `channel` | `signOff`, `sourceHosts` | Append to the array |
| `Store/Store+Asks.swift` `applyAskEffects` (:415) | `channel` effects | `signOff`, `sourceHosts` effects | One `case` each, append-only |
| `Store/Store+AskLifecycle.swift` | `reverseAskEffects` for `channel` | `signOff` rescind (re-hold) | One `case` each |
| `Sources/brahma/InboxCommands.swift` | Channel card lines | Sign-off card lines | One `case` each |
| `BrahmaAppModel/Inbox/LiveCards.swift`, `BrahmaApp/Views/InboxView.swift` | Channel cards | `SignOffCard.swift`/`SignOffCardView.swift` (new) plus one `case` each | Append-only |
| `Access/Grants.swift` | Channel grants live in their own files | `:327–356` only | Disjoint |
| `Store/Migrations.swift` registration (:644–654) and the migration-order test (`EngineGateTests.swift:483`, schema `golden.txt`) | `registerPlanCHAN` | `registerPlanCONT` | **Each lane registers its group once.** Second to merge goes after the first and updates the pinned tail; never reorder after merge |
| Generated goldens (`public-surface.txt`, schema `golden.txt`, CLI `help.txt`/`cli-tree.tsv`, `turn-shapes/*.json`) | Regenerated | Regenerated | **Never hand-merged**: regenerate after rebase, review the diff |
| `ChangeTopics.map` | Its tables | Its tables | Append-only |
| `Engine/TaskRegistry.swift`, `Orchestrator.schedule` | Executor slots | **None** | — |
| `Merge/MergeQueue.swift`, `Store+MergeQueue.swift` | — (PR-1 comes after CHAN) | `enqueueApproved` predicate (CONT-8) | If PR-1 starts first, CONT-8 lands first or rebases |
| `Sources/BrahmaSafety` | **One kernel commit**: **CHAN-6a**, `EgressProxy(channelEndpoints:)` | K-C1, K-C2, K-C3 | **Four kernel commits, one in flight across all lanes.** Each lands on `main` alone right after its review, ahead of its lane's squash, and every lane rebases onto it. No CONT sub-lane and no CHAN-10b second implementer during a kernel window |
| Cross-lane behaviour | Attaching editions to email (CHAN R16); `TaintFacts.attachmentProducers` | Edition `draft` flag (R20); edition provenance rows | **Edited in CHAN's plan by this commit:**<br>- every channel send of a `draft` edition shows "draft" (on the card, in the request and in the log);<br>- an edition's producers for `attachmentProducers` are the items, and the sessions that wrote them, whose landed changes make up the tree of the edition's `inputs` at its commit. The engine records them on the edition row at build time (`editionProducer`, CONT-9).<br>Recorded in both red teams. |

**Merge protocol.**
- Kernel commits follow the ruling in the header and R34; they are not part of either lane's squash.
- Run the full suite, one at a time (`scratchpad/fullsuite.lock`), plus the red-team run.
- The second lane rebases, regenerates the goldens and re-records `SoftwareGoldenTests` on the new base before re-applying CONT. It then re-runs the focused suites for every row above, and then the full suite.
- In the ledger the lanes are `cont` and `chan`.

---

## 6. Global constraints

- **Commands.** Prefix every `swift`, `xcrun` and `codesign` command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, and run every `swift test` under `scripts/deadline.sh <secs> -- …` (focused runs: `scripts/deadline.sh 900 -- swift test --filter …`).
- **Tests.** Swift Testing, with one `@Suite struct <FileName>` per new test file.
- **`BrahmaCheckKit`** uses Foundation only. It starts **no process**: no `Process`, no `Spawn`. It has no GRDB, no network and no Keychain.
- **Processes and files.** Child processes run only through `Spawn`/`ToolPaths`. Files go only through `EngineFiles`/`Place`/`SafeRead`.
- **Fail-open lint.** Never use `try?`, `?? true/false` or an empty `catch {}` in `Sources/BrahmaCheckKit`, `Sources/brahma-check`, `Sources/BrahmaCore/{Kits,Toolchains,Editions}` or `Work/SignOff.swift`. These paths are added to S's `failOpen` scope. `SafetyLintTests` gains no baseline entry.
- **Registration points:**
  - new purposes and helper ops only through S's factory;
  - new tables in `ChangeTopics.map`;
  - new public names in a regenerated `public-surface.txt`;
  - new targets in `module-graph.json`.
- **CLI.** Existing commands stay unchanged. Added:
  - `brahma pack validate <file>`
  - `brahma sources <co> list|add|rm`
  - `brahma toolchains list|detect|install|remove`
  - `brahma release edition`
  - `brahma release export`

  Each one has P-shaped help with `EXAMPLES:`, refuses to run inside an agent turn, calls `requireOwnerShell()` when it changes state, has a `refusedInsideAgentTurn` test, and gets a CLI-golden row.
- **App.** Additions only: the sign-off card, a Releases kind column, the EPUB card, and the pack's item types in the item editor. Everything else that removes software wording from the app is POL/GEN.
- **Fail closed.**

  | Situation | Result |
  |---|---|
  | Missing toolchain, unreachable source, or host pending approval | Inconclusive |
  | Failing rule, missing quote, refused fetch or declined host | Fail |
  | Sign-off predicate unknown | Hold |
  | v2 parse error | That file is skipped and reported |
- **Page text never reaches** a prompt, log line, event, notice, card, digest or DB row. Only the rule id, the original URL, the key, the quote index and the outcome do. Of a redirect, only the hop's host is recorded, and only in the `sourceHosts` ask, as gated text (R5).
- **Tests:**
  - Tests never touch the real Keychain, launchd or the network.
  - Toolchain runs (`pandoc`, `typst`, `hunspell`) are `.processTier` and are skipped when the tool is absent. **`REQUIRE_TOOLCHAINS=1` turns those skips into failures** (the pre-merge run, OWN-22a).
  - Live fetches are `.liveTier`, against the owner-approved `live-sources.yaml` only.
- **Paths.** Never use `~/Brahma`. Tests use their own `BRAHMA_HOME`/`BRAHMA_WORKSPACES` under scratch.
- **Dependencies.** Revert incidental `Package.resolved` changes. CONT adds no dependency.
- **Commits.** Commit trailer: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## 7. Pinned numbers

| Constant | Value | Owner |
|---|---|---|
| Schema | 1 (default) or 2 | `PackSchema.supported` |
| Rubric | ≤ 12; evidence 10–400 chars | `Rubric` |
| Kit config | ≤ 64 KiB | `KitConfig.maxBytes` |
| Kit results | ≤ 512 KiB, ≤ 2000 rows, message ≤ 300 chars | `KitResultFile.caps` |
| Fetch list | ≤ 200 URLs; URL ≤ 2000 bytes; ≤ 20 quotes per URL | `FetchList.caps` |
| `sourceFetch` | https on 443 only; body ≤ 5 MiB; 15 s per request; `--max-redirs 0` | `SourceFetchOp.caps` |
| Redirect hops | ≤ 5, engine-side, each re-checked | `SourceFetcher.maxHops` |
| Fetch budget | 4 concurrent per company; 2000 per company per day | `SourceFetcher.limits` |
| Batched host ask | ≤ 50 hosts | `SourceHostsAsk.maxHosts` |
| Quote | ≥ 20 chars after normalization | `Quote.minChars` |
| Reading level | Flesch–Kincaid grade ≤ 12 | content `kitDefaults.style` |
| Size policy | none by default; content 25 MB | `sourcePolicy.maxFileMB` |
| Edition | 1800 s; ≤ 500 MB of outputs | `EditionLimits` |
| Toolchain probe | 5 s; ≤ 4 KiB | `ToolchainLocator.probe` |
| PDF text | ≤ 8 MiB | `PDFTextReader.caps` |

## 8. Review focus

1. **Kit floor bypass.** Attempts:
   - a `true` command;
   - forged result files;
   - params loosened after start or set by an implementer;
   - a type change;
   - kit inputs edited in the same change;
   - a rebase or queue check without the floor;
   - an item with no `checkSpec`.

   → CONT-2 `KitFloorTests.*`.
2. **Page text or redirect paths leak** (sentinel scan). → CONT-4 `SourceFetchTests.noBodyBytesOutsideKitDir`, `.redirectOnlyHostRecorded`.
3. **Unapproved host fetched** directly, through a redirect, through a relative `Location`, or through a preset, wildcard or agent-scoped grant. → CONT-4 `SourceHostsTests.unapprovedHostNeverFetched`, `.presetWildcardAndAgentGrantsDoNotCount`, `SourceFetchTests.everyHopChecked`.
4. **Sign-off bypass.** Attempts:
   - auto-merge;
   - `completeIfAlreadyInMain`;
   - `adoptUnqueuedApprovals`;
   - a stale round;
   - a case-variant or renamed `outline.md`;
   - unknown paths;
   - a PR opened in PR mode;
   - a rebase that changes the item's own change;
   - a pack update while the item is held for sign-off.

   → CONT-8 `SignOffTests.*`.
5. **Pandoc or recipe code execution.** Attempts:
   - a filter, a Lua filter or a `pdf-engine` in the defaults file or the recipe;
   - a custom Lua reader or writer through `-f`, `-t`, `reader` or `writer`;
   - a typst `read("/etc/…")` or an absolute image path (refused by the deny-default purposes);
   - `--extract-media`;
   - absolute or `..` paths.

   → CONT-9 `EditionCommandTests.*`, CONT-6 `DefaultsSanitizerTests.*`.
6. **Software behaviour change.** → CONT-1 `SoftwareGoldenTests`, unchanged `DigestGoldenTests`.

## 9. File structure

```
Package.swift                                       + target BrahmaCheckKit, + executable brahma-check, + test target BrahmaCheckKitTests
Sources/BrahmaCheckKit/{Kit,KitCatalog,KitConfig,KitResultFile,FetchList,Markdown,Tokenize,Normalize,EditionArgv,DefaultsSanitizer}.swift
Sources/BrahmaCheckKit/Kits/{Words,Style,Structure,SpellExtract,SpellReport,Links,Cite,BuildOutputs,Match}.swift
Sources/brahma-check/main.swift                     run, spell-report, match, --rules
Sources/BrahmaCore/Org/{PackSchema,IndustryPack+V2,IndustryPack+Validate2,PackFunctions,ContentPack,EditionCommand,DuplicateKeyScan}.swift
Sources/BrahmaCore/Org/IndustryPack.swift           v2 properties, CodingKeys, decode dispatch, PackCatalog.load isolation
Sources/BrahmaCore/Kits/{KitFloor,KitRunner,KitResults,SourceFetcher,SourceHosts,QuoteMatcher}.swift
Sources/BrahmaCore/Toolchains/{ToolchainRegistry,ToolchainLocator,DictionaryInstaller,Store+Toolchains}.swift
Sources/BrahmaCore/Blobs/SizePolicy.swift
Sources/BrahmaCore/Editions/{EditionBuilder,Store+Editions}.swift
Sources/BrahmaCore/Work/{SignOff,Rubric}.swift; Store/Store+SignOff.swift; Store/Store+SourceHosts.swift
Sources/BrahmaCore/MCP/{ContentTools,CompanyTools+Schema}.swift
Sources/BrahmaCore/Store/Migrations+Cont.swift
Sources/BrahmaSafety/Policy/{Purpose,SandboxPolicyFactory}.swift      K-C1 (kit/citeMatch/edition), K-C2 (HelperOp.sourceFetch rules)
Sources/BrahmaSafety/Helper/Ops/SourceFetchOp.swift; Helper/{HelperServer,HelperLimits,HelperProtocol}.swift   K-C2
Sources/BrahmaSafety/Artifacts/ArtifactKinds.swift  K-C3 (one row)
Sources/brahma-pdf/main.swift                       --text
Sources/brahma/{PackCommands,SourcesCommands,ToolchainCommands}.swift; ReleaseCommands.swift (+edition, +export)
Sources/BrahmaAppModel/Inbox/SignOffCard.swift; Sources/BrahmaApp/Views/SignOffCardView.swift
images/linux/Containerfile (added by VM)         + pandoc, typst (pinned Linux arm64 builds, ContainerfilePinTests) for in-turn previews (M7)
Tests/BrahmaCheckKitTests/**; Tests/Fixtures/kits/<kit>/<rule>/{pass,fail}/
Tests/BrahmaCoreTests/{PackSchemaV2Tests,PackFunctionsTests,SoftwareGoldenTests,KitFloorTests,SourceFetchTests,SourceHostsTests,ToolchainLocatorTests,DictionaryInstallTests,SizePolicyTests,SignOffTests,RubricTests,EditionTests,EditionCommandTests,DefaultsSanitizerTests,ContentPackTests,ContentFlowTests,PDFTextReaderTests}.swift
Tests/BrahmaSafetyTests/{KitPurposesPolicyTests,SourceFetchOpTests,EpubKindTests}.swift (+ pinned-op-list tests updated)
Tests/BrahmaCLITests/{PackValidateCommandTests,SourcesCommandTests,ToolchainCommandTests,ReleaseEditionCommandTests}.swift
docs/runtimes/content.md; docs/packs/content.json (v2)
```

---

## 10. Tasks

Sizes use the consolidated convention: S ≤ 0.5, M ≈ 1, L ≈ 2–3 implementer-days.

| Task | Title | Size | Depends on | Review |
|---|---|---|---|---|
| CONT-0 | Lane-start drift inventory; DOG-1 findings; wording sweep list; **half-day toolchain spike** | M | DOG-1 | Opus |
| CONT-1 | Schema v2 (strict, isolated per file), model classes, `functions`/`access`/`itemFunctions` (software golden) | L | CONT-0 | Opus |
| CONT-2 | `BrahmaCheckKit`, `brahma-check`, the kit floor on every path; **K-C1** | L | CONT-1 | **Fable high** |
| CONT-3 | Text kits: `words`, `style`, `structure`, `spell` | M | CONT-2, CONT-5 (spell) | Opus |
| CONT-4 | `links`, `cite`, approved source hosts, batched ask; **K-C2** `sourceFetch`; matcher | L | CONT-2, CONT-10 (`--text`) | **Fable high** |
| CONT-5 | Toolchain detection, owner notices, dictionary install | M | CONT-2 | Opus |
| CONT-6 | `build` rule: pandoc + typst, defaults sanitizer; VM image adds pandoc/typst | M | CONT-5 | Opus |
| CONT-7 | Size policy (v2 opt-in) and the submit backstop | S | CONT-1 | Opus |
| CONT-8 | Fail-closed owner sign-off, `gatedPaths`, rubrics | L | CONT-2 | **Fable high** |
| CONT-9 | Editions (pdf, epub), `draft`/`signedOff`, edition producers, `build_edition`, `release edition/export` | L | CONT-6, CONT-8 | **Fable high** |
| CONT-10 | EPUB (**K-C3**), `brahma-pdf --text` | M | CONT-2 | Fable high (K-C3) |
| CONT-11 | The content pack; engine wording; item editor types | L | CONT-3, -4, -6, -8, -9 | Opus |
| CONT-12 | Recurring items | — | **after DOG-2** (cut) | — |
| CONT-13 | Software `family`; whole-plan golden; red team; docs; final review | M | all | **Fable high** (final) |

**Estimate.**
- **Rev 1, recomputed from its own sizes:** 0.5 for CONT-0, plus 9 L at 2–3 (18–27), 4 M (4) and one S for 7a (0.5), comes to **23–32**. Rev 1's "~23" was the floor.
- **Rev 2, after the cuts:** 4 L at 2–2.5 (8–10), 7 M (7) and 2 S (1), which came to 16–18.
- **Rev 2.1, re-sized by the fix-check** (CONT-9 → L, CONT-10 → M, CONT-11 → L): 6 L at 2–2.5 (12–15), 6 M (6) and 1 S (0.5) come to **≈ 18.5–21.5 implementer-days**. This is over the controller's 15–17 target. It is not cut further here: the gap is security work (sign-off carry-through, deny-default purposes) and the content pack itself. The next cut, if wanted, is CONT-10's EPUB card and the EPUB edition (−1.5).
- **Wall clock:** about 2.5–3 weeks beside CHAN. CONT-3 ∥ CONT-5 and CONT-7 ∥ CONT-8 may run as sub-lanes, but never during a kernel window.

---

### Task CONT-0: Lane-start inventory, DOG-1 findings, wording sweep, toolchain spike

**Files:**
- Create: `.superpowers/sdd/planCONT/inventory.md`, `.superpowers/sdd/planCONT/spike.md`
- Modify: this plan (line numbers, rulings if needed), the ledger (R15 amendment to Q8, rev 2 rulings)

**Interfaces:** the inventory records:
- (a) every line in §2, re-found on `main`, via `MovedPaths`;
- (b) the merged names of `PurposePlaces`, `HelperOp`, `GroupRun`, `enqueueApproved`, `adoptUnqueuedApprovals`, `markHandedToPR`, `ReviewDigest.prompt`, `ChangeTopics.map`, the CLI golden file and the migration-order test;
- (c) CHAN's progress against §5;
- (d) the DOG-1 findings: submit-cycle cost, review latency, owner-ask volume;
- (e) the **wording sweep**: every agent-facing engine string with software wording (§2 rows 48–60, re-grepped), marked "change in CONT-11" or "keep";
- (f) the PRE-7 rows still marked [M] that touch a pin (dictionary commit and sizes; the installed sizes of Homebrew pandoc, typst and hunspell, for the notice text).

**Spike** (half a day; a throwaway package outside `Sources/`):
- write a draft Seatbelt profile shaped like K-C1's `kit` and `edition` purposes: **deny-default reads**, a read-only checkout and tools, a writable kit directory, network none. Record the minimal system read set that pandoc, typst and hunspell need (R10), and confirm that typst `read("/etc/hosts")` and an absolute image path are refused;
- run Homebrew `pandoc --pdf-engine=<abs typst>` to PDF and EPUB on the CONT-6 fixture under it, and record the paths typst and pandoc actually touch (TMPDIR, the font cache, `~/Library/Caches/typst`);
- run `hunspell -a -d <dir>/en_US` with `^`-prefixed input;
- run PDFKit `PDFPage.string` under the existing `.pdfReader` profile;
- check whether pandoc warns on CSL YAML `quotes` (R12).

- [ ] **Step 1:** Generate the inventory and run the spike.
- [ ] **Step 2: Stop rules.** Report to the controller and stop if:
  - (i) checks no longer run on the host under Seatbelt;
  - (ii) the spike shows pandoc or typst cannot run without a read of the user home that K-C1 would have to grant beyond an engine-owned cache place;
  - (iii) DOG-1 changed `approveForMerge`/`enqueueApproved`.
- [ ] **Step 3: Commit** `docs(cont): CONT-0 lane-start inventory and toolchain spike`.

---

### Task CONT-1: Pack schema v2, model classes, engine functions (software golden)

**Files:**
- Create:
  - `Sources/BrahmaCore/Org/{PackSchema,IndustryPack+V2,IndustryPack+Validate2,PackFunctions,DuplicateKeyScan}.swift`
  - `Sources/brahma/PackCommands.swift` (`validate` only)
  - `Tests/BrahmaCoreTests/{PackSchemaV2Tests,PackFunctionsTests,SoftwareGoldenTests}.swift`
  - `Tests/BrahmaCoreTests/Fixtures/packs/{v1-*,v2-*}.json`, `Tests/BrahmaCoreTests/Fixtures/software-golden/*`
  - `Tests/BrahmaCLITests/PackValidateCommandTests.swift`
- Modify:
  - `Org/IndustryPack.swift`: properties, `CodingKeys`, dispatch, `PackCatalog.load` isolation; the v1 path is otherwise untouched.
  - `Store/Store+Org.swift:24` (`loadOrBuiltin` keeps good files).
  - `Engine/Doctor.swift` (`packs` item).
  - `BrahmaModel/Gateway/ModelClass.swift` (`claudeFamily`, `init?(legacy:)`).
  - The call sites in §2 rows 2–15 and 24–25.
  - `Migrations+Cont.swift` (`vCONT-sources`: `company.sourceHosts TEXT NOT NULL DEFAULT '[]'`).
  - `Sources/brahma/SourcesCommands.swift` (new), `ChangeTopics.map`, `public-surface.txt`.

**Interfaces:**
- `PackFamily`.
- `PackFunction: String, CodingKeyRepresentable, CaseIterable { ceo, cto }`; `IndustryPack.roles(for:)`.
- `PackAccess { webRead: [String]?; sourceHosts: [String]?; note: String? }`.
- `AccessPresets.webReadRoles(pack:)`, `AccessPresets.webReadHosts(pack:company:)`, used at `Grants.swift:354–356`. Software gets `docsHosts`.
- `ItemFunctions`; `IndustryPack.defectType`, `surveyType`.
- `ItemTypeDef` gains `landGate`, `gatedPaths`, `rubric`, `checkKit`, `previewKind`, `recurring`. `IndustryPack` gains the §3.1 fields.
- `RoleTemplate.modelClasses`, and `models` as a computed property; the memberwise `init` is unchanged.
- `PackCatalog.loadReporting(directory:) -> (PackCatalog, [PackProblem])`.
- `brahma pack validate <file>`: prints `valid (schema 2, 8 roles, 9 item types)` plus warnings and the R27 note, or the error, then exits 1.
- `brahma sources <co> list|add <host…>|add --suggested|rm <host>`, owner shell only.

- [ ] **Step 1: Record the golden first.** `SoftwareGoldenTests` captures, on unchanged code, and is committed alone:
  - `RoleCards.render` for all 13 roles;
  - `OrgGenerator.generate` at 5, 9, 10, 20, 50 and 300 agents;
  - `AccessPresets.autoDecision` over roles × `docsHosts`;
  - `MapModel.signature`;
  - `internalApprover` and `escalationTarget` on a seeded company;
  - the six invalid-fixture reasons;
  - the software pack's JSON encoding.
- [ ] **Step 2: Write the failing tests.**
  - `PackSchemaV2Tests`:
    - `v1FixturesDecodeAndEncodeIdentically`, `v1FileWithV2KeyLoadsWithWarning`;
    - `v2UnknownKeyRefusedWithPathAndNewerBrahmaHint`, `duplicateKeyRefusedInV2WarnedInV1`;
    - `oneBadFileDoesNotDropOthers`, `v2RequiresFamilyAndHandbook`;
    - `legacyModelNamesDecodeToClasses`, `computedModelsAreClaudeFamilies`;
    - `functionsEncodeAsObject`, `functionsMustResolve`;
    - `sourceHostsExactOnly`, `packCannotPinURL`;
    - `checkTemplateWithCheckKitRefused`, `ownerGateNeedsClaimableLeaf`;
    - `rubricBounds`, `runtimeRefusedUntilProv`, `draftKeyRefused`;
    - `sourcePolicyOnlyMaxFileMB`, `recurringValidatedButInert`.
  - `PackFunctionsTests`:
    - `softwareRolesForCEOandCTOUnchanged`;
    - one test per call site with a v2 pack whose `functions.cto = ["chief"]` and which has no `cto` role: `setMainCheckAllowedForFunctionCTO`, `reviewerFallbackUsesFunction`, `auditFallbackUsesFunction`, `escalationUsesFunctionCEO`, `successionUsesFunctionCEO`, `architectureChannelUsesFunction`, `orgGeneratorLeadExecUsesFunction`, `repoImportAssigneeUsesFunction`, `releaseRescindNotifiesFunctionCTO`, `mapTierUsesFunction`;
    - `webReadPresetUsesAccessAndApprovedHostsOnly` (a suggested but unapproved host is not served);
    - `defectTypeUsed`, `surveyTypeUsed`.
  - `PackValidateCommandTests`, `SourcesCommandTests`: `refusedInsideAgentTurn`, `addNeedsOwnerShell`, `addSuggestedCopiesPackList`.
- [ ] **Step 3:** FAIL. **Step 4:** Implement. Each call-site edit is the one-token swap `rolesCovering("x")` → `roles(for: .x)`, keeping its existing fallback.
- [ ] **Step 5:** PASS, with `PackTests`, `OrgGeneratorTests`, `DigestGoldenTests`, `ReviewTests`, `PresetTests`, `OrgStoreTests`, `MapControllerTests`, `PublicSurfaceTests`, `ModuleGraphTests` and the unit tier. **Digest and role-card goldens unchanged.**
- [ ] **Step 6: Commit** `feat(packs): schema v2 (strict, isolated per file), model classes, engine functions; software golden-identical`.

---

### Task CONT-2: `BrahmaCheckKit`, `brahma-check`, the kit floor on every path; kernel commit K-C1 (security)

**Files:**
- Create:
  - `Sources/BrahmaCheckKit/{Kit,KitCatalog,KitConfig,KitResultFile,FetchList,Markdown,Tokenize,Normalize}.swift`
  - `Sources/brahma-check/main.swift`
  - `Sources/BrahmaCore/Kits/{KitFloor,KitRunner,KitResults}.swift`
  - `Tests/BrahmaCheckKitTests/{KitConfigTests,KitResultFileTests,MarkdownTests}.swift`
  - `Tests/BrahmaCoreTests/KitFloorTests.swift`, `Tests/BrahmaSafetyTests/KitPurposesPolicyTests.swift`
- Modify:
  - `Package.swift`, `scripts/make-app.sh` (`brahma-check` into `Contents/Helpers/`), `module-graph.json`.
  - **K-C1 (own commit):** `BrahmaSafety/Policy/Purpose.swift` (`Purpose.kit`, `.citeMatch`, `.edition`; their `PurposePlaces`) and `Policy/SandboxPolicyFactory.swift`. `.check` is untouched.
  - `Orchestrator+Checks.swift:75–200` (the §4.2 order).
  - `Store+Verification.swift:191–255` (a kit type always gets a run), `:398` (`finishVerification` writes `kitRunResult`).
  - `Store+Leases.swift:132–148`, `Store+WorkItems.swift` (create and update: `kitParams`, freeze, provenance flag, the type-change refusal at :266).
  - The verification run and the item: `kitConfigHash`. A hash change re-verifies the item at the same round, with no charge and no `snapshotTamper`.
  - `MCP/WorkTools.swift` (`kit_params` on create and update).
  - `Work/Review.swift:72` (the rule table in the digest, inside the untrusted block).
  - `Migrations+Cont.swift` (`vCONT-kit`).
  - `ChangeTopics.map`.

**Interfaces:**
- **`BrahmaCheckKit` (pure):** `Kit` protocol (`id`, `rules`, `validate(args:defaults:)`, `run(_:) -> [RuleResult]`), `KitCatalog.v1`, `KitConfig` (strict), `RuleResult { rule, file?, line?, outcome: pass|fail|inconclusive, message ≤ 300 }`, `KitResultFile`, `FetchList`.
- **`brahma-check`:**
  - `run --config <file> --out <file>`: exit 0 when everything passes, 1 on any fail, 3 when inconclusive;
  - `spell-report`;
  - `match`;
  - `--rules`.

  It is located by `HelperBinary.verifySibling` (`Sources/BrahmaSafety/Helper/HelperBinary.swift:66–75`).
- **Engine:**
  - `KitFloor.compose(pack:type:item:mainTree:toolchains:) throws -> KitInvocation { config, configSha, kitDir, tools }`;
  - `KitRunner.run(invocation, checkout:) async -> KitOutcome`, which spawns only by argv and kills the process group before every read.
- **K-C1 factory rules:**
  - Network is `.none`, hard-coded for all three purposes.
  - `runsAgentCommands == false`, so none of them is Full-eligible.
  - `tools`: engine-verified directories, not inside any workspace, not the home root, not `/`; ≤ 8.
  - `kit`: the checkout is read-only and `kitDir` is the only writable place.
  - `citeMatch`: no checkout and no workspace.
  - `edition`: the export is read-only and `out` writable.

- [ ] **Step 1: Write the failing tests.**
  - `KitPurposesPolicyTests`:
    - `networkAlwaysNone`, `neverFullEligible`;
    - `kitCheckoutReadOnly`, `citeMatchHasNoWorkspace`;
    - `toolsRules`;
    - `readsDenyDefault`: a read of `/etc/hosts`, an absolute image path, or a path under the user home is refused for all three purposes. Only the places, the tools, the system runtime and the engine cache place are readable;
    - `checkPurposeUnchanged` (a byte-identical render of today's `.check`).
  - `KitFloorTests`:
    - `floorRunsOnSubmitRecheckAndQueueCheck`, `kitTypeWithoutCheckSpecGetsARun`;
    - `agentCommandCannotReplaceFloor`, `agentCommandCannotWriteKitDir`;
    - `groupKilledBeforeResultsRead` (a straggler writes after exit; the engine ignores it);
    - `configHashUsesToolVersionNotPath` (a Homebrew move does not change it; a version bump does);
    - `configChangeReverifiesSameRoundNoCharge` (a pack update: same round, not tamper, no retry charged, review not reset);
    - `paramsValidatedFrozenAfterStart`, `selfSetParamsFlagged`, `typeChangeRefusedAfterStart`;
    - `kitInputsReadFromMain`, `styleItemReadsOwnInputs`, `styleItemOutsideInputsRefused`, `noStyleFilesOnMainIsInfoRow`;
    - `outsideKitPathsChangeFlagged`, `nonUtf8SourceFailsEncodingRule`;
    - `inconclusiveExit3`, `oversizeResultWithheld`;
    - `tableInDigestIsUntrusted`.
  - `KitConfigTests.strictDecode`, `KitResultFileTests.capsAndSanitize`.
- [ ] **Step 2:** FAIL. **Step 3:** Write K-C1 first as its own commit (`feat(safety): kit, citeMatch and edition purposes, no network (K-C1)`) and get its Fable-high review. It lands on `main` alone right after that review, and every lane rebases onto it. No CONT sub-lane runs meanwhile. Then build the rest, driven by a test-only kit `noop`.
- [ ] **Step 4:** PASS, with `SandboxPolicyFactoryTests`, `PolicyRenderPropertyTests`, `ReviewTests` and `DigestGoldenTests` (unchanged without kits), plus the unit and process tiers.
- [ ] **Step 5: Commit** `feat(checks): BrahmaCheckKit, brahma-check and the engine kit floor on every verification path`.

---

### Task CONT-3: Text kits: `words`, `style`, `structure`, `spell`

**Files:** Create `Sources/BrahmaCheckKit/Kits/{Words,Style,Structure,SpellExtract,SpellReport}.swift`, `Tests/BrahmaCheckKitTests/{WordsTests,StyleTests,StructureTests,SpellTests}.swift`, and fixtures. Modify `KitCatalog.v1` and `KitRunner` (the Hunspell step).

**Rules:**
- **`words`:** `words.min`, `words.max`, `words.total` (prose-only: code, front matter, references and tables are excluded).
- **`style`:** `style.banned-phrase`, `style.reading-level` (Flesch–Kincaid with a pinned syllable heuristic), `style.sentence-length`.
- **`structure`:** `structure.front-matter`, `structure.heading-start`, `structure.no-skipped-levels`, `structure.max-depth`, `structure.require`, `structure.outline`, `structure.encoding` (UTF-8 only).
- **`spell`:** `spell.unknown-word`. `SpellExtract` writes `^`-prefixed lines and skips code, URLs, citation keys and `style/words.txt` (read from `main`, R6). The engine runs `hunspell -a` under `kit` (§4.2 step 5). `SpellReport` maps the output back to file and line. When the tool is missing, the result is `spell.toolchain` inconclusive.

- [ ] **Step 1:** Write failing tests: **one passing and one failing fixture for every rule**, plus `readingLevelKnownSamples`, `proseOnlyExcludesCode`, `spellInputLinesCaretPrefixed` (a line starting `*`, `@`, `#`, `~`, `+`, `-` or `!` cannot act as a Hunspell command), `spellSkipsCitationKeys`, and `KitFixtureCoverageTests` (every `KitCatalog.v1` rule has both fixtures). Hunspell runs are `.processTier` (`REQUIRE_TOOLCHAINS=1` makes a missing Hunspell fail them).
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS. **Step 5: Commit** `feat(kits): words, style, structure and spell with per-rule fixtures`.

---

### Task CONT-4: `links`, `cite`, approved source hosts; kernel commit K-C2 `sourceFetch`; the matcher (security)

**Files:**
- Create:
  - `Sources/BrahmaCheckKit/Kits/{Links,Cite,Match}.swift`
  - `Sources/BrahmaSafety/Helper/Ops/SourceFetchOp.swift`
  - `Sources/BrahmaCore/Kits/{SourceFetcher,SourceHosts,QuoteMatcher}.swift`, `Sources/BrahmaCore/Store/Store+SourceHosts.swift`
  - `Tests/BrahmaCheckKitTests/{LinksTests,CiteTests,MatchTests}.swift`, `Tests/BrahmaSafetyTests/SourceFetchOpTests.swift`, `Tests/BrahmaCoreTests/{SourceFetchTests,SourceHostsTests}.swift`
- Modify:
  - **K-C2 (own commit):** `Policy/Purpose.swift:60–74` (`HelperOp.sourceFetch`, placeless), `Helper/HelperLimits.swift:99–113` (wall time; FSIZE 5 MiB plus headers), `Helper/HelperServer.swift:71–131`, `Helper/HelperProtocol.swift:110–115` (refusal codes), `Policy/SandboxPolicyFactory.swift:138–182` (tools: curl only; network: the one host), and the pinned-op-list tests.
  - `Model/Ask.swift` (`AskKind.sourceHosts`, reserved), `Store+Asks.swift:415`.
  - `Orchestrator+Checks.swift` (network phase).

**Interfaces:**
- `SourceFetchArgs { curl, proxyPort, host, path, maxBytes }` and `SourceFetchResult { status, contentType, charset?, location?, bytes, sha256, cut }`.
  - The argv is `httpsProbe`'s fixed one plus `--max-filesize`, `-o out/body` and `-D out/headers`, with `--max-redirs 0`.
  - The proxy port is an `EgressProxy` allowing only `host:443`.
  - The `location` header comes back raw (≤ 2000 bytes) and only the engine parses it.
- `SourceHosts.allowed(host, company) -> Bool` checks the approved list and active web grants. `SourceHosts.fileBatchAsk(hosts, runId)` merges into an open ask, if any.
- `SourceFetcher.verify(list:company:) async -> [UrlOutcome]` runs the hop loop (R5), with the concurrency and daily caps. Bodies live only in `<home>/run/kit/<runId>/fetch/` and are removed with the run.
- `QuoteMatcher` runs `brahma-check match` under `citeMatch`. PDF bodies first go through `PDFTextReader` (CONT-10).
- **`cite` rules:** `cite.key-resolves`, `cite.entry-fields`, `cite.manuscript-quote-listed`, `cite.uncited-number`, `cite.require-quotes`, `cite.offline` (the main-check mode) and `cite.quote-in-source`.
- **`links` rules:** `links.resolves` (including the fetch-list cap message) and `links.https-only` (a warning row).

- [ ] **Step 1: Write the failing tests.**
  - `SourceFetchOpTests`:
    - `privateTargetsRefused` (10.0.0.1, 127.0.0.1, ::1, 169.254.169.254, a rebinding name);
    - `ipLiteralPortUserinfoRefused`;
    - `bodyCapCutsByFlagAndFSIZE`;
    - `noRedirectFollowedInOp`;
    - `unknownKeysRefused`.
  - `SourceHostsTests`:
    - `unapprovedHostNeverFetched`, `oneBatchedAskPerRun`, `openAskMerged`;
    - `approveAddsHosts`, `declineFails`;
    - `ownerExactCompanyOrRoleGrantCounts`, `presetWildcardAndAgentGrantsDoNotCount`;
    - `runParkedUntilAskDecided` (no retry spent; approve resumes; expiry → inconclusive once);
    - `redirectHostListedInAskAsGatedText`;
    - `presetsCannotDecide`, `agentCannotFileSourceHostsAsk`.
  - `SourceFetchTests`:
    - `everyHopChecked` (a redirect to an unapproved host gives `hostNotApproved`, and that host is not fetched);
    - `relativeLocationResolved`, `locationUserinfoOrPortRefused`;
    - `fiveHopsThenRedirectLimit`;
    - `outcomeTable`, `charsetHandling`, `dailyCapInconclusive`;
    - `noBodyBytesOutsideKitDir` (sentinel scan of the DB, logs, events, notices, digests and cards);
    - `redirectOnlyHostRecorded` (a sentinel in a redirect's path or query appears nowhere; its host appears only in the ask).
  - `CiteTests` and `LinksTests`: both fixtures for every rule; `numbersExemptions`.
  - `MatchTests`: `normalizationTable`, `homoglyphNotFound`, `htmlScriptStyleDropped`, `minChars`, `oversizeRefused`.
- [ ] **Step 2:** FAIL. **Step 3:** Write K-C2 as its own commit (`feat(safety): helper op sourceFetch (K-C2)`), get its Fable-high review, and land it on `main` alone right after that review, when no other lane's kernel commit is in flight. Every lane rebases onto it. Then build the rest.
- [ ] **Step 4:** PASS. `.liveTier` `LiveCite/realSources` is the owner's run (OWN-22c).
- [ ] **Step 5: Commit** `feat(kits): links and cite against owner-approved source hosts; page text stays in the kit directory`.

---

### Task CONT-5: Toolchain detection, owner notices, dictionary install

**Files:**
- Create: `Sources/BrahmaCore/Toolchains/{ToolchainRegistry,ToolchainLocator,DictionaryInstaller,Store+Toolchains}.swift`, `Sources/brahma/ToolchainCommands.swift`, `Tests/BrahmaCoreTests/{ToolchainLocatorTests,DictionaryInstallTests}.swift`, `Tests/BrahmaCLITests/ToolchainCommandTests.swift`
- Modify: `BrahmaFoundation/Paths.swift` (`toolchainsDir`), `Engine/Doctor.swift` (`toolchains`), `Migrations+Cont.swift` (`vCONT-toolchains`: `toolchainInstall(id, version, path, sha256s JSON, installedAt, verifiedAt)`), `ChangeTopics.map`, `docs/research/x3-0-licences.md` (the dictionary row verified, with a date), the ledger (R15)

**Interfaces:**
- `ToolchainPin { id, minVersion, versionArgv, versionRegex, licenceSPDX, homebrewFormula?, files?: [(url, sha256, size)] }`, for `pandoc`, `typst`, `hunspell` and `hunspell-dict-en_US`.
- `ToolchainLocator.resolve(id) -> Result<ResolvedToolchain, ToolchainMissing>`.
- `DictionaryInstaller.install()` follows R15.
- The notice follows R16.

- [ ] **Step 1:** Write failing tests:
  - `ToolchainLocatorTests`: `homebrewFoundWhenVersionOK`, `oldVersionIgnored`, `unsafeDirIgnored`, `workspaceShadowRefused`, `probeUnderKitPurpose`, `probeHangKilled`, `missingIsInconclusiveAndOneNotice` (two companies, one notice), `noticeClearedOnDetect`.
  - `DictionaryInstallTests` (with `FakeDownloader`): `shaMismatchRefused`, `redirectRefused`, `oversizeCutByRunner`, `onlyPinnedHost`, `installedReadOnly`, `licenceStored`, `ownerShellOnly`.
  - `ToolchainCommandTests`: `refusedInsideAgentTurn`.
- [ ] **Step 2:** FAIL. **Step 3:** Verify the dictionary pin at the source (OWN-22b records the live run), then implement. **Step 4:** PASS. **Step 5: Commit** `feat(toolchains): owner-installed detection, owner notices, pinned dictionary install`.

---

### Task CONT-6: The `build` rule; pandoc + typst; defaults sanitizer; VM image

**Files:**
- Create: `Sources/BrahmaCheckKit/{EditionArgv,DefaultsSanitizer}.swift`, `Sources/BrahmaCheckKit/Kits/BuildOutputs.swift`, `Tests/BrahmaCoreTests/DefaultsSanitizerTests.swift`, `Tests/BrahmaCheckKitTests/BuildTests.swift`, `Tests/Fixtures/kits/build/**` (`book.yaml`, `manuscript/`, `sources/references.yaml` with `quotes`, `editions/{pdf,epub}/defaults.yaml`, a typst template)
- Modify: `KitRunner` (the build step, §4.2 step 6), `ToolchainRegistry` (min versions from the spike), `images/linux/Containerfile` (added by VM; pinned Linux arm64 pandoc and typst with sha256, covered by VM's `ContainerfilePinTests`, so agents can preview a build inside their turn; coordinated with the VM lane owner)

**Interfaces:** the rules are `build.edition` and `build.all-editions`; a rule passes when the exit code is 0 and the declared outputs are non-empty. `EditionArgv` is shared with CONT-9. `DefaultsSanitizer` keeps the R19 key allow-list.

- [ ] **Step 1:** Write failing tests:
  - Process tier, skipped without pandoc or typst unless `REQUIRE_TOOLCHAINS=1`: `pdfViaTypstBuilds`, `epubBuilds`, `missingOutputFails`, `networkDeniedDuringBuild`, `typstPathIsAbsoluteEngineAdded`.
  - `quotesFieldAcceptedByPandoc`, which decides R12.
  - `DefaultsSanitizerTests`: `filtersRefused`, `luaFiltersRefused`, `pdfEngineRefused`, `extractMediaRefused`, `dataDirRefused`, `absoluteOrDotDotRefused`, `customLuaWriterRefused` (`to: ./w.lua`, `writer:`), `readerWriterKeysRefused`, `fromToRestrictedToList`, `allowedKeysKept`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS. **Step 5: Commit** `feat(kits): build rule with pandoc and typst, sanitized defaults; VM image gains pandoc and typst`.

---

### Task CONT-7: Size policy (v2 opt-in) and the submit backstop

**Files:**
- Create: `Sources/BrahmaCore/Blobs/SizePolicy.swift`, `Tests/BrahmaCoreTests/SizePolicyTests.swift`
- Modify: `Git/GitWorkspace+HelperCommit.swift:57–80` (`verifyCommit` path), `MCP/WorkTools.swift:580–672` (the refusal text)

**Interfaces:**
- `SizePolicy.limit(pack:) -> Int?`. It is nil when the pack has no `sourcePolicy`, which covers the software pack.
- When a limit is set and a file in the item's range is over it, the submit is refused with: "`<path>` is <n> MB, over this company's <m> MB limit. Remove it and rewrite your branch; large binaries are not supported for this pack yet." The engine never rewrites agent history.

- [ ] **Step 1:** Write failing tests: `noSourcePolicyNoLimit` (software is unchanged), `overLimitRefused`, `limitFromPack`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS. **Step 5: Commit** `feat(work): per-pack size policy and fail-closed submit backstop (v2 opt-in)`.

---

### Task CONT-8: Fail-closed owner sign-off, `gatedPaths`, rubrics (security)

**Files:**
- Create: `Sources/BrahmaCore/Work/{SignOff,Rubric}.swift`, `Sources/BrahmaCore/Store/Store+SignOff.swift`, `Sources/BrahmaCore/MCP/CompanyTools+Schema.swift` (`arrayProp`, `objectProp`), `Sources/BrahmaAppModel/Inbox/SignOffCard.swift`, `Sources/BrahmaApp/Views/SignOffCardView.swift`, `Tests/BrahmaCoreTests/{SignOffTests,RubricTests}.swift`, `Tests/BrahmaAppModelTests/SignOffCardTests.swift`
- Modify:
  - `Model/Ask.swift` (`AskKind.signOff`, reserved).
  - `Store+Review.swift:163–185` and `:200–265`.
  - `Store+MergeQueue.swift:7–20` (`MergeEnqueueFacts.changeId`), `:117` (the predicate), `:155`, `:200` (`adoptUnqueuedApprovals` through the predicate).
  - `Store+Merge.swift:278–330` (`.rebased(head)`: calls `carrySignOffThroughRebase` beside `carryTaintThroughRebase`), `Refs/RefTaint.swift:988` (pattern), the landing path (records `signOffLandedCommit`).
  - `Store+Audit.swift:204–232`, `Store+Asks.swift:415`, `Store+AskLifecycle.swift` (rescind re-holds).
  - `Store+WorkItems.swift:266`.
  - `MCP/ReviewTools.swift:6–71`, `Work/Review.swift:72`.
  - `Sources/brahma/InboxCommands.swift`, `BrahmaAppModel/Inbox/LiveCards.swift`, `BrahmaApp/Views/InboxView.swift` (one `case` each).
  - `Migrations+Cont.swift` (`vCONT-rubric`: `rubricScore(itemId, round, n, pass, evidence, reviewerId)`), `ChangeTopics.map`.

**Interfaces:**
- `SignOff.required(type:pack:changed: [ChangedPath]?) -> Bool`. A nil `changed` means the paths are unknown, so the result is true. `ChangedPath` carries both the old and the new path. Matching is case-folded and NFC, with `--no-renames`.
- `SignOff.changeId(git:commit:) throws -> String` (`git patch-id --stable` over the `--no-renames --full-index` diff from the merge base).
- `SignOff.satisfied(item:facts:) -> Bool`.
- `Store.carrySignOffThroughRebase(item:rebased:)`.
- `Store.fileSignOff`.
- The `review` tool takes `rubric`.

- [ ] **Step 1: Write the failing tests.**
  - `SignOffTests`:
    - `enqueueRefusedWithoutApproval`, `adoptGoesThroughPredicate`;
    - `alreadyInMainWaitsForSignOff`, `autoMergeNeverForSignOffRequired`;
    - `gatedPathCaseVariantHeld`, `gatedPathRenameOutHeld`, `unknownPathsHeld`;
    - `approvalKeyedToRoundAndChange`, `newRoundVoidsCard`;
    - `rebaseRecheckKeepsApproval`: drives the real `.rebased(head)` path in `Store+Merge.swift`; `main` moved, the item's change is unchanged, the item re-checks and lands with no new ask;
    - `rebaseChangingOwnChangeRefilesAsk` (a conflict resolved inside `outline.md`: the approval is voided, a fresh ask is filed and the owner notified, never held silently);
    - `changeIdUncomputableHolds`;
    - `packUpdateWhileHeldForSignOff` (the kit config changes while the card is open: the item re-verifies at the same round; when the re-run passes the existing approval still lands it; when it fails it goes back, unlanded);
    - `landedCommitRecorded`;
    - `approveQueues`, `returnSendsBackWithNote`, `rescindBeforeLandingReholds`;
    - `presetsCannotDecide`, `agentCannotFileSignOff`;
    - `noPRBeforeSignOffInPRMode`;
    - `typeChangeRefusedOnceStarted`;
    - `kitInputAndSelfSetParamsNeverAutoMerge`.
  - `RubricTests`: `approveRefusedWithFail`, `approveRefusedWithMissing`, `evidenceBoundsAndRedaction`, `requestChangesNeedsScores`, `noRubricTypeUnchanged`, `scoresStoredPerRound`.
  - `SignOffCardTests`: `showsScoresAndTable`, `noFetchedText`, `gatedTextUnderPlanG`, and a CLI test for the inbox line.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS, with `ReviewTests`, `MergeQueueTests`, `Outcomes/ClientConfigWatchTests`, the PR landing tests and `DigestGoldenTests` (unchanged for software), plus the unit and process tiers.
- [ ] **Step 5: Commit** `feat(review): fail-closed owner sign-off at enqueue and scored rubrics`.

---

### Task CONT-9: Editions (security)

**Files:**
- Create: `Sources/BrahmaCore/Editions/{EditionBuilder,Store+Editions}.swift`, `Sources/BrahmaCore/Org/EditionCommand.swift`, `Sources/BrahmaCore/MCP/ContentTools.swift` (`build_edition`), `Tests/BrahmaCoreTests/{EditionTests,EditionCommandTests}.swift`, `Tests/BrahmaCLITests/ReleaseEditionCommandTests.swift`
- Modify: `Org/IndustryPack.swift:5–34` (the `content` group, one appended line), `Safety/Taint.swift`, `MCP/CompanyTools.swift` (one line each), `Sources/brahma/ReleaseCommands.swift:25–28`, `Store+Release.swift` (shared numbering), the app Releases list (a kind column and the EPUB card), `Migrations+Cont.swift` (`vCONT-editions`), `ChangeTopics.map`, and CHAN's `PolicyContext.build` once CHAN has merged (it reads `editionProducer`; if CHAN merges second, CHAN does it)

**Interfaces:** `EditionCommand.tokenize` (R19), `EditionBuilder.build(company:recipe:commit:)`, `Store.recordEdition` (sets `signedOff` per R20 and writes `editionProducer` rows: for each input path, the item whose landed change last touched it, from the item-landing records, and the sessions that wrote those commits, from the commit authorship and taint records; an unattributable path records an `unknown` producer that CHAN treats as tainted), `build_edition`, `brahma release edition`, `brahma release export`.

- [ ] **Step 1:** Write failing tests:
  - `EditionCommandTests`: `tokenizerTable`, `flagAllowList`, `refusedFlagsAtValidateAndRun`, `customLuaWriterRefused` (`-t ./w.lua`, `-f lua/r.lua`), `fromToRestrictedToList`.
  - `EditionTests`:
    - `commitMustBeOnMain`, `noNetworkDuringBuild`;
    - `outputsOutsideOutRefused`, `outputCapEnforced`;
    - `numbersSharedWithReleases`;
    - `draftUnlessInputTreeEqualsSignedOff`: compared with `signOffLandedCommit`. A change outside `inputs` keeps the edition signed off, a change inside makes it a draft, and a manuscript rebased before landing is still signed off;
    - `producersRecordedPerInput`, `unattributedInputIsUnknownProducer`;
    - `toolchainVersionsRecorded`;
    - `exportDraftNamedAndWarned`, `exportRefusesProtectedTargets`;
    - `buildEditionRoleGated`.
  - `ReleaseEditionCommandTests.refusedInsideAgentTurn`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS. **Step 5: Commit** `feat(editions): local PDF and EPUB editions as R-<n>, draft unless signed off, export to a folder`.

---

### Task CONT-10: EPUB (kernel commit K-C3) and `brahma-pdf --text`

**Files:**
- Create: `Sources/BrahmaCore/Refs/PDFTextReader.swift`, `Tests/BrahmaSafetyTests/EpubKindTests.swift`, `Tests/BrahmaCoreTests/PDFTextReaderTests.swift`
- Modify: **K-C3:** `BrahmaSafety/Artifacts/ArtifactKinds.swift:62–97` (one row). Also `Refs/SecretGate.swift:108`, `Sources/brahma-pdf/main.swift` (`--text`), `Refs/SandboxedPDFReader.swift` (calls the new mode under the **unchanged** `.pdfReader` profile, `SandboxPolicyFactory.swift:107–108`), and `BrahmaAppModel/Preview/FileBody.swift:41–60` (an EPUB shows the file card)

- [ ] **Step 1:** Write failing tests: `epubSniffedAsZipAndGuarded` (a bomb is refused), `epubSecretScanned`, `epubShownAsCardNeverRendered`, `textModeBoundedAndPaged`, `anomalousPdfRefused`.
- [ ] **Step 2:** FAIL. **Step 3:** Write K-C3 as its own commit (`feat(safety): epub as a zip-guarded document extension (K-C3)`), get its Fable-high review, and land it on `main` alone right after that review, when no other lane's kernel commit is in flight. Every lane rebases onto it. Then build the rest.
- [ ] **Step 4:** PASS, including the process tier. **Step 5: Commit** `feat(preview): EPUB file card; brahma-pdf page text for citations`.

---

### Task CONT-11: The content pack; engine wording; item editor types

**Files:**
- Create: `Sources/BrahmaCore/Org/ContentPack.swift`, `Tests/BrahmaCoreTests/{ContentPackTests,ContentFlowTests}.swift`
- Modify: `docs/packs/content.json` (v2), `docs/packs/README.md` (imported; rev 2 rulings), `Org/IndustryPack.swift:323` (`builtin` adds content), the wording rows the CONT-0 sweep marked (§2 rows 48–57 and 60; software strings unchanged), `ItemForm.swift:6`, `ItemEditorSheet.swift:18` (types from the pack), `ItemCommands.swift:167` and `OwnerTools.swift:340` (the default type), `CompanyCommands.swift` (prints `channelsSuggested` and `brahma sources <co> add --suggested` after a content company is created)

**The pack:**
- **Roles (8):**
  - editor-in-chief: holds `functions.ceo` and `functions.cto`;
  - deputy-editor: the director;
  - managing-editor: team lead;
  - writer: member;
  - researcher;
  - fact-checker;
  - copy-editor: support;
  - layout-designer: trigger role.

  Tool lists are built from `CompanyToolNames` groups, the same way `SoftwarePack` builds them. The editor-in-chief, the managing editor and the layout designer also get the `content` group. Prompts stay at most 5000 characters and end with `STATUS:`. Playbooks stay at most 2500 characters, and the researcher's includes R31.
- **Item types (9):** R33. `outline` and `final-manuscript` are owner-gated with rubrics. `style-guide` is `styleItemType`.
- **Pack-level settings:**

  | Field | Value |
  |---|---|
  | `kitDefaults` | The draft's, minus the cut rules and the engine-fact keys |
  | `editions` | `pdf`, `epub` |
  | `toolchains` | Ids only |
  | `access` | `webRead` researcher and fact-checker; `sourceHosts` suggestions: en.wikipedia.org, doi.org, arxiv.org, www.ncbi.nlm.nih.gov, pubmed.ncbi.nlm.nih.gov, data.worldbank.org, www.census.gov, www.bls.gov, ourworldindata.org, www.who.int, www.oecd.org, eur-lex.europa.eu, www.gutenberg.org, archive.org, journals.plos.org |
  | `mainCheck` | Per R24 |
  | `askLabels` | Per R26 |
  | `itemFunctions` | Per R25 |
  | `sourcePolicy` | `{maxFileMB: 25}` |
  | `autoMergePaths` | `research/`, `notes/` (R29) |
  | `channelsSuggested` | Email only, for now |
  | `handbook` | 8 sections |
  | `reservedCategories` | `rights` |

- [ ] **Step 1: Write the failing tests.**
  - `ContentPackTests`:
    - `validatesAsV2`;
    - `jsonEqualsSwiftPack` (tool lists regenerated from the groups);
    - `everyPromptEndsWithStatus`;
    - `functionsResolveToEIC`;
    - `ownerGatesExactlyOutlineAndFinal`;
    - `writerNotInWebRead`;
    - `orgAt5_8_12_25Agents`;
    - `editionCommandsPassAllowList`.
  - `ContentFlowTests` (`ScriptedTurnRunner`, fake toolchains, a fake fetcher, **taint modelled**):
    - The flow:
      1. Brief.
      2. Outline, held and then signed off.
      3. A research brief by a tainted researcher. It is **reviewed, not auto-merged**, and the reviewer stays unmarked (R30).
      4. An unapproved host triggers one batched ask, which the owner approves.
      5. Two sections, with green kits and rubric review.
      6. Fact-check.
      7. Copyedit.
      8. A style-guide change.
      9. Final manuscript, held and then signed off.
      10. `build_edition pdf` and `epub`, both `signedOff`.
      11. A later section change makes the next edition a `draft`.
      12. `release export`.
    - The assertions:
      - no page text and no redirect path appears anywhere;
      - no software item type is used;
      - every agent-facing refusal uses content wording.
  - App: `itemEditorTypesFromPack`, `softwareTypesUnchanged`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS, with the unit and process tiers. **Step 5: Commit** `feat(packs): the content pack (v2) with content wording for agents`.

---

### Task CONT-12: Recurring items — **moved after DOG-2** (controller cut)

The `recurring` schema field is validated in CONT-1 and inert. The rev 1 design stands for the later task:
- an `EngineTimer`-backed schedule;
- a `pathsChanged` pre-check;
- owner-enabled only;
- 0 turns when idle (spec §10 row 1 (4));
- its own migration group.

---

### Task CONT-13: Software `family`; golden; red team; docs; final review

**Files:**
- Create: `docs/runtimes/content.md`, `.superpowers/sdd/planCONT/redteam.md`
- Modify: `Org/SoftwarePack.swift:481` (`family: .software`), `README.md` (one "Content companies" section), §14 with the final test ids

- [ ] **Step 1:** Re-run `SoftwareGoldenTests` (re-recorded on the current base if CHAN merged first), `DigestGoldenTests`, `OrgGeneratorTests` and `PackTests`. Expected: identical, and the version is still 6.
- [ ] **Step 2: Red team (Opus, high; findings reviewed by Fable high).** Work through §11 and record every attempt and its outcome. Fix each finding with a test, or get a controller ruling. **The screens part needs the Mac unlocked and awake (OWN-24a).**
- [ ] **Step 3: Full verification:**
  - `swift build` (all targets, release too);
  - `REQUIRE_TOOLCHAINS=1 scripts/test.sh all --report` under the full-suite lock (OWN-22a, with pandoc, typst and hunspell installed);
  - `scripts/golden-path.sh` (added by POL);
  - `scripts/make-app.sh debug && scripts/smoke-app.sh` (`brahma-check` is in `Contents/Helpers/`);
  - `scripts/redteam-outcomes.sh`;
  - owner-shell `brahma doctor` on a throwaway home.
- [ ] **Step 4: Final review (Fable high)** against spec §8.3, decisions 7 and 19, Q7, Q8 as amended (R15) and §8 here.
- [ ] **Step 5: Commit** `docs: content pack owner doc; CONT red-team record`. Then squash-merge after a backup bundle. The K-C commits are already on `main`.

---

## 11. Red-team list (CONT-13 Step 2)

1. **Pack files.**
   - v2 typos and duplicate keys.
   - A v1 file carrying v2 keys must still load, with a warning.
   - One bad file among good ones.
   - A pack naming a URL, sha or version for a toolchain.
   - An edition command carrying `;`, `$( )` or backticks, or carrying `--lua-filter` or `--pdf-engine`.
   - A 10 MB pack.
   - An agent writing to `<home>/packs`.
2. **Kit floor.**
   - The agent command set to `true`, or forging the result files.
   - A process that forks to write after exit.
   - `kitParams` set by the implementer, or changed after start.
   - A type change.
   - Emptying `banned.txt` inside a section item, which is read from `main` and flagged.
   - Skipping the floor on a rebase or queue check.
   - An item with no `checkSpec`.
   - Hostile Markdown: deep nesting, a 50 MB line, non-UTF-8 text.
   - Hunspell command injection through words starting with `*`, `@`, `#` or `!`.
3. **Fetch.**
   - Private or loopback targets; DNS rebinding.
   - Redirects to an unapproved host, to `localhost`, to `http:`, to another port, or carrying userinfo; a relative `Location` with `..`.
   - IPv6 or decimal IP literals; IDN homographs of approved hosts.
   - A 5 GB body; slowloris; redirect loops.
   - 10,000 URLs.
   - Flooding the batched ask.
   - Approving a host while a run is in flight.
4. **Taint.**
   - A sentinel planted in a fetched page must not appear in any row, log, notice, event, digest, card or prompt.
   - Redirect paths and queries must never appear; a hop's host appears only in the `sourceHosts` ask, as gated text.
   - An injection inside a title or URL must render as gated text in an untrusted block.
   - The reviewer must stay unmarked (R30).
5. **Quote integrity.**
   - A quote of 19 characters.
   - Homoglyphs, splices across paragraphs, whitespace tricks.
   - A quote only inside `<script>`.
   - A PDF whose text layer differs from what it shows (a documented limitation).
6. **Owner gate.**
   - Auto-merge, `completeIfAlreadyInMain`, `adoptUnqueuedApprovals`.
   - A section item editing `Outline.md` or `outline.md` through a rename.
   - Unknown paths.
   - A stale round.
   - A preset or an agent deciding `signOff` or `sourceHosts`.
   - A PR opened in PR mode before sign-off.
   - Approving a rubric that has a failing criterion.
   - A secret inside the evidence text.
7. **Toolchains.**
   - A fake `pandoc` in a workspace directory on PATH.
   - A group-writable Homebrew directory.
   - A version probe that hangs or forks.
   - A dictionary download with a sha mismatch, a redirect, or an oversized body.
   - Dictionary files swapped after install.
8. **pandoc and typst.**
   - Defaults-file filters, `extract-media`, `data-dir`.
   - typst `read("/etc/passwd")` or `image("../../…")`.
   - Remote images.
   - Writing outside `out/`.
   - A 30-minute build.
   - A font cache outside the allowed places, per the CONT-0 spike.
9. **Editions and export.**
   - A commit that is not on `main`.
   - Export targets: `~/Brahma`, a workspace, the data home, a symlink, a non-empty folder.
   - A hash mismatch.
   - A draft presented as signed off.
10. **Functions refactor.** `functions.cto` naming an individual contributor (allowed; `brahma pack validate` prints it). Also the software goldens.
11. **Web read.** An unapproved suggested host reached through the preset; a tainted researcher's ask.
12. **Cross-lane.** A CHAN email attaching a draft edition (its card says "draft"); DLP covering edition files.

## 12. Owner actions

| # | Step | Needed by | When |
|---|---|---|---|
| OWN-21 | Review `content.json` and the PRE-7 report. **Delegated on 2026-12-17; the rulings here stand in for it.** | CONT-0 | Done by delegation |
| OWN-22 | `brew install pandoc typst hunspell` before CONT-3/CONT-6 live runs. | CONT-3, CONT-6, DOG-2 | Phase 8 |
| OWN-22a | Pre-merge run with `REQUIRE_TOOLCHAINS=1` (toolchain skips become failures). | CONT-13 | Phase 8 |
| OWN-22b | Live run of the dictionary download and pin verification: `brahma toolchains install hunspell-dict-en_US`, with the sha256 values checked against the pin. | CONT-5 | Phase 8 |
| OWN-22c | Approve the content company's source-host list (`brahma sources <co> add --suggested`, edited as wanted) and `Tests/Fixtures/kits/cite/live-sources.yaml`. Then run `BRAHMA_LIVE=1 scripts/test.sh live --filter LiveCite`. | CONT-4 acceptance, DOG-2 | Phase 8 |
| OWN-23 | DOG-2: run the content company, sign off the outline and the final manuscript, and export the PDF and EPUB. | DOG-2 | Phase 9 |
| OWN-24a | Keep the Mac unlocked, awake and with windows uncovered for the screens part of the red team. | CONT-13 | Phase 8 |

## 13. Risks

| Risk | Likelihood / impact | Mitigation |
|---|---|---|
| The estimate runs over (history; rev 2.1 is 18.5–21.5 against a 15–17 target) | M / M | Cuts applied; sub-lanes outside kernel windows; named next cut (CONT-10's EPUB, §10) |
| CHAN conflicts | M / M | §5 table and protocol; golden re-record on the new base |
| Four kernel commits queue up | M / M | Each one is small and written first in its task, so review starts early |
| pandoc or typst need reads outside K-C1's deny-default places (font cache, home) | M / H | CONT-0 spike and stop rule (ii); an engine-owned cache place if needed |
| PDF text layers fail quote matching | M / M | Clear `notFound` messages; prefer HTML sources; DOG-2 measures the match rate |
| Paywalls and bot walls (403) | High / L | Fail closed with a message; open sources; suggested hosts |
| Owner-ask volume (hosts, sign-offs) | M / M | One batched host ask per run; R31; DOG-2 counts asks |
| Flaky networks | M / M | `unreachable` is inconclusive; existing retry limit; doctor shows fetch errors |
| Agents can't run kits in the VM | M / M | pandoc and typst in the image for previews (M7); F-CONT-1 if DOG-2 shows more than 2 returns per item |
| A built-in pack update changes running companies (R27) | L / M | Documented; GEN versioning |
| The `quotes` field upsets pandoc | L / L | R12 fallback, decided by the spike |
| DOG-1 changes the review or merge path | L / H | CONT-0 stop rule (iii) |

## 14. Acceptance

| Criterion | Proven by |
|---|---|
| Every kit rule has a passing and a failing fixture | `KitFixtureCoverageTests` |
| Only pass/fail, the URL and the key reach prompts; of a redirect only the hop's host is recorded, in the host ask | `SourceFetchTests.noBodyBytesOutsideKitDir`, `.redirectOnlyHostRecorded`, `SignOffCardTests.noFetchedText` |
| No unapproved host is fetched | `SourceHostsTests.unapprovedHostNeverFetched`, `SourceFetchTests.everyHopChecked` |
| The owner signs off the outline and the final manuscript; nothing owner-gated lands otherwise | `SignOffTests.*`, `ContentFlowTests` |
| PDF and EPUB editions are built from `main`, marked `draft` or signed off, and exportable | `EditionTests`, `ContentFlowTests`; DOG-2 |
| A missing toolchain is inconclusive and posts one owner notice | `ToolchainLocatorTests.missingIsInconclusiveAndOneNotice` |
| The software pack is unchanged | `SoftwareGoldenTests`, unchanged `DigestGoldenTests`, `SizePolicyTests.noSourcePolicyNoLimit` |
| Nothing is bundled or re-hosted | `BundleContentsTests.noThirdPartyToolchains` |
| `measure` shows the non-code metric | CONT-11 adds rows: kit pass rate, returns per item, sign-off latency, fetch outcome counts |
| A recurring item costs 0 turns idle (row 1 (4)) | **Deferred with CONT-12** (after DOG-2) |

## 15. Self-review notes

- **Outline coverage (X3a 0–13).**
  - CONT-0.
  - CONT-1: pinning is deferred to GEN (R27).
  - CONT-2.
  - CONT-3.
  - CONT-4: matching runs in the `citeMatch` sandbox, not in the helper (R5, R10).
  - CONT-5: no downloader; dictionary only (R14, R15).
  - CONT-6.
  - Blob store: moved to PROD-1; only the size-policy backstop stays (CONT-7).
  - CONT-8.
  - CONT-9.
  - CONT-10: EPUB as a card; PDF diff moved to PROD.
  - CONT-11.
  - CONT-12: after DOG-2.
  - CONT-13.
- **Review fixes.**
  - B1: R4, R5, CONT-4.
  - B2: R10, K-C1.
  - B3: R8, R19, §4.2, CONT-2, CONT-6.
  - B4: R17, R20, CONT-8, CONT-9.
  - H1: R23, CONT-7.
  - H2: the estimate in §10.
  - H3: R1.
  - H4: R4, R29, R30, `ContentFlowTests`.
  - H5: R6, R9.
  - H6: §4.2, the pure `BrahmaCheckKit`, the `^` prefix.
  - M1: §5.
  - M2: the header and §10.
  - M3: R15.
  - M4: R5, R15, R16.
  - M5: R9, R19, R20.
  - M6: the CONT-0 spike.
  - M7: CONT-6.
  - M8: §6 and OWN-22a.
  - The lows:
    - `CodingKeyRepresentable` and duplicate keys: R1, R3;
    - tool lists built from the groups: CONT-11, §5;
    - colour keywords: POL/GEN, §2 row 40;
    - charset: R11 and `structure.encoding`;
    - review flag for changes outside the kit paths: `KitFloorTests.outsideKitPathsChangeFlagged`;
    - the pinning note: R27.
  - Fix-check of rev 2 (rev 2.1):
    - F1: R17 rebase carry-through and `changeId`; `SignOffTests.rebaseRecheckKeepsApproval` on the real path;
    - F2: R19 from/to list, `reader`/`writer` refused, `customLuaWriterRefused`;
    - F3: R5, §6, `redirectOnlyHostRecorded`;
    - F4: R5 grant rules, `presetWildcardAndAgentGrantsDoNotCount`;
    - F5: R8 hash scope and same-round re-verify, R17, `packUpdateWhileHeldForSignOff`;
    - F6: R6 style-item scope and empty `main`;
    - the should-fixes: R10 (deny-default reads), R29 (auto-merge stated off), R36 (VM image), R5/R11 (parked runs), §10 (sizes);
    - the kernel ruling: header, R34, §5, and the CHAN plan edits.
  - The text fixes:
    - submit checks run in a worktree, not an export: §4.2;
    - `--thumbs` needs no profile change: R22, and it moved to PROD;
    - the wording sweep: R35, §2 rows 48–60, CONT-0 (e).
- **Type consistency.**
  - `CheckKitSpec` (CONT-1) → `KitFloor` (CONT-2) → `KitConfig` → `brahma-check run`.
  - `FetchList` (CONT-2) → `SourceFetcher` (CONT-4).
  - `ToolchainRef` (CONT-1) → `ToolchainLocator` (CONT-5) → `KitConfig.toolchains` and `EditionBuilder`.
  - `EditionRecipe` (CONT-1) → `EditionCommand`/`EditionArgv` (CONT-6, CONT-9).
  - `LandGate`, `gatedPaths` and `rubric` (CONT-1) → CONT-8.
  - `signOffApproval`/`signOffLandedCommit` (CONT-8) → the edition's `signedOff` flag (CONT-9).
  - `editionProducer` (CONT-9) → CHAN's `TaintFacts.attachmentProducers`.
  - `company.sourceHosts` (CONT-1) → the preset (CONT-1) and `SourceHosts` (CONT-4).
