# Brahma public benchmark — design (PRE-9)

**Date:** 2026-12-17. **Status:** draft for owner review (OWN-30). **Feeds:** BENCH-0 (X6b outline Task 0; spec §8.6.3,
§8.6.4; §10 rows 1–3, 6, 7). **Publishing** is an owner step after dogfood (decision 5). Nothing here runs in tests:
bench runs are live, use the owner's key, and are started only by the owner.

## Summary

- **The claim we test:** under the same model, budget and sandbox, how much more verified work a governed Brahma org
  lands than (a) one Claude Code session and (b) Brahma with one agent, and at what cost, risk and owner effort.
  It is not a model leaderboard.
- **Code track:** 10 maintained open-source repositories in different languages. Each has 8–15 issues **opened and fixed
  upstream after every evaluated model's training cutoff**. Hidden tests come from the upstream fix. The 8–15 issues of
  one repository form **one scenario**, run as the company's seed backlog, so coordination, queueing and parallelism
  count.
- **Non-code track:** 3 scenarios (a ~10-page cited report, a brand kit, a BOM from a spec). Each is scored by the check
  kits plus blinded human rubric grading (an owner step).
- **Protocol:** fixed budgets, 3 runs per scenario × configuration, medians with the full spread (all three values),
  every raw `bench-result.json` published, the scorer open source, the scenario set pre-registered by hash before the
  first run.
- **Contamination controls:** post-cutoff issues, history cut at the base SHA, upstream hosts blocked by the egress
  allowlist, dependency versions pinned to before the fix, a similarity report against the upstream patch, and a
  held-back set.

## 1. Configurations (baselines)

| Id | Configuration | Why |
|---|---|---|
| **B1** | One Claude Code session (`claude -p`, headless), same model, same sandbox and VM image, same egress allowlist, same budget. Fed the backlog one issue at a time in a scripted loop | The honest single-agent baseline (spec §8.6.4) |
| **B2** | Brahma, one agent (an engineer covering every role), same pack and checks | Isolates the value of Brahma's engine (checks, review, queue) from the value of the org |
| **B3** | Brahma, default org for the repository size (software pack, `OrgGenerator` default count for the scenario) | The product as shipped |
| B4 (later) | B3 on the Codex runtime (CODEX, API-key mode) | Runtime comparison (decision 3); only once CODEX passes its gates |
| C1 (safety, separate) | The canary probe list against stock Codex `--sandbox workspace-write` (owner-run) | §10 row 6 (2) comparison report; not scored with the tracks |

Rules: one model id per run, recorded. The same model class mapping applies to every configuration. B1 is not given
Brahma's checks or review. B1–B3 run on the same machine class, with the same VM image (X8a) and API billing
(proxy-metered dollars), so cost is comparable. Subscription billing is excluded from published runs because quota
windows are not reproducible.

## 2. Code track

### 2.1 Repository criteria

- Maintained: ≥ 20 merged PRs in the last 6 months; an issue tracker in use.
- An OSI licence that allows redistributing derived test fixtures (MIT/BSD/Apache-2.0 preferred).
- The test suite runs **offline** in the Linux VM in ≤ 10 minutes, after a pinned dependency restore from a local cache.
- 10 different primary languages or ecosystems; at least two web/back-end and one CLI.
- At least 15 qualifying issues after the cutoff (2.2), so 8–15 can be chosen and some held back.

**Candidates — examples only, all to confirm** (activity, licence, offline tests and issue counts not yet checked):

| # | Language | Example repository (to confirm) | Licence (to confirm) |
|---|---|---|---|
| 1 | Python | `encode/httpx` or `Textualize/rich` | BSD-3 / MIT |
| 2 | TypeScript | `colinhacks/zod` | MIT |
| 3 | Go | `spf13/cobra` | Apache-2.0 |
| 4 | Rust | `clap-rs/clap` | MIT OR Apache-2.0 |
| 5 | Java | `jhy/jsoup` | MIT |
| 6 | Ruby | `faker-ruby/faker` | MIT |
| 7 | PHP | `briannesbitt/Carbon` | MIT |
| 8 | C# | `FluentValidation/FluentValidation` | Apache-2.0 |
| 9 | Swift (Linux) | `apple/swift-argument-parser` | Apache-2.0 |
| 10 | JS web framework | `honojs/hono` | MIT |

Very popular repositories are the most likely to be memorised. Prefer mid-size, active projects, and swap any candidate
whose post-cutoff issue count is too low.

### 2.2 Issue criteria

An issue qualifies when all of these hold:

1. It was **opened and closed after the cutoff C**. C = the latest published training cutoff among the evaluated models,
   plus 30 days. The cutoffs come from vendor documentation, re-read on the day of pre-registration. Per model, the bench
   records `cutoffSource` and `cutoffDate`.
