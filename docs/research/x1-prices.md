# X1 price seed (PRE-2)

**Retrieved:** 2026-12-17. **Method:** read the official pricing pages with a web fetch (no account, no key, no API call). Every number below is copied from the page cited in its row; nothing is derived except where a row says "derived". **Scope:** the three Anthropic models `ModelAllowlist.models` resolves to (`Sources/BrahmaCore/Work/ModePolicy.swift`: `haiku`/`sonnet`/`opus` and `claude-{haiku,sonnet,opus}-5-5`) and the OpenAI models the gateway would pin for the X2 Codex runtime and the X1 OpenAI-compatible adapter.

## Summary

- **Anthropic: the code's pinned rows (`PriceBook.pinned`, `pinnedOn = "2026-10-06"`) still hold for Opus 5.5 and Haiku 5.5.** One row is stale: **Sonnet 5.5 cache reads are $0.10, pinned at $0.20.** That is too high, so it fails closed under Ruling 37 (a cap trips early, never late), but the seed should carry the real rate.
- **A second, older table is stale:** `ModePolicy.cacheWritePerMTokLE = ["haiku": 2.0, "sonnet": 6.0, "opus": 10.0]` holds the 1-hour cache-write prices of the previous generation (Haiku 4.5, Sonnet 4.6, Opus 4.x). The 5.5 rates are $1 (Haiku, over 100K), $4 (Sonnet) and $8 (Opus). Its doc comment says "2× input", which no longer gives those numbers. It is an estimate, not a meter, so this is a calibration error, not a cap bypass; `ModeCalibration.r1Prior = 0.54` ("at current list prices") was not checked and may be stale too.
- **OpenAI:** the four models Codex recommends today are `gpt-6.3-astra`, `gpt-6.2-sol`, `gpt-6.1-terra` and `gpt-6-luna`. They are priced in two context tiers (Short up to 272,000 input tokens, Long above), and they now have **cache-write** columns (30-minute and 12-hour), which earlier OpenAI pricing did not.
- **Pin at the upper bound** (Ruling 37): the Long tier for OpenAI, the over-100K tier for Haiku 5.5, and the longest-TTL write (Anthropic 1-hour, OpenAI 12-hour), because usage does not say which tier or TTL applied.

## Anthropic (first-party Claude API, USD per million tokens)

Source for every row: <https://platform.claude.com/docs/en/about-claude/pricing> ("Model pricing", "Prompt caching", "Batch processing", "Long context pricing"), retrieved 2026-12-17.

| Model id (alias) | Input | 5m cache write | 1h cache write | Cache read (hit/refresh) | Output | Batch in / out | Pinned in code today |
|---|---|---|---|---|---|---|---|
| `claude-opus-5-5` (`opus`) | $4 | $5 | $8 | $0.20 (0.05× input) | $20 | $2 / $10 | 4 / 20 / read 0.20 / write 8 — **matches** |
| `claude-sonnet-5-5` (`sonnet`) | $2 | $2.50 | $4 | **$0.10** (0.05× input) | $10 | $1 / $5 | 2 / 10 / read **0.20** / write 4 — **read is stale (too high)** |
| `claude-haiku-5-5` (`haiku`), prompt ≤ 100,000 tokens | $0.10 | $0.125 | $0.20 | $0.01 | $0.50 | $0.05 / $0.25 | — |
| `claude-haiku-5-5` (`haiku`), prompt > 100,000 tokens | $0.50 | $0.625 | $1 | $0.05 | $2.50 | $0.25 / $1.25 | 0.50 / 2.50 / read 0.05 / write 1 — **matches** (pinned at the upper tier) |

Modifiers on the same page that a meter must not miss:

- **Haiku 5.5 tiering is per request on the whole prompt**, cache reads and writes included: "a request over the threshold pays the higher prices even when part of its prompt is a cache hit". Opus 5.5 and Sonnet 5.5 have no long-context tier (full 1M at standard rates).
- **`inference_geo: "us"` is 1.1× on every category** (input, output, cache write, cache read) for 4.6+ models. Brahma does not send it today; a gateway that ever does must multiply.
- **Fast mode** on Opus 5.5 is $8 / $40 (2×); caching multipliers stack on top. Not available with Batch.
- **Batch** is 50% off input and output; caching multipliers stack with it.
- Bedrock and Vertex (Google-managed) are priced by those clouds, not here; Foundry and Claude Platform on AWS bill the same USD rates in CCUs ($0.01 each).

**Not cross-checked:** <https://claude.com/pricing> (the marketing page the docs page defers to) rendered no API prices to the fetch on 2026-12-17 (they are loaded by script), so the docs page is the only source above.

## OpenAI (API, Standard tier, USD per million tokens)

Source for every row: <https://developers.openai.com/api/docs/pricing> (the old `platform.openai.com/docs/pricing` 301-redirects there; `openai.com/api/pricing` now shows ChatGPT seat pricing with no token prices), retrieved 2026-12-17. Which models to pin: <https://learn.chatgpt.com/docs/models> (the old `developers.openai.com/codex/models` 308-redirects there), retrieved 2026-12-17, which lists exactly these four as Codex's recommended models.

