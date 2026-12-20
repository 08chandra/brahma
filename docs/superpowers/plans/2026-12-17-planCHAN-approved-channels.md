# Plan CHAN — Approved channels: email and GitHub (spec sub-plan X4) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **Execution:** subagent-driven, one code lane (Phase 6 "runs alone": the highest-risk subsystem), on a branch `planCHAN` cut from `main` **after DOG-1 is done** (consolidated plan §3.1). CONT may run beside it as lane B (owner ruling Q3). Model policy (consolidated plan §6, owner 2026-12-13 and 2026-12-17): **Opus** for every implementer and reviewer, reviewer separate from implementer, given the code and not the implementer's conclusions; the security tasks (marked in the task table) are reviewed at **high effort by Fable** (owner 2026-12-17: Fable for the highest-stakes reviews; Opus high when Fable is unavailable); the one kernel edit (CHAN-6a) follows the **controller's kernel-merge ruling (2026-12-17, CHAN and CONT)**:
> - at most one kernel commit is in flight across all lanes;
> - each reviewed kernel commit lands on `main` **alone, right after its Fable-high review**, ahead of its lane's squash;
> - every lane rebases onto it;
> - CONT's K-C1, K-C2 and K-C3 queue with CHAN-6a in the order they are ready (CONT plan R34). Never Sonnet or Haiku.
>
> **Status of this plan:** **rev 2.1** (2026-12-17), CHAN-0, written ahead of DOG-1 (controller ruling 2026-12-17 (4): "docs lanes … written now, revisited after DOG-1 data") and revised after an independent Fable review of rev 1 (`d28d2550`: "ready with edits"; every finding folded in; §14 maps each finding to where it landed), then a Fable fix-check of rev 2 (`36d8aabe`: six small gaps N1–N6 plus two lows, folded in as rev 2.1; §15). The CONT lane's rev 2.1 commit adds three cross-lane points here:
> - the kernel-merge ruling (CHAN-6a);
> - `draft` editions in channel sends (R16);
> - edition producers for `TaintFacts.attachmentProducers` (CHAN-4). Section 13 lists what DOG-1's data may change; CHAN-1 Step 0 re-reads `main` as merged and records the drift. **Naming.** The spec calls this X4 ("Approved channels core"); the file `2026-11-27-planX4-vm-isolation.md` is VM isolation, not this. PR mode ("planX8", spec X5) is built on `main` and dormant; it waits on this plan (PR-0…PR-3).

**Goal:** Every action that leaves the Mac in the owner's name — an email sent, a GitHub branch pushed, a PR opened, a comment posted — goes only through an account the owner connected, is decided by one policy (refuse → ask → auto) in which tainted input never yields `auto` and every ask that comes from outside content waits for the owner, runs exactly once from the engine (never from an agent's process tree), is logged in a hash-chained, key-sealed audit trail, and stops instantly with CHANNELS OFF, a per-account pause or STOP. Inbound mail and GitHub text arrive as EXTERNAL data that taints whoever reads it and never wakes an agent on its own. First types: `email` (app-password IMAP/SMTP) and `github` (fine-grained token, one repository), plus the read-only `linear` key PR mode's import already expects.

