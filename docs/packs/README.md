# Pack drafts (PRE-8) — for owner review, not loaded by any build

**Date:** 2026-12-17. **Review:** OWN-21. **Consumers:** CONT-0 imports `content.json` after review (X3a Tasks 0 and 11);
PROD-0 completes `media.json`, `physical.json` and `business.json` (X3b). Decision 19: content first.

| File | State | Roles | Item types | Owner-gated (`landGate: owner`) | Editions |
|---|---|---|---|---|---|
| `content.json` | **full draft**: Role Card v2 prompts, playbooks, rubrics, kit defaults | 8 | 11 | outline, final-manuscript | pdf, epub, site, newsletter-html |
| `media.json` | light draft: short role cards, no playbooks | 8 | 9 | brand-kit, logo | asset-pack, deck-pdf |
| `physical.json` | light draft (design only; nothing is ordered) | 9 | 12 | requirements-spec | design-package, drawings-pdf |
| `business.json` | light draft | 9 | 10 | business-plan, pricing-model, campaign-plan, pitch-deck | data-room |

Rosters and owner gates follow spec §8.3.3. Additions to the spec's rosters: each pack also has a `director` role
(`deputy-editor`, `art-director`, `program-manager`, `chief-of-staff`), because `OrgShape.director` must name a real role.
The content pack also gets a `publication` container and an `edition-design` item; media and business get a container
type each (`campaign`, `initiative`).

## Format

The files use the real v1 schema, `IndustryPack` in `Sources/BrahmaCore/Org/IndustryPack.swift`: `id`, `version`, `title`,
`roles` (`RoleTemplate`), `itemTypes` (`ItemTypeDef`), `org` (`OrgShape`), `defaultCadence`, `askApprovers`,
`reservedCategories`, `connectors`, `triggerRoles`, `autoMerge`, `autoMergePaths` and `handbook`. Role prompts follow the
Role Card v2 layout of `SoftwarePack` (Mission … Output template). Each prompt names the role's title and ends with the
`STATUS:` line, as `PackTests` expects of the software pack. v1's `JSONDecoder` ignores unknown keys, so the v2 fields
below sit beside the v1 fields.

**Schema v2 fields from spec §8.3.1:** `family`; `roles[].models` as classes (`deep`/`standard`/`fast`); and on item types
`landGate`, `rubric` (≤ 12 criteria, numbered `n`), `checkKit` and `previewKind`; plus pack-level `editions`, `toolchains`,
`channelsSuggested` and `sourcePolicy`.

**Proposed here, not in the spec. Each needs an explicit yes in CONT-1:**

| Field | Why |
|---|---|
| `functions` (`{"ceo": [...], "cto": [...]}`) | The engine finds "the CEO" and "the CTO" by `rolesCovering("ceo"/"cto")`. That lookup drives `set_main_check` (only a CTO may set it: `Store+MergeSettings.swift`), the reviewer fallback (`Store+Review.swift`), audits (`Store+Audit.swift`), the lead executive in `OrgGenerator.generate`, repo-import assignment (`RepoImport.swift`), the architecture channel (`Store+Org.swift`) and acting-CEO succession (`Store+Asks.swift`, `Store+Attrition.swift`). v1 `validate()` refuses `covers: ["ceo"]` in a pack with no `ceo` role. **Without this, nobody in a content company can set the main check.** |
| `access.webRead` | Researchers and fact-checkers must read the web (tainted). The only read-only web preset covers `Grants.engineeringRoles` (`engineer`, `qa`, `devops`, `security`, `architect`) and a list of software documentation hosts. |
| `kitDefaults` | Pack-wide kit settings (house-style files, the Hunspell dictionary, cite rules, loudness targets) so per-item `checkKit` entries stay short. |
| `checkKit` shape | `{paths, timeoutSeconds, rules: [{kit, args}]}`, shaped like `CheckSpec`. `checkTemplate` (v1, unused today) carries the composed `brahma-check …` command. Placeholders: `{slug}`, `{paths}`, `{minWords}`, `{maxWords}`, `{channelSpec}`, `{maxChars}`. Kit arguments are proposals for CONT-3/PROD. |
| edition recipe shape | `{id, title, from: "main", toolchains, inputs, command, outputs, previewKind, note}`. |
| `toolchains[]` shape | `{id, version, licence, requiredBy}`. CONT-5 adds `url` and `sha256`; versions say "pin in CONT-5". |
| `itemTypes[].recurring` | A newsletter suggestion for X3a Task 12 (a recurring item whose plain-code pre-check skips the turn when idle). |
| `_draft` | Review metadata. Delete it on import. |

## Validation run (a script mirroring `IndustryPack.validate()`, kept outside the repo)

- All four files pass every v1 rule except one: the model values are v2 classes. That failure is expected, because the
  legacy decode only runs from old to new (`opus→deep`, `sonnet→standard`, `haiku→fast`). The v1 rules checked: unique
  ids; known tools; `handlePrefix` pattern; known covered roles; prompt ≤ 5000; playbooks ≤ 2500 with known type keys;
  org, approver and trigger roles known; handbook and auto-merge paths relative; cadence; reserved-category pattern.
- v2 shape checks: `landGate` ∈ {review, owner}; rubrics ≤ 12; kit names from spec §8.3.4; relative kit paths ≤ 50;
  edition toolchains declared; `functions` and `access` roles known.
- CONT-1 must run the real validator on schema v2. These drafts are not loaded by any test.

## Other engine facts the drafts ran into (for CONT-0/PROD-0)

1. `AskKind`s are software-named (`prd`, `architecture`, `sprintPlan`, `release`). The packs reuse them: role prompts
   call the editorial brief "propose_decision (kind prd)". A v2 per-pack display label would read better in the Inbox.
2. `blob_add` (X3a Task 7) is not yet in `CompanyToolNames`, so no role lists it. Media and physical roles need it once it
   exists.
3. The `fonts` kit is X3b (media), so the content pack does not use it. Content font licences are a rubric line on
   `edition-design` until then.
4. `RoleCards.render` prints `models:` with a `sonnet` fallback, and groups tools by the software groups. It needs a
   v2 touch for classes.
5. `pricing` is already a built-in reserved category. Packs add only `rights` (all four), `brand`, `safety`,
   `suppliers`, `funding` and `hiring`.
6. With `functions.cto` naming the CEO-equivalent, `OrgGenerator` makes that role the teams' lead executive. In
   `business.json` this is why `cto` maps to `ceo`, not `cfo`. v2 may want a separate `leadExecutive`.
7. PDF editions assume pandoc with `--pdf-engine=typst` (Apache-2.0, about 14 MB) instead of LaTeX. See
   `docs/research/x3-0-licences.md`.

## Owner review checklist (OWN-21)

- [ ] Content roster and titles. Is a deputy editor wanted at all, or only when the company has more than 7 reports?
- [ ] Owner gates: only the outline and the final manuscript (spec). Should newsletter issues also be gated? Sending one is
      already an approval.
- [ ] Rubric wording for `section`, `outline` and `final-manuscript`.
- [ ] Citation convention: pandoc `[@key]` plus CSL YAML in `sources/references.yaml`, with a `quotes` list per source.
- [ ] Default reading level (Flesch–Kincaid ≤ 12) and the en_US dictionary.
- [ ] Auto-merge in content only for `research/` and `notes/`. The other packs have auto-merge off.
- [ ] Yes or no on the proposed fields: `functions`, `access.webRead`, `kitDefaults`, `recurring`.
