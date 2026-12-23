# Billing, providers and the model gateway

How Brahma pays for agent turns, which models serve them, and how fast it spends. This is the owner's reference for
Plan X1; the README's [Billing and models](../../README.md#billing-and-models) section is the short version.

## The gateway

Agent turns that run on a provider key do not talk to the provider. They talk to Brahma's model gateway, which the engine
starts with itself (`brahma run` or the app):

- **Loopback only.** It listens on `127.0.0.1` on a port the system picks, and accepts a request only when its Host header
  names `127.0.0.1` or `localhost`.
- **Two endpoints.** It serves `POST /t/v1/messages` and `POST /t/v1/messages/count_tokens` and nothing else. Request line up
  to 8 KiB, headers up to 32 KiB, body up to 32 MiB; at most 64 open connections and 32 requests upstream at once.
- **Per-turn tokens.** Each gateway turn gets its own random token as its `ANTHROPIC_API_KEY`. The gateway refuses the token the
  moment the turn ends; a reply already streaming may finish within 30 seconds (awake time), then it is cut. The emergency stop
  ends every token at once. The token only works for the models routed to that turn.
- **A stolen token is contained.** On Workspace and Full a turn's token is readable by any process of your user during that
  turn, including another company's agent: those profiles are not tamper-proof. A stolen token spends only within the victim
  company's caps and routes, returns none of the victim's data (only the thief's own requests are answered), and dies with
  the victim's turn.
- **Keys stay in the Keychain.** The gateway reads the provider key from the company's secrets vault for each request, puts it
  in the upstream request and drops it. Agents, checks, prompts, transcripts, logs and the database never see it. On a gateway
  turn the agent's Bash has every `ANTHROPIC_*` variable (the turn token included) removed, on every profile.
- **Nothing extra reaches the provider.** The gateway re-serializes the request it checked, refuses provider-side tools that
  reach the network (web search and fetch, code execution, MCP servers and the like), refuses content the provider would
  download by URL or read from its file store, and allows only the request fields and `anthropic-beta` values it can price.
  Upstream goes only to the provider's pinned host; a redirect is refused.

**A provider key is never relayed back.** Error text from a provider has the key cut out in every form Brahma knows (raw,
percent-encoded, JSON-escaped, base64) before it is relayed or logged. Any reply that still holds the key in any form,
including a piece of it split across stream events, is withheld: the turn gets "the provider's response was withheld" in place
of it. A reply that arrives compressed cannot be checked, so it is withheld too.

Your own chats with a company always use your Claude login, whatever the company's billing mode.

## Billing modes

Each company has one mode:

| Mode | Agent turns run on | Pacing |
|---|---|---|
| `subscription` (the default, "personal mode") | your own Claude login | the pacing preset ([below](#pacing)) |
| `api-key` | the company's Anthropic key, through the gateway | the company's dollar caps |
| `fallback` | your login; the Anthropic key, through the gateway, only while the subscription is limited | both |

```
brahma billing <company>                                       show the mode, caps and spend
brahma billing <company> api-key --monthly-cap <usd> [--daily-cap <usd>]
brahma billing <company> fallback --monthly-cap <usd> [--daily-cap <usd>]
brahma billing <company> subscription
brahma billing <company> caps <provider> --monthly-cap <usd> [--daily-cap <usd>]
brahma secret set <company> ANTHROPIC_API_KEY                  the Anthropic key, engine-held (read from standard input)
```

- `api-key` and `fallback` need an Anthropic monthly cap first; caps given with a mode are the `anthropic` caps.
- A new company starts on `subscription`. `brahma company create ... --api-key-provider anthropic --monthly-cap <usd>` sets
  the caps at creation, and switches to `api-key` only if the key is already there; otherwise it prints the next steps.
  Storing an Anthropic key for a company that has run no turn yet prints the command that switches it.
- A model class routed to another provider ([routes](#model-classes-and-routes)) always runs on that provider's key and
  caps, whatever the mode.
- `fallback` switches to the key when the subscription is closed: the five-hour usage gate, or the provider policy below. A
  fallback turn on the key uses exactly the Anthropic model the subscription would have used.
- **Unattended runs.** When you are away (no keyboard, mouse or trackpad input for 30 minutes; an unreadable reading counts as
  away), subscription turns wait unless you opted in with `brahma company set <company> auth subscription --unattended`. A
  `fallback` company goes to its key instead while its caps are open. `brahma company set <company> auth subscription`
  without the flag clears the opt-in (either form also sets the mode to `subscription`).
- **Provider policy.** `brahma settings provider-policy subscription off` stops every subscription turn in every company;
  `api-key` companies, and `fallback` companies on their key, keep running. `on` turns it back on.
- Pro plans pay full API price; Max, Ultra and Team plans include monthly API credits.

Every one of these commands, the showing forms included, refuses to run inside an agent turn; every change needs the owner
shell.

## Caps

Every provider a company uses through the gateway needs caps for that company. A provider with no caps is refused, never
uncapped.

- Monthly and daily caps in USD, per company and provider, on your calendar (`brahma settings timezone`). The daily cap
  defaults to the monthly cap ÷ 20. Caps are zero or more dollars, and the daily cap cannot be above the monthly one.
- **Enforcement.** Before a request leaves the gateway it is reserved, in the database, at an estimate: the input at about one
  token per 3 ASCII bytes (two per other character) at the higher of the input and cache-write prices, plus `max_tokens` of
  output. A request is admitted only while spend so far, open reservations and its own estimate fit within both caps (the
  first request of a day or month needs only a cap above zero). `count_tokens` is free and never reserved. When the reply ends the
  reservation becomes the real cost from the provider's final usage. A reply that ends early (cut, cancelled, stopped, or with
  no final usage) is charged at least its reservation. A request that never left the gateway is not charged. Reservations
  left open by an engine that died are charged at their estimates when it starts again.
- So a period goes over its cap only by what requests used beyond their estimates, or by its first request alone when that
  one costs more than the cap; a reply already streaming is never cut for the cap.
- `brahma billing <company>` shows each provider's caps and today's and this month's spend; the app shows them under
  Company › Settings › BILLING and Budget › PROVIDER SPEND.
- A capability probe ([below](#the-capability-probe)) is charged to the caps of the company you name for it.

## Providers

Four providers are built in and cannot be removed:

| Provider | Adapter | Host | Key secret |
|---|---|---|---|
| `anthropic` | `anthropic` | `api.anthropic.com` | `ANTHROPIC_API_KEY` |
| `openai` | `openai-compatible` | `api.openai.com` | `BRAHMA_KEY_OPENAI` |
| `openrouter` | `openai-compatible` | `openrouter.ai` | `BRAHMA_KEY_OPENROUTER` |
| `groq` | `openai-compatible` | `api.groq.com` | `BRAHMA_KEY_GROQ` |

```
brahma providers [list] [--company <company>]                 every provider; with --company, whether its key is set
brahma providers add <id> --adapter openai-compatible --base-url https://<host>/... --key-secret BRAHMA_KEY_<NAME>
brahma providers remove <id>
brahma secret set <company> BRAHMA_KEY_<NAME>                  that provider's key for one company
```

- **Adding a provider** makes no network call. The id is 2–32 of `a-z`, `0-9` and `-`, starting with a letter. The base URL
  must be `https://<host name>` on port 443, never an IP address, `localhost` or a private name, with no user name, password,
  query or fragment. Its host is **pinned**: it is the only host the gateway reaches for that provider.
- **Key names.** A provider key is `ANTHROPIC_API_KEY` or `BRAHMA_KEY_<PROVIDER>` (capital letters, digits and `_`).
  `ANTHROPIC_API_KEY` is sent only to `api.anthropic.com`, through the `anthropic` adapter; `BRAHMA_KEY_OPENAI`,
  `BRAHMA_KEY_OPENROUTER` and `BRAHMA_KEY_GROQ` go only to their provider's domain and its subdomains.
- **Keys are per company** and engine-held: set them with `brahma secret set` (or the app's secret sheet), never with `--test`.
  A provider key can never be a test key, so no agent or check is ever given one.
- The gateway checks the provider's record again on every request, before it reads any key. A record that breaks these rules
  (written by a restore or by hand) sends nothing, and you get one alert naming it.
- `remove` is refused for a built-in, and while any route or cap still names the provider.
- Local-network providers are not available yet (they arrive with local servers in a later plan).

## Prices

The gateway meters in USD per million tokens and refuses any model it has no price for.

```
brahma settings model-price                                    every price, pinned and yours
brahma settings model-price <provider>/<model> <usd-in> <usd-out> [--cache-read <usd>] [--cache-write <usd>]
```

- Pinned prices (as of 2026-10-06) cover the Claude models Brahma runs: `claude-opus-5-5` ($4 in, $20 out),
  `claude-sonnet-5-5` ($2 / $10) and `claude-haiku-5-5` ($0.50 / $2.50). They are upper bounds: cache writes at the 1-hour
  rate, Haiku at its long-prompt tier. No other provider's model is pinned: price each model you route.
- A price you set replaces a pinned one. A cache rate you leave unset keeps the pinned rate; for a model with no pinned
  price, an unset cache-read rate is the input price and an unset cache-write rate is 2.5× the input price (an upper bound:
  OpenAI's 12-hour write). Every price must be above zero, and a cache-write price is never below the input price (refused
  when set; a pinned write rate below an input price you set is metered at the input price).
- Lookup is by the exact `<provider>/<model>` key: no aliases or wildcards.

## Model classes and routes

Turns ask for a model class: `deep`, `standard` or `fast` (the opus, sonnet and haiku families). A route says which provider
and model serve a class for a company, one of its roles, or one agent. The agent's own route wins over its role's, which wins
over the company's. With no route, a turn uses the runtime default: the subscription, or Anthropic through the gateway on an
`api-key` company.

```
brahma company models <company>                                the resolved table, then every role and agent override
brahma company models <company> deep=anthropic/claude-opus-5-5 fast=openrouter/vendor/model-1
brahma company models <company> --role engineer standard=openai/example-model
brahma company models <company> clear [--role <role>]
brahma agent model <company> <handle> deep=groq/example-model
brahma agent model <company> <handle> deep=inherit            back to the role's or company's route
```

- The provider must exist and the model must have a price. A model id that ends in `:online` or contains `search` is refused:
  it would let the provider search the web where the agent's tool rules cannot see.
- Setting a route queues a capability probe for it; it never runs one in the command, and makes no network call.
- A route to `anthropic/<model>` on a `subscription` company runs on your login with that model, if the subscription allows it.

## The capability probe

Before a model from a provider other than Anthropic serves agent turns, the engine probes it through the gateway, under the
named company's key and caps:

| Step | Passes when | Time limit |
|---|---|---|
| `streaming` | the model streams a reply | 120 s |
| `context` | it finds a planted fact in a prompt of min(its declared context, 64 000) tokens | 120 s |
| `tools` | at least 19 of 20 single tool calls are right, and all 5 multi-step scripts pass | 120 s |
| `smoke` | it finishes a real sandboxed `claude` turn | 300 s |

| Level | Means | Allowed |
|---|---|---|
| `agent` | every step passed | serves agent turns for any class routed to it |
| `textOnly` | streaming and context passed; tools or the smoke did not | never a turn's main model; it may serve another routed class of a gateway turn, and the gateway refuses any request to it that carries tools |
| `unavailable` | streaming or context failed | not used |

```
brahma providers probe <provider> <model> --company <company> [--wait]    queue a probe (owner only)
brahma providers                                                          PROBES: level, each step's score, date
```

- A turn whose routed model has no probe waits ("not probed yet") and its probe is queued. Turns routed to Anthropic do not
  wait for a probe.
- A record stands for one provider, model, adapter version and `claude` version, for 30 days; after that, or after an update,
  the model is probed again.
- The smoke step's sandbox canary is a subscription turn, so probes wait while subscription turns are off by policy or you are
  away. `--wait` then stops with that reason; the probe stays queued. `--wait` otherwise polls for up to 20 minutes.
- A refusal by the gateway itself (no cap, no price, no key) fails the probe with the gateway's reason and records no level.

## Pacing

One owner-wide preset narrows every company's usage mode; it never widens it.

```
brahma settings pacing                                         the preset in force, with its numbers
brahma settings pacing conservative|standard|full
```

| | `conservative` (default for a new data home) | `standard` (an upgraded data home's) | `full` |
|---|---|---|---|
| Turns at once, all companies | 2 | each mode's cap and the hard cap | the hard cap |
| Five-hour gate | 60%, or the mode's if lower | the mode's (low 80%, balanced 90%, max 97%) | 97%, or the mode's if lower |
| Weekly reserve | at least 50% | yours (30% by default) | yours, at least 10% |
| Weekly pace | the straight line + 15% | the straight line + 15% | the straight line + 15% |
| Daily share | (1 − reserve) ÷ 7 + 5% of the week per day, no catch-up | none | none |
| Audits and standups | skipped on days nothing landed | always | always |

- Presets pace your **subscription**. Companies on a key follow their dollar caps, but the turn ceiling counts their turns too.
- The daily share resets at midnight in your time zone. When it is used, every subscription turn waits until then, work others
  wait on included.
- `full` prints a reminder to check Anthropic's usage policy, and the doctor's `pacing` item warns while it is on.
- The engine applies a change on its next tick. The app shows the presets side by side under Budget › PACING.

## Doctor and `brahma why`

`brahma doctor` items:

| Item | Says |
|---|---|
| `gateway` | listening on `127.0.0.1:<port>` (or no engine running), and each provider with the number of companies holding its key; **fail** when the engine runs without its gateway (key and routed turns wait; subscription turns are unaffected) |
| `model-prices` | **warn** naming each model the gateway refused as unpriced, or a gateway turn reported without a price, in the last 7 days; shows the pinned prices' date |
| `pacing` | the preset and its effective numbers; **warn** on `full` |
| `ambient-claude-auth` | **warn** when `ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN` is set in the engine's environment: turns ignore it |

`brahma why <company>` adds these lines:

- `pacing <preset>`, always; and `pacing <preset>: at most <n> turns at once across all companies (<m> running)` when the
  ceiling is full.
- `paused: today's share of the weekly limit is used; resumes <time>`.
- `paused: the owner is away; unattended runs need an API key (...)`.
- `subscription turns are off by provider policy (brahma settings provider-policy subscription on)`.
- `<provider> daily cap reached ($x of $y); resets <time>` (or monthly).
- Per waiting agent, `@<agent> waits: <reason>`: its routed model has no price, is not probed yet, is `textOnly` or
  `unavailable` (with the failed steps and scores), its provider has no cap or reached one, or (on `api-key`) no Anthropic cap
  is set.

## When a provider fails

A turn that fails at its provider never puts the engine on hold: companies on your own login, or on another provider, go on. The
turn is tried again. When an agent's turns fail in a row because the provider does not answer (3 turns), or because the account
there has no credit (2 turns), the company gets one alert that names the provider. The alert closes by itself when a turn of that
company on that provider works again.

## What each refusal means

Gateway refusals end the turn at once (most are HTTP 400, which `claude` does not retry) and appear in the engine log as
`gateway: turn <id> refused ...`. Every message starts with `Brahma: `; none echoes the request. Most turns that would be
refused never start: the engine checks billing, caps, prices and probes before launch, and `brahma why` names the reason.

| Message (prefix) | Means | What you do |
|---|---|---|
| `Brahma: a valid gateway token for a running turn is required` | the token is missing, unknown, or its turn ended | nothing; a process outside a live turn tried to use the gateway |
| `Brahma: only the Messages endpoints are served` / `only POST is served` | a request for anything else | nothing; it is refused by design |
| `Brahma: the Host header must name 127.0.0.1 or localhost` | a request not addressed to the loopback gateway (for example a web page rebinding DNS) | nothing |
| `Brahma: malformed request`, `request line too long`, `request headers too large`, `request body too large`, `exactly one Content-Length is required ...` | the HTTP request broke the gateway's strict rules or size caps | nothing, unless it repeats: report it |
| `Brahma: the gateway is at its connection limit` / `gateway busy` | over 64 connections, or 32 requests upstream at once | nothing; `claude` backs off and retries |
| `Brahma: model <id> is not routed for this turn` | the turn asked for a model its routes do not give it | check `brahma company models`; an agent asking for another model is refused by design |
| `Brahma: model <id> does not take tools` | a request with tools to a model probed `textOnly` | route the class to a model probed `agent` |
| `Brahma: no price for <provider>/<model>; run brahma settings model-price ...` | the routed model is unpriced | `brahma settings model-price <provider>/<model> <in> <out>` |
| `Brahma: no cap set for <provider>; run brahma billing ...` | the company has no caps for that provider | `brahma billing <company> caps <provider> --monthly-cap <usd>` |
| `Brahma: <provider> daily cap of $<n> reached for ...` (or `monthly`) | the cap is spent, counting requests still in flight | wait for the reset, or raise the cap |
| `Brahma: the daily cap for <provider> is not a dollar amount ...` (or `monthly`) | a stored cap is not a valid number | set the caps again with `brahma billing <company> caps <provider>` |
| `Brahma: unavailable: no provider key: set <NAME> for ...` | the company has no key for the provider | `brahma secret set <company> <NAME>` |
| `Brahma: unavailable: the provider key <NAME> is flagged as a test key ...` | the key was stored as a test key | set it again without `--test` |
| `Brahma: unavailable: the provider key <NAME> could not be read` (or `checked`) | the Keychain did not give the value without a prompt | `brahma secret load` (or Load secrets in the app) |
| `Brahma: unavailable: provider <id> is not configured`, `has no key secret`, `no adapter ...` | the route names a provider the gateway cannot use | `brahma providers`; add the provider or its `--key-secret`, or change the route |
| `Brahma: unavailable: provider <id>: ...` / `provider <id>'s host does not match its base URL` | the provider's record breaks the host rules (you get an alert too) | check `brahma providers`; remove and add it again |
| `Brahma: unavailable: the meter could not record the request` | the database refused the reservation | check the disk and the engine log |
| `Brahma: mcp_servers would let the provider reach the network ...`, `server tool <type> ...`, `content source <type> is not allowed ...`, `an inline tool definition is not allowed`, `the request field <key> is not allowed`, `the beta <name> is not allowed`, `send at most one anthropic-beta header` | the request asked the provider to do something the policy does not allow (HTTP 403) | nothing; refused by design. If a new `claude` version trips it on every turn, report it |
| `Brahma: fast mode is not priced`, `inference_geo is not priced`, `service_tier is not priced`, `fallbacks is not priced`, `max_tokens is required` | a request option the meter cannot price, or with no output bound | nothing; refused by design |
| `Brahma: the provider answered HTTP <n> ...`, `the provider could not be reached`, `the provider stream failed`, `the provider sent ...` | the provider failed or answered with an error (its text redacted) | check the provider's status, the key, and the model id |
| `Brahma: the provider answered HTTP <3xx>; redirects are refused` | the provider is not where its record says | check the base URL in `brahma providers` |
| `Brahma: the provider's response was withheld: it held the provider key` | the reply contained the key, in some form | treat the key as exposed to that provider's output: rotate it, and check the provider |
| `Brahma: the provider's response was withheld: it was compressed and could not be checked` | the reply was compressed, so it could not be checked for the key | report it; the provider or a proxy is sending compressed replies |
| `Brahma: no response` | the gateway's handler wrote nothing | report it |

The cap, price and key refusals name the company by its internal id, not its slug: use the company's name or slug in the
command.