| Model id | Codex role (models page) | Brahma class (proposed) | Short (≤ 272K in): input / cached input / 30m write / 12h write / output | Long (> 272K in): input / cached input / 30m write / 12h write / output | Batch Short: in / cached / out |
|---|---|---|---|---|---|
| `gpt-6.3-astra` | hardest end-to-end work | `deep` | $8 / $0.40 / $10 / $20 / $40 | $16 / $0.80 / $20 / $40 / $60 | $4 / $0.20 / $20 |
| `gpt-6.2-sol` | everyday coding | `standard` | $2 / $0.10 / $2.50 / $5 / $10 | $4 / $0.20 / $5 / $10 / $15 | $1 / $0.05 / $5 |
| `gpt-6.1-terra` | fast, efficient | (spare) | $1 / $0.05 / $1.25 / $2.50 / $5 | $2 / $0.10 / $2.50 / $5 / $7.50 | $0.50 / $0.025 / $2.50 |
| `gpt-6-luna` | high-volume, repeatable | `fast` | $0.10 / $0.01 / $0.125 / $0.25 / $0.50 | $0.20 / $0.02 / $0.25 / $0.50 / $0.75 | $0.05 / $0.005 / $0.25 |

Notes from the same pages:

- **Tier rule (verbatim):** "For models and service tiers with **Long** rates, use **Short** for requests with up to 272,000 input tokens … Above 272,000 input tokens, Long rates apply to all input and output tokens in that request."
- **Regional processing (data residency) adds 10%** for models released on or after 2026-03-05; FedRAMP adds 10%.
- **Older ids still on the API** (not proposed for pinning): `gpt-6.2-astra`, `gpt-6-astra`, `gpt-6.1-sol`, `gpt-6-sol`, `gpt-5.6-{sol,terra,luna}`, `gpt-5.5`, `gpt-5.4`, `gpt-5.3-codex` ($1.75 / $0.175 cached / $14, no tiers). The models page says `gpt-5.6-sol` and `gpt-5.6-terra` left the Codex picker on 2026-12-02 and sessions move automatically from 2026-12-23; the GPT-5.5/5.4 retirements apply to ChatGPT sign-in only, "API-key sessions aren't affected".
- **Unverified:** the meaning of the "30m write" / "12h write" columns. The pricing page has no prose for them; it is unconfirmed whether the Responses/Chat Completions `usage` object reports cache-write tokens separately, and whether writes are billed only on opt-in. Until a probe (PRE-3/PRE-4, owner key) shows the usage fields, meter OpenAI cache writes at the 12-hour rate if they are reported and treat unreported writes as input.

## Proposed upper-bound seed rows (Ruling 37)

What the meter would pin if the owner takes up the open question below. Anthropic rows: the table above, one change. OpenAI rows: Long tier, 12-hour write.

| Key | in | out | cacheRead | cacheWrite | Basis |
|---|---|---|---|---|---|
| `anthropic/claude-opus-5-5` | 4 | 20 | 0.20 | 8 | unchanged |
| `anthropic/claude-sonnet-5-5` | 2 | 10 | **0.10** | 4 | read corrected from 0.20 |
| `anthropic/claude-haiku-5-5` | 0.50 | 2.50 | 0.05 | 1 | unchanged (over-100K tier) |
| `openai/gpt-6.3-astra` | 16 | 60 | 0.80 | 40 | Long tier, 12h write |
| `openai/gpt-6.2-sol` | 4 | 15 | 0.20 | 10 | Long tier, 12h write |
| `openai/gpt-6.1-terra` | 2 | 7.50 | 0.10 | 5 | Long tier, 12h write |
| `openai/gpt-6-luna` | 0.20 | 0.75 | 0.02 | 0.50 | Long tier, 12h write |

Upper-bounding OpenAI costs a lot more than it does for Haiku: Long is 2× input and 1.5× output, so a cap set for Short-tier traffic trips at roughly half to two-thirds of its real spend. A tiered `Price` (threshold plus two rate sets, chosen by the request's input-token count, which the usage does report) removes the over-count for both providers and is the better fix than tighter guessing.

## How prices are stored and updated

- **A dated seed, not truth in code.** Today the rows are a Swift literal with one `pinnedOn` date for the whole table. Proposal: a resource file (`Resources/prices/seed-YYYY-MM-DD.json`) with, per row, `provider`, `model`, the rates, `tier` (threshold and both rate sets where they exist), `source` (URL) and `retrieved` (date). `PriceBook` loads the newest seed; the doctor shows each row's `retrieved` date and warns past a set age (e.g. 90 days). This document is the first seed's source record.
- **Updating** is a reviewed commit that adds a new seed file (old ones stay, so a past turn's cost can be recomputed at the price in force), never a network fetch at run time: the engine stays offline-capable and nothing it meters depends on a page it scraped.
- **Owner rows still win** (`priceRow`, `brahma settings model-price`), with Ruling 38 unchanged (an owner row never lowers a pinned cache rate).
- **Reconciliation** against what the provider actually billed (Anthropic Usage and Cost API, OpenAI usage/costs endpoints) is PROV-1 (F-X1); a seed is an estimate until then.

## Open questions

1. **Pin OpenAI or not?** `PriceBook` says "No OpenAI-compatible model is pinned: the owner prices those (Ruling 36)", while the X1 plan Task 6 says to pin "the OpenAI models the release notes name". This seed gives the rows either way; the owner picks.
2. Fix `PriceBook.pinned` Sonnet 5.5 `cacheReadPerMTok` to 0.10 and `ModePolicy.cacheWritePerMTokLE` to the 5.5 rates now (a small `Sources/` change, out of scope for pre-work), or wait for the seed-file change?
3. Tiered `Price` (Haiku 5.5 at 100K, OpenAI at 272K) now, or keep upper-bound pinning until PROV?
4. OpenAI cache-write accounting: which usage field (if any) carries writes, and are writes billed without an explicit opt-in? Needs an owner-key probe (PRE-3/PRE-4).
5. Which Brahma class `gpt-6.1-terra` maps to, if any (the three classes have three natural matches already).
