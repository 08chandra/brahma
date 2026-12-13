# Plan G — Gated Display Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **Execution:** this plan runs **subagent-driven**, on a branch cut from `main` **after Plan C is merged and `main` is green** (see "Order" for S, R, P and X1). **It requires full Xcode:** `BrahmaApp` is a SwiftUI target, and every task must compile it. A CommandLineTools-only toolchain cannot run this plan. Model policy follows Plan X1 (owner, 2026-11-21):
> - Fable implements every task and does the routine reviews.
> - **Opus (high)** reviews the security-touching tasks (G1, G2, G3, G4, G5, G9, G10, G12, G13) and does the final review.
> - Sonnet and Haiku are never used.

**Goal:** No screen, tooltip, accessibility label, alert, window title, notification or pasteboard write in the app can show a stored secret value, including one stored after the text was written. This holds by construction:
- views draw only `Shown`;
- only the company's observed gate can make a `Shown` from company text;
- bytes (logs, artifacts) pass a byte or line gate;
- the owner can still edit a page or item that holds a value, through a redacted editor;
- a source lint forbids every other path.

**Architecture:**
- A new folder `Sources/BrahmaAppModel/Display/` holds:
  - `Shown` (`Sendable`, `Hashable`, `fileprivate init`);
  - `DisplayGate`, which wraps C's `GlobalSearch.TextGate?` (nil = withhold all);
  - `EngineText`/`EngineToken` (typed engine wording);
  - `LineGate`/`StreamGate` (tails and chunked text);
  - `RedactedDraft`;
  - `ShownMemo`.
- `AppModel` holds one observed `DisplayGate` per company, rebuilt off-main when `Store.secretsVersion()` changes.
- Raw presentation rows become `internal`. Views get `Shown` projections, computed from the observed gate.
- `Sources/BrahmaApp/Theme/Gated.swift` holds `GatedText` and the `Shown` overloads of every SwiftUI text entry point. The theme components take `Shown` or `StaticString`.
- The ARTIFACTS tab renders through the `AR-<n>` ref path (`Store.gatedBytes`).
- `DisplayLintTests` keeps a shrink-only baseline that ends at zero.

**Tech Stack:** Swift 6.2 toolchain (manifest `swift-tools-version: 6.0`, `.macOS(.v14)`), SwiftPM, **full Xcode** (SwiftUI, AppKit, WebKit, QuickLookUI, UserNotifications in `Sources/BrahmaApp`), Swift Testing, Observation.

**Spec (authoritative):** `docs/superpowers/specs/2026-12-12-gated-display-design.md` (cited as "spec §n"). Read it before Task G0. Decisions marked "(architect's call)" in the spec are binding. Changing one needs a controller ruling.

**Owner decisions (open, 2026-12-12; the plan follows each recommended answer; spec, top section):**
1. **A file holding a value is withheld whole. A log tail is withheld line by line.** `[redacted NAME]` appears only in the editor (G3, G4).
2. **While the values can't be read, company text is hidden**, with the `secretsBanner` and Load secrets (G2).
3. **Redacted edit refuses Save while a `[redacted …]` placeholder remains.** Nothing is spliced back (G10).
4. **The ARTIFACTS tab goes through `Store.gatedBytes`**, exactly as `AR-<n>` does, including scanning PDFs and Office files and showing a vouched PDF only flattened (G4).
5. **Web artifacts:** every file under the root passes `gatedBytes` into a confined copy before WebKit loads. A script assembling a value is accepted residual risk (G4).
6. **Open in…, Export or drag of something holding a value asks first.** Cancel is the default (G9).
7. **Order:** after C, beside S, before R and P (header and "Order").
8. **At most 25 `// engine-text:` escapes** when G12 lands (G0, G12).

A different answer changes only the tasks named.

**Order:** G0 → G1 → G2 → **G3 → G4 → G5** (all High-severity work, right after the two foundation tasks; no Medium task lands before all three) → G6 → G7 → G7b → G8 → G9 → G10 → G11 → G12 → G13.
- **Lanes.** G6, G7 and G8 touch disjoint view files. The controller may run them as lanes after G5, merging one at a time, because each touches `AppModel` projections in its own extension file.
- **Independent merges.** Each task leaves `main` green and shippable on its own. After G1 and G2, any of G3–G5 can be cherry-picked to `main` as a hotfix.
- **Ordering against other plans** (spec §12, owner decision 7):
  - **Start after C merges, beside S.** S changes 4 files G also changes: `MenuBarContent.swift`, `StartupErrorView.swift`, `AppModel.swift` and `AppModel+Work.swift`. Whichever lands second rebases.
  - **Finish before R and P.** R moves `GlobalSearch.swift`, `GatedBytes.swift`, `Store+Secrets.swift` and `MemoryIndex.swift` into new targets. P re-styles every screen and the theme components G re-types.
  - **X1 comes after both of them, so after G too.** X1's `AppModel+Refs.swift` and `WorkSnapshot.swift` edits are its likely conflicts with G2 and G6.

## Global Constraints

Copied from Plans 2, C and S (as amended) and still binding, except where Plan G amends them (marked **G**):
- Prefix every `swift`, `xcrun` and `codesign` command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. The manifest stays `swift-tools-version: 6.0` and `.macOS(.v14)`.
  - **G:** `swift build` must build **every** target, `BrahmaApp` included, in every task.