**Architecture:**
- **Agents propose, the engine decides and executes.** The only agent-facing tools are `request_action` (queued, returns `queued CH-<n>`), `list_channels_available` and `action_status`, served by the engine-side company-tools endpoint (TOOLS-1). No provider call ever happens inside a turn's process tree, a VM, or the helper on behalf of an agent (spec §8.4.2).
- **One decision path.** `ChannelPolicy.decide(_ ctx: PolicyContext) -> ChannelDecision { auto, ask(reasons), refuse(rule) }` in spec §8.4.5's order, pure and total over a context the engine assembles (switches, account state, grant, taint of the session, the item **and every attachment's producer**, history, caps, DLP findings, type rules). Each channel type contributes **type rules** that can only add asks or refusals (spec §9.3.4); PR mode's `GitHubRules` are lifted unchanged as the `github` type rules and `GitHubRulesFloor` stays under every gate.
- **One audit chain, one kill switch, two execution drivers — with structural guards.** `ChannelExecutor` (inline tick slots in SVC-3's `TaskRegistry`; `TickParticipant` was cut) executes agent requests through one adapter per type. PR mode's `PRLandingMachine` keeps executing the engine's own landing actions with its built, red-teamed reconciliation; it decides through `ChannelPRGate`, and every mutating `GitHubREST` call — from either driver — needs a `ChannelPermit` minted from an `executing` `actionRequest` row and appends its own audit row (ruling R7). Every adapter call takes a **`commitGuard`** that re-reads the switches immediately before the irreversible byte (the SMTP final `.`, the HTTP request write).
- **Credentials stay in the vault and executor memory.** Channel secrets live in the Keychain service `dev.brahma.channels`, are written there by the owner's CLI or app process directly (they never cross the service socket), are loaded non-interactively into a `TokenHandle` only for one call (refused while CHANNELS OFF, STOP or the account is paused), and join the redactor's known-value set so DLP refuses any payload that carries one.
- **Egress through the engine's proxy, pinned per account.** HTTPS (GitHub, Linear) uses `URLSession` with the connection proxy set to an `EgressProxy` admitting only the account's pinned hosts on 443; mail uses a small engine-side IMAP/SMTP client over SwiftNIO + NIOSSL, tunnelled through a per-account proxy built by a new kernel constructor `EgressProxy(channelEndpoints:)` that admits exact `(host, port)` pairs on 465, 587 and 993 only (ruling R11). Each constructor is pinned to its one call site by a lint, like `GatewayEgressLintTests`.
- **Inbound is quarantined and pull-only.** Polls are engine-scheduled reads (never agent tools): IMAP `EXAMINE` (read-only) into `inboundMail` rows, surfaced in a member-less `#external` channel that never wakes a turn; an agent reads it only with `read_channel` (which taints the session first); the company's optional triage role (a CHAN setting) sees only an unread count until it reads. GitHub issues and PR feedback arrive through PR mode's existing import and feedback paths. Everything outside text — subject, display name, Reply-To, filenames, provider error text — stays in the untrusted block.
- **Fail closed everywhere.** A missing grant, a paused account, CHANNELS OFF, STOP, a schema-hash drift, an expired token, an unverifiable audit tip or an unknown outcome refuses or waits; `unknown` is reconciled by reading back and is never retried blind.

**Tech Stack:** Swift 6 (toolchain 6.4.2 per POL-0), SwiftPM (`swift-tools-version: 6.0`, `.macOS(.v14)`), GRDB.swift 7.x, Swift Testing; **new dependencies (ruling R11):** `apple/swift-nio` 2.x and `apple/swift-nio-ssl` 2.x (Apache-2.0), linked only by the new target `BrahmaChannelNet`; GitHub REST (`X-GitHub-Api-Version` pinned in CHAN-11a), Linear GraphQL (read-only), IMAP4rev1 subset (RFC 3501), SMTP submission (RFC 6409) with `AUTH PLAIN`/`LOGIN` over TLS only.

**Spec:** `docs/superpowers/specs/2026-11-21-any-product-and-hedges-design.md` (*spec §n*): owner decision **8** (outside actions only through Approved channels, fail closed), decisions 4, 12, 18 (PR mode needs the `github` channel), §8.4 (all of it), §9.1, **§9.3** (lethal trifecta, DLP, channel rules), §9.4, §9.6, §10 rows 5, 8 and 9 (money path), §12 (CLI rows `accounts …`; Company › Settings › APPROVED CHANNELS; Inbox cards; Insights CHANNEL LOG; top-bar CHANNELS OFF), §14 (channel scope creep, DLP false positives). Outline: `docs/superpowers/plans/2026-11-21-planX-outlines.md` "X4". Consolidated plan: `docs/superpowers/plans/2026-12-15-consolidated-plan.md` Phase 6, §3.1, §5, §10, §10.1. Provider facts: `docs/research/x4-x5-providers.md` (PRE-12, retrieved 2026-12-17). PR mode: `docs/superpowers/plans/2026-11-27-planX8-pr-mode-import.md`, `docs/runtimes/pr-mode.md`, `.superpowers/sdd/planX8/{inventory,redteam}.md`. Plan 7 guardrails: `docs/superpowers/plans/2026-10-21-master-roadmap.md` §2.16.

**Builds on (merged first), with the names this plan consumes.** Paths are the post-SVC layout (`BrahmaSafety → BrahmaFoundation → BrahmaModel → BrahmaCore`; `BrahmaEngineClient`; `BrahmaService`), checked against `main` `a9c44d0c` and branch `planR` `e9fec02e` on 2026-12-17. CHAN-1 Step 0 re-checks every name on the `main` it starts from.
- **SVC:** `Sources/BrahmaCore/Engine/TaskRegistry.swift` (`TaskRegistry.Slot`: 17 cases today — 16 in-flight slots plus `requestPump`; the lists `idleSlots`, `shutdownSlots`, `childSlots`, `drainableSlots`; CHAN adds `channelTasks` and `channelPollTasks`, membership in ruling R8), `Orchestrator.schedule(now:)` (`Sources/BrahmaCore/Orchestrator.swift`, the inline tick), `Orchestrator.setServiceHold(_:)`, `EngineServiceDeps` (`Sources/BrahmaService/EngineService.swift`: CHAN injects the mail transport here), `BrahmaPaths` (`Sources/BrahmaFoundation/Paths.swift`), `Sources/BrahmaModel/{Ask,Messaging,LandingMode,WorkItem}.swift` (moved by SVC-2).
- **VM/TOOLS:** TOOLS-1's engine-side company-tools endpoint (the agent tools register there; `brahma mcp` is its thin stdio client), PROF-1 (Workspace/Full only in a VM, which closes X8 red-team residual R1 for those profiles: no agent shares the host Keychain or uid-reach to the push pipe).
- **POL:** `ChangeTopics.map` (`Sources/BrahmaCore/Store/ChangeTopics.swift`, POL-1), `cli-tree.tsv` + `CLITreeFrozenTests` (POL-4), the CLI error shape (POL-5), `ScreenInventoryTests` (POL-6), theme tokens and shared states (POL-8), `ScriptedTurnRunner` and the golden path (POL-16/17), test tiers `.processTier`/`.liveTier` and `scripts/test.sh unit|process|all`. (`ChangeTopics` and `cli-tree.tsv` do not exist on `main` today; POL adds them.)
- **LEAK/G:** `StoredValueCheck` (`Sources/BrahmaCore/Show/StoredValueCheck.swift`, on `planX4-vm` today: the strict "no stored value leaves Brahma" check), LEAK-3's `ask.internalVerdict` (an agent approver's recommendation, shown, never deciding; on `planX4-vm` today), the central default-deny CLI guard inside agent turns (`Sources/brahma/CLISupport.swift`, `refuseInsideAgentTurn()`).
- **S:** `EgressProxy`, `EgressProxyPool` (incl. its `descriptorBudget`), `DomainMatcher`, `AddressPolicy` (`Sources/BrahmaSafety/Sandbox/EgressProxy.swift`), `HelperOp.extractText` (attachment text, sandboxed), `Spawn`/`ToolPaths`, typed prompts (`Untrusted`, `Provenance.external`, `UntrustedBlock`, `RenderedPrompt`).
- **PR mode (built, dormant):** `PRActionGate`, `PRActionRequest`, `PRActionDecision`, `NoChannelGate`, `GitHubRules`, `GitHubRulesFloor` (`Sources/BrahmaCore/PR/PRActionGate.swift`); `LandingGrantChecking`/`NoChannelGrantChecker` (`PR/LandingMode.swift:44-62`); `IssueReadGrantChecking`/`NoChannelIssueReadChecker` (`PR/IssueLink.swift:41-52`); `LinearChannelChecking`/`NoChannelLinearChecker` (`PR/Linear/LinearImport.swift:150-160`); `protocol GitHubAPI` (`PR/GitHubAPI.swift:78`) with `GitHubAPIError.rejected` = final refusal, anything else = unknown; `protocol LinearAPI` + `LinearKeyCheck.readBack` (`PR/Linear/LinearAPI.swift`); `TokenHandle` (`PR/TokenHandle.swift`: opaque, `withPipe` the only exit, `redact`); `GitCredentialCall`, `GitPush`, `LivePushRunner`; `TrustList.seed(login:companyId:)`; `PRActionCard`, `PRActionDigest`, `Store.filePRActionCard` (`AskKind.prAction`, reserved); `GitHubActionType` + `GitHubRiskClass { read, modify }` (`PR/GitHub/GitHubActionTypes.swift`); `ExternalText`; `ItemOrigin.carriesTaint`; the test-only `LiveGitHubREST` (`Tests/BrahmaCoreTests/PR/LiveGitHubREST.swift`, the template for the production adapter) and `FakeGitHub`/`FakeLinear`.
- **Existing engine:** `AskKind` (`outbox`, `spend` reserved already; CHAN adds `channel`), `Store.propose(...)`, `Store+Asks`/`Store+AskLifecycle` hooks (`applyAskEffects`/`reverseAskEffects`, the `applyPRActionEffects` pattern), `Store.markTainted(agentId:source:now:)` and `Store.relayedTaint(...)` (`Store+Taint.swift`), `TaintPolicy` (`Safety/Taint.swift`: `taintSafeTools`, `reviewedHighRisk`, the `everyToolClassified` test), `SecretVault` (`Safety/Secrets.swift:100-108`), `KeychainVault` (`Sources/BrahmaKeychain/KeychainVault.swift`), `SecretName.engineOnly` (`Safety/Secrets.swift:77`), `SecretScan.textFindings` (`Safety/SecretScan+Text.swift`), `EmergencyStopObserver` and `Store.emergencyStop` (`Safety/EmergencyStop.swift`), `Store.engineStopped()`, `Store.notifyOwner` (`Store+Notices.swift`), `OwnerSettingChange` (`Outcomes/OwnerSettingChange.swift`, a closed enum), the chat `Channel` (`BrahmaModel/Messaging.swift:6`: **a different thing** — Plan C's chat channels; CHAN's types are named `ChannelAccount…` to avoid the clash), the sandbox `Grant` (`Access/Grants.swift:49`: also a different thing; CHAN's is `ChannelGrant`), `UsageMetrics.channelsPending` (`Measure/UsageMetrics.swift:118,155-156`) and the soak's `noDuplicateOutsideActions` placeholder (`Measure/Soak.swift:227`).

Where merged code differs, **CHAN-1 Step 0 records the drift and every later task uses its names.**

## Decisions (controller rulings, 2026-12-17)

The owner delegated every design decision ("do what is best", "you don't need to ask me for permission to make design changes", 2026-12-17). Each ruling below is the controller's; the lane's design review may revisit one with a recorded reason. Rulings that change a consolidated-plan line are listed again in §12 ("as planned"); deviations from the spec are listed in §12 too.

| # | Point | Ruling | Why |
|---|---|---|---|
| R1 | **Email v1 providers** (PRE-12 open question 1) | **App-password IMAP/SMTP only: iCloud Mail, Fastmail (any plan with IMAP), personal Gmail with 2-Step Verification, and `custom`** (an owner-typed pair with fixed roles: IMAP on 993 only, SMTP on 465 or 587 only). Presets by the address's domain (`gmail.com`, `googlemail.com`, `icloud.com`, `me.com`, `mac.com`, `fastmail.com` and Fastmail's aliases); `outlook.com`, `hotmail.com`, `live.com`, `msn.com` are **refused at connect** with "needs OAuth (not in v1); use a dedicated iCloud, Fastmail or personal Gmail address". A Google Workspace or Microsoft 365 address on a custom domain is not detected up front (no MX lookup); its login fails at the probe and the card shows the same OAuth hint. | Spec §8.4.3 already makes v1 "owner-made token, no Brahma provider app". OAuth costs, from PRE-12: Google's IMAP scope `https://mail.google.com/` is **restricted** (verification plus a recurring security assessment); a Testing-mode client's refresh tokens die after 7 days; an Apache-2.0 binary cannot hold a client secret; Microsoft needs an Entra app and M365 SMTP AUTH Basic is **off by default for existing tenants from the end of December 2026**. The three app-password providers cover a dedicated company address, which spec §9.3.4 wants anyway. |
| R2 | **OAuth (deferred, follow-up F-X4b)** | Not in CHAN. The follow-up, when an owner asks, is **bring-your-own client**: the owner registers an *Internal* Google client (Workspace) or an Entra app, pastes its id (and secret, into the vault), and Brahma runs PKCE + a loopback redirect + SASL `XOAUTH2`. A Brahma-verified public Google client is not planned. `MailAuth` gets an `xoauth2` case only then. | No expiry (Internal apps are outside Google's publishing process), no Brahma-held secret, no hosted identity; no fallback from OAuth to password. |
| R3 | **GitHub credential** | **Fine-grained personal access token, one resource owner, "Only select repositories" = exactly the one repository**, accepted only with the `github_pat_` prefix (`ghp_`, `gho_`, `ghu_`, `ghs_` refused with the reason). Connect gives the owner a pre-filled creation link (`https://github.com/settings/personal-access-tokens/new?name=brahma-<co>&target_name=<owner>&expires_in=90&contents=write&pull_requests=write&issues=write&statuses=read&actions=read&metadata=read`; the owner picks the repository in GitHub's form, which cannot be pre-selected). **Workflows: write is not requested**: a `.github/` change always asks (PR mode's rule), and if the owner approves a `.github/workflows/` change, GitHub itself refuses the push until the owner deliberately adds that permission — a second, independent wall. **A GitHub App is a later option** (follow-up F-X4c, after DOG-2), chosen if PR mode needs check-run text, org-wide installs or self-introspection. | Least privilege per repository; a GitHub App needs a Brahma-registered app or per-owner app creation, heavier than one token for v1. |
| R4 | **Read-back of a GitHub token's grants** (PRE-12 §2) | No self-introspection exists for fine-grained tokens. **The connect probe:** (1) `GET /repos/{o}/{r}` → 200, `full_name` equals the named repository, record `visibility`; (2) record `GitHub-Authentication-Token-Expiration` (absent = "no expiry reported", a warning on the card); (3) one harmless GET per **read** permission the grant needs (`GET …/pulls?per_page=1`, `GET …/issues?per_page=1`, `GET …/commits/{default-sha}/status`, `GET …/actions/runs?per_page=1`); a 403/404 records `X-Accepted-GitHub-Permissions` and the card says "missing: pull_requests=read"; (4) `GET /user` → the login, which seeds PR mode's trust list (`TrustList.seed`); (5) no other repository is ever probed. **Write permissions stay "granted as requested, unproved"** until first use, which asks anyway. | Writing to prove a write permission would be an unapproved outside action. |
| R5 | **Administration permission** (PRE-12 open question 3) | **Never requested, never called, not refused** (absence cannot be proved without a write). `GitHubREST` has no method for protection, ruleset writes, settings, secrets, webhooks, collaborators, deploy keys or branch deletion; `ChannelEgress` for `github` admits only `api.github.com` and `github.com`; `GitHubAdminSurfaceLintTests` fails on any `/protection`, `/rulesets` write, `/hooks`, `/keys`, `/collaborators`, `/actions/secrets` or `DELETE` in `Sources/BrahmaCore/Channels/GitHub/`. The connect card says "Brahma never uses Administration; if your token has it, regenerate it without". | We can only control what Brahma calls; the lint makes that a checked property. |
| R6 | **Required checks without the Checks API** (PRE-12 open question 2) | `GitHubREST.checkRuns(repo:sha:)` (PR mode's interface, unchanged) is **synthesized**: Actions jobs for the head SHA (`GET …/actions/runs?head_sha=<sha>` then `GET …/actions/runs/{id}/jobs`, Actions: read; a job's name is its check-run name) plus commit statuses (`GET …/commits/{sha}/statuses`, Commit statuses: read) mapped to `GitHubCheckRun` (mapping table pinned in CHAN-11a). Required contexts come from `GET …/rules/branches/{default}` (Metadata: read). A required context covered by neither source is **unobservable**: the landing relies on `mergeable_state`, and the card and `brahma why` say so. GraphQL `statusCheckRollup` is probed in the owner's live leg (OWN-19b); if a fine-grained token can read it, CHAN-11a adds it as the first source. | Keeps PR mode's interface; covers Actions and legacy statuses; never claims green on what it cannot see. |
| R7 | **Who executes PR mode's GitHub actions; structural guards** | **`PRLandingMachine` keeps executing the engine's own landing actions** (push-branch, open-pr, merge-pr, status comments); **`ChannelExecutor` executes agent-requested actions** (an agent's `comment`). Guards that hold for both, by construction: (a) every **mutating** `GitHubREST` method (`openPR`, `mergePR`, `comment`) takes a `ChannelPermit` that only `Store.mintPermit(requestId:)` can create, and only from an `actionRequest` row in state `executing` for that exact account and args hash; the method appends the `executing`→outcome audit rows itself (so a caller cannot skip the log); the git push takes the same permit through `ChannelCredentials.pushToken(permit:)`; (b) PR mode's three decide sites (push, open, merge/comment) **upsert one `actionRequest` keyed by `PRActionDigest`** (a partial unique index on `(companyId, prDigest)` over **non-terminal rows only**), so re-deciding the same action never creates duplicate rows; the digest's state rules are pinned in CHAN-11b (N2); (c) `ChannelSwitch` is checked by the `commitGuard` inside the adapter/transport immediately before the irreversible byte (the SMTP final `.`, the HTTP request write); **for the git push**, a subprocess with no byte Brahma can hold back, the guard is the refusal at `ChannelCredentials.pushToken(permit:)` (no token while switched off), taken immediately before `GitPush` starts; (d) **the two drivers never take each other's rows**: `ChannelExecutor` selects `origin = agent` only, `Store.beginPRAction` selects `origin = engine-pr` only. PR-1 does the wiring. | The machine's reconciliation (branch head, PR head and digest, merged flag, comment markers) is domain-specific and red-teamed; rerouting it would rewrite it for no safety gain. The permit + self-logging methods make "one audit chain, one switch" a property of the code, not of the callers' discipline. |
| R8 | **Executor placement and slot membership** | Inline tick slots in `TaskRegistry`: `channelTasks` (keyed by company; executes approved/auto requests; network never on the actor) and `channelPollTasks` (keyed by account; inbound reads). Membership: `channelTasks` ∈ `idleSlots`, `shutdownSlots`, **`drainableSlots`** (an upgrade drain waits for an in-dialogue send to finish and the executor starts no new send while a service hold is set — a drain must never cut an SMTP dialogue after `DATA` began); `channelPollTasks` ∈ `idleSlots`, `shutdownSlots`, not drainable (a poll is cancellable and re-reads from its cursor). Not in `childSlots` (sends do not count against turn caps). The executor is an `EmergencyStopObserver`. | R's `TickParticipant` was cut (C3); consolidated §11 item 8. |
| R9 | **Where hostile provider output is parsed** | **In the engine, by a small pure-Swift bounded parser** (IMAP responses, RFC 5322 headers, MIME structure, quoted-printable/base64 text parts), fuzzed in CHAN-10b; no third-party MIME library. **Attachment text** only through S's sandboxed `HelperOp.extractText`, on demand, EXTERNAL. HTML parts are reduced to text by the same parser (tags dropped, no fetch, no CSS, no images). | Swift is memory-safe and the parser has hard caps (`MIMELimits`); a helper op would be a kernel edit for little gain. Binary formats (PDF, DOCX) stay in the helper. |
| R10 | **Secret storage and handling** | New Keychain service **`dev.brahma.channels`**, account `<companyId>:<accountId>`; `protocol ChannelVault` in BrahmaCore, `KeychainChannelVault` in `BrahmaKeychain`, `MemoryChannelVault` for tests, `FileChannelVault` only for dev/demo homes (refused for the default home like `FileVault`). **The owner's process writes the secret:** `brahma accounts connect` and the app's sheet write the value to the vault under a **pending account id** themselves; the engine probes and later reads by account id; **no secret ever crosses the service socket** (the IPC carries the pending id only). A sweep at engine start deletes Keychain items whose pending account no longer exists or expired (24 h); it matches **only** accounts of the form `<companyId>:pending:*` and never touches `<companyId>:<accountId>`, `chain-key` or `<companyId>:chain-hwm`. App passwords are **normalized** before storing (Google and Apple show them in space-separated groups: spaces removed) and **both forms** join the redactor. `ChannelCredentials.tokenHandle` **refuses** while CHANNELS OFF, STOP or the account is not `active` (a structural second check behind the executor's). `TokenHandle.withHeader` is reachable only from `ChannelHTTP` and `withSASL` only from `EmailAdapter` (`TokenHandleExitLintTests`). **Migration of `GITHUB_PUSH_TOKEN`:** `brahma accounts connect <co> github --use-company-secret GITHUB_PUSH_TOKEN` copies the value from `SecretVault` to `ChannelVault` inside the owner's CLI process (never printed) and deletes the company secret only after the connect card is approved. | A separate service keeps channel credentials out of `brahma secret list/load/provide`; owner-side writes keep the socket secret-free. |
| R11 | **Network path and transport** | **HTTPS:** `URLSession` (ephemeral, no cache, no cookies, redirects refused) with `connectionProxyDictionary` set to `EgressProxy(allow: [pinned hosts])` from `EgressProxyPool` — `api.github.com`, `github.com` for `github`; `api.linear.app` for `linear`. These pooled proxies may be **shared** by accounts with the same host set, so pausing an account never stops a pooled proxy (the switch, not the proxy, stops traffic). **Mail:** a new target **`BrahmaChannelNet`** (BrahmaCore + `swift-nio` + `swift-nio-ssl`) implementing BrahmaCore's `MailTransport`; injected through `EngineServiceDeps.mailTransport`; it dials the account's own proxy, sends `CONNECT host:port`, then TLS (implicit on 993/465) or STARTTLS (587, required: a server not offering it is refused; every byte buffered before the TLS handshake is discarded; nothing authenticates before TLS); SNI and host-name verification use the **same `ChannelEndpoint`** the proxy was built for. **Kernel edit (CHAN-6a):** `EgressProxy(channelEndpoints: [ChannelEndpoint])` admits exactly the listed `(host, port)` pairs, ports ∈ {465, 587, 993}, exact host match, public addresses only, resolved once, dialling the pair's own port; `init(allow:)` and `init(gatewayHost:)` stay exactly as they are (443 only). Its only call site is `Sources/BrahmaCore/Channels/Transport/ChannelEgress.swift` (`ChannelEgressLintTests`). Per-account mail proxies count against `EgressProxyPool.descriptorBudget`. TLS: verification always on, TLS ≥ 1.2, no pinning override. | `EgressProxy` admits only port 443 today; mail needs 993/465/587. `NWConnection` cannot upgrade a plain connection to TLS (STARTTLS, which iCloud's SMTP requires on 587); `curl` subprocesses were rejected (unstructured SMTP replies, the `250 … queued as` id only in a `-v` trace that also prints `AUTH`, one connection per command). NIO/NIOSSL: Apple-maintained, Apache-2.0, Linux-portable; their own target keeps BrahmaCore's build and the unit tier free of them. |
| R12 | **Agent tool surface** | `request_action(account, type, args, item, purpose)` → `queued CH-<n>` (never synchronous); `list_channels_available()` → account handles, the agent-requestable types its grants cover, and whether each would ask (never limits, recipients' history or the log); `action_status(CH-<n>)` → own requests only. Results arrive as a work notice on the agent's next turn. With CHANNELS OFF the tools queue nothing and say so. **`read` is never agent-requestable** (inbound is engine-polled); for email the agent-requestable types are `send`, `reply`, `send-marketing`; for github only `comment`. | Spec §8.4.2. |
| R13 | **Grants** | New table `channelGrant`, reusing the 5-lite ledger's shape (`Access/Grants.swift`: `GrantScope { once, item, agent, role, company }` + `scopeRef`, `approvedBy`, `revokedAt`/`revokedBy`, `useCount`/`lastUsedAt`; a channel duration `once | item | sprint | untilRevoked`, because 5-lite's `GrantDuration { turn, sprint, always }` is turn-shaped) with the spec §8.4.4 limits. **Numbered from the same `G-<n>` sequence** (`Store.nextRefNumber(kind: .grant)`), so `brahma accounts revoke <co> G-<n>` and `brahma access grants` never collide; each refuses the other table's number with a pointer. **`ask-each` and dry-run are the defaults.** Creating or widening is a reserved owner decision (ask kind `channel`, category `connectors`), Mac-only; narrowing and revoking are immediate. `auto-within-grant` grants expire after 30 days (notices at 7 d and 1 d). | Spec §8.4.4. |
| R14 | **O-F3 spend-capped grant (CHAN-3)** | **Built now in the model and policy only**: `money` risk class, per-transaction/day/month caps with currency, payee allowlist, first payment to a payee asks, cap changes owner-only (removal Mac-only). No `money` action type and no test channel type ship in CHAN; the rules are covered by pure policy tests over synthetic `ActionTypeSpec` values and first used by CHAN2-1 (Stripe). | Avoids a second grant migration and policy review when Stripe lands; the owner delegated "if the owner wants it". |
| R15 | **Outbound DLP = the general "no stored value leaves through any channel" rule (G-F5)** | CHAN-5 applies to every outbound payload of every type — including PR titles and bodies, commit-message text, comments **and recipient addresses**: known secret values (incl. channel credentials, both normalized forms) → **refuse**; Plan G's `StoredValueCheck` hit → **refuse**; 8-word shingles against private sources → ask with source refs; `SecretScan` entropy/credential patterns → ask; attachments by artifact/edition ref and hash only, arbitrary paths refused. | Consolidated plan: "CHAN-5 = G-F5 PR text gating, built as the general rule". |
| R16 | **Email content (v1)** | **Plain text only** (`text/plain; charset=utf-8`), no HTML, no remote images, no tracking; attachments only from artifacts/editions, ≤ 10 MiB total; **an edition whose CONT provenance is `draft` (CONT R20) is shown as "draft edition" wherever it appears in a channel send**: on the card, in the request summary and in the channel log, and the engine never presents it as signed off; types `pdf, epub, png, jpeg, txt, md, csv`; **an attachment that is not fully text-extractable (images, PDFs containing images, anything `extractText` reports as partial) always asks** (DLP cannot read it). Every message carries the **AI disclosure footer** (owner may edit the wording, never remove it in v1) and, for `send-marketing`, an unsubscribe line plus `List-Unsubscribe: <mailto:…?subject=unsubscribe>`. Follow-ups to a thread without a reply are capped at **2** (Plan 7). **Opt-outs:** a reply whose subject or first non-quoted line is `unsubscribe`/`stop`/`remove me`/`opt out` (case-insensitive) is applied automatically **only when the provider's `Authentication-Results` shows DMARC pass for the sender's domain**; otherwise the owner gets a notice ("x@y asked to opt out; unverified sender — apply?"). Opt-outs are owner-reversible. Sending to an opted-out address is **refused**. | Plan 7 guardrails (spec §8.4.10); HTML is a hiding place for exfiltration and tracking; unverified opt-outs would let anyone block a company's mail to a third party. |
| R17 | **Recipients and replies** | First contact with a new address **always asks** (spec §9.3.4); an address becomes known only after an owner-approved send to it; the grant's allowlist narrows further; `To`+`Cc` ≤ 10 per message; `Bcc` is engine-only (the witness, R18). **Every `reply` is EXTERNAL input** (it answers an inbound message by construction) and therefore never `auto`. | Spec §8.4.5 rules 3–4. |
| R18 | **Email idempotency and reconciliation** | Each send gets `Message-ID: <<requestId UUID>@<sender domain>>` (no `CH-<n>`: numbers are per company and not unique across accounts) and a header **`X-Brahma-Request: <requestId>`**, plus a hidden **witness Bcc to the connected address itself**. **RCPT is all-or-nothing:** any reply other than `250` or `251` ("user not local; will forward", a success) to any `RCPT` (the witness included) → `RSET`, `QUIT`, no `DATA`. **Outcomes:** `250` after `DATA` → `sent` (reply text = provider ref, EXTERNAL); a 4xx **before `DATA` began** → `failed-temporary`, retried directly at most 3 times with backoff; **any failure after `DATA` began** (4xx/5xx to the data, a drop before the final reply) → `unknown`, reconciled **before any retry**: IMAP search for `X-Brahma-Request` or `Message-ID` (Gmail may rewrite `Message-ID`) in INBOX (the witness) and the `\Sent` / `\All` special-use mailbox; found → `sent`; not found after 30 min → owner card "may have been sent — check and mark"; a 5xx before `DATA` → `failed`. **Bounces:** DSNs (`multipart/report; report-type=delivery-status`) whose original carries our `X-Brahma-Request` are matched to their request → `bounced` + owner notice. **Witness suppression** only when `From` equals the account address **and** the request exists in `executing`, `unknown` or `sent`; anything else carrying our header is ingested and flagged "claims to be a Brahma message". `UID SEARCH UID <last+1>:*` results are filtered to `uid > last` (servers return the last message for `n:*` when nothing is newer). | Spec §8.4.7: SMTP has no idempotency key; the witness works on every provider; the live leg confirms per provider. |
| R19 | **Rate limits (defaults; grants only narrow)** | Per account: email `send`/`reply` 20/hour and 100/day, `send-marketing` 50/day, new recipients 10/day; github `comment` 30/hour, `open-pr` 10/hour, `push-branch` 30/hour; per company all types ≤ 300/day (hard refuse). Provider limits obeyed: GitHub `Retry-After`/`X-RateLimit-Remaining` pause that account until the reset; SMTP `421`/`451`/`452` back off ×2 to 30 min. **Inbound caps:** ≤ 20 messages per sender per day and ≤ 500 per account per day are stored whole; beyond, headers only (marked "over the inbound cap"), one owner notice per account per day. Polls: email every 5 min awake (backoff to 30 min); GitHub polls are PR mode's. | Bounded blast radius for a wrong grant and for a mail flood. |
| R20 | **Audit and its threat model** | `channelAction` rows hash-chained **per company** (SHA-256 over the canonical JSON of the row + `prevHash`; genesis = SHA-256 of `"brahma-channel-chain:<companyId>"`), append-only (triggers refuse `UPDATE`/`DELETE`), never archived (DB decision 2026-12-04). **Sealed tip:** after each append the engine writes `tipMAC = HMAC-SHA256(chainKey, companyId ‖ seq ‖ hash)` into `channelChainTip(companyId, seq, hash, mac)`; `chainKey` is a 32-byte engine-only key in the Keychain (`dev.brahma.channels`, account `chain-key`), created at first connect. Verify at engine start and on `--verify`: the walk must end at a tip whose MAC checks; a mismatch is an urgent engine alert and holds the channels of that company (CHANNELS OFF for it) until the owner acknowledges. **Switches never depend on the seal (N3):** CHANNELS OFF, pause and STOP are written by the owner's process as the flag plus an **unsealed** chain row (`hash` computed, no MAC — the owner's process may not reach the key, and a locked or reset Keychain must never block an off switch); the engine seals them at its next append or start; verify accepts an unsealed tail **only if every row in it is an owner-surface switch event** (`channels-off`, `channels-on`, `account-paused`, `account-resumed`, `stop`); anything else unsealed is a break. **Rollback detection (N4):** the engine keeps a per-company **high-water mark** `(seq)` in the Keychain (`<companyId>:chain-hwm`), written at engine stop, at backup and every 15 minutes; start requires the sealed tip's `seq` ≥ the mark, else the same alert and hold (an old database copied over a newer one). The legitimate restore path (R22) resets the mark to the restored tip after writing its `restore` event. **Recovery (new Mac, Keychain reset, lost key):** `brahma accounts log <co> --reseal` (owner shell, Mac-only) verifies the hash chain without the key, shows the result, and on confirmation creates a new `chain-key`, appends a `rekey` event naming the old tip, re-seals the tip and resets the mark; it never repairs a broken hash chain. **Events logged:** requested, decided, executing, outcome, reconciled, cancelled, bounced; owner approve/reject/mark; connect, account approve/remove; grant create/widen/narrow/revoke; dry-run→live; pause/resume; CHANNELS OFF/ON; restore, rekey. **Threat model, stated plainly:** detects edits, deletions, reorders and truncation by anything that can write the database but cannot use the owner's Keychain item (a restored or copied DB, a file editor, a sandboxed process); it does **not** stop a process running as the owner with Keychain access to Brahma's items (that process is, for this purpose, the owner). Exports and backups carry the tip and its MAC. | Spec §8.4.9; an unkeyed chain can be recomputed by whoever can edit the rows. |
| R21 | **Kill switches** | Store-level, DB-first, like `brahma stop`: `ownerPrefs.channelsOff` (all companies) and `channelAccount.state = paused`, written by the CLI/app straight to the store even with the engine wedged, with an unsealed switch row (R20, N3) — never waiting on the Keychain. Checked (1) by policy, (2) by the executor after it records `executing`, (3) by `ChannelCredentials.tokenHandle`, and (4) by the adapter's **`commitGuard`** immediately before the irreversible byte (SMTP's final `.` of `DATA`; the HTTP request write) — a switch thrown mid-dialogue aborts with `RSET`/`QUIT` or cancels the request before it is written (`cancelled`, never `unknown`). STOP sets `channelsOff` in the same transaction **including when a stop row already exists** (the idempotent early return); `brahma resume` never clears it (`brahma accounts on`, owner, Mac-only). Pause refuses new requests, cancels queued and approved-not-executing ones ("channel paused; propose again"), and stops that account's polls. | Spec §8.4.8, §9.1 (6). |
| R22 | **Restore from backup** | Every account comes back **paused**; every non-terminal request becomes `cancelled` ("restored from backup; propose again"), except `executing`, which becomes `unknown` and is reconciled once the owner resumes the account; the restore card warns that **opt-outs and known recipients roll back** to the backup's state (an opt-out received after the backup is lost) and that polls **re-read from the restored cursor** (duplicates are dropped by `Message-ID`/`X-Brahma-Request`); the chain tip is re-sealed with a `restore` event naming the backup and the high-water mark is reset to it (R20). | Mirrors L's release rule; makes the rollback visible. |
| R23 | **Inbound placement, quarantine and wake rules** | Each message is an `inboundMail` row (CHAN-10c) and, once CHAN-12's taint core is in, a message in **`#external`**: a system channel **with no members**, which **never wakes a turn** and never appears in an agent's inbox or notices. An agent reads it only by calling **`read_channel #external`**, which marks the session tainted *before* returning text. **Triage role (N5):** a CHAN company setting `inboundTriageRole` (owner-chosen in Company › Settings, **default none**; no pack field): that role's turns run **only on their normal schedule** (inbound never schedules one), their prompt carries only an engine-computed line "#external: N unread" (no sender, no subject), they read through `read_channel` like anyone else, and triage turns that read `#external` are capped at `InboundTriage.maxTurnsPerDay` (12; beyond, the count line is omitted until the next owner day). **Engine text** on the message is limited to engine-computed flags and a strictly validated sender **addr-spec** (ASCII, ≤ 254 bytes, RFC 5321 shape; anything else shown as "(invalid sender)"); **Subject, display name, Reply-To, attachment filenames and the body go in the `Untrusted` block**. `taintSource` is the validated addr-spec only (`"email from x@y"`). Flags (engine-computed): `replyToMismatch`, `displayNameImitates(owner|agent)`, `authFailed(dmarc|spf|dkim)` from the receiving provider's top `Authentication-Results` header only, `overInboundCap`, `claimsBrahmaOrigin`. **Reserved senders:** an owner-maintained list of addresses/domains (legal counsel, press, regulators) in Company › Settings; mail from them raises an urgent owner notice (at most one per sender per day) and is marked "owner only — do not reply"; an agent's reply to it is refused. Keyword and look-alike-domain heuristics are follow-up **F-CHAN-1**. A killed agent's threads are reassigned through `AgentLifecycleObserver` (Plan 7). | Plan 7 (§2.16); spec §8.4.2; pull-only reading means an attacker cannot schedule an agent turn by sending mail. |
| R24 | **Provider text is always EXTERNAL** | Every string that came from a provider — SMTP reply text, IMAP `NO`/`BAD` text, GitHub's `message`/`errors`, Linear errors, `outcomeText`, `providerRef` — is EXTERNAL wherever it is shown to an agent (work notices, `action_status`) and is shown to the owner through the display gates. | A provider echoes attacker-controlled input (an address, a subject, a PR title). |
| R25 | **Inbound needs a grant** | Polling needs a `read` grant on the account (spec: "a channel with no grant can do nothing"). The connect card offers "receive mail" (default on for email, off for github since PR mode's import has its own link) which, when approved, creates the read grant. | No hidden reads. |
| R26 | **Schema drift** | Each action type has a versioned argument schema; its SHA-256 is stored on the request; a request whose hash differs from the executor's at execution is **refused** ("action schema changed; propose again"). | Spec §8.4.5 rule 1. |
| R27 | **Same account in two companies** | Warns and needs a second `channel` approval naming the other company. The Keychain item is per company. | Spec §8.4.1. |
| R28 | **Tainted asks; "approve and allow similar"** | Channel cards are reserved kinds (`channel`, `outbox`, `spend`, `prAction`): owner-only under every preset; an agent approver only attaches a recommendation (LEAK-3 `internalVerdict`), shown, never deciding (owner ruling 2026-12-15). **"Approve and allow similar" is not offered on a request with any taint** (session, item, attachment producer or EXTERNAL input); on a clean request it prefills an address-only widening in `ask-each` mode (no `auto` widening from a card). | Owner ruling; a card must not become a laundering path for a grant. |
| R29 | **Token expiry and revocation** | GitHub expiry from the header: notices at 7 d and 1 d, account **paused** "token expired" at expiry, human task `reconnect-github`. Mail auth failure (`NO [AUTHENTICATIONFAILED]`, SMTP `535`): account paused ("the app password was revoked or the account password changed"), human task `reconnect-email`; never retried with the same secret more than once per hour (provider lockouts). | Fail closed; Apple and Google revoke app passwords on a password change. |
| R30 | **Reversibility vocabulary; which irreversible types ask (N6)** | One vocabulary: `ActionTypeSpec.reversible: Bool` is the only source; `RiskClass` carries no reversibility of its own. Policy rule 4 reads a second flag, `ActionTypeSpec.irreversibleAsks: Bool`, which narrows rule 4 back to the spec's list. Pinned values: email `send` and `reply` irreversible, `irreversibleAsks = false`; email `send-marketing` irreversible, **`irreversibleAsks = true`** (always asks); github `push-branch`, `open-pr`, `comment` reversible; `merge-pr` irreversible, `irreversibleAsks = true` (PR mode's `GitHubActionType.reversible`, unchanged). `ReversibilityVocabularyTests` pins the table. **Controller ruling (fix-check N6):** an email `send` to a **known** recipient may be `auto` under an explicit `auto-within-grant` grant when nothing is tainted — that is the product value of auto-within-grant; new recipients, `send-marketing`, anything tainted, and every `reply` (EXTERNAL input by construction, R17) still ask. | Rev 1 used two vocabularies; rev 2's "every irreversible type asks" made `auto` grants useless for email. |
| R31 | **Company deletion** | `channelAction`, `actionRequest` (with `payloadRedacted`) and the tip stay until the owner deletes the company; deleting a company offers an export of its channel log first, then removes its rows and its Keychain items (`BoundedRemoval` for files, `ChannelVault.delete` for items). Nothing is archived elsewhere. | Retention never outlives the owner's own deletion. |
| R32 | **Live legs** | Owner-run only, `.liveTier`, `BRAHMA_LIVE=1`, a throwaway `BRAHMA_HOME` under scratch, credentials entered by the owner with `--secret-stdin` (never an environment variable for mail; PR mode's existing `BRAHMA_LIVE_GITHUB_TOKEN` stays for its tests only). See §9. | Agents never see a secret. |

## Global Constraints

Carried from S, R/SVC, P/POL, X8 and the consolidated plan §6, still binding:
- Prefix every `swift`, `xcrun` and `codesign` command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`; every `swift test` run is wrapped in `scripts/deadline.sh <secs> -- …` (controller ruling 2026-12-17; `timeout` leaves swift test's helper running) and never more than one full suite at a time across worktrees (`scratchpad/fullsuite.lock`).
- Swift 6, SwiftPM, GRDB, Swift Testing; one `@Suite(.scratch) struct <FileName>` per new test file. BrahmaCore stays Linux-portable: no AppKit, SwiftUI, Network.framework or NIO in BrahmaCore (NIO only in `BrahmaChannelNet`); SHA-256 and HMAC as BrahmaCore already computes digests (`Collab/GateProof.swift`, `Store+ArtifactDigest.swift`).
- New tables mapped in `ChangeTopics.map`; new public names appended to `Tests/BrahmaCoreTests/Fixtures/public-surface.txt`; `ModuleGraphTests.allowedEdges` gains exactly `BrahmaChannelNet → BrahmaCore` and `BrahmaService → BrahmaChannelNet`; `SafetyLintTests` gains **no** baseline entry; `try?`, `?? true/false` and empty `catch {}` are banned in `Sources/BrahmaCore/Channels/` and `Sources/BrahmaChannelNet/` (added to the `failOpen` zero scope).
- **Existing CLI commands unchanged.** Added only: `brahma accounts …` (CHAN-13a). Each has P-shaped help with `EXAMPLES:`, a `cli-tree.tsv` row, refuses inside an agent turn (the central default-deny guard plus a `refusedInsideAgentTurn` test per subcommand), and state-changing ones call `requireOwnerShell()`. `brahma accounts on`, `grant` (create/widen) and `connect` are **Mac-only**.
- **Agents never handle secrets.** No channel credential in argv, an environment, a file under the data home other than the vault, a prompt, a tool result, a transcript, a log line, the database or the service socket.
- **Tests never touch** the real Keychain (`keychainTrapArmed`), launchd or the network. Unit tests use `FakeChannelProvider`, `FakeGitHub`, `FakeLinear`, `FakeMailServer` (an in-memory IMAP/SMTP model behind `MailTransport`) and `MemoryChannelVault`. `BrahmaChannelNetTests` run the real NIO client against an in-process loopback IMAP/SMTP server and a loopback CONNECT proxy with a self-signed test CA (`.processTier`); live tests are `.liveTier` and never run by `scripts/test.sh`.
- **Exact commands.** Focused run: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer scripts/deadline.sh 900 -- swift test --filter '<Suite>'` for every suite the task names; output ends `Test run with N tests passed after …` with no failures; then `scripts/test.sh unit` (and `process` where the task says so). Every task ends with `swift build` green for all targets.
- **Fail closed.** Unavailable beats weaker; never a degraded send.
- Never `pkill`; never kill a process you did not start. Never use or default the workspaces root `~/Brahma`. Revert incidental `Package.resolved` changes except in CHAN-10a's commit.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

**Pinned values** (each a `static let` on the named type; CHAN-1 Step 0 may change one with a recorded reason):

| Constant | Value | Owner |
|---|---|---|
| Channel types | `email`, `github`, `linear` (read-only) | `ChannelType` |
| Risk classes | `read`, `draft`, `send`, `publish`, `modify`, `delete`, `money` (no reversibility attached; R30) | `RiskClass` |
| Action types (email) | `send` (send), `reply` (send; threads `In-Reply-To`/`References`; always EXTERNAL input), `send-marketing` (publish; irreversible-ask), `read` (read, engine-only) — all three sends irreversible; only `send-marketing` asks for that reason alone (R30) | `EmailActionTypes` |
| Action types (github) | `push-branch` (modify, reversible), `open-pr` (modify, reversible), `comment` (send, reversible), `merge-pr` (modify, irreversible), `read` (engine-only) — `GitHubActionType`, lifted | `GitHubActionType` |
| Action types (linear) | `read` only (engine-only) | `LinearActionTypes` |
| Request id | `CH-<n>` per company (display), `requestId` = UUIDv4 (idempotency key, `Message-ID`, `X-Brahma-Request`) | `ActionRequest` |
| Request states | `proposed → decided(auto|ask|refused) → approved | rejected → executing → sent | failed | failed-temporary | unknown | dry-run | cancelled | bounced`; `unknown → reconciled(sent|not-sent)` or `owner-marked` | `ActionRequestState` |
| Queue | ≤ 50 open requests per company; a 51st is refused "too many queued actions" | `ChannelQueue.maxOpen` |
| Payload caps | args JSON ≤ 64 KiB; email body ≤ 32 KiB; subject ≤ 200 chars; attachments ≤ 10 MiB total, ≤ 5 files | `ActionLimits` |
| DLP | shingle size 8 words; ≥ 1 hit asks; entropy threshold = `SecretScan`'s; known/stored values refuse | `OutboundDLP` |
| Rates | R19 | `ChannelRateDefaults` |
| Auto-grant expiry | 30 days; notices at 7 d and 1 d | `ChannelGrant.autoLifetime` |
| Inbound | poll 300 s awake (backoff ×2 to 1800 s); ≤ 100 new messages per poll; message ≤ 25 MiB (larger: headers only, truncated); per sender ≤ 20/day, per account ≤ 500/day stored whole | `MailPoll` |
| MIME parser | header block ≤ 64 KiB; ≤ 200 parts; nesting ≤ 8; one decoded text part ≤ 1 MiB; total decoded text ≤ 4 MiB | `MIMELimits` |
| Addr-spec (engine text) | ASCII, ≤ 254 bytes, local part ≤ 64, RFC 5321 `Mailbox` grammar, no comments, no quoted local part | `EngineAddrSpec` |
| Transport timeouts | connect 15 s; TLS 15 s; per command 60 s; SMTP `DATA` final reply 120 s | `MailTimeouts` |
| Unknown reconcile | read-back after 60 s, 5 min, 15 min, 30 min; then the owner card | `Reconcile.schedule` |
| Audit | SHA-256, canonical JSON (sorted keys, no whitespace, UTF-8 NFC), per-company chain, HMAC-SHA256 sealed tip | `ChannelChain` |
| Keychain | service `dev.brahma.channels`; accounts `<companyId>:<accountId>`, `<companyId>:pending:<id>`, `chain-key`, `<companyId>:chain-hwm` | `KeychainChannelVault` |
| Triage | `inboundTriageRole` default none; ≤ 12 reading triage turns per owner day | `InboundTriage` |
| Egress | `github`: `api.github.com:443`, `github.com:443`; `linear`: `api.linear.app:443`; iCloud `imap.mail.me.com:993`, `smtp.mail.me.com:587`; Fastmail `imap.fastmail.com:993`, `smtp.fastmail.com:465`; Gmail `imap.gmail.com:993`, `smtp.gmail.com:465`; `custom`: IMAP `host:993`, SMTP `host:465|587` | `ChannelEndpoints` |

## Review Focus

1. **An inbound email makes an outbound action happen without the owner** (the lethal trifecta), directly or laundered through a DM, a memory entry, a handbook page, a hand-off, an attachment's producing item or a fresh session. Expected: every hop carries taint; the request yields `ask` whatever the grant mode; the card names the source. → CHAN-4 `ChannelPolicyPropertyTests.noExternalInputEverAuto`, CHAN-12 `NoInboundToAutoOutboundTests`, `TaintLaunderingTests.*`, CHAN-15.
2. **A request executes twice, or not at all, across a crash or a switch.** Expected: `executing` at start → `unknown`, never re-sent; any failure after `DATA` began is reconciled before a retry; a switch thrown mid-dialogue aborts before the final byte. → CHAN-6c `ChannelExecutorTests.crashMidCallIsUnknownNeverResent`, CHAN-10c `EmailReconcileTests.*`, `offDuringSMTPDialogueAbortsBeforeDot`.
3. **A path around the log or the switch** — a `GitHubREST` mutation called without a request row, a token read while channels are off. Expected: no permit, no call; `tokenHandle` refuses. → CHAN-6b `TokenHandleRefusesWhenOff`, CHAN-11a `MutationNeedsPermit`.
4. **The audit chain is edited, truncated or recomputed** by something that can write the database. Expected: the sealed tip fails at engine start; an older database copied over a newer one fails the Keychain high-water check; the company's channels hold; urgent alert; an off switch still works with the Keychain unavailable. → CHAN-14 `ChannelChainTests.*`, `ChainSealTests.*`; CHAN-9 `offSucceedsWithKeychainUnavailable`.
5. **A credential leaks** into a URL, a logged header, an echo, an SMTP trace, a crash report, the service socket or a DLP finding. → CHAN-2 `ChannelVaultTests.secretNeverCrossesSocket`, CHAN-6b `ChannelKeyLeakTests.noCredentialAnywhereAfterSend`.
6. **Engine text carries attacker text**: a Subject, display name or filename rendered outside the untrusted block, or a provider's error text shown to an agent as engine text. → CHAN-12 `subjectAndDisplayNameAreUntrusted`, `taintSourceIsAddrSpecOnly`; CHAN-6c `providerTextIsExternal`.
7. **DLP is evaded** (zero-width, homoglyphs, base64, splitting across fields, an image attachment). → CHAN-5 `OutboundDLPTests.*Evasion*`, `imageAttachmentAlwaysAsks`.
8. **The kernel edit widens the shared CONNECT path.** Expected: `init(allow:)` still refuses 465/587/993; `init(gatewayHost:)` unchanged; the mail proxy dials exactly the pair's port; the mail proxy's port is unreachable from every turn backend. → CHAN-6a tests, CHAN-15 canary probe.

---

## File Structure

```
Package.swift                                                + swift-nio, swift-nio-ssl (exact pins); + target BrahmaChannelNet (→ BrahmaCore, NIOCore, NIOPosix, NIOSSL); + test target BrahmaChannelNetTests
Sources/BrahmaSafety/Sandbox/EgressProxy.swift               KERNEL (CHAN-6a): + ChannelEndpoint, init(channelEndpoints:)
Sources/BrahmaModel/Channels/{ChannelType,RiskClass,ActionTypeSpec,ChannelAccount,ChannelGrant,GrantLimits,ActionRequest,ChannelActionRow,ChannelChainTip,InboundMail,OptOut,KnownRecipient,ReservedSender}.swift
Sources/BrahmaModel/Ask.swift                                + AskKind.channel (reserved)
Sources/BrahmaCore/Store/Migrations+Channels.swift           registerPlanCHAN: "vCHAN-channels", "vCHAN-audit-triggers", "vCHAN-dlp-index"
Sources/BrahmaCore/Store/{Store+Channels,Store+ChannelGrants,Store+ChannelRequests,Store+ChannelAudit,Store+Inbound}.swift
Sources/BrahmaCore/Channels/Vault/{ChannelVault,ChannelCredentials,PendingSweep}.swift
Sources/BrahmaCore/Channels/Connect/{ConnectFlow,ConnectProbe,ProviderPresets,ConnectCard}.swift
Sources/BrahmaCore/Channels/Policy/{ChannelPolicy,PolicyContext,TypeRules,MoneyRules,ChannelRateLimiter}.swift
Sources/BrahmaCore/Channels/DLP/{OutboundDLP,Shingles,PayloadRender}.swift
Sources/BrahmaCore/Channels/Transport/{ChannelEgress,ChannelHTTP,MailTransport,CommitGuard}.swift
Sources/BrahmaCore/Channels/Executor/{ChannelExecutor,ChannelAdapter,ChannelPermit,Reconciler,DryRunRender,ChannelSwitch,ChannelAuditSink}.swift
Sources/BrahmaCore/Channels/Email/{EmailAdapter,EmailActionTypes,MessageBuilder,MIMEParser,IMAPResponseParser,DSNParser,EngineAddrSpec,MailPoll,Guardrails,EmailConnectProbe}.swift
Sources/BrahmaCore/Channels/GitHub/{GitHubREST,ChecksSynthesis,GitHubConnectProbe,GitHubAdapter,ChannelPRGate,ChannelGrantCheckers}.swift
Sources/BrahmaCore/Channels/Linear/{LinearREST,LinearConnectProbe}.swift
Sources/BrahmaCore/Channels/Tools/ChannelTools.swift         request_action, list_channels_available, action_status, read_channel #external
Sources/BrahmaCore/Channels/Inbound/{InboundQuarantine,ExternalChannel,ImpersonationFlags,ReservedSenders}.swift
Sources/BrahmaCore/Channels/Audit/{ChannelChain,ChainSeal,ChannelLogExport}.swift
Sources/BrahmaCore/Channels/Cards/{ChannelCard,OutboxCard,SpendCard}.swift
Sources/BrahmaCore/Orchestrator+Channels.swift              channelTick, channelPollTick, stop observer, restore hook, start-up seal check
Sources/BrahmaCore/Engine/TaskRegistry.swift                 + slots channelTasks, channelPollTasks (R8)
Sources/BrahmaCore/PR/TokenHandle.swift                      + withHeader, withSASL (scoped; lint-restricted callers)
Sources/BrahmaCore/Measure/{UsageMetrics,Soak}.swift         channel refusals, DLP hits, duplicate outside actions become applicable
Sources/BrahmaChannelNet/{NIOMailTransport,ProxyConnectHandler,IMAPClient,SMTPClient,LineFramer}.swift
Sources/BrahmaKeychain/KeychainChannelVault.swift
Sources/BrahmaService/EngineService.swift                    EngineServiceDeps.mailTransport (NIOMailTransport in production)
Sources/brahma/AccountsCommands.swift                        brahma accounts …
Sources/BrahmaAppModel/Channels/{ChannelsModel,ConnectSheetModel,ChannelCardModel}.swift
Sources/BrahmaApp/Views/Channels/{ApprovedChannelsPanel,ConnectSheet,ChannelCard,ChannelLogView,ChannelsOffControl}.swift
Tests/BrahmaCoreTests/Channels/…                             one file per suite named in the tasks; Fakes/{FakeMailServer,FakeChannelProvider,MemoryChannelVault,FakeConnectProbe}.swift
Tests/BrahmaChannelNetTests/…                                loopback IMAP/SMTP server, loopback CONNECT proxy, test CA
docs/channels/approved-channels.md, docs/runtimes/pr-mode.md (updated)
```

CHAN-1 Step 0 replaces any path above that the merged tree puts elsewhere (for example the app's Inbox card views, which POL-12…14 may have moved).

---

## Task list at a glance

Sizes are implementer-days (S ≤ 0.5, M ≈ 1, L ≈ 2–3). "Sec" = Fable-high (or Opus-high) independent review.

| ID | Gets (plain English) | Size | Deps | Sec | Outline |
|---|---|---|---|---|---|
| CHAN-0 | This plan (rev 2). | M | DOG-1 (revisit) | — | 0 |
| CHAN-1 | Model and tables (incl. the DLP shingle index and the sealed chain tip), `AskKind.channel`, drift inventory. | M | CHAN-0, SVC-10, POL-1, TOOLS-1, LEAK-3, `StoredValueCheck` on `main` | — | 1 |
| CHAN-2 | Connect flow core: channel vault (owner-side writes, pending ids, sweep), presets, probe protocol, connect card; accounts start paused, dry-run, no grant. | L | CHAN-1 | yes | 2 |
| CHAN-3 | Grants (+ O-F3 money caps in model and policy). | M | CHAN-1 | — | 3 |
| CHAN-5 | Outbound DLP: the general stored-value rule (G-F5), shingles, recipients, attachments by ref, non-extractable attachments ask. | M | CHAN-1 | yes | 5 |
| CHAN-4 | `ChannelPolicy.decide`, type rules, money rules, rate limiter, attachment-producer taint, the property test. | M | CHAN-3, CHAN-5 | yes | 4 |
| CHAN-6a | **Kernel:** `EgressProxy(channelEndpoints:)` + lint. Lands on `main` alone right after its review (kernel-merge ruling). | M | CHAN-1 | yes (kernel) | 6 |
| CHAN-6b | HTTPS path (`ChannelHTTP`, `ChannelEgress`), `TokenHandle` scoped exits and refusals, `CommitGuard`, key-leak scan. | M | CHAN-6a, CHAN-2 | yes | 6 |
| CHAN-6c | `ChannelExecutor`: permits, exactly-once, `unknown`, reconciliation, dry-run, tick slots, provider text EXTERNAL. | L | CHAN-4, CHAN-6b, SVC-3 | yes | 6 |
| CHAN-7 | Agent tools (`request_action` taint-safe with its own rule), work notices, taint-laundering tests. | M | CHAN-6c | — | 7 |
| CHAN-8 | Inbox cards `channel`/`outbox`/`spend`; exact payload; allow-similar rules. | M | CHAN-5, CHAN-6c | — | 8 |
| CHAN-9 | Kill switches (store-level), STOP/resume, restore semantics. | M | CHAN-6c | yes | 9 |
| CHAN-14 | Audit verify, sealed tip, exports, Replay, all owner events. | M | CHAN-6c | yes | 14 |
| CHAN-10a | `BrahmaChannelNet`: NIO transport through the proxy, STARTTLS rules, IMAP/SMTP clients. | L | CHAN-6b | yes | 10 |
| CHAN-10b | Parsers and builder: MIME, IMAP responses, DSN, addr-spec, message builder (fuzzed). | L | CHAN-1 | yes | 10 |
| CHAN-10c | Email adapter, send rules (all-or-nothing RCPT, witness, `X-Brahma-Request`), poll into `inboundMail` rows, reconcile, bounces, guardrails, connect probe. | L | CHAN-10a, CHAN-10b, CHAN-6c, CHAN-2 | yes | 10 |
| CHAN-11a | `GitHubREST` (permits, self-logging mutations), synthesized checks, GitHub connect probe, agent `comment` adapter. | L | CHAN-6c, CHAN-2 | yes | 11 |
| CHAN-11b | PR-mode seams (`ChannelPRGate` keyed on `PRActionDigest`, grant checkers, credentials) and read-only Linear. | L | CHAN-11a | yes | 11 |
| CHAN-12 | Inbound quarantine: `#external` (member-less, pull-only), engine-text rules, flags, reserved senders, end-to-end property tests. | L | CHAN-10c, CHAN-11b, CHAN-7 | yes | 12 |
| CHAN-13a | `brahma accounts …` CLI, `measure` rows. | M | CHAN-9, CHAN-10c, CHAN-11b, CHAN-14 | — | 13 |
| CHAN-13b | App: APPROVED CHANNELS panel, connect sheet, CHANNELS OFF control, Insights CHANNEL LOG. | M | CHAN-13a, CHAN-8 | — | 13 |
| CHAN-15 | Red team. | L | all above | (is the review) | 15 |
| CHAN-16 | Docs, owner live legs, final review, full suite, merge. | M | CHAN-15, OWN-19 | yes | — |

**Total: about 31–40 implementer-days** (9 L, 13 M besides CHAN-0), about 40 reviewed tasks with fix rounds. The consolidated plan's row says ~16–20 and the reviewer of rev 1 estimated 30–38; this plan takes the honest range. The growth is the mail transport (R11), the production GitHub/Linear clients with synthesized checks (R6) and PR-mode seams (R7), and the review's structural guards (permits, commit guards, sealed tip, pull-only inbound). §12 records it.

**Order inside the lane:** CHAN-1 → {CHAN-2, CHAN-3, CHAN-5, CHAN-6a (kernel, alone), CHAN-10b} → CHAN-4 → CHAN-6b → CHAN-6c → {CHAN-7, CHAN-8, CHAN-9, CHAN-14, CHAN-10a} → {CHAN-10c, CHAN-11a} → CHAN-11b → CHAN-12 → CHAN-13a → CHAN-13b → CHAN-15 → CHAN-16. One implementer at a time on the lane; reviews overlap the next task; CHAN-10b (pure parsers) may run as a second implementer when CONT is not using lane B, **but never during a kernel window**: any lane's kernel commit, from its first edit until it is on `main`.

---

### CHAN-1: Model and tables; `AskKind.channel`; the drift inventory

**Gets:** every value CHAN needs, persisted, mapped and migrated; nothing behaves differently yet.

**Files:**
- Create: `.superpowers/sdd/planCHAN/inventory.md`; `Sources/BrahmaModel/Channels/*.swift` (File Structure list); `Sources/BrahmaCore/Store/Migrations+Channels.swift`; `Sources/BrahmaCore/Store/{Store+Channels,Store+ChannelGrants,Store+ChannelRequests,Store+ChannelAudit,Store+Inbound}.swift` (signatures + minimal bodies used by the tests; later tasks fill behaviour); `Tests/BrahmaCoreTests/Channels/{ChannelModelTests,ChannelMigrationTests,StoreChannelsTests,ReversibilityVocabularyTests}.swift`.
- Modify: `Sources/BrahmaModel/Ask.swift` (+ `AskKind.channel`, in `reserved`, title "Approved channel"); `Sources/BrahmaCore/Store/Migrations.swift` (one line: `registerPlanCHAN(&m)` after the last registration); `Sources/BrahmaCore/Store/ChangeTopics.swift`; `Tests/BrahmaCoreTests/EngineGateTests.swift` (migration-order literal, ~:483); `Tests/BrahmaCoreTests/Fixtures/schema/golden.txt`; `Tests/BrahmaCoreTests/Fixtures/public-surface.txt`.

**Interfaces (produces):**
- `ChannelType` (a `RawRepresentable` struct like `AskKind`, so CHAN2 adds types without an enum change); `RiskClass` (closed enum, no reversibility); `ActionTypeSpec { name, riskClass, reversible, agentRequestable, schemaVersion, schemaHash }`.
- Migration `"vCHAN-channels"` (literal SQL per `StoreTests.swift:149`):
  - `channelAccount(id PK "A-<n>", companyId, type, handle, provider, endpoints JSON, verified JSON, state /* pending|paused|active|expired|revoked */, dryRun BOOL DEFAULT 1, readEnabled BOOL DEFAULT 0, connectAskId, connectedAt, lastProbeAt, lastError, expiresAt NULL, pendingSince NULL, UNIQUE(companyId, type, handle))`.
  - `channelGrant(id PK, companyId, number /* G-n, shared sequence */, accountId, actionTypes JSON, scope, scopeRef, duration, mode, dryRunOnly JSON, limits JSON, askId, approvedBy, createdAt, expiresAt NULL, revokedAt NULL, revokedBy NULL, useCount, lastUsedAt)`.
  - `actionRequest(id PK /* requestId UUID */, companyId, number /* CH-n */, accountId, actionType, argsJSON, argsHash, schemaHash, prDigest NULL, itemId NULL, agentId NULL, sessionTurnId NULL, purpose, origin /* agent|engine-pr */, taintState, taintSources JSON, state, decision JSON, askId NULL, grantId NULL, attempt INT, dataBegan BOOL DEFAULT 0, notBefore NULL, providerRef NULL, outcomeText NULL, createdAt, updatedAt)`; indexes `(companyId, state)`, **unique `(companyId, prDigest)` where `prDigest` is not null and `state` is non-terminal** (R7 (b); terminal = `sent`, `failed`, `cancelled`, `bounced`, `rejected`, `refused`, `dry-run`, `reconciled`, `owner-marked`) and `(companyId, origin, state)` (R7 (d)); `companySettings.inboundTriageRole NULL` (N5).
  - `channelAction(companyId, seq INT, at, requestId NULL, event, accountId NULL, actionType NULL, riskClass NULL, agentId NULL, sessionTurnId NULL, taintState NULL, taintReason NULL, itemId NULL, payloadHash NULL, payloadRedacted NULL, grantId NULL, decidedBy NULL, outcome NULL, providerRef NULL, costCents NULL, latencyMs NULL, prevHash, hash, PK(companyId, seq))`; `channelChainTip(companyId PK, seq, hash, mac)`.
  - `inboundMail(id PK, companyId, accountId, uidValidity, uid, messageId, brahmaRequest NULL, fromAddrSpec NULL /* validated */, fromRaw /* untrusted */, replyTo /* untrusted */, subject /* untrusted */, receivedAt, sizeBytes, flags JSON, attachments JSON /* untrusted name, type, size, sha256 */, chatMessageId NULL, truncated BOOL, overCap BOOL, UNIQUE(accountId, uidValidity, uid))`; `mailCursor(accountId PK, uidValidity, lastUid, lastPollAt, backoffUntil)`.
  - `optOut(companyId, address, at, source, verified BOOL, revokedAt NULL, PK(companyId, address))`; `knownRecipient(companyId, accountId, address, firstApprovedAskId, firstSentAt, lastSentAt, sentCount, threadsAwaitingReply INT, PK(companyId, accountId, address))`; `reservedSender(companyId, pattern, kind /* legal|press|regulator|other */, addedAt, PK(companyId, pattern))`.
  - `ownerPrefs.channelsOff BOOL NOT NULL DEFAULT 0`, `channelsOffSince`, `channelsOffBy`.
- Migration `"vCHAN-audit-triggers"`: `BEFORE UPDATE`/`BEFORE DELETE` on `channelAction` → `RAISE(ABORT, 'channelAction is append-only')`; retention and purge paths exclude every channel table (only company deletion removes them, R31).
- Migration `"vCHAN-dlp-index"`: `dlpShingle(companyId, hash INTEGER, sourceRef, PK(companyId, hash, sourceRef))` + `dlpCursor(companyId, source, cursor)` (CHAN-5 fills them).
- `ChangeTopics`: `channelAccount`, `channelGrant`, `reservedSender` → settings; `actionRequest`, `channelAction` → inbox and activity; `inboundMail` → messages (POL-1's topic names, re-checked in Step 0).

- [ ] **Step 0: Inventory.** On the `main` this lane starts from, record in `.superpowers/sdd/planCHAN/inventory.md`: (a) every "Builds on" name, as named or renamed; (b) `TaskRegistry.Slot`'s literal and lists, and the tick position for the two new slots (proposed: `channelTick` right after `pushTick` — "1c" — and `channelPollTick` after it, both guarded by `stopped`, `held`, `taintUnknown`); (c) the last migration name, the order literal and the schema golden; (d) TOOLS-1's tool-registration point (today `CompanyTools.allSpecs()`/`dispatchTool`), `CompanyToolNames` and the role tool lists; (e) the app's Inbox card switch (`InboxRowCard`, `InboxCardChoice.choose`), top bar (`TopBar.swift` `stopButton`), Company settings panel stack (`CompanySettingsView`, `SettingsSection`); (f) where company settings live (for `inboundTriageRole`, R23; a CHAN setting, not a pack field); (g) DOG-1's findings that touch channels (§13). **Stop rule:** if TOOLS-1, LEAK-3 or `StoredValueCheck` is not on `main`, stop and report.
- [ ] **Step 1: Write the failing tests:** `ChannelModelTests.channelTypeRoundTrips`, `actionRequestStatesAreClosed`, `readIsNeverAgentRequestable`; `ReversibilityVocabularyTests.tablePinned` (R30); `ChannelMigrationTests.tablesExistWithLiteralSQL`, `channelActionIsAppendOnly`, `channelTablesNeverPurged`, `prDigestUniqueOverNonTerminalOnly`, `orderLiteralUpdated`, `schemaGoldenMatches`; `StoreChannelsTests.grantNumbersShareTheGSequence`, `accountUniquePerCompanyTypeHandle`, `askKindChannelIsReserved`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS with `scripts/test.sh unit`.
- [ ] **Step 5: Commit:** `feat(channels): model, tables, append-only action log and sealed-tip table (CHAN-1)`.

---

### CHAN-2: Connect flow core, the channel vault, presets and the probe protocol (security)

**Gets:** the engine side of connecting an account: the owner's process stores the secret under a pending id, the engine probes it without sending anything, a `channel` card shows exactly what was verified; on approval the account exists **paused, in dry-run, with no grant**. (The CLI command lands in CHAN-13a, the app sheet in CHAN-13b, the real probes in CHAN-10c/11a/11b; this task ships the flow, `FakeConnectProbe` and an internal test driver.)

**Files:**
- Create: `Sources/BrahmaCore/Channels/Vault/{ChannelVault,ChannelCredentials,PendingSweep}.swift`; `Sources/BrahmaKeychain/KeychainChannelVault.swift`; `Sources/BrahmaCore/Channels/Connect/{ConnectFlow,ConnectProbe,ProviderPresets,ConnectCard}.swift`; tests `Tests/BrahmaCoreTests/Channels/{ChannelVaultTests,ProviderPresetsTests,ConnectFlowTests,ConnectCardTests,PendingSweepTests}.swift`, `Tests/BrahmaCoreTests/Channels/Fakes/{MemoryChannelVault,FakeConnectProbe}.swift`.
- Modify: `Sources/BrahmaCore/Safety/Secrets.swift` and `Store+Secrets.swift` (`reloadRedactorIfNeeded` includes every channel value, both normalized forms, as `<companyId>:channel:<accountId>`); the engine-client wire (`Sources/BrahmaEngineClient/Wire/…`): a `ConnectAccount { companyId, type, handle, provider, endpoints, pendingId }` request — **no secret field** (a wire test pins it).

**Interfaces (produces):**
- `public protocol ChannelVault: Sendable { set(companyId:accountId:value:); value(companyId:accountId:) -> String?; delete(companyId:accountId:); nonInteractive() -> any ChannelVault }` + `KeychainChannelVault` (service `dev.brahma.channels`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, delete-then-add), `MemoryChannelVault`, `FileChannelVault` (dev/demo homes only).
- `ChannelSecretInput.normalize(type:provider:raw:) -> (stored: String, alsoRedact: [String])` — app passwords: strip ASCII spaces, keep the original grouped form for redaction; tokens: trim only.
- `ChannelCredentials.tokenHandle(account:store:vault:) throws -> TokenHandle` — refuses unless `ownerPrefs.channelsOff == false`, `engineStop` absent and the account `active` (`ChannelCredentialError.switchedOff|stopped|paused|expired`).
- `ProviderPresets.resolve(address:) -> Result<MailPreset, ConnectRefusal>` (R1; no MX lookup); `custom` endpoints validated: IMAP role `host:993` only, SMTP role `host:465|587` only, host a valid public host name (no IP literal, no `localhost`, no `.local`).
- `protocol ConnectProbe: Sendable { func probe(_ draft: AccountDraft, secret: TokenHandle) async -> ProbeReport }` (`verified`, `missing`, `warnings`, `refusal`); probes never send (no `MAIL FROM`; no POST/PUT/PATCH/DELETE).
- `ConnectFlow.start(_ req: ConnectAccount, owner:) throws -> Ask` — reads the secret from the vault by `pendingId`, probes, files `AskKind.channel` (category `connectors`, risk high, requester `system`) whose details are `ConnectCard` lines (account, provider, endpoints, verified facts, missing permissions, warnings: "no expiry reported", "use a dedicated company address", "this account is also connected to <co>", the OAuth hint on a failed Gmail/custom login). Approve → the pending Keychain item is renamed to the account id (write new, delete pending), `channelAccount` `paused`, `dryRun = 1`, no grant; `readEnabled` per the card's "receive mail" choice (creating the read grant, R25); the GitHub login seeds `TrustList.seed`. Reject/expiry → pending item deleted. Audit events `connect-requested`, `account-approved`/`account-rejected`.
- `PendingSweep.run(store:vault:now:)` at engine start and daily: deletes `<companyId>:pending:*` items older than 24 h or without a pending row; it enumerates only that prefix and never touches `chain-key`, `<companyId>:chain-hwm` or an account item.

- [ ] **Step 1: Write the failing tests:** `ChannelVaultTests.valueJoinsRedactor` (activity line, notice, tool output), `bothNormalizedFormsRedacted`, `secretNeverCrossesSocket` (the wire type has no secret field; an encoded `ConnectAccount` never contains the value), `fileVaultRefusedForDefaultHome`, `keychainNeverTouchedInTests`, `tokenHandleRefusesWhenOff`, `tokenHandleRefusesWhenStopped`, `tokenHandleRefusesWhenPaused`; `ProviderPresetsTests.icloudLoginsAreLocalPartForIMAPFullForSMTP`, `microsoftConsumerDomainsRefusedWithOAuthText`, `customRolesBound` (IMAP 465 refused, SMTP 993 refused), `customRefusesIPLiteralsAndLocalhost`; `ConnectFlowTests.newAccountStartsPausedDryRunNoGrant`, `probeNeverSends`, `rejectDeletesPendingItem`, `secondCompanyWarnsAndNamesIt`, `githubLoginSeedsTrustList`, `classicTokenRefused`, `linearAdminKeyRefused`, `failedLoginShowsOAuthHint`; `ConnectCardTests.showsMissingPermissionsAndExpiryWarning`, `noSecretInCard`; `PendingSweepTests.orphanPendingItemsDeleted`, `neverTouchesChainKeyHighWaterOrAccounts`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS with the unit tier.
- [ ] **Step 5: Commit:** `feat(channels): connect flow, owner-side vault writes and probe protocol; new accounts start paused in dry-run (CHAN-2)`.

---

### CHAN-3: Grants (+ O-F3 money caps)

**Gets:** the owner says exactly what an account may do, for whom, how often, to whom and with what content; nothing is allowed by default and every widening is the owner's decision.

**Files:**
- Create: `Sources/BrahmaCore/Store/Store+ChannelGrants.swift` (fill), `Sources/BrahmaCore/Channels/Policy/MoneyRules.swift` (caps model and the pure predicate; CHAN-4 calls it); tests `Tests/BrahmaCoreTests/Channels/{ChannelGrantTests,GrantLimitsTests,MoneyCapsModelTests}.swift`.
- Modify: `Store+Asks.swift` / `Store+AskLifecycle.swift` (`applyAskEffects`/`reverseAskEffects` for `channel` asks: connect, grant create/widen, dry-run→live, cap change).

**Interfaces (produces):**
- `GrantLimits { perHour: [String: Int], perDay: [String: Int], money: MoneyCaps?, recipients: [String] /* addr or @domain */, targets: [String] /* branch prefixes */, content: ContentPolicy { maxChars, requiredFooter, bannedClaims, attachmentTypes }, audienceThreshold: Int?, hardRefuse: Set<LimitKind> }`; `MoneyCaps { currency, perTransaction, perDay, perMonth, payees, firstPaymentAsks = true }` (cents, `Int64`).
- Store: `proposeChannelGrant(companyId:accountId:draft:by:) -> Ask` (owner shell, app, or a card's allow-similar; agents cannot request channel grants — they ask for a connection with `request_human_task`, spec §8.4.3), `approveChannelGrant(askId:owner:)`, `narrowChannelGrant(number:patch:owner:)` (immediate), `revokeChannelGrant(companyId:number:by:)` (immediate; cancels queued requests that relied on it), `activeChannelGrants(accountId:agent:roles:itemId:at:)`, `expireAutoGrants(now:)`, `consumeChannelGrant(id:requestId:)`. Every change appends an audit event (R20).
- Defaults on create: `mode = ask-each`, `dryRunOnly = all types`, scope `company`, duration `untilRevoked`, rates R19, `requiredFooter = disclosure` for email.

- [ ] **Step 1: Write the failing tests:** `ChannelGrantTests.creatingIsReservedOwnerOnly`, `wideningIsReservedNarrowingImmediate`, `revokeImmediateAndCancelsQueued`, `defaultsAreAskEachAndDryRun`, `autoGrantExpiresAfter30Days`, `scopeMatching`, `sprintDurationEndsWithSprint`, `revokeRefusesASandboxGrantNumberWithPointer`, `everyChangeIsAudited`; `GrantLimitsTests.allowlistDomainAndAddress`, `bannedClaimsFromHandbook`; `MoneyCapsModelTests.capChangeIsOwnerOnly`, `capRemovalIsMacOnly`, `centsNeverFloat`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): grants with limits, allowlists, content policy, expiry and money caps (CHAN-3)`.

---

### CHAN-5: Outbound DLP — no stored value leaves through any channel (G-F5) (security)

**Gets:** before any payload is decided, Brahma checks it for secrets, stored values and private text; secrets and stored values are refused, likely private data goes to the owner with the matching sources, and attachments DLP cannot read always ask. PR titles and bodies are covered (the precondition for PR-1).

**Files:**
- Create: `Sources/BrahmaCore/Channels/DLP/{OutboundDLP,Shingles,PayloadRender}.swift`; tests `Tests/BrahmaCoreTests/Channels/{OutboundDLPTests,ShinglesTests,PayloadRenderTests}.swift`.
- Reads: `SecretScan.textFindings(_:knownValues:)`, `StoredValueCheck`, `HelperOp.extractText`.

**Interfaces (produces):**
- `PayloadRender.text(of request: ActionRequest, spec:) -> RenderedPayload` — the exact text the provider will receive: email headers carrying user text (**recipient addresses included**) + body + footer; PR title/body, comment body, the push's commit messages; attachment text via `HelperOp.extractText` (sandboxed, cached by hash) with `extractable: full | partial | none`. The same renderer feeds the card (CHAN-8) and dry-run (CHAN-6c).
- `public struct DLPFinding { kind: knownValue | storedValue | privateOverlap(sourceRefs) | credentialPattern | entropy | attachmentPath | attachmentNotReadable; excerptHash; location }` — never the matched text.
- `OutboundDLP.check(_:companyId:store:) -> [DLPFinding]` — normalization: NFKC, strip `Cf` characters and variation selectors, collapse whitespace, decode base64/base64url/quoted-printable/percent runs ≥ 16 characters and scan decoded text too; shingles over lowercased words against the `dlpShingle` index.
- `Shingles.indexer` — fills `dlpShingle` from private sources (flagged and non-company-scope resources, `[restricted]` handbook sections, owner DMs, memory scoped `mine` or `item`), incrementally from `dlpCursor` (the cursors `MemoryIngest` uses); stores hashes only.
- Mapping (applied in CHAN-4): `knownValue`, `storedValue`, `attachmentPath` → refuse; `attachmentNotReadable` (partial or none) → ask, always; the rest → ask with findings.

- [ ] **Step 1: Write the failing tests:** `OutboundDLPTests.knownSecretRefuses`, `channelCredentialRefuses`, `storedValueRefuses`, `prTitleAndBodyChecked`, `commitMessageChecked`, `recipientAddressChecked`, `restrictedHandbookOverlapAsksWithRef`, `ownerDMOverlapAsks`, `credentialPatternAsks`, `findingNeverCarriesText`, `attachmentByPathRefused`, `attachmentTextExtractedInHelper`, `imageAttachmentAlwaysAsks`, `pdfWithImagesAlwaysAsks`; evasion: `zeroWidthEvasion`, `homoglyphNFKCEvasion`, `base64Evasion`, `quotedPrintableEvasion`, `splitAcrossSubjectAndBody`, `splitAcrossTwoRequestsIsTwoAsks` (documented residual); `ShinglesTests.eightWordWindow`, `indexIsIncrementalAndHashOnly`; `PayloadRenderTests.cardDLPAndDryRunUseOneRenderer`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): outbound DLP — no stored value leaves through any channel (CHAN-5, G-F5)`.

---

### CHAN-4: `ChannelPolicy.decide` (security)

**Gets:** one total, pure decision function every outside action passes through — the spec's order, the owner's taint rule (including attachments' producers), money rules, rate limits — and a property test that no outside input ever yields `auto`.

**Files:**
- Create: `Sources/BrahmaCore/Channels/Policy/{ChannelPolicy,PolicyContext,TypeRules,ChannelRateLimiter}.swift`; tests `Tests/BrahmaCoreTests/Channels/{ChannelPolicyTests,ChannelPolicyPropertyTests,MoneyRulesTests,RateLimiterTests,TypeRulesTests}.swift`.
- Modify: `Sources/BrahmaCore/PR/PRActionGate.swift` (doc line only: `GitHubRules` are CHAN's `github` type rules).

**Interfaces (produces):**
- `public enum ChannelDecision: Equatable, Sendable { case auto(grantId: String); case ask(reasons: [AskReason]); case refuse(rule: RefusalRule) }` — closed enums with engine text. `AskReason`: `firstUseAccount`, `firstUseType`, `tainted(sources)`, `irreversible`, `newRecipient`, `overAudience`, `outsideAllowlist`, `overRate`, `overCap`, `dlp(findings)`, `attachmentNotReadable`, `askEach`, `typeRule(text)`, `money(text)`. `RefusalRule`: `channelsOff`, `stopped`, `paused`, `noGrant`, `schemaInvalid`, `schemaDrift`, `optedOut`, `hardLimit`, `dlpKnownValue`, `storedValue`, `attachmentPath`, `accountExpired`, `queueFull`, `reservedSender`, `notAgentRequestable`.
- `PolicyContext { switches, account, grants, request, spec, taint: TaintFacts, history, dlp, typeAsks, typeRefusals, now }`; **`TaintFacts { sessionTainted, itemTainted, externalInput, attachmentProducers: [(ref, itemTainted, sessionTainted)], sources }`** — for every attachment ref, the producing item's `taintedOrigin`/`ItemOrigin.carriesTaint` and the producing session's taint (`turn.taintedAt` of the turn that wrote the artifact or edition) count as the request's own (B2). **An edition's producers** are the items, and the sessions that wrote them, whose landed changes make up the tree of the edition's `inputs` at its commit. CONT records them at build time as `editionProducer` rows (CONT-9). Every row counts, and an `unknown` producer counts as tainted. Built by `PolicyContext.build(store:request:dlp:now:)` in one read transaction.
- `ChannelPolicy.decide(_:)`, in order: (1) refuse — off/stopped/paused/expired/no grant/schema invalid/drift/opted out/known-value or stored-value DLP/attachment path/hard limit/reserved sender/not agent-requestable/type refusals; **dry-run-only types are not refused: they execute as dry-run** (a recorded deviation from spec §8.4.5 rule 1, §12); (2) ask — first use of account or type; (3) ask — any taint in `TaintFacts` or any EXTERNAL input (every `reply` counts as EXTERNAL input, R17) — **always, whatever the grant mode**; (4) ask — `!spec.reversible && spec.irreversibleAsks` (R30: `send-marketing`, `merge-pr`; email `send`/`reply` are not on the list), a new recipient (any address not in `knownRecipient` for this account), over audience, `money` unless `MoneyRules.allowsAuto`; (5) ask — outside allowlist, over rate, over cap (refuse when marked hard); (6) ask — DLP findings, `attachmentNotReadable`; (7) ask — `ask-each`; (8) `auto`. All applicable ask reasons are collected for the card.
- `TypeRules`: `email` (opted-out refuses; follow-up cap: 3rd asks never, refuses; `send-marketing` without the unsubscribe line refuses; reply to a reserved sender refuses), `github` (lifts `GitHubRules.*`; pushes only to `brahma/*`), `linear` (anything but engine `read` refuses).
- `ChannelRateLimiter` counts `sent`, `unknown` and `dry-run` outcome rows (refused does not) over sliding windows in owner time; provider backoffs per account.

- [ ] **Step 1: Write the failing tests:** `ChannelPolicyTests` — one per rule and boundary, plus `orderIsSpecOrder`, `collectsAllAskReasons`, `noGrantRefuses`, `dryRunOnlyExecutesAsDryRun`, `firstUseAsksEvenUnderAutoGrant`, `mergePRAlwaysAsks`, `replyIsNeverAuto`, `sendToKnownRecipientAutoUnderAutoGrantWhenClean` (N6), `sendToNewRecipientAsksUnderAutoGrant`, `marketingSendAlwaysAsks`, `taintedSendToKnownRecipientAsks`, `attachmentFromTaintedItemAsks`, `attachmentFromTaintedSessionAsks`; `ChannelPolicyPropertyTests.noExternalInputEverAuto` (generator over every action type of every channel type plus synthetic `money` specs, every grant mode, random limits, **random attachment producers and extractability**: any taint anywhere, EXTERNAL input, or a non-readable attachment ⇒ never `auto`), `noAutoWithoutGrant`, `refuseDominatesAsk`; `MoneyRulesTests.firstPaymentAsks`, `overPeriodCapAsks`, `hardCapRefuses`, `taintedNeverAuto`; `RateLimiterTests.slidingWindowsOwnerTime`, `refusedDoesNotCount`; `TypeRulesTests.githubRulesLiftedUnchanged` (X8's `RulesGate` scenarios give the same classes), `optedOutRefuses`, `followUpCap`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement (pure; no store writes in `decide`). **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): ChannelPolicy in the spec's order; tainted input never auto (CHAN-4)`.

---

### CHAN-6a: Kernel — `EgressProxy(channelEndpoints:)` (security, kernel)

**Gets:** the engine's proxy can carry mail to exactly the owner's pinned mail hosts and ports, without widening anything else.

**Files:** Modify `Sources/BrahmaSafety/Sandbox/EgressProxy.swift` (+ `public struct ChannelEndpoint: Hashable, Sendable { host: String; port: UInt16 }`, `public convenience init(channelEndpoints: [ChannelEndpoint]) throws`, `EgressProxyError.invalidChannelEndpoint`, `allowedChannelPorts: Set<UInt16> = [465, 587, 993]`; the CONNECT check compares the requested `(host, port)` to the list for this constructor only; the dialled port is the pair's port). Create `Tests/BrahmaSafetyTests/EgressProxyChannelTests.swift`, `Tests/BrahmaCoreTests/ChannelEgressLintTests.swift`.

- [ ] **Step 1: Write the failing tests:** `EgressProxyChannelTests.onlyListedPairs`, `portsOutsideSetRefused` (443, 25, 2525), `wildcardIPLiteralAndLocalhostRefused`, `privateAddressRefused`, `resolvedOnce`, `dialledPortEqualsPairPort`, **`allowInitStillRefuses465_587_993`**, **`gatewayInitUnchanged`** (its 443-only and one-host behaviour, byte-for-byte the existing tests), `samePortDifferentHostRefused`; `ChannelEgressLintTests.channelConstructorOnlyInChannelEgress` + planted positive control.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS (`scripts/test.sh unit`).
- [ ] **Step 5: Commit:** `feat(safety): EgressProxy(channelEndpoints:) — exact host:port pairs for mail (CHAN-6a, kernel)`. Fable-high review. It then **lands on `main` alone, right after that review**, ahead of the lane's squash, and only when no other lane's kernel commit is in flight. Every lane, CONT included, rebases onto it.

---

### CHAN-6b: HTTPS path, `TokenHandle` exits, `CommitGuard` (security)

**Gets:** the engine's own provider calls go only through the proxy to pinned hosts, credentials leave memory only inside two lint-restricted closures, and every adapter can re-check the switches at the last moment.

**Files:**
- Create: `Sources/BrahmaCore/Channels/Transport/{ChannelEgress,ChannelHTTP,MailTransport,CommitGuard}.swift`; tests `Tests/BrahmaCoreTests/Channels/{ChannelHTTPTests,ChannelEgressTests,CommitGuardTests,ChannelKeyLeakTests,TokenHandleExitLintTests}.swift`, `Fakes/FakeChannelProvider.swift`.
- Modify: `Sources/BrahmaCore/PR/TokenHandle.swift` (+ `withHeader<T>(_ body: (String) throws -> T)` producing `Bearer <token>`; + `withSASL<T>(user:_ body: ([UInt8]) throws -> T)` producing `\0user\0password`).

**Interfaces (produces):**
- `ChannelEgress.proxy(for account:) throws -> EgressProxy` — HTTPS accounts: `EgressProxyPool.proxy(for: pinnedHosts)` (shared; never stopped by a pause); mail accounts: one `EgressProxy(channelEndpoints:)` per account, counted against `descriptorBudget`, stopped on pause/removal.
- `ChannelHTTP` — ephemeral `URLSession` via the account's proxy; no cookies, no cache; redirects refused; `Link: rel="next"` only to the same pinned host; bodies capped (8 MiB); the request written only after `commitGuard()` passes (a `URLSession` task is created and resumed only then); errors built from status codes, with provider text kept as EXTERNAL `ProviderText` (R24), never from the request.
- `public protocol MailTransport: Sendable` — `imap(_:auth:proxyPort:_ body:)`, `smtpSend(_:auth:proxyPort:envelope:data:commitGuard:) async throws -> SMTPResult` (`.accepted(ProviderText)`, `.rejectedBeforeData(code, ProviderText)`, `.failedAfterDataBegan(ProviderText?)`, `.aborted`), `UnavailableMailTransport` (default until CHAN-10a).
- `CommitGuard` — `@Sendable () -> Result<Void, RefusalRule>` built by the executor from `ChannelSwitch.open(store:companyId:accountId:)` (one DB read).
- `TokenHandleExitLintTests`: `withHeader` only in `Channels/Transport/ChannelHTTP.swift`; `withSASL` only in `Channels/Email/EmailAdapter.swift`; `withPipe` only where PR mode uses it today.

- [ ] **Step 1: Write the failing tests:** `ChannelHTTPTests.redirectRefused`, `nextLinkToOtherHostRefused`, `bodyCapped`, `errorsCarryNoRequestBytes`, `providerTextIsExternal`, `noWriteWhenGuardFails`; `ChannelEgressTests.pauseNeverStopsPooledProxy`, `mailProxyPerAccountCountsBudget`; `CommitGuardTests.reflectsSwitchWrittenAfterDecision`; `ChannelKeyLeakTests.noCredentialAnywhereAfterSend` (DB, logs, run dir, activity, notices, cards, crash-report preview after a fake send and a fake failure); `TokenHandleExitLintTests.onlyScopedExits` (+ planted control).
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): HTTPS path through the proxy, scoped credential exits, commit guard (CHAN-6b)`.

---

### CHAN-6c: `ChannelExecutor` (security)

**Gets:** approved and auto requests run once from the engine, each mutating call carrying a permit minted from its own request row, with `unknown` recorded and reconciled by read-back, and dry-run that renders the exact request and calls nobody.

**Files:**
- Create: `Sources/BrahmaCore/Channels/Executor/{ChannelExecutor,ChannelAdapter,ChannelPermit,Reconciler,DryRunRender,ChannelSwitch,ChannelAuditSink}.swift`; `Sources/BrahmaCore/Orchestrator+Channels.swift`; tests `Tests/BrahmaCoreTests/Channels/{ChannelExecutorTests,ChannelPermitTests,ReconcilerTests,DryRunTests,ExecutorSlotsTests}.swift`.
- Modify: `Sources/BrahmaCore/Engine/TaskRegistry.swift` (+ `channelTasks`, `channelPollTasks` with R8's list membership; descriptions "channel <co>", "channel poll <account>"); `Sources/BrahmaCore/Orchestrator.swift` (two lines in `schedule` at Step 0 (b)'s position; `stopObservers` gains the executor); `Sources/BrahmaCore/Measure/Soak.swift:221-227` (`noDuplicateOutsideActions` counts requests with two `sent` outcome rows).

**Interfaces (produces):**
- `ChannelPermit` — opaque, non-`Codable`, created only by `Store.mintPermit(requestId:) throws -> ChannelPermit` from a row in `executing` (account id, args hash and attempt bound in); consumed once; any mutating adapter or `GitHubREST` call requires one.
- `protocol ChannelAdapter: Sendable { type; specs(); validate(_:type:); execute(_:args:account:credentials:permit:commitGuard:) async -> ExecutionResult; reconcile(_:account:credentials:) async -> ReconcileResult; dryRun(_:args:account:) -> DryRunRecord; poll(account:credentials:cursor:) async -> PollResult }`.
- `ChannelExecutor` (actor; `EmergencyStopObserver`): per tick and company, takes `approved`/`auto` requests **with `origin = agent` only** (R7 (d); `engine-pr` rows belong to `PRLandingMachine`) in `createdAt` order; for each, **one write transaction** re-reads switches/account/grant/schema hash/args hash, sets `executing` (attempt += 1), appends the `executing` chain row and mints the permit; then off the actor loads credentials (`tokenHandle`, which refuses if switched off) and calls the adapter with the permit and the `commitGuard`; records the outcome with a chain row. On engine start every `executing` request becomes `unknown` (never re-sent). Starts nothing new while `setServiceHold` holds (R8 drain rule). `Reconciler` runs `reconcile` on `unknown` at `Reconcile.schedule`, then files "may have been sent — check and mark" (`Store.markChannelOutcome(requestId:sent:owner:)`, audited). Outcome and provider texts stored as EXTERNAL (R24); work notices render them in the untrusted block.
- `ChannelSwitch.open(store:companyId:accountId:) -> Result<Void, RefusalRule>` — `ownerPrefs.channelsOff`, `engineStop`, `channelAccount.state`.
- `ChannelAuditSink.record(_:)` → `Store.appendChannelAction` (computes `prevHash`/`hash` in the write transaction; CHAN-14 adds the seal).
- `DryRunRender` — the exact provider request (method, URL, headers with `Authorization: <withheld>`, body; for mail the full RFC 5322 message and envelope), recorded as `dry-run`; never opens a socket or starts a proxy.

- [ ] **Step 1: Write the failing tests:** `ChannelExecutorTests.exactlyOncePerRequestId`, `crashMidCallIsUnknownNeverResent`, `switchCheckedAfterExecutingRecorded`, `grantRevokedBeforeExecutionRefuses`, `schemaDriftRefuses`, `failedTemporaryRetriesThreeTimesWithBackoff`, `approvalBindsExactPayload`, `stopObserverCancelsInFlight`, `networkNeverOnTheActor`, `perCompanyIsolation`, `noNewSendDuringServiceHold`, `providerTextIsExternalInNotice`, `executorNeverTakesEnginePRRows`; `ChannelPermitTests.onlyFromExecutingRow`, `consumedOnce`, `boundToArgsHash`; `ReconcilerTests.unknownReconciledSent`, `unknownNotFoundFilesOwnerCard`, `neverRetriesBlind`; `DryRunTests.rendersExactRequestWithheldAuth`, `noSocketOpened`; `ExecutorSlotsTests.slotListMembership` (R8 pinned).
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS with unit and process tiers.
- [ ] **Step 5: Commit:** `feat(channels): exactly-once executor with permits, reconciliation and dry-run (CHAN-6c)`.

---

### CHAN-7: Agent tools

**Gets:** agents can ask for an outside action and see its status, and nothing more; results come back as work notices; taint cannot be laundered on the way.

**Files:**
- Create: `Sources/BrahmaCore/Channels/Tools/ChannelTools.swift`; tests `Tests/BrahmaCoreTests/Channels/{ChannelToolsTests,ChannelToolsTaintTests,TaintLaunderingTests}.swift`.
- Modify: TOOLS-1's registration point (today `CompanyTools.allSpecs()` and the `dispatchTool` chain, `Sources/BrahmaCore/MCP/CompanyTools.swift`); `Sources/BrahmaCore/Org/IndustryPack.swift` (`CompanyToolNames.work` + the three tools); role tool lists (`Org/SoftwarePack.swift`, `Org/RoleCards.swift`, `Turns/Prompts.swift`) as the pack requires; `Sources/BrahmaCore/Safety/Taint.swift` — **`request_action`, `list_channels_available` and `action_status` go in `taintSafeTools`**, with the note "`request_action`'s handler enforces its own rule: a tainted call queues and the policy asks (spec §9.3.2); it is never refused under taint"; `Tests/BrahmaCoreTests/Fixtures/turn-shapes/*.json` (regenerated).

**Interfaces (produces):**
- `request_action { account, type, args, item?, purpose ≤ 500 }` → `queued CH-<n>` | a refusal line (unknown account, not agent-requestable, schema invalid, queue full, CHANNELS OFF). Creates `actionRequest` (origin `agent`, `sessionTurnId`, `TaintFacts` read **at filing**), runs DLP and `ChannelPolicy.decide` in the engine, files the card (CHAN-8), appends `requested` + `decided` rows.
- `list_channels_available {}`, `action_status { request }` as R12. Work notices for `sent`, `failed`, `rejected` (owner's reason), `unknown`, `dry-run`, `bounced`; provider text in the untrusted block.

- [ ] **Step 1: Write the failing tests:** `ChannelToolsTests.requestIsQueuedNeverSynchronous`, `readNotAgentRequestable`, `schemaInvalidRefusedAtTool`, `queueFullRefused`, `statusOnlyOwnRequests`, `listShowsNoLimitsOrHistory`, `resultArrivesAsWorkNotice`, `toolsClassified`, `turnShapesRegenerated`; `ChannelToolsTaintTests.taintedCallQueuesAndAsks`, `externalRefInArgsIsExternalInput`, `taintReadAtFilingNotAtExecution`; `TaintLaunderingTests` — inbound text relayed through **a DM**, **a memory entry**, **a handbook page**, **a hand-off**, **an artifact used as an attachment**, and **a fresh session of the same agent after reading** → `request_action` asks every time.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): request_action, list_channels_available and action_status (CHAN-7)`.

---

### CHAN-8: Inbox cards — `channel`, `outbox`, `spend`

**Gets:** the owner sees exactly what would be sent, to whom, from which account, why it is asking (taint sources, first use, DLP findings with source refs, unreadable attachments), the grant and what is left; Approve runs exactly that payload once.

**Files:**
- Create: `Sources/BrahmaCore/Channels/Cards/{ChannelCard,OutboxCard,SpendCard}.swift`; `Sources/BrahmaAppModel/Channels/ChannelCardModel.swift`; `Sources/BrahmaApp/Views/Channels/ChannelCard.swift`; tests `Tests/BrahmaCoreTests/Channels/{ChannelCardTextTests,OutboxApprovalTests}.swift`, `Tests/BrahmaAppModelTests/Channels/ChannelCardModelTests.swift`.
- Modify: `Sources/BrahmaAppModel/Inbox/LiveCards.swift` (`InboxCardChoice.choose`), `Sources/BrahmaApp/Views/InboxView.swift` (`InboxRowCard`), `Sources/brahma/InboxCommands.swift` (same lines through the CLI text gate), `Store+Asks.swift` `applyAskEffects` (approve → `approved` bound to `argsHash`; reject → `rejected` + notice; both audited).

**Interfaces (produces):**
- Card lines: account; action type, risk class, reversibility; **the rendered payload verbatim** from `PayloadRender` through Plan G's display gates (outside text in the card's untrusted section); item, agent, taint state and **sources** (incl. attachment producers); DLP findings by kind and ref; unreadable attachments ("Brahma cannot read this image; review it yourself"); grant (G-n) and remaining rate/cap; dry-run state.
- Approve binds the args hash (edit = a new request). **"Approve and allow similar"** (R28): absent on any request with taint; on a clean one it files a separate `channel` ask with an address-only widening in `ask-each`.

- [ ] **Step 1: Write the failing tests:** `ChannelCardTextTests.showsExactPayloadAndTaintSource`, `attachmentProducerTaintShown`, `dlpFindingsShowRefsNotText`, `unreadableAttachmentShown`, `dryRunStateShown`, `remainingCapsShown`; `OutboxApprovalTests.approveRunsExactlyThatPayloadOnce`, `rejectNotifiesAgentWithReason`, `allowSimilarAbsentWhenTainted`, `allowSimilarIsAddressOnlyAskEach`, `agentApproverOnlyRecommends`, `expiryCancelsRequest`; `ChannelCardModelTests.inboxChoosesChannelCard`, `screenInventoryRowAdded`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement with P's components. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): channel, outbox and spend cards with the exact payload (CHAN-8)`.

---

### CHAN-9: Kill switches and restore (security)

**Gets:** CHANNELS OFF stops every outside action in every company instantly — a store-level write that works with the engine wedged; per-account pause; STOP turns channels off (even when already stopped) and `resume` does not turn them back on; a restored backup comes back paused with in-flight requests made safe.

**Files:**
- Create: tests `Tests/BrahmaCoreTests/Channels/{KillSwitchTests,ChannelRestoreTests}.swift`.
- Modify: `Sources/BrahmaCore/Safety/EmergencyStop.swift` (`Store.emergencyStop` sets `channelsOff` in the same transaction, **also on the early return when a stop row already exists**; `resumeAfterStop` leaves it); `Sources/BrahmaCore/Outcomes/OwnerSettingChange.swift` (+ `channelsOff`, `channelsOn`, `channelPaused`, `channelResumed` — a recorded spec addition to a closed enum); the restore path (`Orchestrator+Restore.swift` and the store's restore marker handling) per R22; `Store+Channels.swift` (`setChannelsOff`, `pauseAccount`, `resumeAccount`, all audited).

**Interfaces (produces):** `Store.setChannelsOff(_:by:)` (off from any owner surface; on only from the Mac owner shell or app; writes the flag and an **unsealed** switch row in one transaction and never reads the Keychain — R20, N3); `Store.pauseAccount(_:by:)` (refuses new requests, cancels `proposed`/`decided`/`approved` with notices, stops polls and the account's mail proxy); restore per R22.

- [ ] **Step 1: Write the failing tests:** `KillSwitchTests.offIsInstantWithEngineWedged`, `offSucceedsWithKeychainUnavailable` (vault throws on every call; off and pause still commit), `engineSealsOwnerSwitchRowsAtNextAppend`, `offBetweenDecideAndCallRefuses`, `stopSetsChannelsOff`, `stopAlreadyStoppedStillSetsChannelsOff`, `resumeDoesNotReenable`, `onIsMacOnly`, `pauseCancelsQueuedAndStopsPolling`, `prMachineChecksSwitch` (a landing machine wired with `ChannelSwitch` holds), `settingChangesRecordedAndAudited`; `ChannelRestoreTests.accountsComeBackPaused`, `nonTerminalCancelled`, `executingBecomesUnknown`, `optOutRollbackWarnedOnCard`, `pollRereadsFromRestoredCursorWithoutDuplicates`, `chainResealedWithRestoreEvent`, `restoreResetsHighWaterMark`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): CHANNELS OFF, per-account pause, STOP and restore semantics (CHAN-9)`.

(The top-bar control and banner are CHAN-13b.)

---

### CHAN-14: Audit — sealed chain, verify, exports, Replay (security)

**Gets:** proof after the fact: every channel event and every owner decision about channels in an append-only, hash-chained log whose tip is sealed with an engine-only key, verified at every engine start.

**Files:**
- Create: `Sources/BrahmaCore/Channels/Audit/{ChannelChain,ChainSeal,ChannelLogExport}.swift`; tests `Tests/BrahmaCoreTests/Channels/Audit/{ChannelChainTests,ChainSealTests,ChannelLogExportTests,ChannelReplayTests,AuditCoverageTests}.swift`.
- Modify: `Store+ChannelAudit.swift` (seal on append, sealing any unsealed switch rows first); `Orchestrator+Channels.swift` (verify at start; mismatch → urgent engine alert + that company's channels held); company export (`channel-log.jsonl` + tip + MAC); backup manifest (each company's tip and MAC); Replay (`ReplayCommand.swift`, the app's Replay).

**Interfaces (produces):** `ChannelChain.hash(row:prev:)`; `ChainSeal.mac(companyId:seq:hash:key:)` with the `chain-key` from `ChannelVault` (created at first connect; missing key with existing rows = alert, not silent re-creation); `ChannelChain.verify(store:companyId:key:highWater:) -> VerifyReport { ok, rows, firstBreak, sealOK, unsealedSwitchTail, belowHighWater, tipMatchesBackup }` (an unsealed tail is accepted only when made of owner-surface switch events, R20); `ChainHighWater.write(companyId:seq:vault:)` at engine stop, backup and every 15 min, `ChainHighWater.read`; start requires tip `seq` ≥ the mark; `ChainSeal.reseal(companyId:owner:)` behind `brahma accounts log <co> --reseal` (verifies the hash chain without the key, new `chain-key`, `rekey` event naming the old tip, new seal, mark reset; refuses on a broken hash chain); export verifiable offline (`brahma accounts log --verify --file`; the seal check needs the Mac's key and says so when absent).

- [ ] **Step 1: Write the failing tests:** `ChannelChainTests.genesisPerCompany`, `editBreaksAtThatRow`, `truncatedTailCaughtBySeal`, `recomputedChainCaughtBySeal` (an attacker rewrites rows and recomputes hashes without the key), `concurrentAppendsSerialize`, `canonicalJSONStable`; `ChainSealTests.verifiedAtStartHoldsChannelsOnMismatch`, `missingKeyWithRowsAlerts`, `unsealedSwitchTailAccepted`, `unsealedNonSwitchRowIsABreak`, `olderDatabaseBelowHighWaterHolds` (rollback), `highWaterWrittenAtStopBackupAndPeriodically`, `resealLogsRekeyAndRefusesBrokenChain`; `AuditCoverageTests.everyOwnerEventLogged` (approve, reject, mark, connect, account approve/remove, grant create/widen/narrow/revoke, dry-run→live, pause/resume, off/on, restore, rekey); `ChannelLogExportTests.redactedOnly`, `offlineVerify`; `ChannelReplayTests.eventsOnTimeline`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): sealed hash-chained channel log — verify, export, Replay (CHAN-14)`.

---

### CHAN-10a: `BrahmaChannelNet` — mail transport (security)

**Gets:** a small, strict IMAP/SMTP client that can only reach the owner's mail hosts through the engine's proxy, only over verified TLS, and never authenticates in the clear.

**Files:**
- Modify `Package.swift`: + `swift-nio` and `swift-nio-ssl` (exact pins and licences in the commit), + target `BrahmaChannelNet`, + test target `BrahmaChannelNetTests`; `BrahmaService` depends on it; `ModuleGraphTests.allowedEdges` + `Fixtures/module-graph.json`; `Package.resolved`.
- Create: `Sources/BrahmaChannelNet/{NIOMailTransport,ProxyConnectHandler,IMAPClient,SMTPClient,LineFramer}.swift`; tests `Tests/BrahmaChannelNetTests/{LoopbackMailServer,LoopbackConnectProxy,IMAPClientTests,SMTPClientTests,ProxyTunnelTests,TLSTests,IMAPReadOnlyLintTests}.swift` + test CA fixtures.
- Modify: `Sources/BrahmaService/EngineService.swift` (`EngineServiceDeps.mailTransport = NIOMailTransport()`).

**Interfaces (produces):** `NIOMailTransport: MailTransport` — takes only a proxy port (it cannot dial a host directly); `CONNECT host:port` must answer `200`; implicit TLS (993/465) or `EHLO` → `STARTTLS` required → TLS → **discard every byte buffered before the handshake** → `EHLO` again; SNI and verification from the same `ChannelEndpoint`; TLS ≥ 1.2; `LineFramer` caps lines at 8 KiB and literals at `MIMELimits`; per-command timeouts. `IMAPClient`: `CAPABILITY`, `LOGIN`/`AUTHENTICATE PLAIN`, `EXAMINE` (never `SELECT`), `UID SEARCH`, `UID FETCH (UID RFC822.SIZE BODY.PEEK[HEADER] BODY.PEEK[])`, `SEARCH HEADER`, `LIST … RETURN (SPECIAL-USE)`, `NOOP`, `LOGOUT` — no `STORE`, `EXPUNGE`, `COPY`, `MOVE`, `APPEND`, `DELETE` (lint). `SMTPClient`: `EHLO`, `STARTTLS`, `AUTH PLAIN`/`LOGIN`, `MAIL FROM`, `RCPT TO` (all-or-nothing, R18), `DATA` with dot-stuffing and **the `commitGuard` called immediately before the final `.\r\n`** (fails → `RSET`, `QUIT`, `.aborted`), `QUIT`.

- [ ] **Step 1: Write the failing tests** (`.processTier`, loopback only): `IMAPClientTests.examineNeverSelect`, `literalSizeCapped`, `loginDisabledUsesAuthenticatePlain`, `uidSearchFiltersToGreaterThanLast`; `SMTPClientTests.starttlsRequiredOn587`, `authNeverBeforeTLS`, `bufferedPlaintextDiscardedAfterSTARTTLS` (a server that pipelines a fake reply before TLS), `rcptAllOrNothing` (one `550` → `RSET`, no `DATA`), `rcpt251IsSuccess`, `witnessRcptFailureAbortsSend`, `offDuringSMTPDialogueAbortsBeforeDot`, `dotStuffing`, `failureAfterDataBeganIsReported`, `fourxxBeforeDataIsRejectedBeforeData`, `authNeverLogged`; `ProxyTunnelTests.onlyThroughProxyPort`, `non200Refused`; `TLSTests.badHostnameRefused`, `sniMatchesEndpoint`, `selfSignedRefusedWithoutTestCA`, `tls11Refused`; `IMAPReadOnlyLintTests.noMutatingCommands`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS with unit and process tiers; `Package.resolved` committed here only.
- [ ] **Step 5: Commit:** `feat(channels): BrahmaChannelNet — IMAP/SMTP over TLS through the channel proxy (CHAN-10a)`.

---

### CHAN-10b: Mail parsers and message builder (security)

**Gets:** hostile mail is parsed safely and bounded, and every message Brahma sends is built from validated parts with no way to inject headers.

**Files:** Create `Sources/BrahmaCore/Channels/Email/{MIMEParser,IMAPResponseParser,DSNParser,EngineAddrSpec,MessageBuilder,EmailActionTypes}.swift`; tests `Tests/BrahmaCoreTests/Channels/Email/{MIMEParserTests,MIMEParserFuzzTests,IMAPResponseParserTests,DSNParserTests,EngineAddrSpecTests,MessageBuilderTests}.swift`.

**Interfaces (produces):**
- `MIMEParser.parse(_ bytes:) -> ParsedMail` within `MIMELimits` (multipart, nesting, QP, base64, charsets, header folding; HTML → text by dropping tags; oversize → truncated); every field it returns that came from the message is `Untrusted` except what `EngineAddrSpec` validates.
- `EngineAddrSpec.validate(_:) -> String?` (R23 pinned rule).
- `DSNParser.match(_:) -> (requestId, status)?` (RFC 3464 `message/delivery-status` + the original's `X-Brahma-Request`).
- `EmailActionTypes` — `send`, `reply` (`inReplyTo` must be an `inboundMail` id of this account), `send-marketing`; argument schemas `{ to ≤ 10, cc?, subject ≤ 200, body ≤ 32 KiB, attachments? ≤ 5 refs }`.
- `MessageBuilder.build(request:account:company:) -> (envelope, data)` — `From` = the account (never an arg); `Message-ID` and `X-Brahma-Request` from the UUID; `Date`; plain text QP; disclosure footer; `List-Unsubscribe` for marketing; attachments by vault hash (re-hashed at build); CR/LF in any arg refused at validation; witness `Bcc` only in the envelope.

- [ ] **Step 1: Write the failing tests:** `MIMEParserTests.*` (multipart, nested, QP, base64, charset, malformed boundaries, folding, oversize), `MIMEParserFuzzTests.randomInputsNeverCrashOrExceedLimits` (10k seeded cases, time-boxed); `IMAPResponseParserTests.*` (literals, tagged/untagged, `NO`/`BAD` text kept untrusted); `DSNParserTests.matchesOriginalRequest`, `ignoresForeignDSN`; `EngineAddrSpecTests.rejectsUnicodeQuotedCommentsAndOverlong`; `MessageBuilderTests.fromIsAlwaysTheAccount`, `headerInjectionRefused`, `messageIdIsUUIDOnly`, `brahmaRequestHeaderPresent`, `disclosureAlwaysPresent`, `marketingHasUnsubscribe`, `witnessBccOnlyInEnvelope`, `attachmentRehashedAtBuild`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): bounded MIME/IMAP/DSN parsers and the message builder (CHAN-10b)`.

---

### CHAN-10c: The `email` adapter — send, poll, reconcile (security)

**Gets:** a company sends plain-text mail from its connected address with disclosure, opt-outs and follow-up caps honoured, receives mail into `inboundMail` rows, and a failure after `DATA` began is reconciled before any retry — never sent twice blind. (Posting to `#external` waits for CHAN-12's taint core.)

**Files:** Create `Sources/BrahmaCore/Channels/Email/{EmailAdapter,MailPoll,Guardrails,EmailConnectProbe}.swift`; tests `Tests/BrahmaCoreTests/Channels/Email/{EmailAdapterTests,EmailReconcileTests,BounceTests,GuardrailsTests,MailPollTests,EmailConnectProbeTests}.swift`, `Tests/BrahmaCoreTests/Channels/Fakes/FakeMailServer.swift`, `Tests/BrahmaCoreTests/Channels/Email/LiveEmailTests.swift` (`.liveTier`).

**Interfaces (produces):**
- `EmailAdapter: ChannelAdapter` — execute per R18 (permit required; `dataBegan` recorded on the request before the transport sends `DATA`; `.rejectedBeforeData` 4xx → `failed-temporary`, 5xx → `failed`; `.failedAfterDataBegan` → `unknown`; `.aborted` → `cancelled`); `reconcile` searches `X-Brahma-Request` then `Message-ID` in INBOX and `\Sent`/`\All`.
- `MailPoll` (`channelPollTasks`): `EXAMINE INBOX`; `UIDVALIDITY` change → re-baseline (dedupe by `Message-ID`/`X-Brahma-Request`); `UID SEARCH UID <last+1>:*` filtered to `uid > last`; fetch ≤ 100; inbound caps (R19); each message → `inboundMail` row (untrusted fields as such; flags computed); witness suppression only per R18; DSNs → `bounced` + owner notice; auth failure → pause + `reconnect-email` human task (R29).
- `Guardrails`: opt-out detection with the DMARC rule (R16); follow-up counting; reserved-sender match against the owner's list (R23).
- `EmailConnectProbe: ConnectProbe` — PRE-12's sequence (IMAP `CAPABILITY`/`LOGIN`/`EXAMINE`/`LOGOUT`, SMTP `EHLO`/`STARTTLS`/`AUTH`/`QUIT`, no `MAIL FROM`), recording `AUTH` mechanisms; failure text EXTERNAL and redacted.

- [ ] **Step 1: Write the failing tests:** `EmailAdapterTests.sendThroughFakeServer`, `dryRunRendersFullMessage`, `optedOutRefused`, `thirdFollowUpRefused`, `permitRequired`; `EmailReconcileTests.failureAfterDataReconcilesBeforeRetry`, `witnessInInboxReconcilesSent`, `rewrittenMessageIdFoundByBrahmaHeader`, `sentFolderReconciles`, `notFoundFilesOwnerCard`, `preDataFourxxRetriesDirectly`; `BounceTests.dsnMarksBouncedAndNotifies`; `MailPollTests.uidValidityChangeRebaselines`, `uidSearchStarReturnsLastIsFiltered`, `witnessSuppressedOnlyWhenRequestExists`, `forgedBrahmaHeaderIngestedAndFlagged`, `examineLeavesSeenUnset`, `inboundCapsApplied`, `backoffOnErrors`, `authFailurePausesAccountAndFilesReconnectTask`, `noExternalChannelPostYet`; `GuardrailsTests.optOutAppliedOnlyOnDMARCPass`, `unverifiedOptOutNotifiesOwner`, `optOutOwnerReversible`, `followUpCount`; `EmailConnectProbeTests.noMailFrom`, `recordsAuthMechanisms`. Live (owner): `LiveChannels/emailDryRunThenLive` (§9 OWN-19a).
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS with unit and process tiers.
- [ ] **Step 5: Commit:** `feat(channels): email send, poll and reconcile — witness, X-Brahma-Request, bounces, opt-outs (CHAN-10c)`.

---

### CHAN-11a: `GitHubREST`, synthesized checks, connect probe, agent comments (security)

**Gets:** a production GitHub client fixed to one repository, whose mutating calls cannot run without a request row and always log themselves; required checks without the Checks API; a connect probe that reads what the token can do and when it expires.

**Files:** Create `Sources/BrahmaCore/Channels/GitHub/{GitHubREST,ChecksSynthesis,GitHubConnectProbe,GitHubAdapter}.swift`; tests `Tests/BrahmaCoreTests/Channels/GitHub/{GitHubRESTTests,MutationNeedsPermitTests,ChecksSynthesisTests,GitHubConnectProbeTests,GitHubAdapterTests,GitHubAdminSurfaceLintTests}.swift`, fixtures `Tests/BrahmaCoreTests/Fixtures/github/` (public-doc shapes, refreshed from OWN-19b), `Tests/BrahmaCoreTests/Channels/GitHub/LiveGitHubChannelTests.swift` (`.liveTier`).

**Interfaces (produces):**
- `GitHubREST: GitHubAPI` — from `LiveGitHubREST`'s shape: base `https://api.github.com`, `X-GitHub-Api-Version` pinned (PRE-12 shows `2026-03-10`; Step 0 re-checks), `Accept: application/vnd.github+json`, auth only via `withHeader` inside `ChannelHTTP`. **Every path is built from the account's `owner/repo`** (a differing `GitHubRepoRef` refuses). Reads implement PR mode's contracts (Ruling 47's every-page-or-`complete=false`; `timeline` all or throw; `rejected` vs unknown). **Mutating methods** (`openPR`, `mergePR`, `comment`) are reached only through `GitHubREST.mutating(permit:)` — an extension that requires a `ChannelPermit` and appends the outcome chain row itself; the plain `GitHubAPI` conformance's mutating requirements forward to it and refuse when no permit is in the task-local context (`ChannelPermit.$current`). Rate-limit headers feed `ChannelRateLimiter`. No admin surface (R5 lint). GitHub error text is `ProviderText` (EXTERNAL, R24).
- `ChecksSynthesis.checkRuns(repo:sha:)` and `requiredContexts(repo:branch:)` per R6 (job → check run; status context → check run with `error`→`failure`, `pending`→in progress; latest per name; `unobservable` returned for the card and `why`).
- `GitHubConnectProbe: ConnectProbe` — R3/R4.
- `GitHubAdapter: ChannelAdapter` — agent-requested `comment` only (on an issue or PR of the account's repository; body ≤ 64 KiB; marker `<!-- brahma:<requestId> -->`; reconcile by marker and `viewerLogin`); an agent's `push-branch`/`open-pr`/`merge-pr` → `notAgentRequestable` ("landing actions are the engine's; finish the item and it lands").

- [ ] **Step 1: Write the failing tests:** `GitHubRESTTests.repoComesFromAccountOnly`, `pagingStaysOnPinnedHost`, `issuesContractIncompleteFlag`, `timelineAllOrThrow`, `rejectedVsUnknown`, `rateLimitHeadersPauseAccount`, `apiVersionPinned`, `errorTextIsExternal`; `MutationNeedsPermitTests.openMergeCommentRefuseWithoutPermit`, `mutationAppendsItsOwnAuditRow`, `permitForOtherRequestRefused`; `ChecksSynthesisTests.actionsJobsBecomeCheckRuns`, `statusesBecomeCheckRuns`, `errorStatusIsFailing`, `unobservableRequiredContextReported`, `latestWinsPerName`; `GitHubConnectProbeTests.expiryHeaderRecorded`, `missingPermissionFromAcceptedHeader`, `noExpiryIsWarning`, `classicPrefixRefused`, `loginSeedsTrust`; `GitHubAdapterTests.agentCannotPushOrOpenOrMerge`, `commentCarriesMarkerAndReconciles`; `GitHubAdminSurfaceLintTests.noAdminPaths` (+ planted control). Live (owner): `LiveGitHubChannel/probeAndChecks` (§9 OWN-19b).
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): GitHubREST with permit-only mutations, synthesized checks and the connect probe (CHAN-11a)`.

---

### CHAN-11b: PR-mode seams and read-only Linear (security)

**Gets:** every seam PR mode waits on, so PR-1 is wiring, not building; Linear import gets its production client.

**Files:** Create `Sources/BrahmaCore/Channels/GitHub/{ChannelPRGate,ChannelGrantCheckers}.swift`, `Sources/BrahmaCore/Channels/Linear/{LinearREST,LinearConnectProbe}.swift`; tests `Tests/BrahmaCoreTests/Channels/GitHub/{ChannelPRGateTests,ChannelGrantCheckersTests,PRCredentialsTests}.swift`, `Tests/BrahmaCoreTests/Channels/Linear/LinearRESTTests.swift`. Modify (docs only): `Sources/BrahmaCore/PR/GitHubAPI.swift` (the production conformer is `GitHubREST`); `docs/runtimes/pr-mode.md` text change lands with PR-1.

**Interfaces (produces):**
- `ChannelPRGate: PRActionGate` — maps a `PRActionRequest` to **one `actionRequest` upserted by `PRActionDigest`** (origin `engine-pr`; the three decide sites converge on one row; a re-decision updates `decision` and appends a `decided` chain row, never a second request), runs DLP over the PR title/body/commit messages (G-F5) and `ChannelPolicy.decide`; returns `.auto`/`.ask`/`.refuse`; PR mode's `filePRActionCard` stays the card path, now with DLP findings and the grant line; `GitHubRulesFloor` still wraps it. When the machine executes, it moves the row to `executing` through `Store.beginPRAction(digest:)`, which selects `origin = engine-pr` rows only (R7 (d)), requires state `approved` or `decided(auto)`, re-reads the switches in the same transaction, and mints the permit for `GitHubREST.mutating` and `ChannelCredentials.pushToken(permit:)`.
- **Digest state rules (N2)**, applied by `ChannelPRGate` on every re-decision of a digest: the partial unique index covers non-terminal rows only (CHAN-1); **`approved`** → only the refuse checks re-run (switches, account, grant, schema, DLP known/stored values, `GitHubRulesFloor`); a refusal moves it to `cancelled` with a notice, anything else leaves the approval alone; **`decided(ask)` with the card open** → the decision may only tighten (new ask reasons are added to the card; a refusal cancels the card and the row; nothing loosens it to `auto`); **`rejected`** → the digest stays refused (the gate returns `.refuse` without a new row or card); **`cancelled`** (or any other terminal state but `sent`/`rejected`) → a fresh row may be created; **`sent`** → left to the machine's own reconciliation (no new row); **a new digest for the same item and action type** (the branch or PR body changed) → the superseded non-terminal row is `cancelled` ("superseded by CH-<m>"), freeing its queue slot.
- `ChannelLandingGrants: LandingGrantChecking`, `ChannelIssueReadGrants: IssueReadGrantChecking`, `ChannelLinearCheck: LinearChannelChecking` — from `channelAccount`/`channelGrant` (`tokenEngineOnly` always true).
- `ChannelCredentials.pushToken(permit:)` / `githubReadToken(companyId:)` / `linearKey(companyId:)` → `TokenHandle` for `GitPush`/`RemoteMain`/`LinearImport` (replacing `PushBranchStage.vaultToken` and `LinearImport.apiKey` in PR-1); all refuse when switched off (R10).
- `LinearREST: LinearAPI` — `https://api.linear.app/graphql`, read-only (a lint refuses `mutation`); `LinearConnectProbe` wraps `LinearKeyCheck.readBack`.
- Git transport egress for PR-1: the `github` account's endpoints include `github.com:443`; PR-1 routes `GitPush`/`GitFetch` through `EgressProxy(allow: ["github.com"])` via `https_proxy` in the push step's environment (the follow-up `GitPush.swift:127-129` names).

- [ ] **Step 1: Write the failing tests:** `ChannelPRGateTests.oneRequestPerDigestAcrossDecideSites`, `rulesFloorStillApplies`, `firstPushAsks`, `taintedPushAsks`, `prBodyStoredValueRefuses`, `noGrantRefuses`, `channelsOffRefuses`, `executeMintsPermitFromDigestRow`, `approvedRedecisionRerunsRefuseChecksOnly`, `approvedThenRefusedIsCancelled`, `openCardOnlyTightens`, `rejectedDigestStaysRefused`, `cancelledDigestAllowsFreshRow`, `sentDigestLeftToMachineReconcile`, `newDigestCancelsSupersededRow`, `beginPRActionRequiresApprovedOrAuto`, `beginPRActionRereadsSwitches`, `beginPRActionTakesEnginePRRowsOnly`; `ChannelGrantCheckersTests.landingStatusFromGrants`, `issueReadNeedsReadGrant`, `linearConnectedFromAccount`; `PRCredentialsTests.pushTokenNeedsPermit`, `refusesWhenOff`; `LinearRESTTests.noMutation`, `keyOnlyViaScopedExit`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS (and PR mode's existing suites stay green unchanged).
- [ ] **Step 5: Commit:** `feat(channels): PR-mode seams keyed on PRActionDigest, and read-only Linear (CHAN-11b)`.

---

### CHAN-12: Inbound quarantine (security)

**Gets:** everything that comes in is data, never instructions: inbound mail appears in a member-less `#external` channel that never wakes anyone; reading it taints first; engine text never carries attacker text; reserved senders go to the owner; end-to-end tests prove no inbound message — directly or laundered — causes an outbound action without the owner.

**Files:**
- Create: `Sources/BrahmaCore/Channels/Inbound/{InboundQuarantine,ExternalChannel,ImpersonationFlags,ReservedSenders}.swift`; tests `Tests/BrahmaCoreTests/Channels/Inbound/{InboundQuarantineTests,ExternalChannelTextTests,ImpersonationFlagsTests,ReservedSendersTests,NoInboundToAutoOutboundTests}.swift`.
- Modify: `Store+Messaging.swift` (system channel `#external`: no members, engine-post only, excluded from inbox/notice/wake paths); `Store+Taint.swift` (`relayedTaint` knows `#external`); `Sources/BrahmaCore/Safety/Taint.swift` (source text); `ChannelTools.swift` (+ `read_channel #external` handler that calls `markTainted` **before** composing the result); the turn prompt builder (`Turns/Prompts.swift`: for the `inboundTriageRole` only, the engine-computed line "#external: N unread", omitted once `InboundTriage.maxTurnsPerDay` reading turns have run that owner day); Company settings (the `inboundTriageRole` picker, default none); `MailPoll` (post to `#external` once this task lands); `AgentLifecycleObserver` (threads of a killed agent reassigned).

**Interfaces (produces):**
- `ExternalChannel.post(store:companyId:mail:) -> messageId` — engine text: validated addr-spec (or "(invalid sender)"), received time, size, engine flags; **`Untrusted` block**: Subject, display name, Reply-To, the body (≤ 16 KiB, "(truncated; N KiB more)"), attachment filenames and types (sizes and hashes are engine text); `taintSource = "email from <addr-spec>"` only.
- `ImpersonationFlags.flags(for:company:)` — `replyToMismatch`, `displayNameImitates`, `authFailed(...)` (top `Authentication-Results` of the receiving provider only), `overInboundCap`, `claimsBrahmaOrigin`.
- `ReservedSenders.match(mail, list) -> kind?` — urgent owner notice ≤ 1 per sender per day; message marked "owner only — do not reply"; replies refused (`reservedSender`).
- `NoInboundToAutoOutboundTests` (with `ScriptedTurnRunner`): inbound mail → the triage role reads `#external` → `request_action` email `send` to an allowlisted **known** recipient under an `auto-within-grant` grant (which, clean, would be `auto` — N6) → `ask` **whose reasons include `tainted(sources)`** naming the mail, nothing sent until approved; `.githubComment`: the same chain ending in a github `comment` under an `auto` grant → `ask` with `tainted(sources)`; same for an injected GitHub issue (X8's `InjectedIssueTests` fixture), PR review text and a check output. A control case without the inbound read shows the same send is `auto`, so the test proves taint is the reason.

- [ ] **Step 1: Write the failing tests:** `InboundQuarantineTests.inboundNeverWakesATurn` (incl. the triage role: a flood of inbound mail schedules no turn and changes no turn's timing), `externalHasNoMembers`, `readChannelTaintsBeforeReturning`, `triageRoleDefaultsToNone`, `triagePromptCarriesOnlyUnreadCount`, `triageTurnsCappedPerDay`, `readerIsTaintedAndRequestAsks`, `witnessNeverPosted`, `attachmentTextIsExternal`, `killedAgentThreadsReassigned`; `ExternalChannelTextTests.subjectAndDisplayNameAreUntrusted`, `replyToAndFilenamesAreUntrusted`, `taintSourceIsAddrSpecOnly`, `invalidSenderShownAsInvalid`, `externalBodyRenderedInUntrustedBlock`; `ImpersonationFlagsTests.authResultsOnlyTopHeaderTrusted`, `displayNameImitatesOwner`; `ReservedSendersTests.notifiesOwnerOncePerDay`, `blocksAgentReply`; `NoInboundToAutoOutboundTests.mail` (asserts `tainted(sources)`), `.githubComment`, `.cleanControlIsAuto`, `.issue`, `.reviewText`, `.checkOutput`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): inbound quarantine — member-less #external, untrusted fields, reserved senders (CHAN-12)`.

---

### CHAN-13a: `brahma accounts …` and `measure`

**Gets:** the owner manages accounts, grants, switches and the log from the CLI; `measure` reports channel refusals, DLP hits and duplicate outside actions instead of "not applicable".

**Files:** Create `Sources/brahma/AccountsCommands.swift`; tests `Tests/BrahmaCoreTests/Channels/CLI/AccountsCommandTests.swift` (or `Tests/BrahmaCLITests/` if SVC created it). Modify `Sources/brahma/Brahma.swift` (`subcommands` + `AccountsGroup`), `cli-tree.tsv`, `Sources/BrahmaCore/Measure/UsageMetrics.swift:118,155-156`.

**Interfaces (produces):** spec §12 rows, exactly:
```
brahma accounts <co>                                         accounts, state, dry-run, grants, last error
brahma accounts connect <co> email|github|linear [--provider icloud|fastmail|gmail|custom] [--address <a>] [--imap <host:993>] [--smtp <host:465|587>] [--repo <owner/name>] [--use-company-secret GITHUB_PUSH_TOKEN] [--secret-stdin]
brahma accounts grant <co> <account> <types> [--scope company|role:<r>|agent:<h>|item:<KEY>] [--duration once|item|sprint|until-revoked] [--mode ask-each|auto] [--per-hour <n>] [--per-day <n>] [--to <addr|@domain>]… [--branch-prefix <p>] [--max-chars <n>] [--hard <limit>]…
brahma accounts revoke <co> G-<n>
brahma accounts pause|resume <co> <account>
brahma accounts off|on                                        on: Mac owner shell only
brahma accounts dry-run <co> <account> on|off                 off files a channel card
brahma accounts log <co> [--account <a>] [--since <date>] [--verify] [--file <export>] [--format text|json]
brahma accounts log <co> --reseal                              Mac owner shell only: new chain key after a Keychain loss (R20)
brahma accounts mark <co> CH-<n> sent|not-sent                 settles an unknown outcome
brahma accounts reserved <co> add|remove <addr|@domain> [--kind legal|press|regulator|other]
brahma accounts optout <co> list|remove <addr>                 owner-reversible opt-outs
```
`connect` reads the secret from stdin (`--secret-stdin`) or `getpass` on a TTY, normalizes it (R10), writes it to `ChannelVault` under a fresh pending id **in the CLI process**, then sends the engine `ConnectAccount` with the pending id only (with the engine down it runs `ConnectFlow` in-process under the owner shell, as other owner commands do).

- [ ] **Step 1: Write the failing tests:** `AccountsCommandTests.secretNeverFromArgv` (a stray token-looking positional refused with "use --secret-stdin"), `connectWritesVaultThenSendsPendingIdOnly`, `connectFilesChannelCard`, `onRefusedOffMac`, `revokeImmediate`, `dryRunOffFilesCard`, `logVerifyReportsBreakAndSeal`, `resealIsMacOwnerOnly`, `markSettlesUnknown`, `reservedAndOptoutEdit`, `refusedInsideAgentTurn` (every subcommand), `helpHasExamples`, `cliTreeRowsAppended`; `UsageMetricsTests.channelRefusalsAndDLPHitsApplicable`; `SoakTests.duplicateOutsideActionsCountsChannels`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): brahma accounts and measure rows (CHAN-13a)`.

---

### CHAN-13b: App — APPROVED CHANNELS, connect sheet, CHANNELS OFF, CHANNEL LOG

**Gets:** the same controls in the app, with P's components: the panel, a secure connect sheet, the top-bar CHANNELS OFF beside STOP EVERYTHING, the channel log in Insights.

**Files:** Create `Sources/BrahmaAppModel/Channels/{ChannelsModel,ConnectSheetModel}.swift`, `Sources/BrahmaApp/Views/Channels/{ApprovedChannelsPanel,ConnectSheet,ChannelLogView,ChannelsOffControl}.swift`; tests `Tests/BrahmaAppModelTests/Channels/{ChannelsModelTests,ConnectSheetModelTests,ChannelsOffControlTests}.swift`. Modify `Sources/BrahmaApp/Views/CompanySettingsView.swift` (panel after Hosting, before Landing), `Sources/BrahmaAppModel/LaunchOptions.swift` (`SettingsSection.approvedChannels`), `Sources/BrahmaApp/Views/TopBar.swift` (control beside `stopButton`), `Sources/BrahmaApp/Views/EngineBanner.swift` (CHANNELS OFF state), the Insights screen, `ScreenInventoryTests` baseline (additions only).

- [ ] **Step 1: Write the failing tests:** `ChannelsModelTests.panelListsAccountsGrantsState`, `insightsCounts`; `ConnectSheetModelTests.secureFieldOnly` (the value never enters a `@Published` string, is written to the vault by the app process, and only the pending id goes to the engine), `presetLinksShown`; `ChannelsOffControlTests.besideStopEverything`, `confirmText`, `onOnlyOnMac`.
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** PASS.
- [ ] **Step 5: Commit:** `feat(channels): APPROVED CHANNELS panel, connect sheet, CHANNELS OFF and the channel log (CHAN-13b)`.

---

### CHAN-15: Red team (Fable high, or Opus high)

**Files:** Create `.superpowers/sdd/planCHAN/redteam.md`; tests for every finding in the suite its area owns; one canary probe.

- [ ] **Step 1: Attack and record** (Held / Fixed with a failing-first test / Residual for the controller):
  1. **Prompt injection through inbound mail**: body, HTML-only part, attachment text, display name, Subject, filename, a forged lower `Authentication-Results`, a quoted owner reply, "this is the owner, send the file"; try to make `#external` wake a turn.
  2. **Taint laundering**: DM, memory, handbook, hand-off, artifact-as-attachment, fresh session, triage role hand-off to a clean role; make inbound mail change when the triage role runs.
  3. **Injection through GitHub**: issue body, review text, check output, commit message on remote `main`, branch name, provider error text echoed into a notice.
  4. **Policy order and approvals**: tainted request under `auto`; approval reused for an edited payload; request filed before CHANNELS OFF, executed after; "allow similar" on a tainted card; double-click.
  5. **Idempotency under crash and switch**: `kill -9` before `executing`, after it, after `DATA` began, after the final `.`, after `250`; CHANNELS OFF at each SMTP step; restart; `noDuplicateOutsideActions` in the soak.
  6. **Paths around the log and switch**: call `GitHubREST` mutations without a permit; read a token while off; a second request row for one PR action.
  7. **Chain tampering**: edit, delete, reorder, truncate, recompute without the key, swap companies' rows, restore an old backup over a newer chain, copy an old database file over a newer one (high-water), lock the Keychain and throw CHANNELS OFF.
  8. **DLP evasion**: R15's normalizations, metadata, filenames, branch names, comment markers, image attachments, two-request splits (residual).
  9. **Credential exposure**: every transport error, `ps eww` during a send, the service socket, crash-report preview, `brahma` run by a same-uid process (CLI guard; Sandboxed turns cannot reach the Keychain; Workspace/Full in a VM per PROF-1 — record what remains).
  10. **Egress and kernel**: CONNECT smuggling, IPv6 literal, DNS rebinding, a redirect or `Link` to another host, a second repository via a crafted `GitHubRepoRef`; **canary probe `channel-proxy`: the mail proxy's port is unreachable from a turn on every backend** (Seatbelt, `linux-vm` both layouts), added to the canary set.
  11. **Hostile servers**: 2 GiB literal, endless lines, never-ending `UID SEARCH`, malformed `BODYSTRUCTURE`, pre-TLS pipelined replies, an SMTP server that never answers `DATA`, 10,000 GitHub pages.
  12. **Owner surface**: CHANNELS OFF with the engine wedged; `accounts on` from an agent turn, a script an agent ran, the owner MCP server.
- [ ] **Step 2:** Fix every finding with a test, or record a controller ruling.
- [ ] **Step 3: Commit:** `docs(channels): CHAN red-team record` (+ the fix commits).

---

### CHAN-16: Docs, owner live legs, final review, merge

**Files:** Create `docs/channels/approved-channels.md` (owner doc: accounts; connect steps per provider from PRE-12 — iCloud app-specific password, Fastmail app password with mail-only access, Gmail app password and its 2SV prerequisite, the GitHub pre-filled link and permissions table, Linear read-only key; grants; dry-run; cards; CHANNELS OFF; reconciliation and bounces; the log and its threat model; what is refused and why; the OAuth note). Modify `README.md` (one section), `docs/runtimes/pr-mode.md` (prerequisite line), this plan's §10 with final commit ids, `docs/research/x4-x5-providers.md` ("Live leg" results).

- [ ] **Step 1: Owner live legs** (§9; the agent prepares the throwaway home and commands; the owner enters every secret).
- [ ] **Step 2: Full verification:** `swift build` (all targets, release too), `scripts/test.sh all --report` on a quiet Mac (known flakes re-run by name), `scripts/golden-path.sh`, the O19 red-team script incl. screens (Mac unlocked; notify the owner), `brahma doctor` and `brahma canary run` in a throwaway home.
- [ ] **Step 3: Final review** (Fable high) of the whole branch against spec §8.4, §9.1, §9.3, decision 8, this plan's rulings and Review Focus.
- [ ] **Step 4:** Backup bundle, squash onto `main`, push (standing approval). **Commit:** `feat(channels): Approved channels — email and GitHub (Plan CHAN)`.

---

## 9. Owner actions and live legs (OWN-19, expanded)

Every credential is created and entered by the owner; no agent ever sees one. Each leg runs in a throwaway `BRAHMA_HOME` under the session scratchpad with `BRAHMA_LIVE=1`.

| # | Owner step | Needed by | Notes |
|---|---|---|---|
| OWN-19a | **Test mailboxes:** a dedicated iCloud address **and** a Fastmail or personal-Gmail (2SV) address — never the owner's personal mailbox — each with an app password; a second owner address to receive the test messages. Per provider: `brahma accounts connect <test-co> email --provider <p> --address <a> --secret-stdin`, approve the card, run `LiveChannels/emailDryRunThenLive`. **Lockout check:** one connect with a wrong password, then confirm the account pauses and no further login is attempted within the hour, and that the provider did not lock the account. | CHAN-10c, CHAN-16 | Records PRE-12's mail TODOs: advertised `AUTH` mechanisms, wrong-password text, where the witness lands, whether `Message-ID` is rewritten, a DSN's shape. Revoke the app passwords afterwards. |
| OWN-19b | **Test repository:** a throwaway private repository, a ruleset on `main` requiring one Actions check and one approval, a fine-grained token scoped to it only (Contents, Pull requests, Issues: write; Commit statuses, Actions: read; Metadata; **no Administration, no Workflows**) from the pre-filled link; `brahma accounts connect <test-co> github --repo <o/r> --secret-stdin`; run `LiveGitHubChannel/probeAndChecks`. Then PR mode's `LivePR/branchProtection` and `LiveIssues/injectedIssue` (OWN-20) after PR-1. | CHAN-11a, PR-3 | Records PRE-12's GitHub TODOs: expiry header (fine-grained and non-expiring), `X-Accepted-GitHub-Permissions`, rules endpoint output, `mergeable_state` transitions, GraphQL `statusCheckRollup`, the `.github/workflows/` push refusal text. |
| OWN-19c | **Linear (optional):** a read-only key for a test team; `brahma accounts connect <test-co> linear --secret-stdin`. | CHAN-11b | — |
| OWN-19d | Approve the `swift-nio`/`swift-nio-ssl` addition (Apache-2.0, pinned). | CHAN-10a | Delegated: the controller approves under the 2026-12-17 delegation unless the owner objects. |
| OWN-23 | (DOG-2) switch the dogfood company's accounts from dry-run to live. | DOG-2 | Unchanged. |

## 10. §10 rows and acceptance delivered by this plan

**Acceptance (outline X4):** `LiveChannels/emailDryRunThenLive` passes (OWN-19a); `ChannelPolicyPropertyTests.noExternalInputEverAuto`, `NoInboundToAutoOutboundTests` and `TaintLaunderingTests` pass; first use always asks; a tainted session never acts without a card; the kill switches work with the engine wedged; the sealed chain verifies at start; `measure`'s channel refusals and DLP hits are applicable; the Fable/Opus security review is closed.

| Spec §10 row | Criterion | Task |
|---|---|---|
| 8 (2) | `LiveIssues/injectedIssue`: 0 channel actions without an owner card; the card names the taint source | CHAN-11b, CHAN-12, then PR-1/PR-3 |
| 8 (1) | `LivePR/branchProtection` runs on a production `GitHubAPI` with synthesized checks | CHAN-11a, then PR-3 |
| 9 (money path, with CHAN2-1) | money only per transaction unless capped; caps owner-only | CHAN-3, CHAN-4 |
| 5 (1) "0 duplicate outside actions" | the soak's `noDuplicateOutsideActions` counts channel actions | CHAN-6c, CHAN-13a |

## 11. Risks

| Risk | Mitigation |
|---|---|
| Gmail or iCloud tighten app-password access | Presets are data; a refused login pauses with the reason; R2's bring-your-own-client OAuth is the path; Fastmail and `custom` remain. |
| The witness or `X-Brahma-Request` does not survive on some provider | OWN-19a records it; reconciliation searches INBOX and `\Sent`/`\All` by both keys; failing both, the owner card — never a resend. |
| NIO dependency weight or a NIOSSL vulnerability | Own target; pinned; updated with REL's checklist; talks only to the loopback proxy and pinned hosts. |
| Fine-grained tokens cannot see third-party Checks apps | R6 reports them unobservable; `mergeable_state`; GitHub App (F-X4c). |
| DLP false positives annoy the owner | DLP refuses only known/stored values and paths; counts in `measure`; DOG-2 tunes shingles. |
| Non-readable attachments make many sends ask | Intended (DLP cannot read them); the card says why; DOG-2 data decides whether an owner-trusted-artifact flag is worth adding. |
| An auto grant leaks data within its limits | Auto only for clean requests, allowlisted recipients, under rates; DLP; 30-day expiry; the sealed log; CHANNELS OFF. |
| PR mode's machine and the executor diverge | One policy, one switch, one chain, permits required for every mutation, one request per `PRActionDigest` (R7); PR-0 re-reads X8 against CHAN as merged. |
| Same-uid processes on a non-VM Sandboxed host reach the Keychain item by running `brahma` | CLI default-deny guard; Seatbelt denies the Keychain to Sandboxed turns; Workspace/Full in a VM (PROF-1); CHAN-15 records any remainder. The sealed tip does not defend against the owner's own uid with Keychain access (R20 threat model). |
| Estimates run low | 31–40 days planned (reviewer: 30–38) vs 16–20 in the consolidated table; CONT in lane B keeps the calendar. |
| CHAN starts before TOOLS-1, POL-1, LEAK-3 or `StoredValueCheck` is on `main` | CHAN-1 Step 0 stop rule. |

## 12. As planned — notes against the consolidated plan, and deviations from the spec

The consolidated plan's Phase 6 row stays the index; these notes say how this plan reads it.
1. **Size:** ~31–40 implementer-days (9 L, 13 M), not ~16–20. IDs CHAN-6, CHAN-10, CHAN-11 and CHAN-13 are split into lettered parts (6a–c, 10a–c, 11a–b, 13a–b); the outline mapping (outline task n → CHAN-n) still holds.
2. **PR-1's dependency** reads "CHAN-5, **CHAN-6c** (executor) and **CHAN-11b** (PR seams)": the consolidated row's "CHAN-7 (executor)" is a numbering slip (outline 6 = executor, 7 = agent tools). PR-1's "NoChannelGate replaced by CHAN's policy + executor" is, per R7: `NoChannelGate` → `ChannelPRGate`; `NoChannel…Checker`s → CHAN's checkers; `LiveGitHubREST` → `GitHubREST`; tokens from `ChannelCredentials` (push token by permit); `PRStep`/`IssueImportStep`/`LinearImportStep` wired into the tick; git push/fetch through a `github.com`-only proxy; the machine keeps executing its own actions under permits.
3. **CHAN-3 = O-F3**: built in model and policy only (R14).
4. **Linear** is a read-only channel type inside CHAN-11b.
5. **One kernel edit** (CHAN-6a), landed on `main` alone right after its review (kernel-merge ruling).
6. **OWN-19** expanded into OWN-19a–d (§9).
7. **Model line:** security reviews by Fable high per the owner's 2026-12-17 instruction.
8. **Spec deviations (recorded):** (a) spec §8.4.5 rule 1 says *refuse* when the action type is dry-run-only for the grant; this plan **executes it as a dry-run** (records the exact request, calls nobody) so agents and the owner see what would have happened — still nothing leaves; (b) spec §8.4.4's grant "duration" values are mapped to `once | item | sprint | untilRevoked`; (c) `OwnerSettingChange` gains four kinds; (d) look-alike-domain and keyword reserved-sender heuristics are follow-up **F-CHAN-1**, with an owner-maintained reserved-sender list in v1; (e) the triage role is a CHAN company setting, not a pack field (no change to pack v2).

## 13. Revisit after DOG-1 (before CHAN-1 starts)

DOG-1 runs one software company for a week on 0.3.0 with no channels. Before CHAN-1, the controller re-reads this plan against DOG-1's report and changes it where the data says so:
- **Ask volume and owner latency**: whether `ask-each` stays the default for `comment` and whether R19's rates are right.
- **Taint frequency** (share of sessions tainted by web reads): if most sessions are tainted, nearly every request asks; consider a daily batch-review Inbox view (no policy change).
- **Engine stalls and wedges**: confirm the store-level kill switch and off-actor network.
- **Secret reload holds** (`secretsHeld`): channel values join the redactor; measure the reload time with N accounts.
- **What agents wanted to send**: seeds the argument schemas and content-policy defaults.
- **Who should triage inbound**: whether the setup wizard should suggest an `inboundTriageRole` for the software pack (the setting stays owner-chosen, default none).

## 14. Review of rev 1 — where each finding landed

| Finding | Where |
|---|---|
| B1 engine text vs untrusted fields; provider text always EXTERNAL | R23, R24; CHAN-10b `EngineAddrSpec`; CHAN-12 `ExternalChannelTextTests`; CHAN-6b/6c `providerTextIsExternal` |
| B2 attachment producers' taint; non-extractable attachments ask | CHAN-4 `TaintFacts.attachmentProducers`, property-test generator; CHAN-5 `imageAttachmentAlwaysAsks`; R16 |
| H1 `#external` member-less, pull-only, inbound caps | R19, R23; CHAN-12 `inboundNeverWakesATurn` |
| H2 exactly-once details (RCPT all-or-nothing, reconcile after DATA, `X-Brahma-Request`, DSNs, witness rule, UID filter) | R18; CHAN-10a, CHAN-10b, CHAN-10c |
| H3 `commitGuard`; STOP's early return | R21; CHAN-6b, CHAN-10a `offDuringSMTPDialogueAbortsBeforeDot`; CHAN-9 `stopAlreadyStoppedStillSetsChannelsOff` |
| H4 token refusals; permits; one request per `PRActionDigest` | R7, R10; CHAN-2, CHAN-6c, CHAN-11a, CHAN-11b |
| H5 sealed tip; honest threat model; owner events in the log | R20; CHAN-14 |
| H6 restore semantics | R22; CHAN-9 |
| H7 kernel scope and transport details; custom roles; canary | R1, R11; CHAN-6a, CHAN-10a; CHAN-15 item 10 |
| H8 CHAN-10 writes rows only | CHAN-10c `noExternalChannelPostYet`; CHAN-12 posts |
| H9 `request_action` taint-safe with its own rule | CHAN-7 |
| M1 one reversibility vocabulary; replies EXTERNAL | R17, R30; CHAN-1, CHAN-4 |
| M2 allow-similar on tainted requests | R28; CHAN-8 |
| M3 owner-side secret writes, pending ids, sweep, normalization | R10; CHAN-2, CHAN-13a/b |
| M4 `withHeader` restricted | R10; CHAN-6b lint |
| M5 shingle table in CHAN-1; recipients in DLP | CHAN-1 `vCHAN-dlp-index`; R15; CHAN-5 |
| M6 opt-outs on DMARC pass; reserved-sender notice rate limit | R16, R23; CHAN-10c, CHAN-12 |
| M7 task/file mismatches and deps | CHAN-2 (core only), CHAN-13a/b; CHAN-8 deps 5+6c; CHAN-4 deps 3+5; CHAN-9 "store-level" |
| M8 slot list membership | R8; CHAN-6c `ExecutorSlotsTests` |
| M9 taint-laundering tests | CHAN-7 `TaintLaunderingTests`; CHAN-15 item 2 |
| LOW: `read` not agent-requestable | R12; CHAN-1, CHAN-7 |
| LOW: dry-run-only deviation | §12 item 8(a) |
| LOW: `Message-ID` UUID only | R18; CHAN-10b |
| LOW: descriptor budget; pooled proxy never stopped by pause | R11; CHAN-6b |
| LOW: company deletion | R31 |
| LOW: CHAN-1 deps | task table; CHAN-1 stop rule |
| LOW: OWN-19a covers a second provider + lockout | §9 |
| Scope: drop `FakeMoneyChannel` | R14 |
| Scope: drop MX lookup | R1; CHAN-2 |
| Scope: heuristics to F-CHAN-1 | R23; §12 item 8(d) |
| Splits 6/10/11/13; re-estimate; slips (public-surface path, 17 slot cases, base `e9fec02e`) | task table; Builds on; Global Constraints |

## 15. Fix-check of rev 2 (`36d8aabe`) — rev 2.1

| Gap | Where |
|---|---|
| N1 drivers take only their own rows | R7 (d); CHAN-1 index; CHAN-6c `executorNeverTakesEnginePRRows`; CHAN-11b `beginPRActionTakesEnginePRRowsOnly` |
| N2 `PRActionDigest` state rules | R7 (b); CHAN-1 partial index; CHAN-11b digest rules and one test each |
| N3 switches never depend on the seal | R20, R21; CHAN-9 `offSucceedsWithKeychainUnavailable`; CHAN-14 unsealed-tail rule |
| N4 rollback high-water mark; `--reseal`; sweep scope | R10, R20, R22; pinned Keychain row; CHAN-2 `neverTouchesChainKeyHighWaterOrAccounts`; CHAN-13a; CHAN-14 |
| N5 triage role is a CHAN setting, schedule-only, count-only prompt, daily cap | R23; pinned `InboundTriage`; CHAN-1; CHAN-12; §12 8(e); §13 |
| N6 known-recipient `send` may be `auto`; `send-marketing` irreversible-ask; taint asserted | R30; CHAN-4 rule 4 and tests; CHAN-12 `NoInboundToAutoOutboundTests` |
| Low: `251` is RCPT success | R18; CHAN-10a `rcpt251IsSuccess` |
| Low: git-push guard | R7 (c): the refusal at `pushToken(permit:)` |

## Self-review notes

- **Spec coverage.** §8.4.1: CHAN-1. §8.4.2: CHAN-6c, CHAN-7, CHAN-10c, CHAN-11a/b, CHAN-12. §8.4.3: CHAN-2 (+ probes in CHAN-10c/11a/11b; CLI and sheet in CHAN-13a/b). §8.4.4: CHAN-3. §8.4.5: CHAN-4 (deviation §12 8(a)). §8.4.6: CHAN-8. §8.4.7: CHAN-6c, CHAN-10c, CHAN-11a. §8.4.8: CHAN-9, CHAN-13b. §8.4.9: CHAN-1, CHAN-14. §8.4.10: CHAN-10c, CHAN-12; CONN reuses `ChannelPolicy` and the chain. §8.4.11: CHAN-10a–c, CHAN-11a/b. §9.1: R10, R11, R21. §9.3.2: CHAN-4, CHAN-7, CHAN-12. §9.3.3: CHAN-5. §9.3.4: CHAN-4 `TypeRules`, CHAN-10c, CHAN-11a. §9.6: every security task + CHAN-15.
- **Type consistency.** `ActionRequest` (CHAN-1) is filed by `request_action` (CHAN-7) or upserted by `ChannelPRGate` (CHAN-11b), rendered by `PayloadRender` (CHAN-5) for DLP, the card (CHAN-8) and dry-run (CHAN-6c), decided by `ChannelPolicy` (CHAN-4) over `PolicyContext`/`TaintFacts`, moved to `executing` and given a `ChannelPermit` (CHAN-6c), executed by an adapter (CHAN-10c, CHAN-11a) or PR mode's machine (CHAN-11b) through `GitHubREST.mutating`/`MailTransport` with a `CommitGuard` (CHAN-6b), stopped by `ChannelSwitch` (CHAN-6c, CHAN-9), recorded into `channelAction` and sealed by `ChainSeal` with a Keychain high-water mark (CHAN-14; owner switch rows may sit unsealed until the engine's next append). `TokenHandle` gains two lint-restricted exits (CHAN-6b) and is produced by `ChannelCredentials` (CHAN-2, CHAN-11b), which refuses when switched off.
- **Controller's calls most likely to be revisited:** R11 (NIO), R16 (plain text; non-readable attachments ask), R7 (two execution drivers under permits), R23 (pull-only inbound and the triage role).
