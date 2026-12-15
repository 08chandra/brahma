# Plan G — Gated display: design spec

**Status:** proposed (2026-12-12), awaiting the owner's answers to the open decisions below. Build order: cut from `main` **after Plan C (Collab-MVP) is merged and `main` is green**. §12 places it against S, R, P and X1.
**Motivating analysis:** the independent display audit of 2026-12-11, cited below as "the audit". It counted about 685 non-literal text draw sites in `Sources/BrahmaApp`: about 215 go through the stored-value gate, about 300 are safe by construction, and about 170 are **ungated**.
**Implementation plan:** `docs/superpowers/plans/2026-12-12-planG-gated-display.md`.
**Convention:** every decision in this spec that was not taken from the audit or the owner is marked **(architect's call)**. A builder may not reopen one of these without a controller ruling.

The file:line citations below were re-checked on `planC-fwb6-8` at `ebc1a141` (Plan C plus fix rounds FW-B6-8 and FW-B6-9). Task G0 re-checks them on merged `main` and records any drift in §14. A quick regex scan at that commit counts **622** non-literal sites in `Sources/BrahmaApp`: 513 `Text(verbatim:)`, 43 `.help`, 66 `.accessibilityLabel`. Attributed `Text(_:)`, titles and alerts make up the rest of the audit's ~685.

---

## Owner decisions (open, 2026-12-12)

Each question has a recommended answer. The plan is written to that answer. A different answer changes only the tasks named.

1. **A file or log that holds a stored value: hide the whole thing, or show it redacted?**
   - **Recommended:**
     - An artifact or file body is withheld whole, as Markdown already is (Ruling FW-B6-6, `FileBodyView.swift:322-327`).
     - A log or terminal tail is withheld **line by line**: only the lines that hold a value are replaced, so a server log stays useful.
     - `[redacted NAME]` placeholders appear only in the redacted editor (decision 3).
   - **Alternative:** show `gate.redacted(text)` everywhere. More useful, but it shows where a value sits and how long it is. That gives a partial-value oracle for patterns such as `sk-…[redacted]`.
   - Tasks affected: G3, G4.
2. **While the stored values can't be read (at launch, with the vault locked, or after a read error), is company text hidden?**
   - **Recommended:** yes, fail closed, as every C gate does today (`gate == nil` withholds). One banner, `Stored values can't be read — company text is hidden until they can`, sits in the existing `secretsBanner` slot (`AppModel.swift:24`) with the existing Load secrets action.
   - The launch read is one Keychain read per company, done before the first snapshot is drawn, so the hidden state normally lasts less than a poll.
   - Tasks affected: G2.
3. **Redacted edit: what happens when the owner saves text that still holds a `[redacted NAME]` placeholder?**
   - **Recommended:** refuse the save. The editor lists the remaining placeholders by name, and the owner deletes each one or replaces it with real text. The stored value never round-trips through the editor.
   - **Alternative:** put the original values back at the placeholder spots on save. The page keeps its secret, but the splice must survive arbitrary edits around the placeholder, which is a new source of bugs. **Not recommended.**
   - Tasks affected: G10.
4. **Opaque artifact formats in the ARTIFACTS tab (PDF, Office, images, video, glTF, archives).**
   - **Recommended:** route them through the same `Store.gatedBytes` path that `AR-<n>` refs already use (`RefBodies.swift:160-164`, `GatedBytes.swift:50`).
     - A PDF or Office file is scanned through the sandboxed archive and PDF reader.
     - A PDF the owner vouched for is shown only as its flattened copy.
     - Anything that can't be scanned is refused with the gate's own message.
     - Images, video and glTF get the raw-byte scan only. A value drawn into the pixels is out of scope (§3).
   - Tasks affected: G4.
5. **Web artifacts (HTML that loads files from its folder, optionally with scripts on).**
   - **Recommended:** before WebKit loads anything, every regular file under the artifact root passes `Store.gatedBytes`, within `ArtifactPolicy`'s caps. The page is served from a per-open confined copy of the files that passed, and is refused whole if any file is refused.
   - Script enabling (`scriptEnabledArtifacts`, `AppModel.swift:62`) stays. A script that computes a value from pieces the agent already knew is accepted as residual risk (§10 R4).
   - Tasks affected: G4.
6. **Handing a file or page that holds a value to another app (Open in…, Export, drag out).**
   - **Recommended:** a confirmation sheet names the secret (names are not secret), and Cancel is the default. This covers `OpenInHandoff.openCopy` (`FileCardView.swift:65`), the page export (`KBPageView.swift:176`) and `.draggable` (`BoardView.swift:136`, keys only, so it is already safe).
   - The owner owns the data. Brahma only keeps it off screens it draws by itself.
   - Tasks affected: G9.
7. **Ordering against S, R, P and X1 (§12).**
   - **Recommended:** start G as soon as C merges, as a lane beside S, and finish it before R and P start.
     - R moves `GlobalSearch.TextGate` and every `Store` extension into new targets.
     - P's polish pass edits every screen.
     - Either one landing first doubles G's conflict surface.
     - S touches 8 app files (§12).
   - Tasks affected: plan header only.
8. **The `// engine-text` escape cap.**
   - **Recommended:** at most **25** escapes when G12 lands, each with a one-line reason. Raising the cap needs a controller ruling.
   - Tasks affected: G0, G12.

---

## 1. Intent and why

Brahma's secrets model has two halves:
- the **engine** redacts stored values when it writes text (`Redactor`, `ContentScan.redact`);
- the **app** must never draw a stored value.

The engine half covers only values stored **before** the text was written. A value stored later, or text that never passes the engine's writer (git paths, server logs, files agents publish), reaches the app raw. Plan C added a render-time gate, `GlobalSearch.TextGate` (`Sources/BrahmaCore/Show/GlobalSearch.swift:108`). Its check (`holdsSecret`) uses the company's **current** values, every encoded form (`EncodedForms.expand`), the inert and skeleton spellings, and the secret patterns. C applied it surface by surface over six fix rounds (FW-B6-1 … FW-B6-9), and each round found more surfaces. The audit explains why: the gate is **opt-in at each draw site**. Of about 685 non-literal draw sites, about 170 never opted in.

The structural causes are the same kind Plan S named for the engine:

1. **A view can draw any `String`.**
   - `Text(verbatim:)`, `.help(_:)`, `.accessibilityLabel(_:)`, `.navigationTitle(_:)`, `Button(_:)` and the theme components (`Panel(title:)`, `MonoBlock`, `ErrorStrip`, `CapsLabel`, `MonoEmptyState`) all take a `String`.
   - Nothing tells a gated string from a raw one, so a reviewer must trace every argument back to its source.
2. **Models expose company text as `String`.**
   - `BrahmaAppModel` has 458 `public` `String`/`String?`/`[String]` properties in 73 files.
   - Some are gated copies (`RefItemCard`, `HandbookHitRow`), most are not (`ItemRow.reviewFlags`, `GrantRow.value`), and they share the same types.
3. **The gate is read about 30 times, each read its own copy.**
   - 30 `knownSecretValues` call sites in `BrahmaAppModel` each build a private `TextGate`.
   - Some were `@ObservationIgnored` (`HandbookModel.swift:75` at `ebc1a141`; FW-B6-10 (M1) made the Handbook's observed), so a newly stored value did not re-render the screen that shows it.
4. **Bytes skip the gate.**
   - The server log tail (`PreviewLog.tail`, `Supervision.swift:54`) and a CLI demo's sealed output (`:59`) are drawn line by line with no gate.
   - The ARTIFACTS tab reads the workspace file directly (`ArtifactSnapshot.swift:21`), unlike the `AR-<n>` ref, which goes through `Store.gatedBytes`.
5. **Owner lockout.** A Handbook page whose text holds a value can never be edited in the app (`HandbookPresentation.editable`, `HandbookPresentation.swift:165`), because the editor would show it raw. The item editor (`ItemEditorSheet.swift:20,42,103`) has the opposite bug: it opens on the raw text.

Plan G makes the invariant a property of types:
- **a view can draw only a `Shown`;**
- **only a gate can make a `Shown` from company text;**
- **a lint rejects every other path.**

## 2. Goals

- **G1 — One display type.**
  - `Shown` is the only value a view draws as company text.
  - Exactly two things can create one: `DisplayGate.show(…)` (company text, gated now) and `Shown.engine(…)` (engine literals and numbers).
  - A `nil` gate (values not read) creates a withheld `Shown`.
- **G2 — One drawing path.**
  - `GatedText(_ : Shown)` and `Shown` overloads replace every way a view puts text on screen or into the accessibility tree: tooltips, accessibility labels, window titles, alerts, buttons and labels, the theme components, the pasteboard and system notifications.
- **G3 — One gate per company, observed and fresh.**
  - `AppModel.displayGate(for:)` returns the company's `DisplayGate`. It is an observed property whose fingerprint changes when the stored values do.
  - Every screen re-renders when a value is added, replaced or removed. No model keeps a private gate.
- **G4 — Models expose `Shown`.**
  - Every company-derived field a view draws is a `Shown` (or `[Shown]`), computed from the raw row and the observed gate.
  - Raw presentation rows become `internal` to `BrahmaAppModel`, so the compiler stops any view from reaching them.
- **G5 — Bytes are gated.**
  - Log and terminal tails pass a line gate that also checks the joined text, so a value split across lines is caught.
  - Artifact bodies in the ARTIFACTS tab pass `Store.gatedBytes`, the same gate an `AR-<n>` ref uses.
  - A streamed read (`StreamGate`) checks across chunk boundaries.
- **G6 — Redacted edit.**
  - A page or item that holds a value opens in its editor as `gate.redacted(text)`.
  - Save is refused while any `[redacted …]` placeholder remains (owner decision 3).
  - The owner can always edit their own page.
- **G7 — Executable invariant.**
  - `DisplayLintTests` scans `Sources/BrahmaApp` and `Sources/BrahmaAppModel` and fails on any raw draw path.
  - The only escape is an explicit `// engine-text: <reason>`, counted and capped (owner decision 8).
  - A red-team run seeds a value into every surface after the text was written, then inspects every screen.

## 3. Non-goals

- Values drawn into images, video frames, 3D models or a PDF's rendered glyphs that no scan can read.
- Text the owner types into a field (a draft, a search query, a secret's own value in `SecretSheet`). The owner already holds it.
  - **Ruling G-R15 (final fix wave, 2026-12-13):** this covers only what the owner types in this edit. Any editable field
    **prefilled from stored company data** goes through `RedactedDraft` and locking like G10, whoever typed the stored text
    first: stored config can hold a value (a token pasted into a command). Clean fields open as stored; a field holding a
    value opens `[redacted NAME]`, or withheld and read-only (kept as stored by the save); the save refuses, in the model, a
    placeholder left in a field it writes. The shared shape is `PrefilledForm` (`Display/PrefilledForm.swift`): `ItemForm`
    (G10), `MergeSettingsForm` (main check command, timeout), `HostingForm` (project, account ID, production URL) and
    `PushNtfyForm` (ntfy topic, server). A gate change while one is open re-gates only the fields that hold a value now; the
    owner's other edits stay, an engine notice says what changed, and unread values pause the form instead of dropping it.
    Swept (`TextField(`/`SecureField(`/`TextEditor(` in `Sources/BrahmaApp`): every other field starts empty or from a
    literal (search, notes, new-item and hire forms, billing caps, backups, toolchain paths, domains, models, logins); the
    quiet-hour times are `HH:mm`, validated by the store, so they can't hold a value-like text.
- The CLI. It has `safe()` and the engine's redaction, and `brahma inbox show` is already gated (FW-B6-5).
- Agent prompts and tool output. Plan S covers them (`PromptBuilder`, `ToolOutput`).
- Changing what the engine stores. G never rewrites stored text. It decides only what the app draws.
- Layout, theme or wording changes beyond the withheld markers. Plan P owns the polish pass.

## 4. Anti-goals (what Plan G must not do)

- **No second gate.**
  - `DisplayGate` wraps `GlobalSearch.TextGate` and adds no matching logic of its own.
  - `StreamGate` and the line gate call `TextGate.holdsSecret` on every window they show.
  - Bytes go through `Store.gatedBytes`.
- **No fail-open fallback.**
  - A `nil` gate, a thrown read or a timed-out scan always withholds.
  - No code path returns the raw string when gating fails.
- **No gate inside a view.** Views never read the vault or build a gate. Only `AppModel` does, in one place.
- **No silent widening of C's rulings.** Every FW-B6 behaviour (read-only cards, inert links, marked hidden characters) stays exactly as shipped. G changes types around them and keeps their output byte-identical.
- **No "while here" polish.** A view task changes only what reaches the screen, and only how it reaches it.

## 5. What exists (built on, not duplicated)

| Piece | Where | Used for |
|---|---|---|
| `GlobalSearch.TextGate` (`holdsSecret`, `final`, `redacted`, `snippet`, `sameValues(as:)`, `display`) | `Sources/BrahmaCore/Show/GlobalSearch.swift:108-330` | the only matcher. Its `fingerprint` is a per-process salted hash of the values and stays `internal` (Ruling FW-B6-11 (2): no public API returns a value-derived hash; `identity` was removed); gates are compared with `sameValues(as:)` |
| `InvisibleMarkers.marked` | `Sources/BrahmaAppModel/Refs/InvisibleMarkers.swift:23` | `⟦U+XXXX⟧` markers for hidden and bidi characters |
| `RefBodies.withheldText` / `withheldLine` | `RefBodies.swift:496`, `RefExtras.swift:83` | the two withheld texts. G adds no third |
| `SafeMarkdown.renderGated`, `holdsSecret(_:gate:)` | `Sources/BrahmaAppModel/Inbox/SafeMarkdown.swift:37` | gated Markdown (raw **and** rendered) |
| `HandbookPresentation.shown`, `.editable`, `hitRows`, `treeRows` | `HandbookPresentation.swift:125-168` | the per-model pattern G generalizes |
| `AppModel.gatedItemCard`, `gatedInboxRow`, `gatedAskCard` | `Refs/AppModel+RefCards.swift:63-80` and Inbox | gated row copies. G turns them into the standard `Shown` projections |
| `Store.gatedBytes` → `GatedBytes` | `Sources/BrahmaCore/Refs/GatedBytes.swift:50` | the byte gate (stored values in every encoded form, archive members, PDFs, patterns) |
| `MemoryIndex.search(… text: .visible(gate))`, `MemoryIndex.gatedSearch(…, gate:)` | `Sources/BrahmaCore/Memory/MemoryIndex.swift:46-88` | the vault-blanked search (Ruling 57); `gatedSearch` (FW-B6-10 (N2)) is the app's: no hits with a nil gate, snippets cut by `TextGate.snippet` |
| `Store.secretsVersion()` | `Sources/BrahmaCore/Store/Store+Secrets.swift:562` | `"<count>:<max updatedAt>"`: a cheap freshness key |
| `Store.knownSecretValues(companyId:vault:)` | `Store+MemoryEntries.swift:47` | the values, read from the injected vault |
| PushDispatcher's per-company gate on push text | `Sources/BrahmaCore/Owner/PushDispatcher.swift:146-156` | the model for desktop notices (G9) |
| `FinalWaveB6Tests` source lints (`inboxViewDrawsNoUngatedLiveCard`, the `SafeMarkdown.load` regex, `handbookViewsDrawNoUngatedString`) | `Tests/BrahmaAppModelTests/FinalWaveB6Tests.swift:322,621,761` | the scan style `DisplayLintTests` extends |
| `scripts/ui-snapshot.sh`, `seed-demo.sh`, `SelectTarget` | `scripts/`, `Sources/BrahmaAppModel/LaunchOptions.swift` | the red-team run (G13) |

## 6. Architecture

### 6.1 Overview

```
 Store ──knownSecretValues──▶ AppModel.displayGates[companyId] : DisplayGate   (observed; fingerprint)
                                    │
           raw rows (internal) ─────┼──▶ model projections: Shown / [Shown]     (computed, memoized by fingerprint)
                                    │
 bytes: logs ─▶ LineGate ───────────┤
        artifacts ─▶ Store.gatedBytes (via the AR-<n> render path)
                                    ▼
 BrahmaApp:  GatedText(shown) · .help(shown) · .accessibilityLabel(shown) · Panel(title: shown) · ErrorStrip(shown)
             MonoBlock(shown) · Pasteboard.copy(shown) · NoticePoster(GatedNotice) · .navigationTitle(shown)
                                    ▲
                         DisplayLintTests (source scan, shrink-only → zero)
```

### 6.2 `Shown` and `DisplayGate` (in `BrahmaAppModel/Display/Shown.swift`, one file)

```swift
public struct Shown: Sendable, Hashable {
    public let text: String          // what is drawn: gated, hidden/bidi characters marked
    public let isWithheld: Bool
    fileprivate init(text: String, isWithheld: Bool)
    public static func engine(_ s: StaticString) -> Shown
    public static func engine(_ s: EngineText) -> Shown   // literal segments + Int/Double/Date/EngineToken only
    public static let withheld: Shown       // RefBodies.withheldText
    public static let withheldLine: Shown   // RefBodies.withheldLine
    public static let empty: Shown
}

public struct DisplayGate: Sendable, Equatable {
    public let fingerprint: String         // an opaque per-process generation token (never value-derived), or "unread"
    let gate: GlobalSearch.TextGate?       // nil: values not read → everything withheld
    public static let unread: DisplayGate
    public func show(_ raw: String) -> Shown                      // multi-line; markers; whole text gated
    public func line(_ raw: String, max: Int = SafeTitle.max) -> Shown  // TextGate.final, then markers; cut gated
    public func lines(_ raw: [String]) -> [Shown]                 // LineGate (§6.6.1)
    public func redacted(_ raw: String) -> RedactedDraft          // §6.7
    public func holds(_ raw: String) -> Bool                      // for read-only decisions (FW-B6-2/3b)
}
```

- **Minting (architect's call).** `Shown.init` is `fileprivate` to `Shown.swift`. Inside `BrahmaAppModel`, only `DisplayGate` and `Shown.engine` can create one. `BrahmaApp` cannot create one at all.
- **`show` vs `line`.** The two keep today's two output shapes byte-identical:
  - `show` is the shape of `HandbookPresentation.shown`: `holdsSecret` on the raw text, then `InvisibleMarkers.marked`, newlines kept.
  - `line` is the shape of `TextGate.final`: the display pipeline, the whole text gated, cut, and the cut gated again, plus markers on what remains.
- **`EngineText` (architect's call).**
  - It is `ExpressibleByStringInterpolation`. Its interpolations accept:
    - `Int` and `Double`;
    - `Date`, with an explicit `Date.FormatStyle`;
    - `EngineToken`, a closed enum of engine words: state and status raw values, `AskKind.title`, `ActivityKind`, and refs made only of an engine prefix and an engine-assigned number (`R-<n>`, `AR-<n>`, `G-<n>`, `F-<n>`, `A-<n>`, `mem:<n>`).
  - There is **no** `String` interpolation and **no** `Shown` interpolation.
  - Text that mixes engine words and company text is composed as a `String` first and passed to `gate.show` or `gate.line` **whole**. Concatenating two individually gated parts could rebuild a value that spans them, which is the case C's `final` guards against (gate whole, cut, gate the cut).
  - This mirrors Plan S's `Trusted` interpolation rule.
- **Equality.** `Shown` is `Hashable`, so a projection memoized by fingerprint can be diffed by SwiftUI without re-gating.

### 6.3 Drawing (in `BrahmaApp/Theme/Gated.swift`)

- `GatedText(_ s: Shown)` is a `View` wrapping `Text(verbatim: s.text)`. A withheld value is drawn in `BrahmaTheme.text2` italic. It is the **only** `Text(verbatim:)` with a non-literal argument left in `BrahmaApp`, apart from the counted escapes.
- `Text(shown:)` is a `Text` initializer, for `+` concatenation inside `AnsiLinesView`/`TerminalPreviewView.line` and `RefStyle.marked`.
- Each of these overloads takes `Shown`:
  - `.help(_:)`, `.accessibilityLabel(_:)`, `.accessibilityValue(_:)`, `.navigationTitle(_:)`;
  - `.alert(_:isPresented:…)` and `.confirmationDialog(_:…)` titles and messages;
  - `Button(_ : Shown, action:)`, `Label(_ : Shown, systemImage:)`, `Picker`/`Menu` labels.
- **Theme components take `Shown` or `StaticString`, never `String` (architect's call).** This covers `Panel(title:)`, `PanelHeader(title:)`, `CapsLabel`, `MonoChip(text:)`, `StatusChip(label:)`, `KeyValueRow`, `MonoEmptyState(_:detail:)`, `MonoBlock`, `ErrorStrip`, `FileLoadFailure`.
  - The `StaticString` init wraps `Shown.engine`, so engine literals stay one token at the call site (`Panel(title: "Pages")`).
  - A runtime `String` no longer compiles, so the compiler finds every site.
- **Pasteboard.** `Pasteboard.copy(_ : Shown)`:
  - copying a withheld `Shown` copies nothing and beeps;
  - `NSPasteboard.general.setString` appears only in this helper (today: `HumanTaskCardView.swift:94`, `RefContextMenu.swift:16`).
- **Text selection.** `.textSelection(.enabled)` on a `GatedText` copies only what is drawn, so it needs no further rule.

### 6.4 The company gate (`AppModel+DisplayGate.swift`)

- **State.** AppModel holds `public internal(set) var displayGates: [String: DisplayGate]`. It is observed and keyed by company id, because the menu bar, notifications and the company rail draw several companies at once. `func displayGate(for companyId: String?) -> DisplayGate` returns `.unread` for an unknown company.
- **Freshness.**
  - `Snapshot.load` reads `store.secretsVersion()` (one `COUNT`/`MAX` query) on every poll. When it differs from the version the gates were built at, or the company list changed, AppModel reloads `knownSecretValues` for each company **off the main actor** and publishes the new gates together.
  - A failed read sets that company's gate to `.unread`, which withholds everything. It never keeps the old gate.
  - The engine's own redactor reload stays as it is (`secretsReloadNeeded`).
  - When Plan P replaces the poll with change notifications, the `secret` table's topic drives the same reload. G records the topic name for P to use (§12).
- **One vault read per change (architect's call).** The gates are rebuilt only when `secretsVersion` changes or the company set changes, so a quiet app makes no Keychain read per poll.
  - `knownSecretValues`' side effect (`Redactor.protectShortValues`) still runs on every rebuild.
- **Migration.** The ad hoc gate reads are replaced by `displayGate(for:)` and removed: `HandbookModel` (3 reads, plus the `@ObservationIgnored` gate at `:75`), `AppModel+RefCards.cardGate`, `AppModel+Refs` (about 14), `AppModel+RefViews`, `DigestModel` and `ResourceDropModel`'s display reads. The engine-facing reads stay where they gate a **write** or a share (`ReviewDraft.swift:52`, `ResourceDropModel` intake, `AppModel+Refs` share paths), because a write must use the values read in its own transaction.
- **Fingerprint.** Reconciled with Ruling FW-B6-11 (2) (no public API returns a value-derived hash): `DisplayGate.fingerprint` is an opaque generation token, `g<n>` from a process-wide counter assigned when a `DisplayGate` is built, or `unread`. It holds nothing derived from a value. `AppModel` keeps the old `DisplayGate` (and so its token) when a rebuilt `TextGate` has `sameValues(as:)` the old one, so the token changes exactly when the values do. `DisplayGate`'s `==` is `sameValues(as:)`. Projections memoize on the token.

### 6.5 Models expose `Shown`

- **Raw rows go internal (architect's call).** These presentation rows keep their `String` fields, but become `internal` to `BrahmaAppModel`:
  - `ItemRow` (`Work/WorkPresentation.swift:36`), `GrantRow` (`Owner/AccessModel.swift:65`), `MergeRow` (`Merge/MergePresentation.swift:21`), `ReleaseRow` (`Release/ReleasesPresentation.swift:20`);
  - `ResourceRow` (`Resources/ResourcesPresentation.swift:7`), `MemoryRow` (`Memory/MemoryBrowserModel.swift:22`), `SidebarRow` (`Presentation/Sidebar.swift:26`);
  - `SmokeRow` (`Preview/PreviewBodiesMore.swift:7`), `OpenAPIOperation` (`Preview/OpenAPISummary.swift:4`);
  - the strings `ActivityText` and `BlockerText` (`Presentation/ActivityText.swift:34`, `Presentation/Formatting.swift:72`) produce.
- **Core records stay behind the model.** Core records a view draws today (`ReplayEntry`, `Agent`, `WorkItem`, `Artifact`) can't be made internal, because they are `BrahmaCore`'s. Views stop receiving them: the model hands over a `Shown` projection instead.
- **Each view gets a `Shown` projection.** Examples: `ShownItemRow`, built as `ShownRows.item(_:gate:)` (top-level, so it can't shadow `Shown`). Its company-derived fields are `Shown`. Its ids, keys used for actions and enum states stay typed values and are never drawn. Where a key **is** drawn, the projection has a `Shown` for it next to the action value.
- **Projections are computed properties on the observed model,** for example `AppModel.backlogRows: [ShownItemRow]`. They read `displayGate(for: selectedCompanyId)`, so a gate change re-renders them.
- **Memoization.** Large lists (backlog, activity, memory, merge queue) memoize the projection by `(fingerprint, raw rows)` in a `ShownMemo<Key, Value>` with one slot per list, so a poll that changes neither re-gates nothing.
- **C's gated cards stay.** `RefItemCard`, `GatedAskCard` and `HandbookHitRow` keep their output, and their `String` fields become `Shown` built by the same `DisplayGate` calls. Their pinned tests (FinalWaveB3/B4/B6) keep their expected texts and read `.text`.
- **Read-only decisions.** Read-only decisions (FW-B6-2, -3b, I-B) read `DisplayGate.holds(_:)` on the raw field, never `Shown.isWithheld`. The second would make a field shown as `(withheld)` for any reason read-only, which is a different rule.

### 6.6 Bytes

#### 6.6.1 Log and terminal tails (`LineGate`, in `Display/LineGate.swift`)

What it gates:
- `PreviewBody.status(…logTail:)` (`PreviewPane.swift:256-275`);
- `.backend(…logTail:)` (`BackendPreviewView.swift:35`);
- the CLI demo's `TerminalPreviewView(lines:)` (`PreviewPane.swift:279`, its spans at `TerminalPreviewView.swift:105-112`).

The algorithm (architect's call):
1. The tail as read (`PreviewLog.tail`: at most the last 64 KiB, `Supervision.swift:76-88`) is joined with `\n` and gated whole. If it is clean, every line is shown, through `show` for markers.
2. Otherwise each line that holds a value on its own becomes `Shown.withheldLine`.
3. The kept lines are joined again and gated. If they still hold a value (a multi-line value such as a PEM key, or one split across lines), the whole tail is withheld and the pane says `LOG WITHHELD — it held a stored secret`.
4. ANSI parsing (`AnsiText.parse`) runs **after** gating on the kept lines. Escape sequences can't hide a value from the gate, because the gate sees the raw bytes, SGR codes included, and `holdsSecret` also checks the skeleton with the dropped characters removed.

A tail is **re-gated on every poll**: it is small, and the gate may be newer than the text.

#### 6.6.2 Streams (`StreamGate`)

Any reader that gates text in chunks keeps an overlap of `maxFormBytes − 1` bytes between chunks. `maxFormBytes` is the longest UTF-8 form in the gate's expanded set, plus the longest pattern trigger. A value split by a chunk boundary is then always seen whole in one window.

Today no app reader streams: tails are read whole, and files go through `gatedBytes`. `StreamGate` exists for the case where `PreviewLog.tailWindow` grows past what one `holdsSecret` call should take (§9). Its property test (§9.1) pins the boundary behaviour, so a later streaming reader cannot regress it (architect's call: built and tested now, used by `LineGate` once a tail is over `LineGate.wholeLimit`).

#### 6.6.3 Artifact bodies (ARTIFACTS tab)

- `ArtifactSnapshot` stops building `FileBody` from the workspace file (`ArtifactSnapshot.swift:21`, `PreviewBodies.fileBody`). The ARTIFACTS tab instead renders each artifact through `RefBodies`' `.artifact` path (`RefBodies.swift:160-164`): `renderRef` → `Store.gatedBytes` → a per-open confined copy → `FileBody`.
- The tab and the `AR-<n>` ref then show the same bytes, with the same refusals and the same vouch and flatten behaviour (owner decision 4).
- Text, CSV, code and Markdown bodies from that copy are also gated as text at render (`CSVFileView`, `FileBodyView.swift:337-425`; `TextFileView`, `:427-460`), against the **current** gate. A value stored after the copy was made is then caught without a new copy. A body that holds one becomes the `WITHHELD` failure card Markdown already uses (`:322-327`).
- Web artifacts (owner decision 5) stage every regular file under the artifact root through `gatedBytes` into the confined copy, within `ArtifactPolicy`'s entry and byte caps. WebKit's content rule list keeps loads inside that copy, as it does inside the root today (`FileBodyView.swift:153-285`).
- QuickLook, image, video and glTF modes open only the confined gated copy, never the workspace path.

### 6.7 Redacted edit (`RedactedDraft`)

```swift
public struct RedactedDraft: Sendable, Equatable {
    public let text: String                 // gate.redacted(raw), checked: !gate.holdsSecret(text)
    public let placeholders: [String]       // the "[redacted NAME]" spans, in order
    public static func remaining(in edited: String) -> [String]   // placeholders still present
}
```

- **Opening.**
  - `HandbookModel.beginEdit()` and `ItemForm(item:…)` open on the raw text when `!gate.holds(raw)`, so today's behaviour holds for clean text.
  - Otherwise they open on `gate.redacted(raw)`, and only if the redacted text no longer holds a value. A value split across characters the redactor can't see through stays locked, with the existing `canEdit == false` message (`TextGate.redacted` doc, `GlobalSearch.swift:183-185`).
  - A `nil` gate opens nothing.
- **Saving.** `save(edit:…)` refuses while `RedactedDraft.remaining(in: edit)` is non-empty. It names the placeholders: `Remove or replace [redacted STRIPE_TEST_KEY] before saving: the stored value is never put back.`
  - The check runs in the model, not the view, so the CLI-parity path cannot bypass it.
  - The pattern is `\[redacted [^\]]+\]` (`ContentScan.swift:137`, `Secrets.swift:624`).
- **A placeholder the owner typed themselves** is refused too (architect's call). The text is indistinguishable, and refusing is the fail-closed reading.
- **Item editor.** `ItemEditorSheet`'s title, check command and description fields (`ItemEditorSheet.swift:20,42,103`) open through `ItemForm(item:handles:parentKey:gate:)` with the same rule. A field that can't be redacted is shown withheld and read-only, and the rest of the form stays editable.

### 6.8 Notifications, window titles and hand-offs

- **Desktop notices.**
  - `UNNotificationPoster.post` (`UNNotificationPoster.swift:58-63`) takes a `GatedNotice { title: Shown; body: Shown; … }` built by `AppModel` from `PostedNotice` with the company's `DisplayGate`.
  - A notice whose title or body is withheld is posted as the engine-only fallback `Brahma: 1 item needs you in <company>`. The company name is gated too, and if it is withheld the text is `Brahma: 1 item needs you`. This is the same fallback-to-counts rule PushDispatcher applies (`PushDispatcher.swift:153-154`).
  - Today the desktop path gates ask titles in core (`NoticeDelivery.swift:143-150`), but not notice titles or bodies (`:155`).
  - A posted notice persists in Notification Center, so this path re-gates at the poster with the gate at that moment.
- **Window titles.** `MainWindow.swift:60` (the company name) and `ChatView.swift:88` (a channel or DM title) use `.navigationTitle(_ : Shown)`.
- **Hand-offs** (owner decision 6). `OpenInHandoff.openCopy`, the page export and any drag of company text first run `DisplayGate.holds` on the bytes or text (through `gatedBytes` for files). If the check fails, a confirmation sheet is shown.

### 6.9 `DisplayLintTests` (in `Tests/BrahmaAppModelTests`, the scan style of `FinalWaveB6Tests`, comments blanked)

| Rule | Scope | Flags |
|---|---|---|
| `verbatim` | `Sources/BrahmaApp` | `Text(verbatim:` whose argument is not one string literal, outside `Theme/Gated.swift` |
| `textInit` | `Sources/BrahmaApp` | `Text(` with a non-literal first argument, or a literal containing `\(` |
| `modifier` | `Sources/BrahmaApp` | `.help(`, `.accessibilityLabel(`, `.accessibilityValue(`, `.navigationTitle(`, `.alert(`, `.confirmationDialog(` whose argument is not a literal or a `Shown` expression (by type: the `String` overloads are marked `@available(*, unavailable)` in `Gated.swift`, which makes this rule a compile error; the lint keeps the regex as a backstop for `Text(verbatim:)` inside them) |
| `titleInit` | `Sources/BrahmaApp` | `Button(`, `Label(`, `Toggle(`, `Picker(`, `Menu(`, `Section(`, `LabeledContent(`, `Link(`, and (final fix wave) `TextField(`, `SecureField(`, `Stepper(`, `DatePicker(` with a non-literal title (a field's title is its accessibility label; the gated form is `TextField(shown:)`/`SecureField(shown:)`) |
| `coreStrings` | `Sources/BrahmaApp` | (final fix wave) a view init whose first argument, labelled or not (not `shown:`), is a member access ending in a BrahmaCore public `String`/`String?`/`[String]` property name (`TextField(field.label, …)`, `Text(verbatim: x.title)`): Core's agent-written strings that `modelStrings` can't see. Zero |
| `pasteboard` | `Sources/BrahmaApp` | `setString(` outside `Theme/Gated.swift` |
| `notification` | `Sources/BrahmaApp` | `content.title =` / `content.body =` not from a `GatedNotice` |
| `rawSearch` | `Sources/BrahmaAppModel` | `MemoryIndex(…).search(` with no `text: .visible(` in the same call |
| `privateGate` | `Sources/BrahmaAppModel` | `GlobalSearch.TextGate(` outside `Display/` and the write-path allowlist (§6.4) |
| `modelStrings` | `Sources/BrahmaAppModel` | `public` stored or computed `String`, `String?` or `[String]` properties. Shrink-only. Target: only the ones annotated `// not drawn` |
| `escape` | both | count of `// engine-text:` lines. Must be ≤ the cap (owner decision 8), each with a reason after the colon |

- Every rule has a shrink-only baseline (`Tests/BrahmaAppModelTests/Fixtures/display-lint-baseline.json`, the shape of Plan S's `safety-lint-baseline.json`). G0 records the start values, and each task lowers its own.
- G12 sets every rule except `modelStrings` to zero, and `modelStrings` to its reviewed allowlist.
- C's existing lints in `FinalWaveB6Tests` stay. They become narrower duplicates and are not deleted (architect's call: deleting a security test needs a ruling).

### 6.10 What counts as engine text

Engine text is a `StaticString`, or an `EngineText` built only from literals, numbers, formatted dates and `EngineToken` cases. Everything else is company text, including:
- company, agent, team and channel names, handles and slugs (owner- or agent-chosen);
- item keys (`INITE-3`): the prefix comes from the company or team name and is checked only against the reserved prefixes (`IndustryPack.validateKeyPrefix`, `Sources/BrahmaCore/Org/IndustryPack.swift:262`), not for length or alphabet, so a key is company text and is drawn through `gate.line` (architect's call; §10 R3);
- every error description (`\(error)` can quote a path, a value or agent text).

## 7. Site inventory (verified at `ebc1a141`)

Severity follows the audit:
- **High:** the text never passed the engine's redactor, so it can hold **any** stored value.
- **Medium:** the text was redacted at write time, so it can hold only values stored after that.
- **Low:** error and status text, or text spoken only through accessibility.

### 7.1 High

| # | Site | Source of text | Task |
|---|---|---|---|
| H1 | `PreviewPane.swift:256-275` (`.status` log tail, `Text(verbatim: line)` at `:264`) | `PreviewLog.tail`, the server's own log | G3 |
| H2 | `BackendPreviewView.swift:34-35` (`AnsiLinesView(lines: logTail)`), and `:75,77,80,96,109,111,114` (smoke rows and OpenAPI method, path and summary) | server log; agent-authored OpenAPI copy | G3 |
| H3 | `TerminalPreviewView.swift:19` (footer), `:105-112` (spans), via `PreviewPane.swift:279` | `PreviewLog.outputTail`, the CLI demo's sealed output | G3 |
| H4 | `FileBodyView.swift:379` (CSV cell), `:448` (text line); web (`:153-285`), QuickLook (`:76-78`), image, video and glTF modes, via `ArtifactPreviewView.swift:49` | the workspace file an agent published (for example a `.env`) | G4 |
| H5 | `BacklogView.swift:103` (`.help(row.reviewFlags…)`), `:290` (`Text(verbatim: flag)`) | `WorkItem.reviewFlags`: git file paths, never redacted (the ref card already gates them, `AppModel+RefCards.swift:73`) | G5 |
| H6 | `GrantsView.swift:75` (`row.value`) | a grant's domain or path (`<value>.evil.com`) | G5 |
| H7 | `SearchModel.swift:80-85` (`MemoryIndex(store:).search` in `.raw`: a query oracle and raw snippets); also `HandbookModel.swift:224` | the memory index | **done in Plan C FW-B6-10 (N2)** for both: each calls `MemoryIndex.gatedSearch` (`SearchModel.swift:100`, `HandbookModel.swift:266`). G5 verifies it, and `rawSearch` pins both |

### 7.2 Medium

| Area | Sites | Task |
|---|---|---|
| Work | `BacklogView.swift:105,113,135,137,261-262,273,302,332-333`; `BoardView.swift:38,111,114,122,125`; `ItemEditorSheet.swift:36,83,129` (plus the prefilled fields, §6.7); `ItemMergeSection.swift:25-26` | G6 |
| Merge and releases | `MergeQueueView.swift:45,51,59,74,144,153-163` (incl. `.help` and accessibility); `ReleasesView.swift:66,100-117,209-210,226` (the rollback alert) | G6 |
| Conversation | `ChatView.swift:88,190`; `ActivityFeedView.swift:98`; `Sidebar.swift:151,175,184` (channel slugs, DM names); `NewDMPicker.swift`; `ThreadView.swift`; `Composer.swift` (placeholder names a channel) | G7 |
| People | `AgentsView.swift:115,202`; `MissionControlView.swift:95`; `AgentNowView.swift:22,50,68,86-87`; `TurnStreamView.swift`; the Map views (`MapTeamCardView`, `MapHoverCardView`, `MapHeader`, `VacancySheet`, `FillVacancySheet`) | G7 |
| Replay | `ReplayView.swift:126,219` | G7 |
| Memory and resources | `MemoryBrowserView.swift:45,153,155,193`; `ResourcesView.swift:50,101,135,154,189`; `PendingDropChips.swift`; `DropZone.swift:106` | G8 |
| Handbook residue | error strips (`HandbookView.swift:236-248`, being fixed in C); `KBPageView.swift:23` panel title (already gated in C as `pageTitle`; G8 makes it typed) | G8 |
| Notices | `UNNotificationPoster.swift:62-63` (persists in Notification Center); `RefContextMenu.swift:95` (purge alert with a title) | G9 |

### 7.3 Low

- **Errors in alerts and banners:**
  - `MainWindow.swift:90` (`model.errorMessage`) and `EngineBanner.swift:69`;
  - `ItemEditorSheet.swift:129`, `StartupErrorView`;
  - every `"Couldn't …: \(error)"` the models set.
- **Stall reasons:** `TopBar.swift:117` (`stallLine`), the `WhyPopover` (`:151`) and `MenuBarContent.swift:35`.
- **Drop chips:** `PendingDropChips.swift:77` and the trust tooltips.
- **Accessibility labels:** the file cards' labels (`FileCardView`, `AttachmentCardView`).
- **Theme internals:** `Components.swift`, `Controls.swift` and `Instruments.swift`. They draw whatever `String` they are given, so they are fixed by changing their parameter types (§6.3).

All of these are in G11.

### 7.4 Already gated by C (kept; typed in passing)

These are already gated by C:
- the Inbox (`InboxView`, the gated card copies);
- refs (`RefBodyView`, `CodeView`, `DiffView`, `FactCardView`, `AttachmentCardView` bodies);
- the Show bar and palette (`GlobalSearch.TextGate.hit`);
- CHANGES (`ChangesDiffView`, `ChangesBoardView`, `ReviewPopover`);
- the Handbook page (`KBPageView`, `HandbookView` lists) and the digest (`DigestModel.shown`).

Their projections change type to `Shown` in the task that owns their area, and their outputs stay byte-identical.

### 7.5 Live web preview (Ruling G-R14, added at G13)

The G13 red team found a site §7 did not list: the preview pane's WEB tab (a surface's page, the LIVE site and a `preview:` ref; `WebPreviewView`) drew the agent server's page in a `WKWebView` as served, so `<h1>Key <value></h1>` reached the screen (screens `mission`, `map`, `preview-web`, and behind `find`). WebKit content is outside `Shown` and outside the text dump. Artifacts' web mode was already gated (H4, G4).

| # | Site | Source of text | Task |
|---|---|---|---|
| H8 | `WebPreviewView.swift` (`LoopbackWebView`), via `PreviewPane.swift` (`.web`) and `RefBodyView.swift` (`PreviewRefBody`) | the agent-run server's responses (HTML, scripts, fetch/XHR bodies, headers), and the LIVE site's | G13b |

**Ruling G-R14 (controller, 2026-12-13).**
1. Web-preview traffic reaches WebKit only through the engine's path. There was no scheme handler or proxy, so one was added: WebKit loads `brahma-http(s)://<host>[:port]/…` (`WebPreviewScheme`), the web view registers `GatedSchemeHandler` (a `WKURLSchemeHandler`) for both schemes, and the content rule list lets only the gated origin through (`PreviewGuards.gatedRuleList`): no http(s) load is made by WebKit itself. The handler maps a load back to the upstream URL only when it names the preview's own origin, and fetches it with `URLSessionWebPreviewTransport` (ephemeral session per view, same-origin redirects only).
2. `WebPreviewFetcher` scans, with the company's `DisplayGate` (`holds`: every `EncodedForms` form of every value, the patterns, the skeleton and the multi-line pieces), the request URL (as written and percent-decoded) before it is sent, the final response URL and every response header, and the whole body before WebKit receives a byte. The body is scanned as it arrives (`WebBodyScanner`): each window carries the previous `StreamGate.overlap(for:)` characters (four times the longest form plus the pattern allowance, so at least the longest needle), a UTF-8 sequence cut by a boundary waits for its remaining bytes, and the skeleton is scanned the same way. The body is delivered only once complete and clean. On a hit (or with the values unread):
   - the response is not delivered (the load fails);
   - the pane shows `EngineLabels.webPreviewWithheld`, "Preview withheld: the page holds a stored value.", drawn as `Shown.engine`, with no company text; a body over `WebPreviewFetcher.maxBody` (64 MiB) is withheld the same way ("…too large to check.");
   - an activity line of kind `preview` is recorded once per load (`AppModel.recordWebPreviewWithheld`, engine words only).
   A gate change (a value stored later) reloads the page through the new gate.
3. No gate needle is put into the web content: the only user script is the fixed CSP script, and the handler passes on only what the upstream sent (`WebPreviewGateTests.noUserScriptCarriesAValue`).
4. Residual: see §10.1. The WEB tab carries a persistent engine label, `EngineLabels.webPreviewLiveLabel`, "Live page — not gated for runtime-built text", drawn outside the web view.

## 8. Behaviour changes an owner could notice

| Row | Change | Surfaced as |
|---|---|---|
| D1 | A string that holds a stored value now reads `(withheld)` or `(withheld: it held a stored secret)` on screens that drew it raw before (§7.1, §7.2) | the existing withheld texts, `text2` italic |
| D2 | Storing a new value re-renders every open screen within one poll | no new UI |
| D3 | While values can't be read, company text is hidden (owner decision 2) | the `secretsBanner` line with Load secrets |
| D4 | A log line holding a value reads `(withheld)`. A tail whose kept lines still hold one is withheld whole | `LOG WITHHELD — it held a stored secret` |
| D5 | The ARTIFACTS tab refuses or flattens exactly as `AR-<n>` does | the gate's own refusal text in `FileLoadFailure` |
| D6 | A page or item that holds a value opens in its editor with `[redacted NAME]` placeholders, and save is refused until they are removed | the editor's notice line and a disabled Save with the reason |
| D7 | A desktop notice that would hold a value is posted as `Brahma: 1 item needs you in <company>` | Notification Center |
| D8 | Copying a withheld string copies nothing | a system beep |
| D9 | Open in…, Export or drag of something that holds a value asks first | a confirmation sheet naming the secret |

Every changed golden or snapshot names its D-row in the commit message.

## 9. Performance

- **The cost** is `TextGate.holdsSecret`: a literal needle pre-check (`mayHold`), then `ContentScan.redact` only on a hit. Most company text has no needle, so the cost is one `NSString.range(of:)` per needle.
- **Budgets** (release build, asserted by `DisplayBenchTests` with `BRAHMA_BENCH=1`, measured in G1, re-run in G6 and G12):
  - the 2000-row backlog projection: ≤ 50 ms cold, ≤ 4 ms warm (memo hit);
  - a 200-line tail: ≤ 10 ms;
  - one `DisplayGate` rebuild for 50 stored values: ≤ 30 ms, excluding the vault read.
  - A budget missed by more than 2× stops the task for a controller ruling. The fix is the memo or the needle list, never skipping the gate.
- **Memo** (`ShownMemo`): one slot per list, keyed by `(fingerprint, raw hash)`. It never stores a raw string: the key is `StableHash.fnv1a64` of the raw rows, and the value is the already-gated projection.

### 9.1 Testing strategy

- **Unit and property tests** (`ShownTests`, `LineGateTests`, `StreamGateTests`, `RedactedDraftTests`):
  - for random company strings with a value inserted at a random offset, in a random encoded form (`EncodedForms`), with hidden characters inside it, `show`, `line` and `lines` never return a `.text` for which `TextGate.holdsSecret` is true, and never one containing the raw value;
  - `StreamGate` finds every value at every chunk boundary offset;
  - `RedactedDraft` round trips never contain the value.
- **Freshness** (`DisplayGateFreshnessTests`): store a value after text was written. Within one `refreshSnapshot`, every projection that showed it shows it withheld, through observation tracking (`withObservationTracking` fires). A failed vault read gives `.unread`.
- **Parity:** C's pinned FinalWave tests keep their expected strings.
- **Lint:** `DisplayLintTests` (§6.9), with its regex self-tests on spaced and wrapped forms, like FW-B6-9 (2).
- **Red team (G13):** §11.

## 10. Risks

- **R1 — Conflict surface.** G touches about 45 view files and about 25 model files. Mitigation: tasks are cut by area, and each is independently mergeable. Owner decision 7 orders G before R and P.
- **R2 — Byte-identical C outputs.** Re-typing C's gated cards could change a pinned string. Mitigation: `Shown.text` is compared to the old `String` in the existing tests, and any change is a D-row or a bug.
- **R3 — `EngineToken` creep.** Every new token is a way around the gate. Mitigation: `EngineToken` is a closed enum in one file, and adding a case needs a reviewer's sign-off in the task's review notes. Item keys are **not** a token (§6.10): their prefix is not validated for length or alphabet. A key drawn withheld still works as an action value, because actions use the raw key held next to its `Shown`.
- **R4 — Scripted web artifacts.** A script can assemble a value from parts. It is accepted (owner decision 5), because an agent that holds the parts can already use them.
- **R5 — Withheld storms.** A short value protected as a whole token (`protectShort`) could withhold many rows. That is the existing FW-7b behaviour, unchanged, and the red-team run measures it.
- **R6 — Requires full Xcode.** `BrahmaApp` is SwiftUI. Every task must build the app target (`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build`), and a CommandLineTools-only machine cannot run G.

### 10.1 Residual (G fix round 1)

What the gates do not see, recorded so a later plan can close it or accept it:

- **Non-UTF-8 text inside bytes.** `Store.gatedBytes` → `SecretGate.scanBytes` → `ContentScan.scan` matches the values' UTF-8 forms (raw, percent, JSON, lower/upper hex, base64 at each alignment; `EncodedForms.expand`). Covered: plain and UTF-8 text, PNG `zTXt`/`iCCP`/compressed `iTXt` (inflated, `EmbeddedContent.pngTexts`), zip members, and every PDF part the sandboxed helper decodes. **Not covered:** a value written as UTF-16/UCS-2 (a UTF-16 `.txt` or `.csv`, XMP serialized as UTF-16, an EXIF `UserComment` in `UNICODE`, Windows resource strings), or Latin-1/other legacy encodings of a non-ASCII value (PNG `tEXt`); and metadata compressed in a container the engine does not walk (e.g. HEIC/AVIF item data, TIFF tags in a compressed strip, WebP with a compressed chunk). Such bytes are a binary or an image to the gate, so a match needs the value's UTF-8 bytes; JPEG APP1 EXIF/XMP in UTF-8 is matched as raw bytes. Values drawn into pixels are F2.
- **Multi-line values (G fix round 1, M1; re-review minors 1, 2, 5, 6).** Each value-like line of a multi-line value (16 characters or more) and its value-like stride-16 pieces are stored values of the gate itself (`DisplayGate.values`, `textGate`), so every path — renders, cards, titles, sharing rows, search — sees a whole stored line or an unbroken stretch of 31 characters or more, in every encoded form. `DisplayGate.holdsValuePart` (the `show`/`line`/`lines`/`holds` paths) also sees **any** 16 consecutive characters of the compact text (white space, controls, format and default-ignorable characters removed, by scalar), however re-wrapped. Value-like: no `-----` armor, 8 or more distinct characters, and upper, lower and digits, or 4 or more digits and 4 or more letters (Ruling request G-R (c): config boilerplate such as `[default]`, `"type": "service_account",` or `auth_provider_x509_cert_url` withholds nothing). **Not covered:** a key re-wrapped at 15 columns or fewer **with a visible per-line prefix** (`> `, a timestamp): no 16 consecutive value characters remain, so it can be drawn in full on the `show`/`line` paths and is drawn on the other paths whenever no stretch of 31 is unbroken; a stretch with no 16 value-like characters (a 16-gram of base64 without a digit or a case is skipped, ~7 %); pieces are matched as written on the compact path (the encoded forms only for the stored lines and stride pieces).
- **Stream overlap.** `StreamGate` scans the text and then its skeleton (hidden characters removed), so any number of hidden characters between a value's characters is seen across a chunk boundary; a value whose own characters are separated by **visible** filler is not a value.
- **Live web preview (Ruling G-R14).** Every byte WebKit gets passed the gate (§7.5), but a page's scripts can still **compose a value at run time from parts that are each clean** (two halves in two responses, `String.fromCharCode`, arithmetic on a clean seed), and that text renders. The WEB tab says so with its persistent label. Also: a streaming response (server-sent events, a long poll) is delivered only once it ends, so it never shows; a same-origin subresource written as an absolute `http://` URL is blocked by the rule list (a main-frame link of that form is reloaded through the gated scheme); WebSockets stay blocked, as before; and a value in an encoding the gate does not expand (every character percent-escaped, `\uXXXX`-escaped JSON, UTF-16) is not seen, as for artifacts. A secret pattern in page text (`sk-` and 20 characters in minified JS) withholds the page: fail closed.
- **Matcher residuals (final fix wave, should-fix 7).**
  - **Cross-script confusables.** Text is normalized with NFKC only: a value retyped with look-alike letters from another
    script (Cyrillic `а` for Latin `a`, Greek `Ο` for `O`) is a different string and is drawn. A confusables skeleton
    (UTS #39) is not applied.
  - **Case variants of short values.** A value whose slug is under 8 characters is matched as stored (and in its encoded
    forms), not case-folded: `ABC123x` stored is not seen as `abc123X`. Longer values' slug forms are case-insensitive.
  - **Static-HTML spellings in the live web preview.** Closed in the fix wave for the common cases: an HTML response
    (`Content-Type` holding `html`) is scanned once more with comments and tags removed (a value split by `<b>…</b>`) and
    character references decoded (decimal, hex and a short table of named ones, `&shy;` and the zero-width ones included)
    (`WebPreviewFetcher.htmlText`, `WebPreviewGateTests.htmlEntitiesAndTagSplitsAreWithheld`). Final fix wave 2: the scan
    is `HTMLStaticText`, a hand-written scanner over the body's UTF-8 bytes, linear in the body (the regexes it replaced
    were quadratic on `<` or `<!--` repeated: 80 KB took 12–25 s), reading every input as they did, and it stops at the next
    64 KiB when the load is cancelled (`htmlScanIsLinearOnAdversarialBodies`, `cancelledLoadStopsTheScanAndDeliversNothing`).
    The body is also scanned with its references decoded and its tags kept, so a value written as references inside an
    attribute (`value=`, `alt=`, `title=`), which stripping the tags drops, is withheld
    (`referenceEncodedValueInAnAttributeIsWithheld`). **Not covered:** named references outside that table, text a stylesheet draws (`content:` in CSS, `::before`), a value split across
    attributes or elements the layout puts side by side but the source does not (absolute positioning, flex `order`), and
    HTML served under another content type.
- **White space in stored text (Plan O gate fix round 3).** White space inside an escape (`%6 8`), or between two adjacent escapes (`%5A…%4B\n%32…`, `\xc3 \xa9`), is joined wherever stored text is read or scanned. **Accepted limit:** a value, or the part of one, that is written raw and is broken by ordinary white space (`Zq7RvK2m Wp9XtB4n`) is kept in stored text: joining raw words would take ordinary prose out. The display gate still withholds it. The same holds where one side of the white space is a raw character and the other an escape.
- **Message search** (G-R (b)): `SearchResultsView` draws `hit.message.text` raw (match and drawn text not gated); moved to G7.

## 11. Red-team acceptance (G13)

1. **Seed.** `scripts/seed-redteam.sh` creates company `Redteam` in a temp home (the `ui-snapshot.sh` rules: file vault, fake claude, never the real data home).
   - It writes text holding the canary value into every surface in §7: item titles, blockers, checks, review flags (a committed file named with the value), channel slug, agent name, grant value, memory fact, resource name, KB page, server log, CLI demo output, artifact (`.env`, `.csv`, `.html`, `.pdf`), release version, merge detail, activity, a notice, and an error message (a path holding it).
   - Then it stores the value as a secret, so it is stored **after** the text was written and the engine's write-time redaction never saw it.
   - A second value is stored first and written afterwards, to check the write-time path too.
2. **Walk.** For every `SelectTarget` case and every sheet (`AppSheet`), `ui-snapshot.sh` with `BRAHMA_SNAPSHOT_REUSE_HOME=1` takes a PNG, and a new harness flag `--ui-text-dump <file>` writes every string in the key window's accessibility tree, tooltips included.
3. **Check.**
   - `scripts/redteam-display.sh` fails if any dump contains the value in any form from `EncodedForms.expand` (raw, percent, hex, base64 at each alignment).
   - The posted notices (a recording poster) and the pasteboard after a copy-all on each screen are checked the same way.
   - A reviewer reads every PNG and records `seen: none` per screen in `task-G13-report.md`.

## 12. Dependencies and ordering

- **After C.** G consumes C's `TextGate`, `InvisibleMarkers`, `SafeMarkdown.renderGated`, the gated cards, `Store.gatedBytes` and FW-B6-10's `SearchModel` fix.
- **Beside S.** S touches these app files:
  - `AppDelegate.swift`, `MenuBarContent.swift`, `StartupErrorView.swift`;
  - `AppModel.swift`, `EngineHost.swift`, `ToolLocator.swift`;
  - `ClaudeUpdatesPreference.swift`, `AppModel+Work.swift`.

  Of these, **`MenuBarContent.swift`, `StartupErrorView.swift`, `AppModel.swift` and `AppModel+Work.swift`** overlap G (G7, G11, G2, G6). The rest of S is `BrahmaCore` and `BrahmaSafety`. Whichever lands second rebases. The conflicts are small and additive.
- **Before R** (owner decision 7). R splits `BrahmaCore`, which moves `GlobalSearch.swift`, `GatedBytes.swift`, `Store+Secrets.swift` and `MemoryIndex.swift`. G only reads these (Ruling FW-B6-11 (2) keeps `TextGate.fingerprint` internal, so G changes no `BrahmaCore` line). If R lands first, G0 re-points the names.
- **Before P** (owner decision 7). P's polish pass, `ThemeLintTests`, `TruncatedText` and `ErrorState` touch every screen and the theme components that §6.3 re-types. If P lands first, G's G1 and G11 must re-type P's new components too. If G lands first, P's components are born taking `Shown`. P's change notifications should name the `secret` table topic for §6.4.
- **X1.** X1 touches `AppModel.swift`, `EngineHost.swift`, `Formatting.swift`, `AppModel+Refs.swift` and `WorkSnapshot.swift` in the app. **`AppModel+Refs.swift`** (G2's gate migration) and **`WorkSnapshot.swift`** (G6's rows) are the likely conflicts. X1 builds after S, R and P, so G before R puts it before X1 as well.

## 13. Follow-ups (not in Plan G)

- F1: a `Shown`-typed CLI printer (`safe()` with a gate), for parity in `brahma` output of text stored after it was written.
- F2: gated OCR of image artifacts. This would cover values drawn into pixels (§3).
- F3: re-splice redacted edits (owner decision 3, alternative), if the owner asks for it after dogfood.

From the gate review of Plan O (fix round 3):

- F4: fields of rows stored before the gate that are cut by `max:` before they are gated: in `ReviewDigest`, in `WorkTools`, and the `TurnDigest` fields that `redacted(by:)` omits.
- F5: PR titles and bodies are not gated. **This is a precondition for enabling sends:** it must be done before `NoChannelGate` ever allows one.
- F6: `.rtf` and `.step` files are scanned as binary, though they are text.
- F7: a stray partial escape directly before a value, in a text that mixes single and double encoding.
- F8: the last bits of a redacted base64 value stay after its marker (`[redacted NAME]g==`).
- F9: PDFs and images in the resource mirror are scanned as raw bytes; their decoded parts (`EmbeddedContent`) are not.
- F10: `claude plugin validate` output printed by the CLI's extension lint is cut before it is gated (a proposal's stored issues are gated first).
- F11: an encoded value written over several lines of a diff has the diff's own `+`/`-` between its parts: the merge scan joins the added lines, a reviewer's digest does not.

## 14. Re-baseline on merged `main` (G0, 2026-12-12)

Measured on `plan-gated-display` after merging `planC-fwb6-8` at `ede78d0a` (Plan C's final state, FW-B6-10 and FW-B6-11 included). Plan C is not merged to `main` yet; this branch is its stand-in.

**Lint start values** (`Tests/BrahmaAppModelTests/Fixtures/display-lint-baseline.json`):

| Rule | Hits | Files |
|---|---|---|
| `escape` | 0 | 0 |
| `modelStrings` | 494 | 74 |
| `modifier` | 121 | 55 |
| `notification` | 2 | 1 |
| `pasteboard` | 2 | 2 |
| `privateGate` | 52 | 12 |
| `rawSearch` | 0 | 0 |
| `textInit` | 9 | 9 |
| `titleInit` | 25 | 18 |
| `verbatim` | 489 | 86 |

- Non-literal draw sites (`verbatim` + `modifier` + `textInit` + `titleInit`): **644**, against 622 at `ebc1a141` (+3.5 %, inside the 20 % stop line). The lint's `textInit` counts only `Text(` with an unlabelled non-literal first argument, and `titleInit` only an unlabelled one, so `Button(action:)`-style calls are not counted.
- `privateGate` also counts `knownSecretValues(` calls (the spec's rule names only `GlobalSearch.TextGate(`): those reads are what builds every private gate. `DisplayLint.writePathAllowlist` starts with `Changes/ReviewDraft.swift` only; G2 reviews the rest.
- `modelStrings` is 494 (the spec's 458 counted 73 files; the lint finds 74 and counts `public let` and `public static` too).

**§7 sites.** Between `ebc1a141` and this merge only `AppModel.swift`, `Handbook/HandbookModel.swift` and `Search/SearchModel.swift` changed in the app and model; every view line in §7 is unchanged. Re-checked: `PreviewPane.swift:264` (`Text(verbatim: line)`), `:279` (`TerminalPreviewView(lines:)`); `BackendPreviewView.swift:35`; `TerminalPreviewView.swift:16` (`AnsiLinesView(lines:…spans:)`); `FileBodyView.swift:379,448`; `ArtifactSnapshot.swift:21`; `BacklogView.swift:103,290`; `GrantsView.swift:75`. Moved model lines: `AppModel.refreshSnapshot` is at `:681` (was `:670`), `refArchives` at `:134` (was `:132`), the raw `"Search failed: \(error)"` at `:598`; `HandbookModel`'s search is at `:266` (was `:224`).

**H7.** Done in Plan C: FW-B6-10 (N2) routes `SearchModel.searchMemory` (`SearchModel.swift:100`) and `HandbookModel.runSearch` (`HandbookModel.swift:266`) through `MemoryIndex.gatedSearch` (the `text: .visible(gate)` search; no hits with a nil gate; snippets cut by `TextGate.snippet`). `rawSearch` is 0 at the start. The message search (`SearchModel.search`, `Store.searchMessages`) is not a memory search and is outside H7; it is listed for G7.

**`EngineToken` cases G1 needs:** `state(AgentState)`, `itemStatus(WorkItemStatus)` (the plan's `ItemStatus` is `WorkItemStatus`), `askKind(AskKind)` (only the engine's own kinds draw their `title`; any other kind draws `ask`, because `AskKind.title` falls back to the raw value, which a later plan may let an agent choose), `activityKind(ActivityKind)`, and `ref(prefix: EngineRefPrefix, number: Int)` with `EngineRefPrefix { R, AR, G, F, A, mem }`.

**Bench (G1, debug build, shared machine, `BRAHMA_BENCH=1`):** tail of 200 lines through `LineGate` 14.0 ms (budget 10); gate rebuild for 50 values 18.2 ms (budget 30); backlog stand-in, 2000 rows `line`d: cold 442 ms (budget 50), warm from `ShownMemo` 0.62 ms (budget 4). A debug build is about ten times slower than the release build the budgets are pinned for, so in debug the bench allows 20 × the budget (release: 2 ×). The cold backlog number is the one to re-measure in release before G6 builds the real projection; no release run was made here.

**Lint after G1:** `verbatim` 482 (−7: the theme components and `ErrorStrip` now take `StaticString` or `Shown`); the rest unchanged. `modelStrings` leaves out `Sources/BrahmaAppModel/Display/` (the gate's own types, whose `String` is the gated output). The deprecated `String` overloads warn at 256 call sites (unique `file:line:col`).

**Bench after the merge with main (final fix wave, 2026-12-13, release with `-Xswiftc -enable-testing -Xswiftc -DDEBUG`,
needed since main's tests use DEBUG-only hooks; the numbers are compared with the release budgets by hand, as the `DEBUG`
flag gives `within` its 20× room; load average 1.4 at the start, 4.8 at the end, another agent idle):** tail 3.3 ms; tail+PEM
**6.0 ms** (was 12.1 ms at G12b, 11.0 ms before it: `ValuePieces.isDropped` now answers ASCII without the `CharacterSet`
and property lookups, the same answer, `FinalFixWaveGTests.asciiFastPathMatchesTheFullTest`), inside the 10 ms budget;
rebuild 8.1 ms, rebuild 50+PEM 11.0 ms; backlog cold 31.4 / warm 0.36 ms; backlogRows cold 34.2 / warm 2.4 ms;
backlogRowsWithPEM cold 30.0 / warm 3.1 / one row changed 2.9 ms (re-projected 1).
**Gate build with the 3 KB PEM (10 values + PEM): 47.8 ms**, now asserted (`backlogRowsWithPEM`, the rebuild budget).
**Ruling G-R16 (fix wave):** it is over the 30 ms rebuild budget but inside the 2× stop line (60 ms), and it is the first
gate the process builds (the same gate shape built later, 50 values + PEM, is 11.0 ms): the cost is one-time set-up, not
per rebuild. Accepted with these numbers; the assertion holds it to 2× (60 ms) in release.
Final fix wave 2: in debug the gate build is held to 200 ms, not `within`'s 20× (600 ms): measured 141–143 ms in debug
(three runs, load average 1.5) against 47.8 ms in release, so 200 ms is the release stop line scaled by that ratio, with
room for a shared machine. G-R16 also covers the **app-wide union** (`DisplayGate.union`, several companies' values): it
was built on the main actor on the first `appWideGate` read after a change; it is now built off the main actor by
`refreshDisplayGates`, as the per-company gates are, and published with them under the same token cache (a read whose
values are unchanged keeps the cached union and its token). The main actor makes only the unions that cost nothing (no
company or one, or one unread); a miss over several read gates is `.unread` until the refresh that builds it publishes
(`FinalFixWave2GTests.appWideUnionIsBuiltWithTheRefresh`).