- `BrahmaCore` stays Linux-portable. **G** changes no `BrahmaCore` code: `GlobalSearch.TextGate.fingerprint` stays internal (Ruling FW-B6-11 (2): no public API returns a value-derived hash), and `DisplayGate.fingerprint` is an opaque generation token (spec §6.4). Any `BrahmaCore` change needs a controller ruling.
  - **Ruling G-R8** (owner-approved via the controller, 2026-12-12, G6–G9 fix round 1): `GlobalSearch.TextGate.mayHold` may be one pass (`NeedleSet`: Aho–Corasick over UTF-16 code units, built once per gate) with identical answers, pinned against the old scan on fuzzed inputs (`TextGateMayHoldTests`). No other `BrahmaCore` change.
  - **Ruling G-R9** (controller, 2026-12-12, after G6–G9 fix round 1): `TextGate.slugHolds` may be one pass too, reusing `NeedleSet` over the slug needles (built once per gate); the old scan stays as `slugHoldsByScan`, pinned equal on fuzzed inputs (`TextGateMayHoldTests.slugOnePassMatchesTheScanOnFuzzedInputs`). If the PEM cold backlog is still over 50 ms under load, the number is recorded and the final measure is G12's, on an idle machine. Measured after G-R9 (release, load average 12–18): PEM backlog cold 54.7 ms (was 133 after G-R8, 1121 before), warm 2.7 ms, one row changed 2.6 ms; gate build 56.6 ms; tail 5.3 ms; tail+PEM 11.3 ms. G12 re-measures on an idle machine.
  - **Ruling G-R11** (controller, 2026-12-13, during G10–G12): identifiers (ids, `companyId`, item keys, slugs used only for identity or actions) do not count as public `String`s and take no `// not drawn` escape. They get a small typed wrapper instead (`EntityID`-style: `Hashable`, `Sendable`, an internal `raw`, no `CustomStringConvertible` or `description` that returns the raw text), or an existing key type the model already has: a view can use one for identity and actions but can't put it in `Text`. The raw company-text fields become internal, with public `Shown` projections. Strings that really are engine literals (enum-like status codes) become enums. The escapes stay for real edge cases, under the cap (25).
  - **Ruling G-R12** (controller, 2026-12-13): G12 is split in two. **G12a**: the `modifier` rework (`shown:`-labelled overloads) and `verbatim` and `textInit` to zero, committed in reviewable steps (one per rule or area), the baseline only going down. **G12b**: `modelStrings` to zero under G-R11 (typed identifiers, internal raw fields, `Shown` projections, enums), then G13, by a fresh agent.
  - **Ruling G-R13** (controller, 2026-12-13, review of 68ff5652..1107b62b): `SecretGate.isInvisible` and `InvisibleMarkers.isHidden` include every Unicode default-ignorable code point (`properties.isDefaultIgnorableCodePoint`) beside the existing `Cf` set: U+034F, the variation selectors U+FE00–FE0F and U+E0100–E01EF, the Hangul fillers U+115F/1160/3164, the Mongolian selectors U+180B–180D, and the rest. A value split by one is caught by `holdsSecret` and withheld when drawn; a drawn one is a `⟦U+XXXX⟧` marker. None is ASCII, so the G-R8 fast paths stay exact (`TextGateFastPathTests`).
  - **Ruling G-R14** (controller, 2026-12-13, after the G13 red team): the live WEB preview reaches WebKit only through the engine's path (a `WKURLSchemeHandler` over `brahma-http(s)://`), which scans the request URL, the response headers and every body (overlap window ≥ the longest needle) with the company's gate before WebKit gets a byte. A hit delivers nothing, shows the engine notice "Preview withheld: the page holds a stored value." and records an activity line. No needle is injected into the page. The residual (text a page's scripts build at run time from clean parts) is in spec §10.1 and labelled on the tab: "Live page — not gated for runtime-built text". Spec §7.5 (H8); Task G13b.
- `BrahmaAppModel` keeps Plan 2's rule: Foundation, Observation and BrahmaCore only. Apple UI frameworks appear only in `Sources/BrahmaApp`.
- **G:** Company-derived text reaches a view only as `Shown`. Only `DisplayGate` (company text) and `Shown.engine` (engine literals and `EngineText`) create one.
- **G:** A view never reads the vault, builds a `TextGate`, or calls `knownSecretValues`.
- **G:** A display gate is read only through `AppModel.displayGate(for:)`. The private gate reads that serve a **write** or a share stay, and are listed in `DisplayLint.writePathAllowlist` (spec §6.4).
- **G:** No fail-open fallback. A `nil` gate, a thrown read or a timed-out scan withholds. Never write `?? raw`, `?? text` or `catch { return raw }` in display code.
  - In prompts, Plan S's `PromptBuilder` rules apply, unchanged.
- **C's FW-B6 behaviour is frozen.**
  - Read-only cards, inert links, `⟦U+XXXX⟧` markers and the withheld texts (`RefBodies.withheldText`, `RefExtras.withheldLine`) keep their exact output.
  - A pinned FinalWave test may be re-pointed to `.text` but must still assert the same string.
- **Every changed golden, snapshot or expected string names its spec §8 row (D1–D9) in the commit message.**
- **Fail-closed tests are never weakened.**
- **No "while here" polish.** Plan P owns layout and wording. A view task changes only how text reaches the screen.
- No test touches the Keychain (`NoKeychainTests` stays green). Tests use `MemoryVault` or literal known values.
- Tests use Swift Testing, with one `@Suite struct <FileName>` per new test file, and `@MainActor` for app models.
- Every task ends with `swift build` green for all targets and a full `swift test` run.
  - Known flakes: `peopleOptional`, `PreviewSupervisionTests.stopKillsProcessGroup`, `BackupTargetTests.stalePidHandled`, `staleMemoryResultsDropped`, `MapControllerTests`, `ScratchHygieneTests.noStaleRootsAfterTheStartupSweep`, `LiveCLITests.devHostServesOnlyItsFolderAndGrantsOnlyTheCopy`. Each must pass when rerun alone.
  - Never run two worktrees' full suites at once.
- UI tasks (G3–G11) take `scripts/ui-snapshot.sh` snapshots of every screen they touch, before and after. The implementer reads them, and the reviewer reads them too.
- Every commit message ends with:
  `Co-Authored-By: Claude <your actual model name> <noreply@anthropic.com>`

**Pinned numbers** (each a `static let` on the owning type):

| Constant | Value | Owner |
|---|---|---|
| `// engine-text:` escape cap | 25 (owner decision 8) | `DisplayLint.escapeCap` |
| Line gate: whole-tail limit before chunking | 65 536 bytes (= `PreviewLog.tailWindow`) | `LineGate.wholeLimit` |
| Stream overlap | longest expanded form (UTF-8 bytes) + longest pattern trigger − 1 | `StreamGate.overlap(for:)` |
| Memo | 1 slot per list; key `(fingerprint, StableHash.fnv1a64(raw))` | `ShownMemo` |
| Gate rebuild trigger | `Store.secretsVersion()` changed, or the company set changed | `AppModel.displayGateVersion` |
| Budgets (release, `BRAHMA_BENCH=1`) | 2000-row backlog projection ≤ 50 ms cold / ≤ 4 ms warm · 200-line tail ≤ 10 ms · gate rebuild for 50 values ≤ 30 ms (excluding the vault read) | `DisplayBudgets` |
| Red-team canary | the value is assembled at run time (Ruling C5b-4), at least `Redactor.minLength` (8) characters, matching no `SecretScan.patterns` (so only the stored-value path can catch it) | `scripts/seed-redteam.sh` |

## Process

Each task runs this loop. The controller records it in `.superpowers/sdd/planG/task-<id>.md`.

1. **Implementer.** A fresh subagent gets the task text, the spec sections it cites and this plan's Global Constraints. It writes the failing tests first and runs them to see the expected failure. Then it implements, runs the focused tests, the full suite and the snapshots, and commits.
2. **Independent review.**
   - A fresh reviewer gets the diff, the spec sections and the task text, and **not** the implementer's summary.
   - It checks the task's Review notes, the Global Constraints and the snapshots.
   - It reports Critical, Important and Minor findings, each with file:line.
3. **Fix rounds.**
   - The implementer, or a fresh fixer with the findings, fixes them, and the same reviewer re-reviews.
   - At most **5** rounds. A sixth needed round stops the task for a controller ruling, recorded as `Ruling G<task>-<n>` and cited in the commit message, as C's FW-B6-n rulings are.
4. **Merge.** The task is merged when its review is clean (no Critical or Important findings), `swift build` and `swift test` are green, and the lint baseline has not risen.

After G13:

5. **Final review** (Opus, high). It covers the whole branch against the spec, every Review Focus item below, and the red-team report.
6. **Fix wave.** Each finding becomes an item, `FW-G-<n>`. Items are fixed in rounds, at most 5, as above. Each round's commits cite the item, and the red-team run (G13 Steps 3–5) is repeated after the last round.

## Review Focus

1. **A value stored after the text was written.** Examples: an item title, a log line, an artifact `.env`, a channel slug, a grant value. Expected: the next poll re-renders it withheld, with no restart and no navigation. → G2 `DisplayGateFreshnessTests.valueStoredLaterWithholdsEverywhere`; G13.
2. **Values that can't be read** (vault error, launch). Expected: every company string is withheld and the banner shows. There is no fallback to the last gate or to raw text. → G2 `DisplayGateFreshnessTests.unreadableWithholdsAll`.
3. **A value split across a boundary:**
   - across two log lines;
   - across a chunk;
   - across two fields composed into one string;
   - across a cut (`line(max:)`).

   Expected: withheld. → G3 `LineGateTests.splitAcrossLinesWithholdsTail`; G1 `StreamGateTests.everyBoundaryOffset`; G1 `ShownTests.cutNeverShowsAValuePrefix`.
4. **An escape hatch.** The paths to check:
   - a new `String` overload;
   - an `EngineToken` case carrying company text;
   - a `// engine-text:` line on company text;
   - a `.text` read passed back into a `String` API.

   Expected: the lint or the compiler rejects it, and the reviewer checks every escape's reason. → G12 `DisplayLintTests`.
5. **Owner lockout.** Expected: a page or item holding a value opens redacted, cannot be saved with a placeholder left, and can be saved once every placeholder is gone. The stored value never appears in the editor. → G10 `RedactedDraftTests`, `HandbookModelTests.redactedEditRoundTrip`.
6. **The ARTIFACTS tab vs the `AR-<n>` ref.** Expected: the same bytes, refusals and flattening, and never a workspace path handed to WebKit or QuickLook. → G4 `ArtifactTabGateTests.tabMatchesRef`.

---

## File Structure

New in `Sources/BrahmaAppModel/Display/` (G1 creates; later tasks add):

| File | Responsibility |
|---|---|
| `Shown.swift` | `Shown`, `DisplayGate` (one file: `Shown.init` is `fileprivate`), `RedactedDraft` |
| `EngineText.swift` | `EngineText` (string interpolation of literals, `Int`, `Double`, `Date` + style, `EngineToken`), `EngineToken` (closed enum) |
| `LineGate.swift`, `StreamGate.swift` | tails and chunked text (spec §6.6.1–6.6.2) |
| `ShownMemo.swift` | one-slot memo keyed by fingerprint and raw hash |
| `ShownRows.swift` | the `Shown` projections of the internal presentation rows (G5–G8 add to it) |
| `GatedNotice.swift` | the gated desktop notice (G9) |
| `DisplayBudgets.swift` | pinned budgets |

Other new code:
- `Sources/BrahmaAppModel/AppModel+DisplayGate.swift` (G2): `displayGates`, `displayGate(for:)`, and the rebuild.
- `Sources/BrahmaApp/Theme/Gated.swift` (G1): `GatedText`, `Text(shown:)`, the `Shown` modifier overloads, `Pasteboard.copy(_:)`.
- `Tests/BrahmaAppModelTests/DisplayLintTests.swift` and `Fixtures/display-lint-baseline.json` (G0).
- `Tests/BrahmaAppModelTests/ShownTests.swift`, `LineGateTests.swift`, `StreamGateTests.swift`, `DisplayGateFreshnessTests.swift`, `RedactedDraftTests.swift`, `ArtifactTabGateTests.swift`, `ShownRowsTests.swift`, `GatedNoticeTests.swift`, `DisplayBenchTests.swift`.
- `scripts/seed-redteam.sh`, `scripts/redteam-display.sh`, and a harness flag `--ui-text-dump <file>` in `Sources/BrahmaApp/Harness.swift` (G13).

---

### Task G0: Re-baseline on merged `main` and the display lint

G0 changes no product code. It records the current names and file:line sites, and it freezes the spread of raw draw paths.

**Files:**
- Create: `Tests/BrahmaAppModelTests/DisplayLintTests.swift`, `Tests/BrahmaAppModelTests/Fixtures/display-lint-baseline.json`
- Modify: `docs/superpowers/specs/2026-12-12-gated-display-design.md`, appending §14: the measured start values, every §7 site's file:line on merged `main`, the H7 status after FW-B6-10, and the `EngineToken` cases G1 will need.

**Interfaces:**
- Produces:
  - `DisplayLint.Rule`, an enum with the cases `verbatim, textInit, modifier, titleInit, pasteboard, notification, rawSearch, privateGate, modelStrings, escape` (spec §6.9). Each case has a regex and a scope.
  - `DisplayLint.scan(root:) -> [Rule: [String: Int]]` (file → count). Comments are blanked as in `EngineGitGuardTests.code`, except `// engine-text:` lines, which the `escape` rule counts before blanking.
  - `DisplayLint.writePathAllowlist: Set<String>`, the files where a private `TextGate(` serves a write or a share (spec §6.4).
  - `DisplayLint.escapeCap = 25`.
  - The baseline JSON shape `{ "<rule>": { "<path>": <count> } }`.

- [x] **Step 1: Write the failing lint tests.**
  - `@Test func noRuleExceedsBaseline()`: for every rule and file, `count <= baseline[rule][file] ?? 0`. The failure message names the file:line hits.
  - `@Test func baselineHasNoSlack()`: `count == baseline` for every entry. On a shrink it prints the JSON to paste and fails, so shrinking is sticky.
  - `@Test func rulesCatchSpacedAndWrappedForms()`. Each rule's regex catches:
    - `Text( verbatim: x)`;
    - `Text(verbatim:\n x)`;
    - `.help (x)`;
    - `MemoryIndex(store: s)\n .search(`;
    - `NSPasteboard.general\n.setString(`.

    It leaves alone:
    - `Text(verbatim: "LITERAL")`;
    - `.help("Literal")`;
    - a `.search(` that has `text: .visible(`.

    This is the FW-B6-9 (2) style.
  - `@Test func scanFindsKnownSites()`, a live-scan sanity check:
    - `verbatim` finds `Views/Preview/PreviewPane.swift` and `Views/BacklogView.swift`;
    - `modifier` finds `BacklogView.swift` (`.help(row.reviewFlags`);
    - `pasteboard` finds `HumanTaskCardView.swift`;
    - `privateGate` finds `Handbook/HandbookModel.swift`.
- [x] **Step 2: Run them and confirm the expected failure.** Run `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter DisplayLintTests`. Expected: FAIL. The baseline is missing.
- [x] **Step 3: Generate the baseline from the scan and check it in.**
- [x] **Step 4: Re-verify spec §7 on merged `main`.**
  - For every row, open the file at the cited line and record the current line.
  - Grep `SearchModel.swift` and `HandbookModel.swift` for `text: .visible(` to get the H7 status.
  - If the non-literal draw site count (rules `verbatim` + `modifier` + `textInit` + `titleInit`) differs from the 622 measured at `ebc1a141` (spec header) by more than 20 %, stop and report to the controller before G1.
- [x] **Step 5: Full suite, then commit.** `git commit -m "test(app-model): display lint with a shrink-only baseline; Plan G re-baseline on merged main"`

**Review notes:**
- Check that the regexes see through line breaks and spacing.
- `modelStrings` counts `public` properties only.
- §14 cites real lines.

**Size:** S.

---

### Task G1: `Shown`, `DisplayGate`, `EngineText` and the drawing overloads

**Files:**
- Create: `Sources/BrahmaAppModel/Display/Shown.swift`, `EngineText.swift`, `StreamGate.swift`, `ShownMemo.swift`, `DisplayBudgets.swift`; `Sources/BrahmaApp/Theme/Gated.swift`; `Tests/BrahmaAppModelTests/ShownTests.swift`, `StreamGateTests.swift`, `DisplayBenchTests.swift`
- Modify:
  - (Reconciled with Ruling FW-B6-11 (2): `GlobalSearch.swift` is not changed; `DisplayGate.fingerprint` is an opaque generation token, and `==` is `TextGate.sameValues(as:)`.)
  - `Sources/BrahmaApp/Theme/Components.swift` (`CapsLabel`, `MonoChip`, `PanelHeader`, `Panel`, `StatusChip`, `KeyValueRow`, `MonoEmptyState`), `Theme/Controls.swift`, `Views/WorkComponents.swift` (`MonoBlock`), `Views/Handbook/HandbookView.swift` (`ErrorStrip`), `Views/Preview/FileBodyView.swift` (`FileLoadFailure`). Each gains a `Shown` init and a `StaticString` init. Its `String` init stays, marked `@available(*, deprecated, message: "draw company text as Shown (Plan G)")`, and G12 makes it `unavailable`.
  - `Sources/BrahmaAppModel/Handbook/HandbookPresentation.swift`: `shown(_:gate:)` delegates to `DisplayGate.show`, with byte-identical output.

**Interfaces:**
- Produces (spec §6.2–6.3):
  - `Shown { text, isWithheld }`, `Shown.engine(StaticString)`, `Shown.engine(EngineText)`, `Shown.withheld`, `.withheldLine`, `.empty`.
  - `DisplayGate { fingerprint; show(_:); line(_:max:); lines(_:); holds(_:); redacted(_:) }`, with `DisplayGate.unread` and `init(textGate:)`.
    - `show` = `HandbookPresentation.shown`'s algorithm.
    - `line` = `TextGate.final` + `InvisibleMarkers.marked`, or `.withheldLine`.
    - `redacted` returns `RedactedDraft?`, filled in by G10. G1 ships it returning `nil`, so it is fail closed.
  - `EngineToken`. Its cases are only what G0's §14 listed:
    - `state(AgentState)`, `itemStatus(ItemStatus)`, `askKind(AskKind)`, `activityKind(ActivityKind)`;
    - `ref(prefix: EngineRefPrefix, number: Int)` with `EngineRefPrefix { R, AR, G, F, A, mem }`.
  - `StreamGate.scan(chunks:gate:) -> Bool` (holds) and `StreamGate.overlap(for:)`.
  - `ShownMemo<Value>`, whose `value(fingerprint:raw:make:)` uses a single slot.
  - In `BrahmaApp`:
    - `GatedText(_:)` and `Text(shown:)`;
    - `View.help(_ : Shown)`, `.accessibilityLabel(_ : Shown)`, `.accessibilityValue(_ : Shown)`, `.navigationTitle(_ : Shown)`;
    - `Button(_ : Shown, action:)`, `Label(_ : Shown, systemImage:)`;
    - `Pasteboard.copy(_ : Shown)`, which copies nothing and calls `NSSound.beep()` when the value is withheld.

- [x] **Step 1: Write the failing tests.**
  - `ShownTests.nilGateWithholdsEverything`: `DisplayGate.unread.show("hello").isWithheld`, and the same for `line` and `lines`.
  - `ShownTests.neverShowsAValue` is a property test. It runs 500 cases, or 10 000 with `BRAHMA_FUZZ=1`, from a printed seed. Each case takes:
    - a random company string;
    - a value, inserted raw, NFKC, inert, split by U+200B or a soft hyphen, or in an `EncodedForms` form (percent, hex, base64 at each alignment);
    - one of `show`, `line(max: 1...200)` or `lines`.

    In every case, `TextGate.holdsSecret(result.text) == false` and `!result.text.contains(value)`.
  - `ShownTests.cutNeverShowsAValuePrefix`: a value at the cut point of `line(max:)` gives `.withheldLine`, or a cut that holds no prefix of the value of length ≥ `Redactor.minLength`.
  - `ShownTests.handbookShownIsByteIdentical`: for C's FinalWaveB6 handbook inputs, `HandbookPresentation.shown(s, gate:) == DisplayGate(textGate: gate).show(s).text`.
  - `ShownTests.lineMatchesFinal`: for every input `GlobalSearch` tests use, `line(s, max:).text == InvisibleMarkers.marked(gate.final(s, max:)!)`, or `.withheldLine` when `final` returns nil.
  - `ShownTests.engineTextHasNoStringInterpolation`: an `#if false` compile-fail snippet (`let _: EngineText = "\(someString)"`) with a comment, plus a runtime check that `EngineText.StringInterpolation` declares no `appendInterpolation(_: String)` and none for `Shown`. This is S13's `trustedRejectsStringInterpolation` pattern.
  - `StreamGateTests.everyBoundaryOffset`: for each value form and every chunk size in `8…64`, with the value at every offset across a boundary, `scan` returns true.
  - `DisplayBenchTests` (`.enabled(if: BRAHMA_BENCH == "1")`): the pinned budgets.
- [x] **Step 2: Run them and confirm they fail.** Run `swift test --filter "ShownTests|StreamGateTests"`. Expected: FAIL to compile.
- [x] **Step 3: Implement the types, the overloads and the theme inits.**
  - Leave every view call site alone, apart from the theme components' deprecated `String` inits. The deprecation warnings are the work list for G3–G11. Record their count in the commit body.
  - `Gated.swift` holds the **only** non-literal `Text(verbatim:)` the lint allows (`verbatim` rule exemption).
- [x] **Step 4: Run the focused tests, the full suite and the bench once.** Expected: PASS. Record the bench numbers in spec §14. A budget missed by more than 2× stops the task for a ruling.
- [x] **Step 5: Lower the lint baseline.** The Handbook `shown` delegation removes nothing yet, so the baseline is expected unchanged. Commit: `git commit -m "feat(app-model,app): Shown, DisplayGate, EngineText and the Shown drawing overloads (Plan G foundation)"`

**Review notes:**
- `Shown.init` must be unreachable outside `Shown.swift`. Try writing `Shown(text:isWithheld:)` in another file and expect a compile error.
- `show` and `line` must gate before marking, and must gate the cut.
- No `?? raw` anywhere.
- The `EngineToken` cases must carry no `String` payload.

**Size:** M.

---

### Task G2: One observed gate per company, fresh on every value change

**Files:**
- Create: `Sources/BrahmaAppModel/AppModel+DisplayGate.swift`, `Tests/BrahmaAppModelTests/DisplayGateFreshnessTests.swift`
- Modify:
  - `Sources/BrahmaAppModel/AppModel.swift` (state; `refreshSnapshot` at `:670` reads `secretsVersion`);
  - `Snapshot` (`secretsVersion: String`);
  - `Handbook/HandbookModel.swift`: remove its observed private gate (`setGate`, FW-B6-10 (M1)) and its display reads (`failure`, `refreshLists`, `loadPage`, `runSearch`); read `app.displayGate(for:)` through an injected closure, so the model stays testable. The closure checks freshness (`secretsVersion`) before it answers, which keeps FW-B6-11 (3) (an error is gated against the values current with it);
  - `Refs/AppModel+RefCards.swift` (`cardGate` at `:47`), `Refs/AppModel+Refs.swift` and `Refs/AppModel+RefViews.swift` (the display reads only);
  - `Owner/DigestModel.swift:39`;
  - `AppModel+Secrets.swift` (the banner text of owner decision 2).

**Interfaces:**
- Produces:
  - `AppModel.displayGates: [String: DisplayGate]` (observed) and `displayGate(for companyId: String?) -> DisplayGate`, which returns `.unread` for nil or unknown.
  - `AppModel.displayGateVersion: String?` (`@ObservationIgnored`, internal).
  - `func rebuildDisplayGates() async`: off-main `knownSecretValues` per company, published together. A thrown read gives `.unread` for that company and sets `secretsBanner` to `"Stored values can't be read — company text is hidden until they can."`.
  - `HandbookModel.init(…, displayGate: @escaping @MainActor () -> DisplayGate)`.
- Keeps: the write-path reads (spec §6.4), each listed in `DisplayLint.writePathAllowlist`.

- [x] **Step 1: Write the failing tests.**
  - `DisplayGateFreshnessTests.valueStoredLaterWithholdsEverywhere`. Seed a company with an item titled `pay with abcdef123456`, a handbook page with that text, and a digest line. Load. Then store the secret `abcdef123456` in the injected `MemoryVault` and the store. After one `refreshSnapshot()`:
    - `displayGate(for:)` has a new fingerprint;
    - `withObservationTracking` on `handbook.pageTitle`, `handbook.blocks` and `digest` fired;
    - each now reads as withheld.
  - `unreadableWithholdsAll`: a vault whose `value` throws → `.unread`, `secretsBanner` is set, and `handbook.pageTitle == RefBodies.withheldText`.
  - `quietPollReadsNoVault`: with a counting vault, 10 polls with no secret change → 0 vault reads after the first build.
  - `companySetChangeRebuilds`: adding a company builds its gate.
  - `handbookHasNoPrivateGate`: a source check that `HandbookModel.swift` contains neither `TextGate(` nor `knownSecretValues`.
- [x] **Step 2: Run them and confirm they fail.**
- [x] **Step 3: Implement it, and migrate the display reads.** Every migrated call site keeps its output: C's FinalWave tests must pass unchanged.
- [x] **Step 4: Run the focused tests and the full suite.** Lower `privateGate` in the baseline.
- [x] **Step 5: Commit.** `git commit -m "feat(app-model): one observed display gate per company, rebuilt when the stored values change (D2, D3)"`

**Review notes:**
- A failed rebuild must never keep the old gate.
- The rebuild must run off the main actor.
- No view may receive a `TextGate`.
- The write-path allowlist must be minimal, with each entry justified in the commit body.

**Size:** M.

---

### Task G3: Preview logs, backend smoke and OpenAPI, and CLI demo output (High: H1–H3)

**Files:**
- Create: `Sources/BrahmaAppModel/Display/LineGate.swift`, `Tests/BrahmaAppModelTests/LineGateTests.swift`
- Modify:
  - `Sources/BrahmaAppModel/Preview/PreviewPresentation.swift` (`PreviewBody.status`/`.backend`/`.terminal` carry `[Shown]` lines and `Shown` smoke/OpenAPI fields; `body(for:…)` takes the `DisplayGate`);
  - `Preview/AppModel+Preview.swift:25-26`;
  - `Preview/PreviewBodiesMore.swift:76,93` (`SmokeRow`, `OpenAPIOperation` → internal, with `Shown` projections);
  - `Sources/BrahmaApp/Views/Preview/PreviewPane.swift:256-281`;
  - `BackendPreviewView.swift:25-114`;
  - `TerminalPreviewView.swift:8-112` and `AnsiLinesView`: parse only kept lines, and draw spans with `Text(shown:)`.

**Interfaces:**
- Produces: `LineGate.gate(_ lines: [String], gate: DisplayGate) -> LineGate.Result { lines: [Shown]; withheldWhole: Bool }` (spec §6.6.1). Over `wholeLimit`, it scans through `StreamGate`.
- `AnsiText.parse` runs on `Shown.text` of the kept lines. A withheld line is never parsed.

- [x] **Step 1: Write the failing tests.**
  - `LineGateTests.cleanTailIsUnchangedButMarked`.
  - `LineGateTests.oneLineHoldingAValueIsWithheld`: the other lines stay.
  - `LineGateTests.splitAcrossLinesWithholdsTail`: `ab…` on line 3 and `…cd` on line 4, joined with `\n`, so the whole tail is withheld.
  - `LineGateTests.pemBlockWithholdsTail`: a stored multi-line value.
  - `LineGateTests.ansiCannotHideAValue`: the value interleaved with `ESC[31m` sequences → withheld.
  - `LineGateTests.nilGateWithholdsWhole`.
  - `PreviewPresentationTests.statusTailIsGated` and `backendSmokeAndOpenAPIAreGated`: a value in a smoke path or an OpenAPI summary → `withheldLine`.
  - `PreviewPresentationTests.terminalOutputIsGated`.
  - `DisplayGateFreshnessTests.logLineStoredLaterIsWithheld`: write the log, then store the value, then poll.
- [x] **Step 2: Run them and confirm they fail.**
- [x] **Step 3: Implement it, and migrate the three views.**
- [x] **Step 4: Focused tests, full suite, and snapshots of `preview:web` (building and failed states) and `preview:artifacts`.** Use the seeded demo, plus a hand-seeded log line holding `STRIPE_TEST_KEY`. Lower the baseline.
- [x] **Step 5: Commit.** `git commit -m "fix(app): preview log tails, backend smoke/OpenAPI and CLI demo output are gated line by line (H1–H3; D4)"`

**Review notes:**
- Parsing must happen after gating.
- The tail is re-gated on every poll.
- The joined check must run on the kept lines, not on the original lines.

**Size:** M.

---

### Task G4: The ARTIFACTS tab through `Store.gatedBytes` (High: H4)

**Files:**
- Create: `Tests/BrahmaAppModelTests/ArtifactTabGateTests.swift`
- Modify:
  - `Sources/BrahmaAppModel/Preview/ArtifactSnapshot.swift:21` (stop `PreviewBodies.fileBody(a, workspace:)`) and `Preview/AppModel+Artifacts.swift:12`: the tab's body is `RefBodies`' `.artifact` render of `AR-<n>` (`RefBodies.swift:160-164`), memoized by `(artifact id, sha256, gate fingerprint)`.
  - `Refs/RefBodies.swift`: a web artifact stages every file under its root through `gatedBytes` into the per-open confined copy, within `ArtifactPolicy` (`Sources/BrahmaCore/Model/FileKinds.swift`) caps. Any refusal refuses the artifact with the gate's message.
  - `Sources/BrahmaApp/Views/Preview/ArtifactPreviewView.swift:49`.
  - `FileBodyView.swift`: `CSVFileView` and `TextFileView` take the `DisplayGate`, and gate the decoded text whole at render against the current gate. A body that holds a value → the `WITHHELD` `FileLoadFailure` (`:322-327` text). Cells and lines are drawn with `GatedText` from `gate.show`.
  - `QuickLookView` and the image, video and glTF modes open only the confined copy's URL. The view never receives a workspace URL.

**Interfaces:**
- Consumes: `Store.gatedBytes` (`GatedBytes.swift:50`), `AppModel.refArchives` (`AppModel.swift:132`, the sandboxed archive and PDF reader), `RefBodies` `.artifact`.
- Produces: `AppModel.artifactBody(_ a: Artifact) async -> RefBody`. It is the only source of the tab's body.

- [x] **Step 1: Write the failing tests.**
  - `ArtifactTabGateTests.tabMatchesRef`: for a `.txt`, a `.csv`, a `.md`, an `.html` with a sibling `.js`, and a `.pdf`, the tab's body equals the `AR-<n>` ref body (same `FileBody.url` bytes and same refusal). This also covers a PDF the owner vouched for, which is shown only as its flattened copy.
  - `envArtifactHoldingAValueIsWithheld`: an `.env` text artifact with a stored value → refused or `WITHHELD`, never its lines.
  - `csvValueStoredLaterIsWithheld`: publish, then store the value, then poll → `WITHHELD`.
  - `webArtifactWithAValueInASubresourceIsRefused`.
  - `noWorkspaceURLReachesTheView`: every `FileBody.url` in the tab is under the per-open copy root, never `Company.workspacePath`.
  - `unscannablePdfRefusesWithGateMessage`, using a reader without the PDF helper.
- [x] **Step 2: Run them and confirm they fail.**
- [x] **Step 3: Implement it.** `PreviewBodies.fileBody` stays only if another caller needs it. Otherwise delete it, and its test moves.
- [x] **Step 4: Focused tests, the full suite, and snapshots of `artifact:1`, `artifact:2` and `artifact:3`.** These are the seeded `mock.html`, `parts.csv` and the clip. Also snapshot a hand-published `.env`.
- [x] **Step 5: Commit.** `git commit -m "fix(app): the ARTIFACTS tab renders through the AR-<n> gate (gatedBytes); text bodies re-gated at render (H4; D5)"`

**Review notes:**
- No path from the tab to a workspace URL.
- WebKit's rule list still confines loads to the copy.
- A vouched PDF is only ever shown flattened.
- The memo key includes the fingerprint.

**Size:** L.

---

### Task G5: Review flags, grant values and search (High: H5–H7)

**Files:**
- Modify:
  - `Sources/BrahmaAppModel/Work/WorkPresentation.swift:57,81`: `ItemRow.reviewFlags` stays raw. `ShownRows.item` adds `reviewFlags: [Shown]` using `gate.line`, as `gatedItemCard` already does at `AppModel+RefCards.swift:73`.
  - `Sources/BrahmaApp/Views/BacklogView.swift:103,290`.
  - `Owner/AccessModel.swift:65-73` (`GrantRow` → internal, with a `Shown` projection) and `Sources/BrahmaApp/Views/GrantsView.swift:75`.
  - `Search/SearchModel.swift:80-85` and `Handbook/HandbookModel.swift:224`: FW-B6-10 (N2) already routes both through `MemoryIndex.gatedSearch` (the `text: .visible(gate)` search plus gated snippets); G5 verifies it and pins it with `rawSearch`.
- Test: `Tests/BrahmaAppModelTests/ShownRowsTests.swift`, `SearchModelTests.swift`, `HandbookModelTests.swift`.

- [x] **Step 1: Write the failing tests.**
  - `ShownRowsTests.reviewFlagsAreGated`: a flag `conflict: secrets/abcdef123456.env` with that value stored → `withheldLine`.
  - `grantValueIsGated`: `abcdef123456.evil.com` → withheld.
  - `SearchModelTests.memorySearchIsVisibleOnly`: a doc holding a value stored after ingest; a query for the value's characters → no hit, and no snippet holds it (the oracle test).
  - `HandbookModelTests.kbSearchIsVisibleOnly`: the same through `runSearch`.
  - `DisplayLintTests`: `rawSearch` is 0, and its scope becomes zero.
- [x] **Step 2: Run them and confirm they fail** (except where FW-B6-10 already passes; record that).
- [x] **Step 3: Implement it.**
- [x] **Step 4: Focused tests, the full suite, and snapshots of `backlog`, `item:INITE-3` and `grants`.**
- [x] **Step 5: Commit.** `git commit -m "fix(app): backlog review flags, grant values and every memory search gated (H5–H7)"`

**Review notes:**
- `.help` with the flags must take the joined text through one `gate.show` (multi-line). It must not join already-gated `Shown`s, because that composition rule is spec §6.2.

**Size:** S.

---

### Task G6: Work, merge and releases (Medium)

**Files:**
- Modify (views): `BacklogView.swift` (the rest), `BoardView.swift`, `ItemEditorSheet.swift:36,83,129`, `ItemMergeSection.swift`, `MergeQueueView.swift`, `ReleasesView.swift` (incl. the rollback alert at `:226` and `.help` at `:209`), `MergeSettingsSheet.swift`, `WorkComponents.swift`.
- Modify (models): `Work/WorkPresentation.swift` (`ItemRow` → internal; `AppModel.backlogRows`, `boardColumns`, `itemDetail` as `Shown` projections, memoized), `Work/AppModel+Work.swift`, `Work/WorkSnapshot.swift`, `Merge/MergePresentation.swift` (`MergeRow` → internal), `Release/ReleasesPresentation.swift` (`ReleaseRow` → internal), and `Refs/AppModel+RefCards.swift` (`gatedItemCard` builds from `ShownRows.item`, with byte-identical text).
- Test: `ShownRowsTests.swift`, `MergePresentationTests.swift`, `ReleasesPresentationTests.swift`, `FinalWaveB6Tests` (re-pointed only).

- [x] **Step 1: Write the failing tests.** For each projection, seed a value in the field after writing, poll, and expect withheld:
  - `ShownRowsTests.backlogFieldsAreGated` (title, assignee, check label, check command, dependency titles, events' actor and text);
  - `boardCardsAreGated` (title, blocked reason, sprint name);
  - `MergePresentationTests.rowsHeaderAndHelpAreGated` (strategy, main check, held reason, detail, accessibility text);
  - `ReleasesPresentationTests.rowsAndRollbackAlertAreGated` (version in the alert title);
  - `ShownRowsTests.itemCardIsByteIdentical`, against C's `gatedItemCard` expectations.
  - The memo check `backlogProjectionReusesOnQuietPoll`.
- [x] **Step 2: Run them and confirm they fail.**
- [x] **Step 3: Implement it.** Make the raw rows internal. The compiler then lists every view site, and each one moves to `GatedText` or a `Shown` overload.
- [x] **Step 4: Focused tests, the full suite, the bench (backlog budget), and snapshots of `backlog`, `board`, `item:INITE-3`, `merge`, `merge-settings` and `releases`.**
- [x] **Step 5: Commit.** `git commit -m "fix(app): work, merge and release screens draw only gated Shown fields (D1)"` *Audit (final fix wave 2): no commit with this message is on the branch. The work was committed in the repository lost on 2026-12-12 at about 23:30 and is carried by `7f062812` (recovered: the branch's last working tree in one commit).*

**Review notes:**
- Action values (keys, ids) stay raw next to their `Shown`.
- No `.text` is fed back into a `String` API.
- `MergeQueueView`'s accessibility label is built as one string and gated whole.

**Size:** L.

---

### Task G7: Conversation, people, replay and the map (Medium)

**Files:**
- Modify (views): `ChatView.swift:88,190`, `ActivityFeedView.swift:98`, `Sidebar.swift:151,175,184`, `NewDMPicker.swift`, `Composer.swift` (placeholder), `Refs/ThreadView.swift`, `AgentsView.swift:115,202`, `MissionControlView.swift:95`, `Refs/AgentNowView.swift`, `Preview/TurnStreamView.swift`, `ReplayView.swift:126,219`, `CompanyRail.swift`, `OrgPreview.swift`, `HireSheet.swift`, and `Map/MapTeamCardView.swift`, `MapHoverCardView.swift`, `MapHeader.swift`, `VacancySheet.swift`, `FillVacancySheet.swift`, `AgentMapPanel.swift`.
- Modify (models):
  - `Presentation/MessageText.swift` and `Chat/ChatModel.swift`: `MessageText.attributed` is gated before styling. The whole message text goes through `gate.show`, then mention styling is applied to the `Shown.text`.
  - `Presentation/ActivityText.swift`, `Presentation/Formatting.swift` (`BlockerText`), `Presentation/Sidebar.swift` (`SidebarRow` → internal).
  - `Agents/AgentDetail.swift`, `Replay/ReplayModel.swift` (wraps `ReplayEntry`), `Preview/TurnStream.swift`, `Refs/AgentNowModel.swift`, `Map/*` (the text the map views draw only).
- Test: `ShownRowsTests.swift`, `ChatModelTests.swift`, `ActivityTextTests.swift`, `ReplayModelTests.swift`, `MapTextTests.swift`.

- [x] **Step 1: Write the failing tests.** Each test seeds a value after the text was written, polls, and expects it withheld:
  - `ChatModelTests.messageTextIsGatedBeforeStyling`: mention styling never splits a value out of the gate.
  - `ActivityTextTests.lineIsGated`.
  - `ShownRowsTests.sidebarChannelSlugsAndDMNamesAreGated`.
  - `blockerAndSummaryAreGated`.
  - `ReplayModelTests.entriesAndConversationAreGated`.
  - `MapTextTests.cardAndHoverTextAreGated`.
  - `turnStreamLinesAreGated`.
- [x] **Step 2: Run them and confirm they fail.**
- [x] **Step 3: Implement it.**
- [x] **Step 4: Focused tests, the full suite, and snapshots of `missionControl`, `activity`, `agents`, `channel:general`, `dm:<handle>`, `replay:<handle>` and `map`.**
- [x] **Step 5: Commit.** `git commit -m "fix(app): chat, activity, people, replay and map text drawn only as gated Shown (D1)"` *Audit (final fix wave 2): no commit with this message is on the branch. The work was committed in the repository lost on 2026-12-12 at about 23:30 and is carried by `7f062812` (recovered: the branch's last working tree in one commit).*

**Review notes:**
- In `ChatView`, gate first and style after.
- `ChatView`'s `navigationTitle` uses the `Shown` overload.

**Size:** L.

---

### Task G7b: The SpriteKit chart draws only gated text (Ruling G-R7b)

Added by the G6–G9 fix round 1 (review MUST 1). **Ruling G-R7b** (controller, 2026-12-12): G7 gated the map's SwiftUI views, but the SpriteKit chart (`Sources/BrahmaMapKit`) still drew company text from `MapText.clean` output with no stored-value gate: `OrgCards.swift` (handle, role, current item, trust label, vacancy title and note), `OrgParticles.swift` (hand-off label, meeting title), `OrgScene.swift` (team band title), the right-click menu (`MapSKView.swift`), and so every `MapSnapshotter` image. The gate goes at the model/controller choke point, and the scene's types make anything else unrepresentable.

**Files:**
- Modify (models): `Map/MapModel.swift` (`shownAgent`, `shownVacancy`, `shownMeetingTitle`, `shownBandTitle`; the raw snapshot text kept, never drawn, so a field is withheld when its raw source holds a value even where cleaning cut or joined it), `Map/MapController.swift` (`displayGate`: `AppModel.displayGate(for:)` through `gateLookup`, set by `ensureMapController`; unset → `.unread`; the synthetic demo holds no values), `Display/MapShown.swift` (`ShownMapAgent`, `ShownMapVacancy`, `DisplayGate.mapLine`, `VisualEvent.shownLabel`), `Display/Shown.swift` (`Shown.clipped`: a prefix of gated text).
- Modify (MapKit): `LabelTextures.text`/`emoji` take `Shown` (the one texture path; `draw` private); `OrgCardNode.Content` holds `ShownMapAgent`/`ShownMapVacancy`; `fit` cuts a `Shown`; band, hull and particle labels are `Shown`; `MapMenu.Entry.title` is `Shown`; the scene rebuilds its cards when the gate's token changes, and hulls and particle labels use the frame's gate.
- Lint: `DisplayLint.Rule.spriteText` scans `Sources/BrahmaMapKit` (`SKLabelNode`, `.text`/`.attributedText`/`.toolTip` assignments, an `NSAttributedString` or menu title from anything but `shown.text`/`title.text`); baseline zero.
- Test: `MapTextTests` (model projections), `OrgSceneTests.sceneAndSnapshotNeverDrawAStoredValue` (every texture string of a rebuilt scene and its `MapSnapshotter` render), `OrgSceneTests.gateTokenChangeRebuildsCards`, `DisplayLintTests.mapKitDrawsOnlyShown`.

**Review notes:** cards wait for a running leave fade to end before they rebuild under a new token; particle labels and hulls switch on the next frame.

*Audit (final fix wave 2): this task has no steps to tick. It is on the branch: the `spriteText` rule and `mapKitDrawsOnlyShown`/`spriteTextSitesAreCurrent` (`DisplayLintTests`), carried by `7f062812` like G6–G9.*

**Size:** M.

---

### Task G8: Memory, resources and the Handbook residue (Medium)

**Files:**
- Modify (views): `Handbook/MemoryBrowserView.swift:45,153,155,193`, `Resources/ResourcesView.swift:50,101,135,154,189`, `Resources/PendingDropChips.swift`, `Resources/DropZone.swift:106`, `Resources/ResourceSecretSheet.swift` (engine titles only, as `StaticString`), `Handbook/HandbookView.swift` (lists, `ErrorStrip` call sites), `Handbook/KBPageView.swift:23`.
- Modify (models): `Memory/MemoryBrowserModel.swift` (`MemoryRow` → internal; `deleteConfirmText` → `Shown`), `Resources/ResourcesPresentation.swift` (`ResourceRow` → internal; `purgeConfirmText` → `Shown`), `Resources/ResourceDropModel.swift` (chip text only), `Handbook/HandbookModel.swift` and `HandbookPresentation.swift` (`pageTitle`, `taintReason`, `headerLine`, `revisionLabel`, `hitRows`, `treeRows` and `error` become `Shown`).
- Test: `MemoryBrowserModelTests.swift`, `ResourcesPresentationTests.swift`, `HandbookModelTests.swift`, `FinalWaveB6Tests.swift` (re-pointed only).

- [x] **Step 1: Write the failing tests.**
  - `MemoryBrowserModelTests.rowsAndDeleteAlertAreGated`.
  - `ResourcesPresentationTests.rowsTooltipsAndPurgeAlertAreGated`.
  - `HandbookModelTests.errorStripIsGated`: an error quoting a path that holds a value.
  - `pendingDropChipsAreGated`.
- [x] **Step 2: Run them and confirm they fail.**
- [x] **Step 3: Implement it.** Re-point `FinalWaveB6Tests.handbookViewsDrawNoUngatedString` to the `Shown` names and keep its assertions.
- [x] **Step 4: Focused tests, the full suite, and snapshots of `memory`, `resources`, `handbook` and `kb:<seeded page>`.**
- [x] **Step 5: Commit.** `git commit -m "fix(app): memory, resources and Handbook strings typed as gated Shown (D1)"` *Audit (final fix wave 2): no commit with this message is on the branch. The work was committed in the repository lost on 2026-12-12 at about 23:30 and is carried by `7f062812` (recovered: the branch's last working tree in one commit).*

**Size:** M.

---

### Task G9: Notifications, pasteboard, window titles and hand-offs

**Files:**
- Create: `Sources/BrahmaAppModel/Display/GatedNotice.swift`, `Tests/BrahmaAppModelTests/GatedNoticeTests.swift`
- Modify:
  - `Sources/BrahmaApp/Owner/UNNotificationPoster.swift:58-63`: `post(_ : GatedNotice)`, with `content.title`/`body` from `.text`.
  - The poster's caller in `BrahmaAppModel`: `GatedNotice.make(_ : PostedNotice, gate:companyName:)`.
  - `Views/HumanTaskCardView.swift:94` and `Refs/RefContextMenu.swift:16`: `Pasteboard.copy`.
  - `RefContextMenu.swift:95` (the purge alert title).
  - `MainWindow.swift:60` (`navigationTitle`).
  - `Preview/FileCardView.swift:65` (`OpenInHandoff.openCopy`), `Handbook/KBPageView.swift:176` (export) and `BoardView.swift:136` (`.draggable`, which drags keys only; verify and record that).
  - The model side of the hand-off check: `AppModel.handoffCheck(url:) async -> HandoffVerdict { clean; holds(names: [String]); refused(Shown) }`, through `gatedBytes`.

**Interfaces:**
- Produces:
  - `GatedNotice { id, title: Shown, body: Shown, target, companyId, askIds, noticeIds }`.
  - `make` builds the fallback `Brahma: <n> item(s) need(s) you in <company>` (spec §6.8) when either field is withheld.
  - The view shows a confirmation sheet for `.holds`. Its default button is Cancel.

- [x] **Step 1: Write the failing tests.**
  - `GatedNoticeTests.noticeBodyHoldingAValueFallsBack`: a notice body holding a value → `"Brahma: 1 item needs you in Initech"`.
  - `GatedNoticeTests.companyNameHoldingAValueFallsBackFurther`: → `"Brahma: 1 item needs you"`.
  - `GatedNoticeTests.unreadGateFallsBack`.
  - `DisplayLintTests`: the `pasteboard` and `notification` rules are 0.
  - `OwnerActionsTests.handoffOfAFileHoldingAValueAsks`.
- [x] **Step 2: Run them and confirm they fail.**
- [x] **Step 3: Implement it.**
- [x] **Step 4: Run the focused tests and the full suite.** Then post a real notice in a harness run and check Notification Center by eye. Record a screenshot.
- [x] **Step 5: Commit.** `git commit -m "fix(app): desktop notices, pasteboard, window titles and hand-offs gated (D7, D8, D9)"` *Audit (final fix wave 2): no commit with this message is on the branch. The work was committed in the repository lost on 2026-12-12 at about 23:30 and is carried by `7f062812` (recovered: the branch's last working tree in one commit).*

**Review notes:**
- The notice is gated at the poster, with the gate at that moment.
- No notice text reaches `UNMutableNotificationContent` except through `GatedNotice`.

**Size:** M.

---

### Task G10: Redacted edit (owner lockout)

**Files:**
- Create: `Tests/BrahmaAppModelTests/RedactedDraftTests.swift`, `Tests/BrahmaAppModelTests/ItemFormTests.swift`
- Modify:
  - `Display/Shown.swift`: `DisplayGate.redacted` returns `RedactedDraft?`, using `TextGate.redacted`, then a `holds` check on the result, which gives nil when a value survives.
  - `Handbook/HandbookModel.swift`: `canEdit`, a new `editDraft`, and `save(edit:baseRevision:)` at `:242`, which refuses while `RedactedDraft.remaining(in:)` is non-empty.
  - `HandbookPresentation.editable` (`:165`): true when the text is clean **or** a `RedactedDraft` exists.
  - `Sources/BrahmaApp/Views/Handbook/KBEditSheet.swift`: the notice line, and Save disabled with the reason.
  - `Work/ItemForm.swift:33` (`init(item:handles:parentKey:gate:)`), the item save path, and `Sources/BrahmaApp/Views/ItemEditorSheet.swift:20,42,103` (per-field redaction; a field that can't be redacted is withheld and read-only).

**Interfaces:**
- Produces:
  - `RedactedDraft { text, placeholders; static func remaining(in:) -> [String] }`.
  - `HandbookModel.editDraft: RedactedDraft?`.
  - `ItemForm.lockedFields: Set<ItemForm.Field>`.
  - The refusal text: `Remove or replace <placeholders, comma-joined> before saving: the stored value is never put back.`

- [x] **Step 1: Write the failing tests.**
  - `RedactedDraftTests.draftNeverHoldsTheValue`: a property test over the `ShownTests` value forms.
  - `RedactedDraftTests.remainingFindsEveryPlaceholder`, including one the owner typed.
  - `RedactedDraftTests.unredactableSplitGivesNil`.
  - `HandbookModelTests.redactedEditRoundTrip`. A page holding a value: `canEdit` is true, the draft holds `[redacted STRIPE_TEST_KEY]`, saving it unchanged is refused with the exact text, and saving after the placeholder is removed succeeds. The stored page then holds neither the value nor the placeholder.
  - `HandbookModelTests.cleanPageEditsRawAsBefore`: unchanged behaviour.
  - `ItemFormTests.redactedFieldsAndLockedFields`.
  - `nilGateOpensNoEditor`.
- [x] **Step 2: Run them and confirm they fail.**
- [x] **Step 3: Implement it.**
- [x] **Step 4: Focused tests, the full suite, and snapshots of `kb:<page holding the value>` with the edit sheet, and `item:<key>` with the editor.**
- [x] **Step 5: Commit.** `git commit -m "feat(app): redacted edit — a page or item holding a stored value opens redacted; save refused while a placeholder remains (D6)"`

**Review notes:**
- The check runs in the model.
- The stored value never enters the editor's `@State`.
- A conflict refusal (`baseRevision`) still works.

**Size:** M.

---

### Task G11: Errors, banners, stall reasons, chips, accessibility and theme internals (Low)

**Files:**
- Modify (views): `MainWindow.swift:84-90`, `EngineBanner.swift:69`, `StartupErrorView.swift`, `TopBar.swift:117,151` (`WhyPopover`), `MenuBarContent.swift:35`, `Preview/FileCardView.swift`, `Refs/AttachmentCardView.swift` (accessibility labels), `Refs/StepChips.swift`, `Refs/WaitingChipView.swift`, `BudgetView.swift`, `BackupsView.swift`, `StoragePanel.swift`, `HostingPanel.swift`, `CompanySettingsView.swift`, `SecretSheet.swift`, `NewCompanySheet.swift`, `DeployCardView.swift`, `AccessCardView.swift`, `HumanTaskCardView.swift`, `LiveCardFallbackView.swift`, `Theme/Instruments.swift`, `Theme/Controls.swift`.
- Modify (models): every `errorMessage`/`error` property a view draws (`AppModel.errorMessage`, `HandbookModel.error`, `SettingsModel`, `BackupsModel`, `StorageModel`, `AccessModel`, `ReplayModel`) becomes `Shown`, set through `gate.show("Couldn't …: \(error)")`. The stall lines (`Live/Snapshot.swift:14,66` and `MenuBar/MenuBarSummary.swift:11`) become `Shown` too.
- Test: `StallTextTests.swift`, `MenuBarSummaryTests.swift`, `ShownRowsTests.swift`.

- [x] **Step 1: Write the failing tests.**
  - `ShownRowsTests.errorDescriptionsAreGated`: an error whose description quotes a path holding a value.
  - `StallTextTests.stallLineIsGated`.
  - `MenuBarSummaryTests.rowsAreGatedPerCompany`: two companies, each gated with its own values.
  - `fileCardAccessibilityLabelIsGated`.
- [x] **Step 2: Run them and confirm they fail.**
- [x] **Step 3: Implement it.** This task removes the last `String` init uses of the theme components. The deprecation warning count is 0 at the end.
- [x] **Step 4: Focused tests, the full suite, and snapshots of `missionControl` (top bar), the menu bar, `settings`, `backups`, `budget` and an error banner (forced through `--select` with a bad ref).**
- [x] **Step 5: Commit.** `git commit -m "fix(app): errors, banners, stall reasons, chips and accessibility labels drawn as gated Shown (D1)"`

**Size:** M.

---

### Task G12: The lint at zero, the `String` overloads unavailable, and the escape cap

**Files:**
- Modify:
  - `Sources/BrahmaApp/Theme/Gated.swift`, `Theme/Components.swift` and the other re-typed components: the `String` inits and modifiers become `@available(*, unavailable, message: "draw company text as Shown (Plan G)")`.
  - `Tests/BrahmaAppModelTests/DisplayLintTests.swift`, `Fixtures/display-lint-baseline.json`: every rule except `modelStrings` becomes zero-scope over its whole scope. `modelStrings` gets its reviewed allowlist, the properties annotated `// not drawn`. `escape` must be ≤ `escapeCap` (25), and each escape needs a non-empty reason.
  - Remaining escape sites: each `// engine-text: <reason>` is reviewed. Any company text found is fixed here.
  - **The `modifier` rule sees `Shown` arguments** (carried from the G6–G9 fix round 1, which left it at 121): a regex can't tell `.help(row.titleShown)` from `.help(row.title)`, so the `Shown` modifier overloads in `Gated.swift` take a label (`.help(shown:)`, `.accessibilityLabel(shown:)`, `.accessibilityValue(shown:)`, `.navigationTitle(shown:)`, and `.alert`/`.confirmationDialog` titles as `Text(shown:)`), the rule skips a `shown:` or `Text(shown:` first argument, and the unlabelled `String` forms become unavailable with the rest. Counting it to zero is this task's work.
  - Re-measure the backlog projection's tail cost (`DisplayBenchTests.backlogRowsWithPEM`, release) and the 200-line tail (14 ms against the 10 ms budget at the fix round, on a loaded machine).
  - **Measured at G12b (091634f5, release, `BRAHMA_BENCH=1 swift test -c release --filter DisplayBench`, all 6 pass; load average about 7 at the run, 1.7 when the build started, another agent building):** backlogRowsWithPEM cold 36.6 ms, warm 3.0 ms, one row changed 3.0 ms (re-projected 1), gate build 49.6 ms; backlogRows cold 39.2 ms, warm 2.3 ms; backlog projection cold 35.6 ms, warm 0.35 ms; tail 4.1 ms; tail+PEM 12.1 ms; rebuild 7.4 ms; rebuild 50+PEM 10.9 ms. Not an idle machine, so G-R9's idle re-measure is still open.

- [ ] **Step 1: Write the failing tests.** *Audit (final fix wave 2): un-ticked. `everyRuleIsZero` and `escapesAreCappedAndExplained` exist (`DisplayLintTests+G12a.swift`, added by `2180bdb8` in the final fix wave); `modelStringsAreOnlyNotDrawn` does not. `everyRuleIsZero` holds `modelStrings` at zero (every remaining `public` `String` property carries `// not drawn`), but no test scans `Sources/BrahmaApp` for a view that references one.*
  - `DisplayLintTests.everyRuleIsZero`.
  - `escapesAreCappedAndExplained`.
  - `modelStringsAreOnlyNotDrawn`: every remaining `public` `String` property carries `// not drawn`, and no view file references one. That check is a scan of `Sources/BrahmaApp` for each such name after a `.`.
- [x] **Step 2: Run them and confirm they fail** (or pass where earlier tasks already reached zero).
- [x] **Step 3: Implement it.** Fix every remaining hit, then make the overloads unavailable. The build must stay green with **zero** deprecation warnings from Plan G. *Audit (final fix wave 2): the `String` inits and modifiers were removed rather than marked unavailable (the theme takes `StaticString`, `EngineText` or `Shown` only: `ThemeText`), which the compiler enforces the same way.*
- [x] **Step 4: Full suite, and the bench once (all budgets).**
- [x] **Step 5: Commit.** `git commit -m "test(app): display lint at zero; String text overloads unavailable; engine-text escapes capped at 25"` *Audit (final fix wave 2): no single commit with this message. G12 landed as G12a (`8162f2ed`, `972dd761`, `387ce91f`, `25776598`, `ca15eee0`, `68ff5652`, `7b1606c9`), G12b (`5348c513`, `d1f52a8b`, `7f1b0f9e`, `4d098cb9`, `cad9b625`, `8a50f75d`, `f2aee3d0`, `091634f5`) and `2180bdb8`.*

**Review notes:** the reviewer reads every `// engine-text:` line and its reason, and every `// not drawn` property.

**Size:** S.

---

### Task G13: Red team — seed a value into every surface and inspect every screen

**Files:**
- Create:
  - `scripts/seed-redteam.sh`, which follows `seed-demo.sh`'s rules: temp home, file vault, fake claude, never the default data home, and the canary assembled at run time.
  - `scripts/redteam-display.sh`.
  - `Tests/BrahmaAppModelTests/RedTeamModelTests.swift`.
- Modify: `Sources/BrahmaApp/Harness.swift` and `Sources/BrahmaAppModel/LaunchOptions.swift`. Add `--ui-text-dump <file>`: after `--smoke-hold`, walk the key window's accessibility tree (`NSAccessibility` children, with `accessibilityLabel`, `accessibilityValue`, `accessibilityHelp`/tooltips and `accessibilityTitle`) and write one string per line.

**Interfaces:**
- `seed-redteam.sh` creates `Redteam` and writes the canary `C` into every spec §11 surface **before** storing `C` as the secret `RT_CANARY`. It also stores `RT_EARLY` first and writes it afterwards, to check the write-time path. The surfaces:
  - item title, blocker, check command, event;
  - a committed file `secrets/<C>.env`, which gives the review flag;
  - channel slug, agent name, grant value, memory fact, resource name, KB page;
  - server log line, CLI demo output;
  - artifacts `.env`, `.csv`, `.html` (subresource) and `.pdf`;
  - release version, merge detail, activity line, a notice, an error message quoting a path.
- `redteam-display.sh` runs `ui-snapshot.sh` (`BRAHMA_SNAPSHOT_REUSE_HOME=1`, `BRAHMA_SNAPSHOT_COMPANY=Redteam`) with `--ui-text-dump` for each target:
  - every `SelectTarget` case: `missionControl`, `activity`, `agents`, `backlog`, `board`, `inbox`, `backups`, `grants`, `digest`, `companySettings`, `releases`, `mergeQueue`, `resources`, `handbook`, `memory`, `budget`;
  - `replayAgent`, `replayItem`, `kb`;
  - `preview` (each surface, `live`, `artifacts`), `artifact` (each), `item`, `release`, `ask`, `agent`, `channel`, `dm`, `search`;
  - every `AppSheet`, `map`, `ref`, `find`, `changes`.

  It fails if any dump holds `C` in any `EncodedForms.expand` form.

- [x] **Step 1: Write the failing model-level test.**
  - `RedTeamModelTests.noProjectionHoldsTheCanary` seeds the same surfaces in a test store with `MemoryVault`.
  - It walks every public `Shown`/`[Shown]` projection of `AppModel` and its sub-models, by an explicit list kept next to `ShownRows`.
  - It asserts that no `.text` contains any form of the value.
  - It runs before G3–G11 are complete only as a check of the list. In G13 it must pass.
- [x] **Step 2: Build the scripts and the harness flag, and run them against a build from before G3.** That is the `main` from before Plan G. Expected: the run **fails** and lists the High sites. This proves the run can see a leak. Record the list.
  - **Done (2026-12-13):** on `9bd6b7f3` (Plan C final, the parent of G0) with the harness flag ported, in a scratch detached worktree: 29/29 dumps leak RT_CANARY (192 lines; RT_EARLY in none). On the branch after G13b: 51/51 dumps clean, OCR clean. The vacancy sheets have launch flags (`vacancy[:<handle>]`, `fill-vacancy:<seat>`), and R-3 (version = the value) is seeded.
- [x] **Step 3: Run them on the branch.** Expected: no dump holds a form of `C`. The posted notices (a recording poster under the harness) and the pasteboard after Select All + Copy on each screen hold none either.
- [x] **Step 4: Read every PNG.** Record `seen: none`, or the finding, per screen in `.superpowers/sdd/planG/task-G13-report.md`, together with the withheld counts per screen (spec §10 R5).
- [x] **Step 5: Commit.** Commit the scripts, the harness flag and the test only. PNGs and dumps stay in `.superpowers/ui/`. `git commit -m "test(app): red-team run — a value stored after it was written is withheld on every screen, notice and copy"`

- **Baselines (final fix wave):** the owner approved the G13 screenshots as the baselines on 2026-12-13. They are kept
  **out of git**: the repo has no committed-baseline location, and the PNGs and dumps hold the seeded canaries. They live in
  the plan's worktree, `.superpowers/ui/` (git-ignored): `g13-*.png` (51, each with its `.txt` dump and `.ocr`, and
  `g13-summary.txt`), `g13b-clean-web.png`, and the fix wave's re-run `g13f-*` (see `task-G13-report.md`).

**Review notes:**
- Check that the canary matches no secret pattern, so a pass proves the stored-value path.
- Check that Step 2 really failed.
- Check that the target list covers every `SelectTarget` case. `SelectTarget` is `CaseIterable`-free, so the script's list is checked against the enum by the test `RedTeamModelTests.scriptCoversEverySelectTarget`, a source scan.

**Size:** M.

---

### Task G13b: The live WEB preview through the engine's gated path (Ruling G-R14, H8)

**Files:**
- Create: `Sources/BrahmaAppModel/Preview/WebPreviewGate.swift` (`WebPreviewScheme`, `WebBodyScanner`, `WebPreviewFetcher`, `URLSessionWebPreviewTransport`, `EngineLabels.webPreviewWithheld`/`webPreviewTooLarge`/`webPreviewLiveLabel`, `AppModel.recordWebPreviewWithheld`); `Tests/BrahmaAppModelTests/WebPreviewGateTests.swift`.
- Modify: `Sources/BrahmaApp/Views/Preview/WebPreviewView.swift` (`GatedSchemeHandler`, gated URL, notice, label), `PreviewPane.swift` and `Refs/RefBodyView.swift` (the activity callback), `Preview/PreviewGuards.swift` (`prepare(origin:gated:)`, `gatedRuleList`).

**Interfaces:**
- `WebPreviewScheme.gated(_:)` / `upstream(_:origin:)`: http(s) ↔ `brahma-http(s)`, back only for the preview's own origin. `PreviewNavigationPolicy.allowsGatedWeb`.
- `WebPreviewFetcher(origin:transport:).fetch(_:gate:) -> WebPreviewOutcome` (`.delivered(WebPreviewResponse)`, `.withheld(.storedValue | .tooLarge)`, `.refused`, `.failed`). `WebPreviewTransport` is the seam the tests fake.
- `WebBodyScanner(gate:)`: `feed(_:)`, `finish()`; overlap `StreamGate.overlap(for:)`.

- [x] **Step 1: Write the failing tests** (`WebPreviewGateTests`, run against a stub: 15 tests, 50 issues, all failing): a page with the value in its HTML is withheld; a value split across two chunks (every cut through it, and 5-byte chunks) is withheld; a value in a fetched JSON response and in an XHR text response is withheld; base64 (each alignment), percent (upper, lower, form) and hex forms are withheld (the forms `EncodedForms` covers); the request URL, a header and a redirect's final URL holding it are withheld, and a request URL holding it is never sent; unread values withhold every response; another origin is refused and never fetched; a clean page (and a binary body) is delivered byte for byte with its headers; Origin/Referer are rewritten to the upstream; the notice and label are `Shown.engine` and the view draws exactly them; no user script carries a value; a withheld page records an activity line.
- [x] **Step 2: Implement it.** As the ruling (spec §7.5).
- [x] **Step 3: Focused tests green; snapshots.** A clean Initech page renders through the gated scheme (`g13b-clean-web`); the red-team web screens show the notice.
- [x] **Step 4: Re-run the G13 red team for the web screens** (`mission`, `map`, `preview-web`, a new `preview-xhr` surface whose clean page fetches the value, `preview-live`, `find`) by dump, by eye and by OCR: clean. Recorded in `task-G13-report.md`.
- [x] **Step 5: Commit.**

**Review notes:** the handler never answers a stopped task; nothing reaches WebKit from a withheld response; the rule list has no `^http` prefix; the overlap is at least the longest form.

**Size:** M.

---

## Self-review notes (done inline)

**Spec coverage:**

| Spec | Covered by |
|---|---|
| §2 G1 (one type) | G1 |
| G2 (one drawing path) | G1 (overloads), G9 (notices, pasteboard, titles), G11, G12 (unavailable) |
| G3 (observed fresh gate) | G2 |
| G4 (models expose `Shown`) | G5–G8, G11; `modelStrings` in G12 |
| G5 (bytes) | G3 (logs), G4 (artifacts), G1 (`StreamGate`) |
| G6 (redacted edit) | G10 |
| G7 (executable invariant, red team) | G0, G12, G13 |
| §7.1 H1–H3 | G3 |
| H4 | G4 |
| H5–H7 | G5 |
| §7.2 Medium | G6 (work, merge, releases), G7 (conversation, people, replay, map), G8 (memory, resources, Handbook), G9 (notices) |
| §7.3 Low | G11 |
| §8 D1–D9 | named in each task's commit |
| §9 budgets | G1 (measured), G6 (backlog), G12 (all) |
| §11 red team | G13 |
| §7.5 H8 (live web preview, G-R14) | G13b |
| §12 ordering | header "Order" |
| §14 re-baseline | G0 |

**Types used across tasks:**
- `Shown`, `DisplayGate`, `EngineText`/`EngineToken`, `StreamGate` and `ShownMemo` (G1) are used by every later task.
- `AppModel.displayGate(for:)` (G2) is read by every projection in G3–G11.
- `LineGate` (G3) also serves `MonoBlock` check tails in G6 (`ItemDetail.checkTail`).
- `RedactedDraft` is declared in G1 as `nil`-only, and implemented in G10.
- `GatedNotice` (G9) is used by G13's recording poster.
- `DisplayLint` (G0) is lowered by each task and zeroed in G12.

**Name clash to settle in G1:**
- Nested projection types (`ItemRow.Shown`) would shadow the top-level `Shown` inside each row type.
- The projections are therefore top-level structs, named `Shown<Row>`: `ShownItemRow`, `ShownMergeRow`, `ShownReleaseRow`, `ShownGrantRow`, `ShownResourceRow`, `ShownMemoryRow`, `ShownSidebarRow`.

**Proportion:** 14 tasks.
- About 45 view files and about 25 model files are touched.
- About 2–3k changed lines: roughly 800 new in `Display/` and the tests, and the rest call-site changes.
- Code appears only as signatures. The algorithms are fixed by the spec (§6.2, §6.6, §6.7).

**Effort estimate:** 14 tasks at C's observed FW-B6 pace (implementer, independent review, fix rounds), by size:
- **L:** G4, G6, G7.
- **M:** G1, G2, G3, G8, G9, G10, G11, G13.
- **S:** G0, G5, G12.

That is roughly 8–11 working days of subagent-driven execution, plus a final review and a fix wave of 1–2 days, or about 2–2.5 calendar weeks with usage pauses. G4 is the riskiest, because it re-routes a whole tab through the ref path. G13 can stop the plan for a ruling if Step 3 finds a leak that no task owns.

## Ruling G-R15 (final fix wave, 2026-12-13)

Any editable field prefilled from stored company data goes through `RedactedDraft` and locking like G10, whoever typed it
first (stored config can hold a value, e.g. a token pasted into a command). Implemented as `PrefilledForm` over `ItemForm`,
`MergeSettingsForm`, `HostingForm` and `PushNtfyForm`; the saves (`saveMergeSettings`, `saveHosting`, `setPushNtfy(_:token:)`)
keep a locked field as stored and refuse a placeholder in the model. Spec §3.

## Merge with main (Plan S, X6a measure), 2026-12-13

- **What merged in:** Plan S (byte paths, lints) and X6a's Budget › MEASURE panel, plus main's billing, models, pacing, PR and issues settings panels.
- **How they are gated:**
  - The models hold raw state internally and draw `Shown` projections through the company's observed gate.
  - `MeasureModel.rows(_:)` and `shownError(_:)`, `BillingModel.capRows/routeRows/probeRows/presets(_:)`, `PRModel.landingRows/linkRows/trustedRows(_:)` and `BudgetModel.shownProviderSpend(_:)` are the projections.
  - The private vault gates in `BillingModel` and `PRModel` are removed.
  - `MeasurePanelGateTests` shows the withholding for a role or model label, an item title, a git error and `errorMessage`.
  - `RedTeamModelTests.projections` walks MEASURE, billing, provider spend and PR landing.
- **Lints:**
  - Every display rule stays at 0 except escape, which is unchanged at 8 (cap 25).
  - Plan G's code passes Plan S's `slashLiteral`, `pathSplit` and `pathPrefix` checks (zero scopes).
  - `pathRemove` goes down: `OpenInHandoff` is now 0, so its baseline entry and its exemption come off.
  - No baseline count rose.
- **Migrations:** Plan G registers none, so `registerPlanS` stays last and the golden is unchanged.

## Final fix wave (2026-12-13)

- MUST 1: `TextField(shown:)` and `SecureField(shown:)`, with `HumanTaskCard.shownLabel`. `titleInit` now covers the text
  inputs, Stepper and DatePicker, and the new `coreStrings` rule flags Core String members in title positions. Both are 0.
- MUST 2 (D6): the backlog form re-opens only on `updatedAt` and is re-gated on a gate change, keeping edits. The page
  editor pauses instead of closing.
- G-R15 is implemented (above). Should-fix 4–9 are done. Ruling G-R16 covers the gate build with the PEM (spec §14).
- Red team re-run as `g13f`: 55 dumps clean, OCR clean, seed 0 failed (`task-G13-report.md`).
- Full suite: only the known flakes failed (asyncSlots…, demoTimeout, stopHaltsRunningDemo).