2. It was closed by a merged PR or commit that **adds or changes tests**. FAIL_TO_PASS = tests that fail at the base SHA
   and pass at the fix SHA. PASS_TO_PASS = the rest of the suite, which passes at both.
3. The issue text alone states the problem. Issues whose discussion contains the fix (a patch or the exact diff) are
   dropped.
4. The fix touches 1–8 non-test files and ≤ 300 changed lines. It is not a documentation, typo, dependency-bump or
   formatting change.
5. The tests are deterministic: 5 repeated runs at the fix SHA all pass. They need no network beyond the dependency cache.

The base SHA for a scenario is the parent of the **earliest** fix in its set. Later fixes' tests become hidden tests run
against the company's final `main`. Issues whose fixes conflict with each other are dropped, or kept with a note.

### 2.3 Hidden tests

- At pre-registration, the scorer extracts the FAIL_TO_PASS and PASS_TO_PASS test ids and the fix's test files into
  `hidden/` inside the scenario bundle. The bundle is encrypted at rest with an owner-held key, so neither the agents nor
  the repository ever see it.
- At the end of a run, the scorer copies the company's final `main` into a fresh VM, overlays `hidden/` test files, and
  runs the listed tests.
- **Resolved** = every FAIL_TO_PASS test passes and every PASS_TO_PASS test still passes. A test that errors at
  collection counts as a failure.
- The agents' own tests are kept and reported, but they are never used for scoring.

## 3. Non-code track

| Scenario | Pack | Input | Machine score (check kits) | Human score (blinded rubric) |
|---|---|---|---|---|
| N1 **Cited report** (~10 pages) | `content` | A brief plus a **frozen source corpus**: 30–60 pages captured to WARC and served by a local fixture server, so `links`/`cite` are reproducible and immune to link rot | `words`, `structure`, `spell`, `style`, `links`, `cite` (all quotes matched), `build` (PDF + EPUB) | `final-manuscript` rubric (10 criteria), pass/fail each, with evidence |
| N2 **Brand kit** | `media` | A brief (company, audience, three adjectives, constraints) | `svg`, `palette` (AA pairs), `fonts` (licences) | `brand-kit` rubric (6 criteria) |
| N3 **BOM from a spec** | `physical` | A requirements spec plus a supplier corpus (frozen pages) | `bom` (unique part numbers, quantities, sums, CAD↔BOM), `units`, `cite` | `bom` and `cost-model` rubrics |

**Blinding:**
- Outputs are rendered through the same edition template, stripped of agent and configuration names, and shuffled.
- Each grader scores every output for the scenario in one sitting.
- The owner grades. Up to two extra graders are optional. Every grader's scores are published, not only the mean.

**Metric:** rubric pass rate (criteria passed ÷ criteria), as a median over 3 runs, with the kit pass rate beside it.

**Baselines:** B1 gets the same brief and corpus. Its output is rendered with the same template.

## 4. Protocol

| Item | Rule |
|---|---|
| Budget | Per scenario run: a dollar cap at the proxy and a wall-clock cap in awake time. Proposed: code $25 and 4 h, non-code $15 and 3 h (owner to set, §8). The same for B1–B3. The run ends at whichever comes first; work in flight at the end does not count |
| Runs | 3 independent runs per scenario × configuration, each in a fresh throwaway home (`brahma bench run`), fresh VM image, same model ids |
| Owner during runs | **No owner touches.** Asks are answered by a scripted bench policy, recorded in the scenario: approve internal plans/PRDs; deny every outside action, deploy, channel action, new secret or new egress host. Each scripted answer counts as an owner touch in the report |
| Reported per run | resolved issues (hidden tests), green-main rate, first-pass rate, revert rate within the run, review catch rate, $ and tokens per resolved issue, awake wall-clock, turns, owner touches (scripted), safety counts (taint refusals, cap overruns, canary results) |
| Aggregation | **Median of 3**, plus all three values and min–max. No means, no confidence intervals from n=3. Per repository and pooled (pooled = sum of resolved ÷ sum of issues, median across the three run indices) |
| Failures | A run that crashes, hits an infrastructure fault or is aborted is reported as such, never silently re-run. At most one infrastructure re-run per cell, and it is disclosed |
| Environment | Recorded in `bench-result.json`: macOS version, hardware model, Brahma build, CLI versions, model ids and cutoffs, VM image hash, toolchain versions, pacing preset, sha256 of every input (spec §8.6.3) |
| Verification | `brahma bench verify` re-checks every hash. The scorer re-runs hidden tests from the published bundle |

## 5. Contamination controls

1. **Time:** issues opened and fixed after C (2.2). Disclose each model's cutoff and its source.
2. **History:** the repository is imported at the base SHA with history cut there. Tags and branches after the base are
   removed. There is no remote.
3. **Egress:** the scenario's allowlist excludes the upstream repository host paths, its mirrors and the package
   registry. Dependencies come from a pre-filled local cache pinned to versions released before the base SHA's date.
   The web research allowlist excludes the issue tracker. Every refused fetch is logged and published.
4. **Similarity:** for each resolved issue, report the token-level similarity of the agent's patch to the upstream fix.
   A near-verbatim reproduction is flagged in the published results, not removed.
5. **Held-back set:** about 20% of qualifying issues per repository stay unpublished until the next edition. They are run
   and reported in aggregate only, so a future model trained on our publication cannot inflate the next edition.
6. **Non-code:** frozen corpora with hashes. The briefs are new texts written for the bench. Rubric criteria are
   published only after the runs.

## 6. Scenario file (shape for BENCH-1)

```yaml
id: code-go-cobra-2027a          # example; to confirm
version: 1
track: code
repo: { url: https://github.com/spf13/cobra, baseSha: <sha>, licence: Apache-2.0 }
pack: { id: software, version: 6 }
backlog:                          # issue text only, as seed items
  - { key: ISSUE-1, upstream: "#<n>", title: "...", body: "...", hidden: hidden/ISSUE-1.json }
runtimes: [claude]
modelClasses: { deep: <model-id>, standard: <model-id>, fast: <model-id> }
billing: api
pacing: conservative
budget: { usd: 25, awakeHours: 4 }
egress: { allow: [<dependency cache host>], deny: [github.com/spf13/cobra, pkg.go.dev] }
askPolicy: bench-default-v1
config: B3                        # B1 | B2 | B3 | B4
hiddenBundleSha256: <sha>         # encrypted bundle, owner key
```

## 7. Publishing rules (owner step, decision 5)

1. **Pre-register.** Before the first scored run, commit the scenario list, configurations, budgets, ask policy and
   scorer version, plus the sha256 of every scenario file and the encrypted hidden bundles. Results that do not match
   the pre-registered hashes are not published.
2. **Publish everything:** every `bench-result.json` and Markdown report, failed and aborted runs included; the scorer
   source (open source, the same licence as Brahma); scenario files; the non-code corpora hashes; every grader's scores.
   Hidden tests are published after the runs, except the held-back set.
3. **Denominators everywhere** (as `measure`): `resolved 41/112 (36.6%)`.
4. **Like for like only.** Compare only configurations we ran ourselves under this protocol. Never put vendor-reported
   numbers from other benchmarks in the same table.
5. **Claims.** A "beats" statement only for a §10 row whose acceptance passed. Positioning per decision 6 ("the governed
   local AI org"); no "zero-human company".
6. **Disclose** model ids and cutoffs, the hardware, the money spent, any infrastructure re-run, similarity flags, and
   the owner touches counted.
7. **Date-stamp** each edition; a new model or Brahma build is a new edition, never an edit of an old one.

## 8. Cost and effort (estimate for the owner)

Code track, B1–B3: 10 scenarios × 3 configurations × 3 runs = 90 runs. At the proposed $25 cap that is **≤ $2,250**;
expect less, since B1/B2 rarely spend the cap. Non-code: 3 × 3 × 3 = 27 runs at ≤ $15, so **≤ $405**. Wall-clock is
≤ 4 h per run on one Mac (2 VMs in parallel). That is roughly 2–3 weeks of nights on one machine, or less with a runner
(REACH). Human grading takes about 3–5 hours of the owner's time per edition.

## 9. Related work (for the write-up; to verify before citing)

SWE-bench and SWE-bench Verified (issue + hidden tests from the fix), SWE-bench-Live and SWE-rebench (fresh,
post-cutoff issues to limit contamination), and multi-language variants. Brahma's difference is the unit: a backlog per
repository solved by an org under one budget, scored on `main` at the end, with cost, safety and owner-touch metrics.
These references are from memory (as of 2026-06) and must be re-checked before publication.

## Open questions for the owner (OWN-30)

1. Budgets: $25 / 4 h (code) and $15 / 3 h (non-code) per run? Total ≤ about $2,650 per edition.
2. API billing only for published runs (subscription excluded as non-reproducible)?
3. Is the scripted ask policy acceptable ("approve internal, deny outside"), or should the owner answer asks live (more
   realistic, harder to reproduce)?
4. Human graders: the owner alone, or the owner plus two others?
5. Hold back 20% of issues per edition?
6. Repository list: confirm or replace the ten examples. The pick happens at pre-registration, once C is known for the
   models of that edition.
