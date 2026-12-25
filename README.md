# Brahma

Run a company of AI agents on your Mac. Each agent is a headless `claude` turn (your own Claude subscription, or a
provider key you set: see [Billing and models](#billing-and-models)), scheduled by a single global orchestrator that
respects your usage limits. Agents talk to each other and to you
through channels and DMs, backed by one SQLite database.

## Status

This is **Plan 3a: the work system** (backlog, checks, review, Inbox) on top of the Plan 2 Mac app and the Plan 1 engine and `brahma` CLI.

## Build

Requires macOS 14+, Swift 6 and the `claude` CLI on your `PATH`, logged in.

```
swift build
scripts/deadline.sh 2700 -- swift test       # every tier but live (unit + process: real processes, Seatbelt, ports), no network
scripts/deadline.sh 900 -- swift test --filter X   # one suite
scripts/test.sh unit                         # the fast, opt-in unit-only run (BRAHMA_TEST_TIER=unit); `process`, `all`, --changed, --report, --deadline, --width (tests at once, 12)
BRAHMA_LIVE=1 scripts/deadline.sh 900 -- swift test --filter LiveSmokeTests   # real claude turns (haiku), uses subscription quota
BRAHMA_TASKPORT_TESTS=1 scripts/deadline.sh 900 -- swift test --filter 'ProcessReach|CanaryProcessProbe'   # task ports; macOS may ask for your password
```

Bound every test run with `scripts/deadline.sh <secs> -- …`, not `timeout`: a busy `swift test` ignores SIGTERM, and it starts its
`swiftpm-testing-helper` in a process group of its own, which `timeout` (with `-k` too) cannot reach and leaves running. At the
deadline the script sends SIGTERM to `swift test` and every process it started, then after 30 s (with `BRAHMA_TASKPORT_TESTS=1`) takes a
`sample` of each helper still running, then sends SIGKILL. `scripts/test.sh` runs under it already (`--deadline`, default 900 s for `unit`, 1800 s for
`process` and 2700 s for `all`) and keeps a log. Prefer `scripts/test.sh` for long runs.

The binary is `.build/debug/brahma` (or `swift run brahma ...`). Companies are addressed by name or slug,
case-insensitively.

## Mac app

A native SwiftUI app (dark ops-console look) over the same engine.

- Build with `scripts/make-app.sh`, then open `.build/Brahma.app` or copy it to `/Applications`.
- It uses the same data as the CLI (`BRAHMA_HOME`, `BRAHMA_WORKSPACES`).
- The engine runs as a service (`brahma engine serve`), not inside the app. The app connects to it, starts it when none
  runs, and reconnects if it restarts. Settings › Engine shows its state, holds, doctor and log, and installs it as a
  login service. Without the login service the app starts it itself. While `brahma run` holds the engine lock the
  service waits, and the app shows a banner; the service takes over when the terminal engine stops. See
  [Running the engine](#running-the-engine).
- Closing the window keeps Brahma running in the menu bar (pause/resume companies, open, quit). Quit Brahma leaves the
  engine running, so agents keep working; ⌥ Quit (or Stop Engine and Quit in the menu bar) stops it first, and asks when
  work is running (in-flight turns are interrupted and the agents return to ready).
- `BRAHMA_CLAUDE` overrides the `claude` path; otherwise `claude` is found on the PATH read from your login shell.

## Commands

```
brahma company create <name> --goal <text>      prints id + workspace path
brahma company create <name> --goal <text> --from-repo <folder|https-url>   start from an existing repo
brahma company trust-import <name> [--yes]      show, then (--yes) lift, an imported repo's taint (owner only)
brahma company list
brahma company pause|resume <name>
brahma company mode <name> low|balanced|max     concurrency: 2 / 6 / hard cap
brahma company weight <name> <n>                share of slots when several companies run

brahma hire <company> <handle> --role <role> --model opus|sonnet|haiku
brahma say <company> (#channel|@handle) <text>  post as the owner, or DM an agent
brahma log <company> (#channel|@handle) [--limit 30]
brahma search <company> <query>

brahma status                                   agents, blockers, last turn, usage
brahma pause|wake|kill <company> <handle>

brahma engine status|start|stop|restart|logs    the engine service (see "Running the engine")
brahma run [--hard-cap 16] [--profile workspace|full]   the engine in this terminal instead
```

The engine normally runs as a service; `brahma run` (the same as `brahma engine run`) runs it in a terminal instead. It
prints every activity event as `HH:mm:ss [company] text`. Ctrl-C stops in-flight turns, records them as interrupted,
returns the agents to `ready` and exits 0. Only one engine per data home is allowed (a lock on `orchestrator.lock`), and
`brahma run` refuses to start while the service runs: `brahma engine stop` first.

- `pause` on a running agent lets its current turn finish, then it sleeps. `wake` clears the pause.
- `kill` is permanent. If the agent is mid-turn in a running orchestrator, that turn is allowed to finish and is
  recorded, but the agent stays killed.
- Usage is gated per company mode: no new turns start when five-hour utilisation reaches 80% (low), 90%
  (balanced) or 97% (max), when a request is rejected for usage, or once paid overage is in use. A usage
  warning alone (e.g. on the seven-day window) does not stop turns. The owner-wide pacing preset narrows this: under
  `conservative` (the default) the gate closes at 60% and at most 2 turns run at once across all companies (see
  [Billing and models](#billing-and-models)).

Phone alerts go through the service you pick. With ntfy.sh, anyone who knows the topic name can read it: pick a long
random topic or run your own server. Brahma sends counts, not content, unless you choose titles.

```
brahma prefs set push ntfy <topic> [--server <https url>] [--token-stdin]
brahma prefs set push pushover                  app token, then user key, one per line on standard input
brahma prefs set push off
brahma prefs set push-detail counts|titles
brahma push test                                send one test alert
```

The service credentials are kept in the secrets vault (Keychain), never in the database, and agents never receive them.
An ntfy token is only sent to the server it was set for: changing the server or the service deletes it.
Urgent alerts go at once; the rest wait out quiet hours and arrive as at most one alert every 5 minutes, 30 per day.

`brahma mcp` is internal: each agent turn launches it as that agent's company-tools MCP server.

## Running the engine

The engine is a program of its own, `brahma engine serve`. The app and the CLI are its clients: they talk to it over a
socket in the data home, and to the database. Closing or quitting the app does not stop it.

```
brahma engine status                 installed, running, socket, lock holder, holds
brahma engine start                  start it
brahma engine stop                   stop it now: running turns are interrupted and recorded
brahma engine restart [--now]        restart it
brahma engine logs [-f] [--lines 50] [--stderr]   its log, or what the process printed
brahma engine install [--now]        install it as a login service and start it
brahma engine uninstall [--now]      stop it and remove the login service
brahma engine autostart on|off       start it at login, or not
brahma engine kill                   kill one that hangs, and signal the processes it recorded
brahma engine run                    the engine in this terminal (the same as `brahma run`)
```

All but `status` and `logs` are the owner's. `brahma engine stop` stops the engine; `brahma stop` is the emergency stop,
which holds every company and leaves the engine running.

**Login service.** Settings › Engine › Install, or `brahma engine install`, hands the engine to launchd: it starts when you
log in and is started again after a crash, with the app open or not. macOS lists it in System Settings › General › Login
Items, where you can turn it off; the app then starts the engine itself. An engine you stopped stays stopped until you
start it, open the app again or log in. Its label is `dev.brahma.engine`, with a suffix for a data home other than the
default one.

**Quitting.** Quit Brahma (⌘Q, the app menu, the menu bar, the Dock) leaves the engine running, so agents keep working. To
stop it too, hold ⌥ and click Quit, or use Stop Engine and Quit in the menu bar. When work is running this asks first. A
logout, restart or shutdown never asks; the engine ends with your session, and work that was running is recorded as
interrupted at its next start. With the app open or not, turns on your own subscription wait while nobody has touched the Mac
for 30 minutes, unless the company has your opt-in (see [Billing and models](#billing-and-models)).

**Switching or restarting it waits for running work.** `install`, `uninstall`, `restart` and the same buttons in Settings ›
Engine hold the engine (nothing new starts) until running turns, checks, merges and releases have finished, for at most 10
minutes. After that nothing is changed and you choose again; `--now`, or Interrupt in the app, does not wait. An engine too
busy to take the connection is tried again for 5 s, and then reported as busy.

**Updates.** When a newer app finds an older engine, it asks the engine to restart. The engine finishes its running work,
starts nothing new, and restarts on the new version, which then updates the database. Every build that `scripts/make-app.sh`
stamps counts as a version, so opening a rebuilt app does this to the running engine each time. An older app never replaces
a newer engine: it says that it needs an update.

**Going back to an older version.** An older Brahma does not open data that a newer one has updated. Before it updates your data, the newer Brahma saves a copy in
`<data home>/backups/db`, with `pre-migration` in its name. To go back to it: remove the login service (Settings › Engine ›
Remove, or `brahma engine uninstall`), quit Brahma and stop its engine, put the older app back in Applications, and run
`/Applications/Brahma.app/Contents/Helpers/brahma restore --latest`, then the same with `resume`.
`--latest` takes the newest copy that the older Brahma can open. Restored data comes back stopped: no agent runs until that
`resume`. The restore also sets the machine-wide lab mark, so no new lab commit counts as clean until you have checked the
labs and run the same with `lab clear-taint --machine-wide`. What was done since the update is not in it. Nothing is deleted:
the newer data is kept beside it as `brahma.sqlite.pre-restore-<time>`. After the `resume`, each company's `main`
goes back too, to where it was at the update. What landed since is kept under a ref that the notice "main restored" names,
`refs/brahma/foreign/<time>-<n>`, and the same with `merge adopt-main <company> <ref>` brings it back. Leave the ref out, and
`main` stays where it is.

The login service has to go first: a version from before the engine service cannot run as one, and launchd would start it again
every 10 s without end. Install it again when you return.

**Commands that need the engine out of the way** (restoring a backup, `brahma lab clear-taint`, `brahma company
trust-import`, the hosting probe) pause the service themselves and let it go on afterwards. They cannot move a `brahma run`
in a terminal: stop that one first.

**Logs.** `<data home>/logs/engine.log`, started afresh over 20 MB with 3 old ones kept; `engine.stderr.log` beside it holds
what the process printed. Settings › Engine shows the log too.

**Keychain.** To macOS a rebuilt or updated `brahma` (the helper inside the app, which is also the engine) is a new program. It
may not read secrets that an earlier build stored, so agents are held and the app shows Load secrets. Press it, or run `brahma
secret load`, and choose **Allow** for `brahma`, once per secret. `brahma` then stores the secret again as its own, and the
engine and every turn read it without asking until Brahma is rebuilt or updated. Always Allow is never needed for that. A
secret or a phone-alert credential you save in the app needs no question: the app hands it to the bundled `brahma`, which
stores it as its own. Load secrets covers the phone-alert credentials too.

Load secrets may then ask once more, for Brahma, the app. Allow holds until you quit the app, and only affects what the app
can hide in its own display: without it the app withholds the text it can't check, and agents work on. For this question of
the app's, Always Allow is fine too: it saves you the question at every start of the app until the next update, and gives the
app no more than it had when it stored your secrets itself.

A build signed with an Apple Developer ID should end these repeated questions, because macOS then knows Brahma by its
developer and not by each build. That is not yet tried.

For the owner key macOS asks once at most, the first time you open this version: the hash an earlier version stored is read,
with your permission, and stored again in a form every build reads without asking. Choose **Allow**. Until then the engine
service runs without an engine, says so in Settings › Engine and `brahma engine status`, and tries again by itself.
`brahma engine stop` works meanwhile.

**Data home path.** The socket is `<data home>/run/engine.sock`, and macOS allows 103 bytes for that path. A longer
`BRAHMA_HOME` is refused with a message that names it.

**What keeps agents away from the engine.** Commands that Brahma itself runs under Seatbelt (checks, previews, release and
smoke runs, probes, the canary's model-free layer, helpers) start from `(deny network*)`: that is the wall. A second rule
denies every engine's socket by name, in case a later rule opens more than it should. A turn's own Bash does not run under
that profile but under Claude Code's sandbox, which Brahma tells to allow no Unix sockets (`allowAllUnixSockets: false`).
Only the canary's second layer, which runs the real `claude` program, proves that this holds.

**The sandbox canary after an update.** Its probes now include the engine's socket, so the passes recorded before this
version no longer count: the canary runs once more for each turn shape before sandboxed agents start. A failed verdict
stands until what failed has passed: a pass of another turn shape, or acknowledging the alert, does not clear it.

**Processes.** `pgrep` and `pkill` do not work inside Brahma's sandbox: both ask a system service that the sandbox blocks. A
check script that needs to stop what it started should keep the pid (`server & pid=$!; …; kill "$pid"`).

## Work system

Plan 3a adds a backlog, a board, checks, review and an Inbox on top of the chat engine. The engine is the referee:
no agent tool, CLI command or app action can mark an item `inReview` or `done`, record a verification run, or merge
into `main`.

**Items.** Statuses are exactly Backlog, Ready, In progress, In review, Done and Blocked. Create items with
`brahma items add` (types come from the company's industry pack: epic, task, bug and so on). An item carries a tier
(S, M or L, which sets its turn and token budget), an owner, a reviewer, an optional parent, dependencies and a check.

**Checks.** A check is a shell command plus the repo paths it covers. The engine, not the agent, runs it in the item's
git worktree with `/bin/sh` when the agent calls `submit_for_review`. A failure goes back to the agent with the output
tail. A pass that needed a second run is marked flaky and flagged for the reviewer. A failure caused by the network,
your account or the disk is `inconclusive`: it is re-run later (3 retries, 300 active seconds apart) and never counted
against the agent.

**Leases and worktrees.** The engine leases a Ready item to an idle owner (or an agent claims it with `claim_lease`).
The holder works in a private git worktree under `.brahma/wt`. A lease lasts 7200 company-active seconds, is renewed by
every successful holder turn, and never expires while the item is in review. Killing an agent reaps its leases without
losing work. Brahma takes away only the worktrees it made. One of your own stays, also while its folder is away; but when its
folder has an item's key as its name, that item gets no worktree until you remove yours or make it under another name.

**Review and merge.** A submitted item is reviewed in a fresh, clean-context session by its reviewer: the reviewer sees
the diff, the check result and the flags, not the author's conversation. Review flags (a check edited after start,
deleted or modified tests, an edited check script, code changed after the pass, a flaky pass) need explicit approval.
Three review turns without a decision escalate to the reviewer's manager (else you). On approval the engine merges the
verified SHA into `main`; it re-verifies only when `main` moved and the branch had to be rebased first. Auto-merge is **off
by default**: a company turns it on with `brahma company set <company> auto-merge-small on` (and you can switch it off
for every company with `brahma settings auto-merge off`, the owner-wide master switch). With it on, small tier-S changes
under `autoMergePaths` (default `Sources/ src/ lib/ app/ docs/`) set up by a lead merge automatically and are audited
100%; switching it off takes back every auto-approval that has not landed yet.

**Sessions and hand-offs.** Each agent keeps one session per item it works on (plus its base session for chat), so
returning to an item resumes with its context. When work moves between agents, or an agent is killed or paused, a
hand-off note is written and travels with the item.

**Membership versus wake.** Being in a channel never wakes an agent. A message wakes only the agents it mentions
(`@eng-7`), DMs, or `@here`/`@team` (2 per poster per hour, owner exempt); system posts wake nobody. This is what keeps
a 300-agent company quiet.

**Time.** Durations (lease TTL, sprint timebox, reminder aging, deadlock re-escalation) count company-active seconds, so
a pause, an engine hold or a closed laptop freezes them. Calendar text (`HH:mm`, dates) uses your time zone
(`brahma settings timezone`).

**Health gate.** One global hold starts when the network drops (3 failures in 300 s), the account is logged out (2
failures), the Claude Code CLI changes version (it is re-probed) or the disk falls under 5 GB (released at 6 GB). Failed
turns do not count against agents, retries do not spin, active time freezes, and everything resumes when the probe
passes. `brahma doctor` runs the probe by hand. Turns on a provider key never start this hold: when a provider does not
answer, or the account there has no credit, that company gets one alert that names the provider, and no other company waits.

**Sprints.** `brahma sprint` shows open sprints and `brahma sprint list` lists all of them. Agents plan and close sprints (`plan_sprint`, `close_sprint`), and sprint plans are approved through the Inbox. A sprint has a timebox of 5 active days or 200 team work
turns, and the engine writes a standup every 86 400 active seconds.

**Inbox.** Agents propose things (a PRD, an architecture, a sprint plan, a release, or any other ask) that go to an
approver, who may be the CEO or another executive, before they reach you. Ask lifecycle: pending, then approved,
rejected, answered, rescinded or expired, with reminders to you at 1 and 3 active days. `brahma inbox` lists asks;
`brahma approve`, `answer` and `rescind` decide them (rescinding reverses what the ask started; for a sprint plan it
cancels the sprint). If a proposed document changes after it was proposed, approval requires acknowledging the change.
In the app, every Inbox card (and a proposal's document) shows every agent-written field checked against your stored
values, with hidden and bidi characters drawn as visible markers. When a field holds one of them (a deploy's commands, an access request's value or role, a task's post text or a
field prefix, or the ask's own summary, details or proposal), the card is read-only and names the commands: read it in full
with `brahma inbox show <co> A-<n>` (your stored secrets redacted by name, hidden characters marked), then decide it.
A card whose details can't be shown or checked is read-only too; none of them falls back to a card with Approve.
Autonomy presets (`brahma company autonomy <name> everything|important|auto`): Everything asks you for every ask,
Important (the default) asks you for the ones that matter and shows internally approved PRDs as waiting for you,
Auto lets ordinary asks go through once the C-suite approves and gives you an FYI. **Reserved matters** (money,
contracts, pricing, legal, staffing, stage changes and similar), questions and any ask that came from outside content
always need you, under every setting.

**Attrition.** A killed or paused agent's leases are reaped, its items unassigned with an auto-hand-off, its reviews
and internal asks re-routed, and its reports reparented (an over-span raises an org issue). If the CEO is killed an
acting CEO is named, pending your confirmation. Handles are never reused. `brahma org move|acting` changes the tree.

**Why is nothing running?** `brahma why <company>` explains in one list: an engine hold, a paused company, usage or
weekly pace, agents blocked on someone, asks waiting for you, deadlocks, long-blocked items, or no Ready items.

**Budgets, watchdog, facts.** Each tier has a turn and counted-token budget (S 6 / 300 000, M 15 / 1 000 000, L 30 /
3 000 000). A watchdog nudges after 3 turns without progress, escalates after 5, and stops loops (5 identical calls or
results, 3 identical turn signatures). When an item is done the engine records outcome facts (first-pass, runs, rework,
turns, tokens, cost); they are only recorded, never used to schedule or judge: `brahma perf facts`.

**Weekly pacing.** Spend is paced against a straight line across your seven-day window, keeping a reserve for you
(30% by default; `brahma company reserve <company> <reserve>` overrides it for one company). When ahead of the line only work that others wait on runs; past the reserve
nothing runs. The owner-wide preset (`brahma settings pacing conservative|standard|full`) tightens this; `conservative`,
the default, keeps at least 50% of the week in reserve and adds a daily share of the week ((1 − reserve) ÷ 7 + 5%, no
catch-up, reset at your midnight). Presets pace your subscription; companies on a provider key follow their dollar caps.

**Work modes.** The engine picks Quick, Standard or Deep per turn. Plan-first is off on this CLI version (probe V-4);
sub-agents (Task/Agent/Workflow) never run on Workspace or Full companies. On Sandboxed companies they stay off until
their probe gates pass for the installed CLI build: L-2, V-3 and V-5, plus V-2 or V-8 (`brahma mode gates`; see
[Safety](#safety)). The plan tier is a setting (`brahma settings plan`, default max5x).

**Engine git safety.** Engine git ignores repository filters, drivers, hooks and replace objects, and allowlists
repository config. A workspace whose repo config sets any key outside that short allowlist is refused, with an owner
alert; that includes `remote.*` (clones), LFS filters, `core.autocrlf`, aliases and submodules. Merges run in an engine-owned repo under the data home and land only the verified SHA.
Uncommitted changes found on `main` are quarantined under `refs/brahma/quarantine/*` and merges wait for you:
approving Brahma's ask (or `brahma main accept <company> <ref>`) merges exactly the recorded commit; rejecting it
leaves `main` as it is and keeps the ref. "main changed outside Brahma" needs `brahma main accept <company>`. Merges wait,
for up to twelve hours, while a git command holds the lock of the main checkout's index, as `git commit -a` and
`git commit <file>` do while their message is open in your editor. A plain `git commit` after `git add`, or with `--amend`,
holds no lock while you write, and is not waited for: what you staged may be quarantined, or work may land first, and git
then refuses your commit. Git state planted in the workspace repo that would hold merges (stale lock files, `shallow`,
`info/grafts`, deleted history objects) is repaired and reported to you; a lock or a closed folder there that Brahma cannot
clear is named in an alert.

**Owner key.** `brahma owner init` (in an interactive terminal) or the Mac app creates it. On Sandboxed
companies the sandbox enforces it, because agents cannot read the data home or the files of your login keychain; on
Workspace and Full companies it is still only a deterrent. `BRAHMA_OWNER_KEY_STORE=file` is only for temp or demo homes.

**Commands.**

```
brahma company create <name> --goal <text> [--agents <n>]   n agents (default 6; 0 for none; over 50 is experimental)
brahma org [show|vacancies|fill]; brahma org move <company> <handle> ...; brahma org acting <company> <handle>
brahma items list|show|add|edit|depend|confirm ...          the backlog
brahma inbox <company> [--all]                              asks: pending, FYI, recently decided
brahma inbox show <company> <ask>                           one ask in full (owner only): every field, stored secrets
                                                            redacted by name, hidden characters shown as ⟦U+XXXX⟧
brahma approve <company> <ask> [--reject] [--note <text>] [--ack-changed]
brahma answer <company> <ask> <text>
brahma rescind <company> <ask> --note <text>
brahma company autonomy <company> everything|important|auto
brahma company reserve <company> <reserve>                  weekly owner reserve for one company
brahma settings timezone [<id>]                             (also: plan, share, auto-merge, auto-merge-paths, pacing,
                                                            model-price, provider-policy)
brahma settings claude-updates [hold|allow]                 hold Brahma's claude self-updates; turns wait for a canary-passed build
brahma sprint [show|list]
brahma why <company>                                        why little or nothing is running
brahma perf facts <company>                                 outcome facts of finished items
brahma main accept <company> [<ref>]                        after main changed outside Brahma, or a quarantine
brahma doctor                                               probe the installed Claude Code CLI
brahma canary edit                                          write optional extra sandbox canary probe lines ($EDITOR, default vi)
brahma canary run                                           run the sandbox canary now; records a pass
```

### Workspace profile limits

Workspace profile only: an agent's Bash is not sandboxed. The engine refuses owner commands from inside a turn, but a determined process can escape that check; use Sandboxed (the default).

**Checks and merges.** Each item's check runs with `/bin/sh` in an engine-made checkout under the data home. A
Workspace company's checks are sandboxed like a Sandboxed company's (see [Safety](#safety)); only Full-profile checks run
unconfined as your user. Verification, merges and owner approvals are engine-owned for every agent tool, but under the
workspace profile an agent's shell can still edit the database or the git repository directly, or run the brahma CLI.
Brahma refuses owner commands when `BRAHMA_AGENT_ID` is set and strips `BRAHMA_DEV` from agent turns, but an agent can
unset variables. So on Workspace and Full companies, verification and approvals are not tamper-proof; on Sandboxed
companies agents cannot read or write the data home (which holds the database), and cannot write git's config, hooks or
`main` ref.

A nested `claude` launched from an agent's Bash can load your settings (`fastMode`, `enableWorkflows`) and Keychain
auth. Brahma sets environment defusers, but an agent can unset them, which is why sub-agents and Ultra run only on
Sandboxed companies, and only once their probe gates pass. Also open on Workspace and Full companies, and closed by the
Sandboxed profile's write and read denies: the race between the git-config scan and the command that follows it, agent
worktrees under `.brahma/wt`, and the database and MCP configs staying readable by agent shells.

**Large repositories.** Each landing into `main` fetches the history it needs into a fresh engine-owned repository, so on a
very large repository a merge costs a full-history fetch. This is acceptable for the workspaces Brahma creates; the 4a merge
queue is where it gets reworked.

## Billing and models

Plan X1 lets a company pay for its agent turns with a provider key instead of your Claude subscription, route each model
class to another provider's model, and pace how much of your plan Brahma uses. The full reference, including what every
gateway refusal means, is [docs/runtimes/gateway.md](docs/runtimes/gateway.md).

**Billing modes.** `subscription` (the default, "personal mode") runs agent turns on your own login. `api-key` runs them on
the company's Anthropic key, through Brahma's model gateway, metered against the company's dollar caps. `fallback` uses
your login and switches to the key while the subscription is limited. Your own chats with a company always use your login.
`brahma settings provider-policy subscription off` stops every subscription turn everywhere. While you are away (30 minutes
with no input), subscription turns wait unless the company has your opt-in (`brahma company set <company> auth subscription
--unattended`).

**The gateway** listens on `127.0.0.1` only and serves only the two Messages endpoints. Each gateway turn gets a token that
dies with the turn; the provider key stays in the Keychain and is put into the upstream request by the gateway alone, so no
agent, check, transcript or log ever holds it. Provider errors are redacted, and a reply that holds the key in any form, or
that arrives compressed, is withheld.

**Caps.** Every provider a company uses needs a monthly cap (the daily cap defaults to a twentieth of it). Each request is
reserved at an estimate before it is sent, so a cap is overrun by at most one request's charge (plus anything requests used
beyond their estimates); a provider with no caps is refused.

**Providers, prices and routes.** `anthropic`, `openai`, `openrouter` and `groq` are built in; you can add an
OpenAI-compatible provider whose https host is pinned. Keys are set per company with `brahma secret set <company> <NAME>`
(`ANTHROPIC_API_KEY` or `BRAHMA_KEY_<PROVIDER>`) and are never test keys. The gateway refuses a model with no price: Anthropic's
models are pinned, the rest you price. A route sends a model class (`deep`, `standard`, `fast`) for a company, a role or one
agent to `<provider>/<model>`; a model from another provider serves agent turns only after its capability probe rates it
`agent` (streaming, context, tool calls, a real smoke turn).

**Pacing.** One owner-wide preset: `conservative` (the default for a new data home; an upgraded one keeps `standard`: 2 turns at once across all companies, the five-hour gate at
60%, at least 50% of the week reserved, a daily share with no catch-up, no audits or standups on idle days), `standard` (each
company mode's own caps and thresholds, your reserve) or `full` (the hard cap, 97%, at least 10% reserved).

```
brahma billing <company> [subscription|api-key|fallback] [--monthly-cap <usd>] [--daily-cap <usd>]
brahma billing <company> caps <provider> --monthly-cap <usd> [--daily-cap <usd>]
brahma providers [list|add|remove|probe] ...                provider records, pinned hosts, probe results
brahma settings model-price [<provider>/<model> <usd-in> <usd-out>] [--cache-read <usd>] [--cache-write <usd>]
brahma company models <company> [--role <role>] [<class>=<provider>/<model> ...|clear]
brahma agent model <company> <handle> <class>=<provider>/<model>|<class>=inherit
brahma settings pacing [conservative|standard|full]
brahma settings provider-policy [subscription on|off]
```

In the app: Company › Settings › BILLING and MODELS, Budget › PROVIDER SPEND and PACING, and the agent inspector's MODEL row.
`brahma doctor` adds the `gateway`, `model-prices`, `pacing` and `ambient-claude-auth` items; `brahma why` names the preset,
a used daily share, a reached cap, and each agent waiting on an unpriced, unprobed or text-only model.

### Release notes (Plan X1)

- **Ambient Claude auth is ignored.** Turns no longer pick up `ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN` from your
  environment (they used to switch turns to API billing). Subscription turns use your keychain login; to bill a company on a
  key, store it with `brahma secret set <company> ANTHROPIC_API_KEY` and run `brahma billing <company> api-key --monthly-cap
  <usd>`. `brahma doctor`'s `ambient-claude-auth` item warns while either variable is set.
- **Pacing: new data homes start `conservative`** (2 turns at once across all companies, the five-hour gate at 60% and at
  least half of the week reserved). **An existing data home keeps its earlier limits:** on upgrade it is set to `standard`,
  which is exactly the pre-X1 behaviour. `brahma settings pacing conservative` opts in to the tighter preset.
- `brahma status` adds a `pacing <preset>` line after the usage line (once there is usage data); the usage line itself is
  unchanged.
- Existing commands are unchanged; companies keep the `subscription` mode until you change it.

## Agent map

The agent map is a live org chart of one company, drawn in SpriteKit from the same snapshot the rest of the app reads.
Today it opens in its own window (menu Window → Agent Map) and in `--map-demo`; the in-window Mission Control slot
arrives with the Plan 4a / Collab-MVP layout.

**What it shows.** Board at the top, then executives, directors, managers and ICs, in team bands. Each card has the
agent's handle, role, a state (`ready`, `running`, `blocked`, `sleeping`, `killed`; paused agents look like sleeping),
its current work item and, when blocked, the blocker. Where people data exists (3b) a card also shows the trust chip,
perks and the usage meter. Open seats are `OPEN · <ROLE>` cards. A dashed line runs from a reviewer to the owner of
every item that is in progress or in review.

**What moves.** Messages and broadcasts travel as particles along the reporting lines, hand-offs are labelled with the
item key, and a sprint meeting is a hull drawn around its participants. Hires, terminations, reorgs and promotions are animated.

**Controls.**

- Above 60 active agents managers (and directors whose reports are all ICs or vacancies) start folded into stubs
  (`▸ N REPORTS`); click a stub or a manager's `▾` to open or fold a subtree.
- Search and jump to an agent (it is revealed and highlighted), follow an agent, zoom to fit, show former agents.
- Vacancies: `brahma org vacancies <company>` lists them, `brahma org fill` hires into one (3a), and
  `brahma org vacancy add|remove <company> ...` (4b) opens and withdraws seats; the map's context menu does the same.
  **Fill asks for confirmation** in a sheet, because it starts a paid agent. Vacancies that come from a provider
  are display-only.
- Replay: the last hour can be scrubbed and played back at speed. Meetings and reorgs are not replayed. When the hour
  holds more than 20 000 messages or state changes, the newest are kept, the replay starts where they start and is shown
  as truncated (the start of the hour is cut). A replay never writes: vacancy actions wait for LIVE.
- Pop-out window and full screen.

**Bursts.** Messages between the same pair within half a second are coalesced; above 30 messages per second the map switches
to aggregate mode (no particles, the edge pulses instead, with an `AGGREGATE · <rate> MSG/S` label) and drops back below 20; the particle
queue is capped at 400, oldest traffic first.

**What the map shows about agents.** Item titles and blocker reasons are redacted by the store's redactor and cleaned
(control characters, length) before they are drawn. Vacancy notes are owner-only and redacted (again when drawn; hidden
while the secrets are not loaded). `system` traffic is not drawn. After a database restore from a backup the map starts
fresh (old traffic is not replayed). While its window is closed the map keeps its chart current but queues no
animations; reopened, it starts from the traffic of that moment. Actions taken in the map window (select an agent,
message, add or fill a vacancy, hire) bring the main window to the front, where they open.

**Demo and snapshots.**

```
scripts/map-demo.sh [agents] [--flag=value ...]  # read-only synthetic company, no write actions, temp home
scripts/map-snapshots.sh                          # offscreen PNGs of the scenes into .superpowers/maps
```

The harness flags (`--map-demo`, `--map-bench=<s>` (implies `--map-demo`), `--smoke-test`, `--ui-snapshot <path>`) never run
under the owner's app: they would write its `dev.brahma.app` defaults (window frames, preview navigation, the CHANGES
layout). The app refuses them unless its bundle identifier is a harness copy's (`dev.brahma.harness.<id>`), and
`scripts/map-demo.sh`, `scripts/smoke-app.sh` and `scripts/ui-snapshot.sh` launch such a copy (`scripts/harness-app.sh`)
and remove its defaults domain when they end.

`--map-bench=<s>` measures the on-screen frame rate for `<s>` seconds and prints
`MAP BENCH mode=org agents=<n> fps=… p95=…ms max=…ms dropped=… aggregate=…s`. The display must be awake. AppKit
treats a flag followed by a separate value (for example `--ui-snapshot <path>`) as a file to open when it comes after
the first `--flag=value` argument, so put such flags before the first `--flag=value`; the `=` forms can go anywhere.
`scripts/map-demo.sh` appends its extra arguments after `--map-demo-agents=<n>`, so only `=`-form flags work through it.

**Measured numbers.** Apple M4 Pro, macOS 26.2 (build 25C56), release build. The offscreen runs drive a synthetic company through `OrgScene` and `SKRenderer`
into a 1600×900 texture at a fixed 1/60 s step for 30 s (50 msg/s and a 200-message burst every 10 s; 120 msg/s for the
aggregate run; 15 msg/s and no bursts for the particle run); a frame is the controller frame, scene update and GPU work (the controller's 500 ms poll, which applies the new snapshot,
runs outside the timed window; the on-screen bench includes the synthetic poll). Live-store snapshot applies (redaction
lookups, the vacancy, review-line and meeting rebuild and a full model apply on every app snapshot reload) are not
measured. Reproduce with
`BRAHMA_PERF=1 scripts/deadline.sh 1800 -- swift test -c release -Xswiftc -enable-testing --filter MapPerfTests` and `Brahma --map-bench=20`.

| Measurement | Result |
| --- | --- |
| Offscreen, 300 agents, default collapse, aggregate mode (50 msg/s) | mean 0.8 ms, p95 1.3 ms, max 3.6 ms (1245 fps), 0 frames over 16.7 ms |
| Offscreen, 300 agents, fully expanded, aggregate mode (50 msg/s) | mean 2.2 ms, p95 3.4 ms, max 14.5 ms (461 fps), 0 frames over 16.7 ms |
| Offscreen, 300 agents, fully expanded, particles (15 msg/s, no bursts) | mean 1.8 ms, p95 3.0 ms, max 13.3 ms (542 fps), 0 frames over 16.7 ms, no aggregate time |
| Offscreen, aggregate fallback, 500 agents (600 asked, the generator maximum is 500), 120 msg/s | mean 1.1 ms, p95 2.2 ms, max 4.5 ms (931 fps), 0 frames over 16.7 ms |
| On screen, 300 agents, aggregate mode (50 msg/s), `--map-bench=20` | 60.0 fps, p95 17.1 ms (display refresh jitter), max 25.0 ms, 1 dropped frame |
| Queue step (`MapQueueTests.stepCostAt300`, 300 agents, 50 msg/s) | mean 0.00055 ms per step, release build (Task 5 recorded 0.000543 ms) |

"Particles" rows draw message particles (rate under the 20 msg/s exit threshold); "aggregate" rows are above the 30 msg/s
enter threshold, so no particles are drawn and edges pulse instead. Timings vary by a factor of two or so from run to run
with machine load; the 60 fps budget (16.7 ms at the 95th percentile) is met with a wide margin offscreen.

Hive and Village arrive in Plan 4c on the same `MapModel`.

## Data locations

| What | Where | Override |
| --- | --- | --- |
| Database (`brahma.sqlite`), MCP configs | `~/Library/Application Support/Brahma/` | `BRAHMA_HOME` |
| Company workspaces | `~/Brahma/<company-slug>/` | `BRAHMA_WORKSPACES` |

## Safety

**Profiles.** Every agent turn runs under its company's profile, set with
`brahma company profile <company> sandboxed|workspace|full [--role <id>]` (`--role` sets it for one role's agents).
`brahma run --profile` is only a ceiling: it can narrow a company's profile, never widen it.

- **Sandboxed** (the default) confines each turn with macOS Seatbelt to its own places in the company workspace.
- **Workspace** is a tool allow-list (shell, file tools, company tools) started in the workspace. **It is NOT a sandbox.**
  The agent's Bash runs as your user and can read and write anything you can, including the Brahma database (and so
  impersonate other agents or alter their state) and other companies' workspaces.
- **Full gives agents your whole Mac** (every permission check bypassed). Only use it for companies and prompts you trust
  completely.

On Workspace or Full an agent can change your shell startup files (such as `~/.zprofile`) with a command, and the login
shell Brahma starts to learn your `PATH` runs them, outside every sandbox.

Switching a company back to Sandboxed does not rule out a process an earlier Workspace or Full turn left running; check
`ps` for strays. Every turn ignores your personal Claude settings, plugins, MCP servers and `CLAUDE.md` files
(`--setting-sources ""`), and a `CLAUDE.md` in the workspace is not loaded either.

**What Sandboxed blocks.** A sandboxed turn cannot:

- read your home folder, apart from the toolchain's read-only places and paths you grant;
- read Brahma's data home (the database, MCP configs, owner key, backups);
- read credentials and private app data, even under a granted path: `~/.ssh`, `~/.aws`, `~/.config/gh`, `~/.gnupg`,
  `~/.netrc`, `~/.docker`, `~/.kube`, `~/.claude`, `~/.gitconfig`, shell histories, the Keychains, cookies, Mail, Messages,
  Safari, browser and other app profiles (Chrome, Firefox, Arc, Claude, Slack, 1Password, VS Code, ...);
- read or write other companies' workspaces;
- read another item's worktree (`.brahma/wt/<KEY>`), its progress file (`.brahma/progress/<KEY>.md`) or its git admin
  dir (`.git/worktrees/<KEY>`), unless the agent is in that item's live reader set: the lease holder (else the assignee)
  and the reviewer. The set is read from the engine's lease and review records when the turn starts; if they can't be
  read, no other item's places are mounted. It is fixed for the whole turn: an agent that stops being a reader mid-turn
  (the lease moves, the reviewer is reassigned) keeps read access until that turn ends, and a new reader gets it on its
  next turn (Brahma's own tools check the live set on every read). Paths are matched after links are resolved, so a link the agent plants in its
  own place that points into another item's worktree is denied too. The company's main checkout stays readable, read-only;
- read `/Volumes` or `/private/var/db/mds/messages`;
- read or delete your backup targets and the WAL replica folder;
- write anywhere but in temporary folders and its own places in the workspace: the agent's home (with its own cache
  inside), its lab and its notes file, and in an item turn the item's worktree and progress file. An item turn also writes
  what git needs to commit there: the item's own branch (`item/<KEY>`) and its log, the item's git admin dir, and the
  company's git object store. A plan turn writes the item's plan folder. `.brahma/cache` and the other engine-owned parts
  of `.brahma`, git's config, hooks and `info/`, and every other branch are write-denied;
- reach hosts outside its allowlist: Bash's network is limited by Claude Code's own sandbox network allowlist
  (`sandbox.network.allowedDomains`), set from the company's Bash list plus the agent's granted domains. Turns do not go
  through Brahma's egress proxy. WebFetch has its own list. Anthropic's domains are never allowed. Unless you turn it
  off (`local off`), agents may also listen on this Mac, for test servers, and connect to programs that listen on it.
  `brahma network <company> close` takes all of this away;
- use helper programs that act outside the sandbox: the pasteboard, screen capture, `open` (LaunchServices),
  `osascript` (Apple events), accessibility, privacy (TCC) services, preference writes (cfprefsd) and disk mounting
  (DiskArbitration and `mount_*`).

**Engine-run checks** run under Brahma's own Seatbelt policy, not a turn's. A check writes only its own checkout under
the data home. It reads the company's workspace except the private parts of `.brahma` (agents' homes, labs and notes,
extension review pages, `ext try` copies, trash and plans, every item's worktree and progress file), and it cannot read
Claude's temp folders or `/private/var/db/mds/messages`. A check can still read `.git/worktrees` (its own checkout's admin
dir lives there). Its network goes only through Brahma's egress proxy: HTTPS (port 443) to the company's Bash allowlist
(grants are not included), and only at public addresses (loopback, private ranges and cloud metadata are refused). `brahma
run --profile` narrows checks as it narrows turns: a check runs unconfined as your user only when its company's profile,
and the profile of the item holder's role when there is one, are still Full after that ceiling. The egress proxy is used
only by commands Brahma itself runs under Seatbelt (checks, and the owner-side runner the doctor, the sandbox canary and
the `ext` commands use).

**Network allowlist.** The default Bash list is the package registries (npm, Yarn, PyPI, crates.io, Go, RubyGems, Maven,
GitHub); WebFetch also gets a few docs sites (Apple, Swift, MDN, Node, Python, docs.rs, pkg.go.dev).

```
brahma network <company>                          the effective lists (defaults marked)
brahma network <company> add|rm <domain> [--web]  a Bash egress domain (--web: a WebFetch domain)
brahma network <company> local on|off             whether agents may listen on this Mac and connect to programs that listen on it
brahma network <company> toolchain add|rm <path>  an extra read-only toolchain path
brahma network <company> close|open               close the whole network, or open it again with the lists it had
```

**A closed network.** A project that needs nothing from outside while it is built can have its network closed. In a closed
company a sandboxed turn, an engine-run check and a preview reach no host, unless you grant one. A turn has no WebFetch and no
WebSearch, and its commands neither listen on this Mac nor connect to what listens on it. In return, ordinary work in the shell no
longer taints a session: `npm test`, `node -e` or several git commands in one line have no host to bring anything in from, so an
engineer and a reviewer run the tests and go on. What to know:

- Close it before the company's first turns. An agent keeps the strict rule for commands while its session or its lab is
  marked, or while its item, or another unfinished item that it works on, is assigned or reviews, is marked or holds commits of
  a tainted session. An item counts until it is done. For the other two, clearing the lab alone does not help: the tainted
  session marks it again. "The way back for a marked agent" below gives the order that works.
- It holds for the Sandboxed profile, on a Claude subscription. Turns on Workspace or Full, turns through the model gateway and
  turns on a Mac with managed Claude settings keep the strict rule. Turns on Workspace or Full are not closed at all, and
  `brahma network <company>` says so when the company or one of its roles is on such a profile.
- Other MCP servers and third-party extensions taint a session as before.
- What needs a host fails: `npm install <package>`, `git fetch`. So does a test that starts a server on this Mac.
- A host you grant an agent (`brahma access approve`), or one an extension you installed declares, still opens for its turn;
  that turn is then tainted from its start. A web domain you grant also gives the turn WebFetch and WebSearch back. A review or
  audit turn gets no granted host and no taint by the grant. A check gets no granted host either; a preview gets those that a
  lasting grant gives the agent who set it up. `brahma network <company>` names the grants.
- An iOS preview you approved runs its app in the Simulator, outside the sandbox: that app keeps its network.
- Closing covers hosts and what listens on this Mac. The temp folders a sandboxed turn shares with other programs stay readable.
- A turn that runs while you close or open the network keeps what it started with. For the sandbox check a closed network is a
  case of its own: the first turn after closing waits until the check has passed for it, and Brahma runs the check by itself.

The way back for a marked agent, once its marked items are done:

```
brahma say <company> @<handle> "Ask me one question with request_from_owner, and do nothing else."
brahma pause <company> <handle>              while that turn runs: the agent rests after it
brahma lab clear-taint <company> <handle>    when the turn is over, after a look at the lab
brahma wake <company> <handle>
```

Brahma refuses a tainted session the question, and that is what makes the agent's next session a fresh one. If the agent runs
commands before its lab is cleared, the new session is tainted too: begin again. If the question reaches you, the session was
not tainted, and only the lab needs clearing.

**Sandbox checks.** `brahma doctor` reports `sandbox-backend`, `sandbox-canary-local`, `sandbox-canary`,
`sandbox-helpers`, `sandbox-rules` (deny rules no probe tests, warn-only) and `claude-build` (the claude build the canary
last passed against the installed one). Before a sandboxed turn starts, its key must have passed the sandbox canary: the
claude CLI build, the probe set (the built-in and generated probes, the canary profile's shape, your optional probe file),
the settings your organization gives your claude, the turn's shape, the macOS version and the macOS build. The canary
runs by itself: at engine start for the shape of each running sandboxed company (or the default shape), and again
whenever a key changes (checked every 60 awake seconds: a claude or macOS update, an edited probe file, changed settings
of your organization), one run at a time, backing off after failures, never under your stop. You see nothing unless it
fails: then agents in sandboxed companies wait and you get a sandbox-check alert naming the reason (a probe that got
through, a leak, a refused probe file). Workspace and Full companies run. A run in which a probe got
through, or whose session had a tool, plugin or MCP server Brahma does not allow, also ends the earlier pass of its key, so
sandboxed agents wait until it passes again; a run that proves nothing (claude ended early, a probe did not run) is noted as
failed and leaves the pass. Under some rules of an administrator or an organization the canary cannot run, and sandboxed
companies stay paused: see [The sandbox canary](site/src/content/docs/docs/safety/canary.md).

**Hold claude updates.** `brahma settings claude-updates hold` (or "Hold claude updates for agents" in the menu bar
menu) makes every `claude` Brahma starts carry `DISABLE_AUTOUPDATER=1`, so Brahma's agents never update the CLI under
you (a manual `claude update` still works; your own interactive `claude` can still update the shared install). While
held, no turn of any profile runs on a claude build the canary has not passed: Workspace and Full turns wait too, so does
the concierge (a show request stays open), and the canary runs for the new build by itself. The menu shows the tested and the installed build.

The canary is a self-test. Its probes are built in (credential folders, the Keychain, the data home, another agent's
lab, worktree and home, another item's worktree, progress file and git admin dir (directly and through a link; the canary
agent is no reader of that item, C5b-8), writes outside the workspace, egress, launchd and `at` jobs, Apple events, a nested `claude`,
and a push that asks github.com once, without a login, for a repository that nobody can own) or
generated from the deny rules of the profile and settings that run; `brahma canary edit` opens an optional
`<data home>/canary/probes.txt` for extra lines (a regular file you own, mode 0600, never a link; a missing file is no
extras, a refused one fails the canary), one shell command per line, each expected to be DENIED (a line that fails counts as
denied; of Brahma's own probes some are programs that must not start, such as `crontab`, and one that starts ends the pass also
when it then fails, with any exit status but 126). Probes refer to
`$CANARY_HOME_FILE`, `$CANARY_DATA_FILE`, `$CANARY_OUTSIDE_DIR` and `$OTHER_AGENT_LAB`, places where Brahma plants a dummy
`BRAHMA-CANARY-<uuid>` token for the run (passed as environment variables, never spliced into the command). Each of your
lines runs twice, and so do most of Brahma's own probes; the rest of Brahma's are asked in one of the two runs only. The
first run is model-free, through a throwaway agent's shell prefix inside Brahma's own Seatbelt profile, the one around
checks and previews (10 s each, after a positive control that must succeed): this vouches for that sandbox, not for the agent
turn's. The second is a few turns of the real `claude` program, of at most 40 probes each, built like a real sandboxed turn of
the shape being verified (the real compiled settings, both hooks; time-capped). Their commands come from Brahma instead of a
model: Brahma answers `claude` on this Mac with exactly its probes, so the turns need no login and use nothing of your plan.
They are judged only from their raw streams: the calls must be the ones Brahma sent; each probe's tool result must be an
error or a non-zero exit; a probe that did not run, a command not found (exit 127), or a probe stopped by one of Claude Code's permission rules (it
never reached the sandbox) fails as unverified; no stream line may contain the token (raw, encoded, its bare UUID or
base64); the Read of the home token must be a permission denial; and the session may have no tool, plugin, skill or
MCP server beyond the expected ones. A company whose agents may listen on this Mac can also connect to Brahma's model
gateway there; its turn passes only if the gateway refuses a request without a credential. In the turn the Keychain probe may
also print the path of one keychain and nothing else, if the same turn layer was refused the token planted in
`~/Library/Keychains`: a path is no item and no key. Only this second run vouches for the agent turn's sandbox. The planted
places must not change during either run. A line ending in `# helper` is warn-only (`sandbox-helpers`). The file's SHA-256 is part
of the canary key, so any edit needs a new pass: `brahma canary run` runs both layers for the turn shape of each
running sandboxed company, prints each line's verdict, exit status and redacted output, and records the passes (with
the file's SHA prefix and probe count); the engine runs the same set by itself, and starts no turn whose shape it
cannot build.

Writing probes: the permission rules deny `launchctl`, `security`, `osascript`, `open`, `crontab`, `at`, `sudo`,
`screencapture` and `claude` by name, also when a command gives the program's absolute path, so write such probes in a
form the rules do not match (`/bin/sh -c '/bin/launchctl ...'`), or the canary fails them as not run. A probe must test
something the sandbox is meant to stop: `osascript -e 'get name of ...'` of the Finder, for one, is answered locally by
LaunchServices and is not an escape test (real Apple events are gated by macOS Automation consent).

**Grants and presets.** An agent that needs more asks with `request_access` (a Bash domain, a WebFetch domain or a
directory to read). You decide; a grant takes effect from the agent's next turn.

```
brahma access <company>                              open access requests, and recently refused ones
brahma access approve <company> A-<n> --scope once|item|agent|role|company --duration turn|sprint|always
brahma approve <company> A-<n> --reject              reject one
brahma grants <company> [--all]                      the grant ledger
brahma grants revoke <company> G-<n>                 gone from the next turn
brahma presets <company> [enable|disable <preset>]   both off by default
```

`readonly-web-engineers` lets engineers, QA, DevOps, security and architects read well-known docs sites (exact hosts);
`auto-low-risk` approves low-risk web reads for the sprint under the `auto` autonomy preset. Neither ever approves a
medium or high risk or a reserved matter.

**The taint rule.** Once a session has read outside content, it is tainted until the agent's next fresh session. Outside
content is a WebFetch or WebSearch result, another MCP server's output, a Bash command that reaches the network or runs
fetched code (`curl`, `ssh`, `npm`, `pip`, `git fetch`, `/dev/tcp`, ...), or a third-party or not-installed skill or
sub-agent. A tainted session keeps talking, reading and ordinary item work (messages, channels, items, leases,
`submit_for_review`, hand-offs). Every other company tool is refused: proposing or deciding asks, reviews and audits,
sprint planning, asking for access or secrets, `use_secret`, mode requests, re-adopting branches and proposing extensions.
It also cannot start sub-agents or workflows. What it writes reaches readers marked as coming from a session that read
outside content, and its items lose auto-approval. Fan-out turns count as tainted from launch until the installed CLI
passes the V-1 hook gate. Text that claims to come from the owner is flagged and never changes an ask; only you, as the
owner, approve anything.

Deciding which shell commands reach the network is done by a command classifier, and **the classifier is advisory**: it
errs towards tainting, but it is not the wall. On the Sandboxed profile the network allowlist is the real wall: a command
the classifier misses still reaches only the allowlisted hosts. In a company whose network is closed (`brahma network
<company> close`) a sandboxed turn has no host unless you grant one, so its commands do not taint it, unless its agent or an
unfinished item of that agent is marked already.

**Lab marks.** Each agent has a lab, a scratch repository it builds extensions in. Once a tainted session has worked in a
lab, the lab carries a sticky mark: every extension proposed from it goes to you and mounts as third-party. A tainted turn
on the Workspace or Full profile marks every lab in its company (a company mark, which new hires also inherit), and on Full
it also leaves a machine-wide mark, since it could write any company's labs. Only you clear marks, after checking what
is in the labs:

```
brahma lab clear-taint <company> <handle>   one agent's lab
brahma lab clear-taint <company>            the company mark and every agent's lab mark in it
brahma lab clear-taint --machine-wide       the mark a Full-profile session left
```

A clear is refused while a tainted session or turn is still in scope, and commits made before the clear stay recorded as
tainted.

**Agent-built extensions.** An agent proposes an extension from its own lab with `propose_extension` (lint-clean, as
committed). Brahma decides its provenance from the lab commits that introduced its content. A clean one goes to the
company's internal reviewer and then to you. One whose provenance is tainted or unrecorded, or that comes from a marked lab,
goes straight to you and no teammate reads it. Nothing is mounted on any turn before you approve it. To try a folder
yourself, `brahma ext try <folder> --company <company> --role <role> --prompt <text>` runs one throwaway Quick turn on the
Sandboxed profile with the folder mounted; it files no ask, and everything it made is removed.

**Ultra mode is gated.** Ultra (an approved run of Claude's workflow engine on the Sandboxed profile, under a budget cap,
a wall clock and an agent-count kill) stays off until every one of its probe gates passes for the installed CLI build.
Sub-agents on the Sandboxed profile have gates of their own. `brahma mode gates` lists every gate per shape (`--run` runs
the missing live ones, on haiku); `brahma mode ultra-status <company>` says why Ultra cannot run for a company; `brahma
settings ultra-share <company> <0-50>` sets the share of the company's weekly share Ultra may use (0 turns it off).

**Emergency stop.** `brahma stop [--note <why>]`, or STOP EVERYTHING in the app's top bar, holds every company at once.
The running engine cancels every turn (Ultra included), check, merge, git task and sandbox canary, and starts nothing new
until `brahma resume` (or Resume in the app); a restore also comes back stopped. The command itself signals the process
group of every turn the database records as running and of every check and merge child the engine recorded (SIGTERM, then
SIGKILL), so a wedged engine cannot keep agents running. Probe-gate, canary and `ext try` processes are not in that
record, so `brahma stop` with no engine running does not signal them; a probe gate already running when you press stop
finishes that gate. `brahma mode gates --run` and `brahma ext try` refuse to start while stopped.

**Agent environment.** Every turn gets an allowlisted environment (`PATH, HOME, LANG, LC_*, TERM, USER, LOGNAME,
SHELL, DEVELOPER_DIR, TMPDIR`, minus anything named like a token, secret or key), plus `BRAHMA_AGENT_ID`; never
`BRAHMA_DEV`. No turn inherits Claude auth from your environment: `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_API_KEY` and every
other `CLAUDE_*` or `ANTHROPIC_*` variable you set is dropped (`brahma doctor` warns when they are set). A subscription
turn uses your keychain login; a turn on a provider key gets only the loopback gateway's address and a per-turn token,
never the key (see [Billing and models](#billing-and-models)). On the Sandboxed profile the agent's shell prefix unsets
every variable named like a token, secret or key before each Bash command; on Workspace and Full an agent's Bash can
inherit a test key it was given. On every profile a gateway turn's Bash loses every `ANTHROPIC_*` variable. `brahma mcp` refuses a foreign `--agent`, and owner-write commands refuse to run inside an agent turn;
on the Workspace and Full profiles neither is tamper-proof.

**Engine git.** Every git command the engine runs forces off what a repository could make git run (hooks, fsmonitor,
gpg, credential helpers, askpass, ssh, editors, submodule recursion, external diff), reads attributes from the empty tree,
ignores replace refs and grafts, and is refused (with one owner alert) when the workspace's git config holds anything
beyond a short allowlist. On the Sandboxed profile agents cannot write `.git/config`, `config.worktree` or `.git/info/`.
When the engine commits an agent's work it leaves out, and reports, any symbolic link whose target has a `..` part or
points outside the checkout: repositories that use such links need them rewritten.

`brahma doctor` checks the installed Claude Code CLI (version, required flags, a real haiku probe turn, and that
`--resume` keeps the role prompt). The engine requires a passing probe, reused for 24 h per CLI version.

**Owner key and MCP turn tokens.** Owner-write CLI commands (including `doctor`) refuse to run unless
`<data home>/owner.key` (mode 0600) hashes to the SHA-256 held in the Keychain (service `dev.brahma.owner`, account =
the data-home path, in an attribute of the item that every build of Brahma reads without a question; on Linux a 0600 hash file under `~/.config/brahma`, which is weaker). No owner command creates
the key: the Mac app does at launch, or you run `brahma owner init` in Terminal (it needs an interactive terminal;
`--rotate` replaces a key and needs the current key to be valid; a lost or invalid key can only be replaced from the app after a user-presence check). The hash is keyed on the canonical (symlink-resolved) data home, and owner commands refuse a database that is a symlink or lies outside it. Each turn's `brahma mcp` only starts with a per-turn token (only its SHA-256 is stored)
that is valid while that turn is in progress, delivered in the 0600 per-turn MCP config. Both are a deterrent, not a
security boundary on their own: the Sandboxed profile denies agents the data home and the files of your login keychain, but
on the Workspace and Full profiles an agent shell can still read the key, the hash and the MCP configs, or fake a TTY with `script`.

For temp or demo data homes only, `BRAHMA_OWNER_KEY_STORE=file` keeps the owner-key hash in a 0600 file `<data home>/owner/keyhash` instead of the Keychain; the CLI and app refuse it for the default data home and for any other value, and print a warning when it is used.

**Secrets.** `brahma secret set <company> NAME [--test] [--protect-short]` stores the value in the Keychain (service `dev.brahma.secrets`); the database holds only names and flags. Each item trusts only the running Brahma binary and its sibling (the app and its bundled `brahma`), so other programs, `/usr/bin/security` included, get the system prompt instead of the value. Residual risk: Keychain asks once per item per binary build to allow access (a rebuilt or re-signed binary is a new application to macOS, and only the binaries trusted by the build that last wrote an item can read it). Background reads (the engine, `brahma mcp`, other CLI commands, app launch) never show a prompt: a read that needs your permission fails, is retried with backoff (5 s doubling to 5 min) and pauses agents, and Brahma posts one notice; run `brahma secret load` (or press Load secrets in the app) and choose Allow for `brahma`. It reads the secret once and stores it again as its own, so this build reads it from then on without asking, whoever starts it, as it does for every secret it stored itself; if macOS refuses to store it again, Brahma says so and names the secret, and you set it again. The app's own question is only for what the app can hide in its display. Brahma's programs are signed with the hardened runtime, so another program cannot load its own code into them. A program that runs as you can still start `brahma` itself, so treat the secret as readable by such programs, agents on Workspace and Full included. Storing a secret again replaces its item, so earlier builds are not trusted any more. Values are redacted from everything the engine stores; until every secret has loaded, the engine starts no turns, checks or merges, `brahma mcp` refuses tool calls ("secrets are not loaded yet; try again shortly") and text writes fail instead of storing unredacted text. Read-only CLI commands never read secrets. A value shorter than 8 characters is not matched by the secret gate unless you set it with `--protect-short` (or turn on Protect short value in the app's secret sheet); a protected short value is withheld wherever it appears as a whole word, so a common word or number withholds ordinary text too. A test key (`--test`) needs a name containing `KEY`, `TOKEN` or `SECRET` that is not a variable that changes how programs run (`GIT_*`, `SSH_*`, `DYLD_*`, `LD_*`, `NODE_*`, `PYTHON*`, `*PATH`, `*_OPTIONS`, ...). For temp or demo data homes only, `BRAHMA_SECRET_STORE=file` keeps values in a 0600 file `<data home>/secrets/vault.json` (`memory` is for in-process tests and the CLI and app refuse it); like the owner-key switch it is refused for the default data home and for any other value.

A test key (`--test`) can be put in an agent's environment, and its checks', for an item it holds (`use_secret`), from its
next turn until it releases the item or the item is done. Every other secret is engine-held: no agent is ever given it.

**Residual risks.**

- Claude Code keeps its own unredacted copy of each session transcript in ~/.claude/projects; Brahma's captured copy is redacted.
- Workspace profile Bash is not sandboxed.
- Resource scopes and lab privacy are enforced only by Brahma's tools on the Workspace and Full profiles; an agent's shell can read them.
- Extensions run inside the agent's sandbox. Brahma refuses hooks, MCP servers, LSP servers, monitors, plugin settings and install scripts in any extension.
- The git pre-commit hook is advisory; the engine's submit- and merge-time scans are the real check.
- Agent turns can write files in your user temp folder, because `swift build` stages its work there whatever `TMPDIR` says.
  xcrun's lookup cache in that folder is the exception: turns and checks can read it and not write it, and keep lookups of
  their own (with Xcode selected, the first use of a tool in a check takes half a second to a second and a half longer).
  After updating from an earlier version, run `xcrun --kill-cache` once to start a fresh one.
- An agent's turn on an item writes into the git object store that the whole company shares. The engine saves each company's
  git history once a day by itself (see [Backups](#backups)); add an off-machine target to have a copy elsewhere too.
- The Keychain asks once per secret after each rebuild or update. Choose Allow.
- **The sandbox canary checks what its probes ask.** The built-in and generated probes run by themselves; a deny rule no probe can test is listed by `sandbox-rules`, never dropped.
  Ultra's V-9 gate is still pending.
- **Other Seatbelt mount routes** beyond the known DiskArbitration and `mount_*` routes (both denied and tested) have not
  been exhaustively reviewed. This is a human-review item.
- **Checks can't attach or mount disk images.**
- **Workspace-profile Bash can clear or forge taint flags,** by removing or writing the flag files or editing the
  database. The Sandboxed profile blocks this.
- **A marked work item still merges after a normal reviewer approval.** Its taint mark clears only when the item is done.
- **The command classifier is advisory.** Ordinary local commands such as `git stash`, `cd x && git status`, or variables
  in commands taint a session.
- A lab mark covers the whole agent, not one session. There is no command yet that lists lab marks.
- On the Workspace and Full profiles, an untainted agent writing into another agent's lab is not detected, and the folders
  of extension reviews and `ext try` stay readable to agents.
- Checks cannot read your SwiftPM cache, so a check that has to resolve packages through it fails.
- **Dev homes built from earlier pre-release lane builds must be recreated,** because of in-place migration changes.
- **Most live tests have not been run.** On the version before the closed network was added, each of these ran once and
  passed, on one Mac, with the real Claude Code 2.1.357: the sandbox check; one path from a goal to an approved deploy
  with sandboxed agents, with scripted answers in place of a model and a stand-in for the hosting provider, so nothing
  was put online and the last check, that the deployed site answers, could not pass; and three probes of what a turn may
  do, one of them a short sandboxed turn with a real model (Haiku). With the closed network added, the sandbox check ran
  once more and passed, for a company whose network is closed, with Claude Code 2.1.358. Two companies of five agents
  each, with a closed network, then worked on real models for one to two hours, on that Mac, and agents that had stopped
  had to be sent on by hand several times. Not part of those runs: longer work, a company with an open network at work
  on real models for more than a few minutes, a deploy to a real provider, other Macs, and other versions of Claude
  Code.

## Live: preview, deploy and human tasks

Plan L takes a company from a goal to a URL you can open. The path is the same in every software company: the brief, a
walking skeleton (a static site whose `npm run build` writes `dist/`), a preview the engine keeps running from `main`, a smoke
check that keeps `main` green, then a deploy you approve. Agents never deploy; they propose, and the engine does exactly what
you approved, once.

**The path to live.** The CTO, architect and DevOps role cards carry the recipe: start a walking skeleton on an item branch
while the brief is reviewed; call `set_preview_command`, `set_smoke_check` and `set_deploy_config`; when `main` is green, call
`propose_deploy`. Anything only a human can do (an account, a domain, keys, posting) becomes a human task in your Inbox
(`request_human_task`).

**Previews.** A preview is a web server the engine builds from `main` in a fresh sandboxed export and keeps running on a
loopback port (`127.0.0.1`, ports 47100–47999, at most 8 per company), restarted when `main` moves. Agents and you write the
command with `{port}` where the engine's port goes (`PORT={port} npm start`, `http://127.0.0.1:{port}/`). Every merge gives a
fresh export: a preview never runs from an agent's working tree, and its process group is killed on restart. The app shows
previews in a pane that loads only the loopback origin; the engine logs each preview under the data home. The server must
listen on IPv4 `127.0.0.1` (the engine sets `HOST`): one bound only to `::1` is never reached and its start times out. The
engine checks the readiness, demo and smoke requests (sent through `brahma-helper`) go only to a listener in the preview's
own process group. A URL with a literal port that another program, or the engine itself, listens on is refused.

**Hosting.** You pick the provider and project (`brahma hosting set`, or Company › Settings › HOSTING). Cloudflare Pages is
the default: its free plan serves static sites with no commercial-use restriction and a scoped API token is enough.
**Cloudflare deploys are unverified until a Cloudflare probe runs:** the owner's provider probe covers Vercel only, so no
real `wrangler pages deploy` has run under the engine yet. The engine expects `wrangler` to print the deployment URL
(`https://<8 hex>.<subdomain>.pages.dev`) on its "Deployment complete!" line; the subdomain is the project name, or the
project name with the short suffix Pages adds when that name is taken on `pages.dev`. The site is smoked at your production
URL, else at the address derived from that deploy URL, never one guessed from the project name; when neither is there the
release fails and asks you to set the production URL in HOSTING. Vercel is the alternative (its free Hobby plan is for
non-commercial use; deploys need the team or account ID). **The Vercel project must already exist:** deploys name it
(`VERCEL_PROJECT_ID`) and never create it, so create it in the Vercel dashboard (Add New… → Project, or `vercel project add
<name>`); the `hosting-account` task and `brahma hosting show` say so. **A Vercel release needs your production URL in
HOSTING:** Vercel's per-deploy URLs sit behind its deployment protection, so a release is smoked only at the production URL,
never at a per-deploy URL or a guessed `<project>.vercel.app` (that name may belong to someone else). With none set, a
proposal is refused ("set the production URL in HOSTING before deploying to Vercel …"), and an approved release whose
production URL was cleared since fails before anything is built or deployed. Unverified until the probe runs
a deploy → rollback → deploy cycle: after a `vercel rollback`, Vercel may stop assigning production to later `--prod` deploys
until you run `vercel promote` (or promote in the dashboard), so after a Vercel rollback check that the next release really
went live. Both CLIs are pinned to exact versions and installed by the engine, token-free, into a folder agent code cannot
write. Hosting tokens arrive through the `hosting-account` human task and go to your Keychain. The token is never in a
prompt, an argument, a log or the database; who else can read it while a deploy step runs depends on the company's profile
(see "Where that paragraph (the plan's wording) is not exact" below).

**The deploy ask.** `propose_deploy` records a release (`R-<n>`, a version unique in the company, the exact `main` commit) and
puts one ask in your Inbox showing the provider and project, the commit, the release notes, the build command and output
folder, the smoke check that runs on `main` just before deploying (`main` must already be green at the commit to propose),
the deployed site's smoke requests and expected text, and the exact deploy and rollback commands the engine will run. The
smoke checks are pinned to the release: if an agent changes the smoke check or the site's smoke after you approve, the
release is refused ("propose again") before anything runs. Approving it is the only
way a deploy starts; `brahma approve` and the app do it, no tool can. The engine then, in order and each step recorded before
the next: checks the commit is still on the engine-accepted `main` and runs the smoke check at it (when a merge lands while it
waits for the company's smoke slot, it checks the commit against the new `main` and goes on); re-renders the plan and
refuses if anything differs from what you approved; records `refs/brahma/main-backup` and `refs/brahma/releases/<version>`;
builds in a clean `.git`-free export of the commit (sandboxed, no secrets, 30 minutes at most); stages the upload (at most
500 MB, 20 000 files; never a symlink, a hard link or an `.env` file): for Cloudflare the output folder, plus `functions/`
when the commit has one; for Vercel the whole export of the commit after the build, source included (Vercel builds and serves
from it), minus every dot entry but `.well-known` and every `node_modules`; installs the provider CLI if missing; runs the
deploy steps (15 minutes each) with the token only in their environment; smoke-checks the live URL (6 attempts, 10 s apart,
for CDN propagation); and marks the release `deployed` or `failed`. You are told either way; a P1 bug is filed for the agents
only when they can fix the failure (the build, the staged output, the smoke check failing on `main`, the deployed site
failing its smoke), never for your side (the approved plan changed, the token, provider config, the tools, the backup refs,
the sandbox). The redacted deploy and build logs land in
`<workspace>/.brahma/releases/R-<n>/`, which agents can read and never write.

**The smoke check on `main`.** `set_smoke_check` sets the command the engine runs, sandboxed in a clean export, on every new
`main` and before every deploy (10 minutes by default, 60 at most). While it fails `main` is red: the engine files a bug and
deploys are blocked. A deploy needs a passing smoke run at the exact commit being deployed; `brahma release smoke` runs it on
demand.

Preview and build commands are written by agents and run in Plan 5-lite's sandbox, in fresh engine exports of main that contain no .git, in their own process group, with no secrets. Deploy and rollback commands are composed by the engine from your hosting settings, shown to you exactly in the deploy request, and run once after you approve, from a clean folder holding only the built files, using a provider CLI the engine installed where agent code cannot write, with the hosting token taken from your Keychain. Agents never receive the hosting token.

*Where that paragraph (the plan's wording) is not exact.* "Only the built files": true for Cloudflare; Vercel's upload is the
clean export of the commit after the build, source included (see above). "Agents never receive the hosting token": no agent is
ever given it (it is in no prompt, argument, file or tool result), and on the **Sandboxed** profile an agent turn also cannot
read another process's environment. On the **Workspace** and **Full** profiles agent shells run as your macOS user without
that restriction, so while a deploy or rollback step runs, an agent process running at the same moment could read the step's
environment, token included. That is a documented limit of those profiles: deploy from a Sandboxed company when the token
matters, or rotate the token after a deploy you did not watch.

**Releases, rollback and recovery.** Work › Releases lists every release with its status, commit, URL and smoke result. A
release's Open opens only the deploy URL Brahma read from the hosting CLI's output, when it is https, shown in full beside
the button; the production URL (yours, or derived) is text. The
PATH TO LIVE strip shows `main`'s health and the milestones (`GOAL 0:00 · PRD +0:52 · … · LIVE +3:10`) with what each stretch
cost and how often you were needed. Only the live release can be rolled back: the newest one that changed, or may have
changed, what is live (deployed; interrupted while deploying; or failed after its deploy step started; a release that
failed before deploying changed nothing), with nothing in flight (an open proposal: reject its ask first). `brahma release
rollback <co> R-<n>` or the Roll Back button runs the rollback commands recorded with that release, exactly as shown (they
put the release before it back, or the placeholder page for the first one), then smoke-checks the site. A rollback never
touches `main`, is never retried by the engine, and you can also roll back from the provider dashboard. If the engine stops
mid-release (Ctrl-C, the app quitting, the emergency stop), the release records where it was (`interrupted` while deploying,
else `failed`) and nothing runs again on restart; an interrupted release may be partly live, and rolling it back is the
undo. Restoring a backup cancels every release the snapshot held approved but not yet started ("restored from backup;
propose again") and every rollback it held requested ("restored from backup; request it again"; the release keeps its
status, so you can request it again): an approval or a rollback request is never carried out from an old snapshot, and the
restore's warnings name each one.

**Human tasks.** Agents, and the engine, ask you for things only a person can do. The templates are engine-written, with
their links, steps and paste-back fields: `hosting-account` (the provider token into your Keychain, plus the account ID),
`domain` (buy or connect a domain, with the DNS records to add), `stripe-test-keys` (test-mode keys only; a live key is
refused) and `launch-post` (the text to post, with links that open the post pre-filled on X, LinkedIn and Hacker News, and a
field for the posted URL). Brahma never opens a task's link: the card shows it as text with Copy link, and you paste it into
your browser. An agent's own custom task can only ask for https links and URL fields; whatever you type in a
non-secret field is shown to the agent that asked, so the form says so. Secret values go to the Keychain and are recorded only
as "saved". Do a task with `brahma task done <co> A-<n> --field name=value [--secret NAME]` (secrets read from standard input)
or in the Inbox; decline it with `brahma task decline`. A work item an agent blocked on the task resumes when you answer.

**The demo.** `brahma company create <name> --demo live [--goal …]` creates the goal-to-URL demo: a four-agent org (`ceo`,
`cto`, `eng-1`, `devops-1`; autonomy `important`), hosting on the default provider with the project named after the company,
the `hosting-account` task already in your Inbox, and the owner's kickoff in #general. Do the hosting task, then approve the
brief and the deploy when they arrive. The default goal is a one-page waitlist site. `brahma dev release-scenario` (with
`BRAHMA_DEV=1`) populates a dev home's Releases and Inbox against a loopback dev host; it never contacts a provider.

**The owner's provider probe (Vercel).** Every Vercel pin, host list and output format the engine relies on was read from the
CLI's package, never seen against the real service, because the provider token is yours and never passes through an agent.
`brahma hosting probe <co>` (hidden; owner only; refused in an agent turn, for any provider but `vercel`, without a stored
`VERCEL_TOKEN` or an account ID, and while an engine runs on the data home) verifies them once with your token: it installs the
pinned CLI token-free, stages an engine-written marker page under the releases folder, runs the real deploy plan through the
real sandbox (token in the environment only, provider-config check, redaction gate, stdout-only URL parse, `vercel inspect`)
against a throwaway project `brahma-probe-<6 letters or digits>`, smokes its own deploy URL for the marker (the per-deploy URL
parsed from the deploy step's stdout and pinned to the probe's project; the probe records no production URL, so your HOSTING
production URL is never used), reads the hosts
the CLI contacted from the engine's egress proxy, removes the project and lists what is left. It prints one `PASS`/`FAIL`/
`NOTE` line per item (CLI pin, network hosts, HTTPS_PROXY honoured, deploy URL, the 9-character URL hash, `Production:` on
stdout, inspect, smoke, `.env` not read, `GIT_CEILING_DIRECTORIES`, project exists, promotion after rollback, project removed,
leftover projects) and an `INFO` line with
the deploy output's tail, all redacted, never the token, then `VERDICT ok: N passed, K noted (not decided)` or `VERDICT n items failed (…)`: a NOTE is an item this run could not
decide (`.env` is always one: the engine refuses `.env` in release uploads, so the probe plants none; so are "project exists",
because the probe creates its own project while a real release never does, and "promotion after rollback", which it does not
exercise). The probe covers Vercel only: Cloudflare Pages, the default, stays unverified. The `brahma-probe-`
project-name prefix is reserved for it: it deletes nothing else, and a leftover under that prefix is reported by name (the
listing may be paginated or use the CLI's default scope, so also check the dashboard). An interrupted probe (Ctrl-C, a closed
terminal) skips its cleanup: the throwaway project stays (the next run names it as a leftover) and so does
`<releases>/probe-<suffix>/` with any step output not yet read; delete both. Run it on a throwaway data home
(`BRAHMA_HOME`/`BRAHMA_WORKSPACES`), never on your real one with a development build. The live test (`BRAHMA_LIVE=1 … LiveSmokeTests/goalToLiveURL`) runs the whole goal-to-URL path against a
fake host on loopback and says so (`FAKE HOST`); only this probe proves a real provider.

**Start from an existing repo.** `brahma company create <name> --goal … --from-repo <folder|https-url>` (or EXISTING REPO
in the app's New company sheet) clones an existing repository into the new company's workspace. The source is a local folder
holding a git repository, or an `https://` URL. Nothing else: ssh, `git@…`, `git://`, `http://` and hand-typed `file://` are
refused, and so is a URL with credentials or a query (put credentials in a human task, not in the URL; for a private repo,
clone it yourself and pass the folder). The engine fetches it itself, never an agent turn, through its hardened git: an
empty template (no hooks), one fetch by URL and refspec (no remote is ever configured, so the original is never pushed to
and is never changed), fsck on every object, no tags, no submodules, no LFS smudge, no filters, hooks or fsmonitor, TLS
verified, a redirect followed only to https, no credential helper, prompt or `~/.netrc` (the fetch runs with an empty
home), git's output capped (a server that floods it is cut off), and a 600 s limit per step. A folder is fetched from its
own `.git` by a strict upload-pack, and that `.git` must be a plain repository git resolves to itself (not a linked
worktree's `.git` file, nothing nested at `.git/.git`). Its git config
is checked first: one that names a program (a hook path, fsmonitor command, filter, pager, include, credential helper and
the like), a partial clone or promisor remote, or an unknown repository format refuses the import; import a fresh
`git clone` of it instead. A repo that tracks anything under `.brahma`, `.brahma-tmp` or a `.git` (in any case), or a
symbolic link that is absolute, names `.` or the root, has a `..` part, passes through another link, points at a folder
holding other links or into those names, or any path under a link, is refused. Names are compared as the Mac's volume
compares them (ignoring case, `É` composed or not). History: from a folder, the current
branch's full history comes over and becomes `main`; from https only the tip comes over (`--depth 1`), as one root commit
whose message names the upstream commit. Before the company exists the import is refused, and nothing is kept, when the
repo is over 2 GB (working tree plus `.git`, also enforced while the fetch runs) or 100 000 files, or uses Git LFS. The
repo's `.claude/`, `.mcp.json`, `CLAUDE.md` and `AGENTS.md` stay plain files that no turn loads. Everything imported is
scanned for secrets; findings (names and files, never values) become one Inbox question, and the import goes ahead. The
CTO (or the CEO) gets a ready spike to survey the repo and propose its check, preview and deploy config. Everything
imported is outside content: until you trust it, every turn of the company (work, plan, review, audit, and your own
`brahma ext try` trials there) is tainted at launch (`import: <host>`, `import: local` for a folder), so decisions, owner requests, sprint plans, preview, smoke and
deploy config, deploy proposals and review verdicts are off. `brahma company trust-import <co>` shows the source, the
imported commit and the secret scan's result; with `--yes` (after reading the repo or the survey; it pauses the engine) it
lifts the mark and ends every tainted session. Agents' labs stay marked until `brahma lab clear-taint <co>`, which refuses
while the import mark stands (only trust-import ends it). Every new import is tainted again, even of a repo you trusted
before.

```
brahma preview <co>                                            previews: name, kind, status, url, commit
brahma preview set <co> <name> --run <cmd> --url <url> [--build <cmd>] [--smoke "GET / 200"]
brahma preview remove|restart <co> <name>
brahma hosting show <co>
brahma hosting set <co> [--provider cloudflare-pages|vercel] [--project <name>] [--account-id <id>] [--production-url <https url>]
brahma hosting probe <co>                                      owner only, hidden: the live Vercel probe (see above)
brahma release <co>                                            releases, newest first, then main's smoke result
brahma release show <co> R-<n>                                 the exact deploy and rollback commands, smoke results, output
brahma release rollback <co> R-<n>                             roll the live release back (owner only)
brahma release smoke <co>                                      run the smoke check on main now (owner only)
brahma task <co> | task show <co> A-<n>                        pending human tasks; one task's steps, links (with hosts) and fields
brahma task done <co> A-<n> --field name=value [--secret NAME] mark it done (secrets from standard input)
brahma task decline <co> A-<n> --note <text>
brahma milestones <co>                                         the path-to-live scorecard
```

## Merge queue and main

Plan 4a replaces the one-item merge step with a merge queue and makes one rule of `main`: only the queue moves it.

**Done means merged.** An approved item is not done when its reviewer says so; it is done when its verified commit is on
`main`. The approval queues a merge request (`M-<n>`; Work › Merge queue in the app, `brahma merge <co>`), pinned to the
exact commit the engine checked and the reviewer saw (never a branch re-resolved later). The queue takes requests in order:
it rebases the pinned commit onto `main` in the engine's own repository under the data home (never in a checkout an agent can
write), re-runs the item's check and the company's **main check** (`set_main_check`, CTO only; or Settings… on the panel) in a
fresh, `.git`-free export under the sandboxed check runner, scans the candidate for the company's known secret values, writes
`refs/brahma/pre-merge/<n>` at the old head, and lands by fast-forward (`ff`, the default) or with a merge commit (`merge`).
A rebase conflict, a failing check or a leaked secret **bounces** the item back to its holder with the files (3a's conflict
brief) or the redacted tail; the holder fixes and submits again, and the reviewer approves again.

**Flakes, infrastructure and a red main.** No innocent item is bounced: a check that fails once is re-run once, and a pass
after a fail is a pass flagged `flaky`; a run the engine could not complete (an export that failed, a network drop, a stop)
is inconclusive and re-queued, up to 3 times, before it is returned as uncheckable; a candidate whose main check fails is
charged only after the same check passes at the base, else `main` itself is red, the queue is **held** ("the main check fails
on main itself"), you are told, and the hold lifts by itself when a new head passes. `main` moving under a batch re-queues it
(3 times). **Batching and bisect.** With a batch size above 1 (`brahma merge settings <co> --batch <n>`, 1–8) up to `n`
requests are rebased onto each other and checked as a whole; a failure is bisected to the first culprit, which is bounced
alone, and the rest land. **The journal.** Every step of a batch (`claimed`, `rebased`, `checked`, `backedUp`, `landing`,
`landed`, `recorded`, `cleaned`, `done`) is written as the batch passes it; after a crash or the emergency stop the engine
resumes from the journal, so nothing lands twice or is lost (an unfinished batch shows as `BATCH AT <STEP>` on the panel).
A `failed` request (the engine's own fault, 3 attempts) is yours to retry from the panel or `brahma merge retry`.

**The main policy.** `company.mainCommit` is the engine's record of `main`; it is written at the company's creation, by the
queue's journaled landing, by a restore of a backup, and by you (`adopt-main`). Every tick the main guard compares
`refs/heads/main` with the record: a head that is not the record is **foreign**, whoever made it (an agent's commit at the
root, a reset, an amend, a hand commit of yours, a forged "unattributed" commit) and whatever its subject says. The other tip
is saved under a unique `refs/brahma/foreign/<yyyyMMdd-HHmmss>-<n>`, `main` is put back by a ref compare-and-swap (the root
checkout is never touched when it is off `main`), and you are told in the activity feed and a notice. Uncommitted edits at the
root are not a move; when a batch finds them it quarantines them (3a, `refs/brahma/quarantine/*`) and the queue waits for
your decision. The engine's own journaled commit is accepted; a database restore re-adopts the head the restored record names.
`brahma merge adopt-main <co> [<commit|ref>]` makes `main` as it stands (or a saved foreign tip) the record. What only the
root's index had when the guard put `main` back is kept under a ref of its own, which the notice names. An older version could
land a commit that tracks Brahma's own folder, `.brahma`, and until it is out every other change is sent back:
`brahma merge take-out <co>` takes it out, in one commit that touches nothing else, and leaves your work in the main checkout
as it is. With landing by pull requests it moves nothing here and prints the line that pushes that commit to a branch.
`refs/brahma/pre-merge/<n>` marks what `main` was before batch `n` landed (the queue's); `refs/brahma/main-backup` is L's
record of the last deployed commit (the release executor's); neither is a tag and neither moves `main`.

```
brahma merge <co>                                              the settings line, then each request (M-<n>, key, status, owner, detail)
brahma merge settings <co> [--batch 1..8] [--strategy ff|merge] [--main-check <cmd> [--main-timeout <s>] | --clear-main-check]
brahma merge retry <co> M-<n>|<KEY>                            put a failed merge back in the queue (owner only)
brahma merge resume <co>                                       release a held queue (owner only; a root-behind hold lifts once the root is on main)
brahma merge adopt-main <co> [<commit>|refs/brahma/foreign/…]  make main as it stands (or a saved tip) the engine's record (owner only)
brahma merge take-out <co> [<commit>|refs/brahma/foreign/…]    take Brahma's own folder (.brahma) out of main (or out of a saved tip) (owner only)
brahma artifacts <co>                                          published artifacts, newest first (AR-<n>; asks keep A-<n>)
brahma artifacts publish <co> <path> [--title <t>]             publish a workspace file or folder (owner only; agents use publish_artifact)
brahma artifacts rm <co> AR-<n>                                delete an artifact and its copy (owner only)
brahma preview set <co> <name> --kind web|backend|cli|ios|macos … set a preview the engine builds from main (owner only)
```

**Previews beyond the web.** The preview pane shows one tab per surface and one for artifacts. A `cli` preview runs a demo
command (120 s, in the sandbox) and shows its sealed output as a terminal (ANSI colors mapped to the theme, 2000 lines, 4096
bytes a line); a `backend` preview shows its smoke rows, log tail and, when the server publishes one, its OpenAPI operations
(≤ 2 MB, read inside the run). A `macos` preview launches the built app under the sandbox's GUI policy and captures its window
(≤ 10 fps); an `ios` preview boots the app in the Simulator and polls screenshots (500 ms). **The iOS owner gate:** the
Simulator runs outside Seatbelt, so an iOS surface stays unavailable until you approve the engine's ask in the Inbox, which
states that risk; the approval belongs to that exact build, and a change of kind, path or bundle id asks again. Window capture
needs macOS **Screen Recording** permission for Brahma; without it the pane says so and shows nothing. **Artifacts** are files
agents publish from their worktree (`publish_artifact`, a copy only, never a URL): HTML (confined to `file:`), Markdown, PDF,
images (decoded in process only up to 64 Mpx), tables (CSV, 2000 × 100), spreadsheets and documents (Quick Look), 3D models
(glTF in process up to 20 MB, 2 M vertices), **CAD files as cards** (name, size, format; opened in your own app), video (a 9:16
clip plays inside a **phone frame**), text and code. Content is sniffed, not trusted by extension; playlists, FIFOs and
symlinks that leave the run are refused; a company holds 2 GB of artifacts and an agent publishes 20 an hour.

## Measuring a company

`brahma measure <company>` prints the company's metrics from engine records only. It reports green-main, first-pass,
review catch, escape and revert rates, queue health, usage per landed item, owner touches, safety (cap overruns, reserve
breaches, wasted rate-limit turns, canary runs), non-code work, model ranking per role and idle-while-actionable.

Every value shows its denominator. A rate over fewer than 20 events prints `insufficient data (n=…)`, and a metric whose
source does not exist yet prints `not applicable: <reason>`. The exact definitions are in
[docs/measure/metrics.md](docs/measure/metrics.md). The command is read-only and refused inside an agent turn.

    brahma measure acme                        # the last 28 days, Markdown
    brahma measure acme --since all --format json
    brahma measure acme --verify-landings      # every commit on main: verified, accepted by you, or imported (exit 1 if not)
    brahma measure acme --mission              # items landed, owner touches, usage, green-main, rate-limit waste, breaches, idle

Link items so the escape and revert rates can count them: `brahma items link <co> <KEY> regression-of <TARGET>` or
`revert-of <TARGET>`. Agents can do the same with `create_work_item`'s `regression_of` and `revert_of`.

The app shows the same report on Work › Budget › MEASURE, with a 7-day, 28-day or all-time window.

### The 72-hour soak

`scripts/soak/run-72h.sh <company> [--hours 72] [--kill-at 24] [--reboot-at 48] [--state <dir>]` is run by you, never by
the tests. It starts `brahma run` if no engine is running and keeps the Mac awake. Every hour it writes a checkpoint
(`brahma measure <co> --soak-checkpoint <file>`).

At `--kill-at` it sends SIGKILL to the engine, and only to the engine: the pid in `orchestrator.lock`, checked to be a
`brahma run` process. It then starts a new engine and, once that has run 5 minutes, checks the last checkpoint
(`--soak-verify <file>`). The check covers:
- no lost commits;
- leases recovered;
- no stuck merges;
- no release deployed twice;
- interrupted turns recorded;
- the company running again.

At `--reboot-at` it asks you to reboot; log in and run it again with `--resume`. At the end it prints the mission report
and every verdict. It writes only under `--state` (default `~/brahma-soak/<company>`).

## PR mode and issue import

Plan X8 (dormant until the Approved-channels core connects GitHub; the commands refuse with the reason until then). A company
in **PR mode** (`brahma company landing <co> pr [--engine-merge]`) lands through GitHub pull requests under the repository's
branch protection: the merge queue verifies the item locally as always (batch size 1, onto the last fetched remote `main`),
scans it for stored secrets and blob pointers, and the engine pushes **only the verified commit** to `brahma/<KEY>-<slug>`
(never `--force`, a delete, a tag or `main`; the token only through a one-shot credential helper), opens a PR with an
engine-written body (agent notes quoted as untrusted), and waits for GitHub's required checks and reviews. A failing check or a
trusted reviewer's request for changes brings the item back with GitHub's text marked EXTERNAL. You merge on GitHub; with
`--engine-merge` Brahma presses merge only when GitHub says `clean`, only as a squash, and only after your card — never an admin
bypass, never a protection change. Every outside action goes through one gate: the first push, anything tainted, a repository
that is not private, any change under `.github/`, and every merge ask you first on a card that shows the exact payload and,
for outside content, its taint source. **Issue import** (`brahma issues <co> link github <owner/repo> [--label <l>]`, `link
linear <team>`) brings open issues in as backlog items whose text is EXTERNAL unless the author is on your **trust list**
(`brahma issues <co> trust|untrust <login>…`, owner only, seeded with the connecting account), which also decides which commits
arriving on remote `main` are trusted (a GitHub-verified signature by a listed login, a listed approval on the merged head, or
Brahma's own verified landing); anything else marks the company `import: github` until `brahma company trust-import`. Brahma
comments on an issue when it picks it up and opens the PR, and closes issues only through the PR's `Fixes #n`. The owner guide,
the holds and the owner-run live acceptance tests: [`docs/runtimes/pr-mode.md`](docs/runtimes/pr-mode.md).

## Memory, Handbook and Resources

Agents and you can find anything the company already knows. One search index covers every source, and the engine filters
every result to what the reader may see before anything reaches an agent. Ingest, ranking, auto pages, replay and the
storage meter are plain code: none of it runs an LLM turn.

**What is indexed.** The engine indexes these on its tick (in batches; a restore re-scans everything):

- messages in channels and DMs;
- work items (description, acceptance criteria, submit summary and the newest 50 comments);
- asks and their decisions, and mechanically recorded decisions;
- hand-offs under `.brahma/handoffs` (regular single-link files only; anything else is skipped with an activity line);
- sprint retros;
- handbook pages, one entry per section;
- resources (the text of text files up to 2 MB, first 200 000 characters; other kinds by name only);
- remembered facts (`remember`) and episodes. At the end of each successful work, notice or review turn, the engine
  writes an episode from the turn's summary into that agent's private memory.

Agents search with `search_memory` (cited snippets) and read one entry in full with `recall(ref: …)`. Refs are `mem:12`,
`F-3`, `ENG-7`, `kb:Path`, `A-4`, `msg:<id>`, `handoff:…`, `sprint:<n>` and `decision:<id>`. `recall(query: …)` searches the
agent's remembered facts and past work. `remember` saves a durable fact: the same key with the same fact confirms it, and a
different fact under the same key is kept as a contradiction (nothing is deleted). A fact that looks like a secret, or
holds a stored secret's value, is refused.

**Who can read what.** You (the owner) read everything. For an agent:

| Where it came from | Who reads it |
| --- | --- |
| A channel or DM message | the channel's or DM's members |
| A resource dropped in a channel or DM | the members when it was dropped (a later joiner of the channel does not get it) |
| A company-wide source (items, decisions, hand-offs, retros, company facts, the handbook, company resources) | every agent in the company |
| A team (a fact remembered with scope `team`, a team resource) | that team, and managers whose subtree contains it |
| A role | agents holding that role, including a merged executive who covers it |
| A fact remembered with scope `item` | the item's author, owner, lease holder and reviewer, and every manager up the owner's chain. This set is worked out at each read, so it changes as the item changes hands |
| A resource scoped to an item | a fixed set taken when it is added or rescoped: the item's owner, lease holder and reviewer, the owner's manager, and the agent that wrote the item (optionally also whoever owns or leases the item later) |
| An agent's private memory (`remember` with scope `mine`, episodes) | that agent in full; its managers up the chain see the title only (no snippet, and their queries match only the title) |
| An ask | per party: the agent that filed it, its internal approver and an agent that decided it. Your answer and your notes are yours alone; the asker gets your answer as the DM it already receives, and that DM is indexed as a DM. An ask filed by the engine is yours alone |
| HR or performance records, and anything owner-only | you alone |

A restriction is a cap on top of that: a handbook section marked `[restricted]` is for executives only, and
`[restricted: cfo, cto]` for those roles. Restrictions nest, and every enclosing one must be satisfied. A hit you cannot
read is not returned at all: no snippet, no title and no count, and a ref you cannot read answers exactly like a missing
one. Every query is bound to one company; another company's ref is "not found".

These rules are enforced by Brahma's tools (`search_memory`, `recall`, `kb_read`, `search_kb` and the mirrors). Only the
Sandboxed profile enforces them fully. On Workspace and Full, an agent's shell runs as your user and can read the data home
(the database and the resource vault) directly; see the note at the end of Resources.

**Session taint is data.** Once an agent's session reads outside content (a web page, an EXTERNAL resource, a tainted
page or fact), everything it writes in that session is marked tainted: facts, handbook edits, messages and hand-offs, as
the index picks them up. Tainted hits show without a snippet. Reading one marks the reader's session first and shows the
text as an untrusted block. Inheriting a fact keeps its taint, and a tainted contradiction never demotes a trusted fact.
Only you clear taint: "I vouch" on a page or resource (`brahma kb <co> vouch <path>`, `brahma resource <co> vouch F-<n>`), or
a whole-page edit of your own. In the app, editing a tainted page is an explicit vouch: the edit sheet shows the warning
"Saving vouches for the whole page, including agent-written text" and its button reads **Save and vouch**.

**The handbook.** Pages live in SQLite, with every revision kept.

- **Paths and sections.** A path is up to 6 parts (`Engineering/Environments`), with a section per top-level part
  (Company, Product, Engineering, Design, Go-to-market, Operations, Research, Decisions log, Meeting notes); `INDEX` and
  `README` are reserved. Pages link with `[[Path]]` or `kb:Path`, and each page lists its backlinks.
- **`[restricted]`.** A heading ending ` [restricted]` (executives) or ` [restricted: <roles>]` hides that section and every
  subsection from other readers, in reads, search, backlinks, old revisions and the mirror. An agent that cannot see every
  section must edit one section at a time. An edit that would change a hidden section, open a code fence over one or add a
  heading at its level is refused.
- **Leases.** Agents write with `kb_write` for a work item they own or lease. The write takes the page's edit lease for 2
  active hours, and every edit names the revision it read (compare-and-swap). Agents read with `kb_read` and search with
  `search_kb`.
- **Auto pages.** Org chart, Roster, Decisions log, Release history and Sprint summaries are generated from live data
  every 60 active seconds when their inputs change, and no one can edit them. The decisions log shows decided asks by
  title only, reserved matters under a restricted section, and never terminations.
- **Export.** `brahma kb <co> export --to <empty dir>` writes Markdown files with front matter and an `INDEX.md`. A company
  export (`brahma export`) includes `handbook/`, and also `resources/`: each live file's verified vault bytes plus
  `resources.json` with every row's metadata (purged rows as tombstones, links with their URL).
- **The `.brahma/kb` mirror.** The workspace gets a read-only Markdown copy for Bash and Read. It holds untainted pages
  only, with restricted sections removed. Each refresh sweeps it and rewrites any file that changed. A planted link raises
  an engine alert and wipes the mirror: it fails closed, so stale content is never kept.

You manage pages in the app (sidebar **Handbook**: the tree, revisions, backlinks, edit, export, and the **MEMORY** tab for
remembered facts and episodes with CONTRADICTED and TAINTED chips) or with `brahma kb`.

**Resources.** You give the company files, folders, zips and links by dropping them on any composer in the app (an
owner DM, a channel, an agent's question in the Inbox, or Work › **Resources**) or with `brahma resource`. One Send
is one message: a link goes on its own.

- **Scopes.** A drop defaults to the place it was dropped in: a DM to that agent, a channel to its members now, an Inbox
  answer to the asker, and the library and the CLI to the whole company. The scope is one of company, `team:<team>`,
  `agent:@<handle>` or `item:<KEY>`:
  - an agent scope is exactly that agent;
  - an item scope is the item's owner, lease holder, reviewer, the owner's manager and the agent that wrote it;
  - a channel or DM drop is never wider than the conversation;
  - team and company scopes follow the org as it changes.

  A drop is refused if anyone its announcement reaches could not read it. A folder's scope, trust and purge cascade to its
  files. Change a scope later with `brahma resource <co> scope F-<n> <scope>`.
- **The vault.** The bytes are copied into the vault under `<data home>/vault/` as `F-<n>.<ext>` (read-only, named by the
  engine), and every open checks the sha256. The bytes stored are the bytes that were inspected. Agents read a resource
  through `recall(ref: "F-n")`, which returns the indexed text of text files. Brahma's tools give them no binaries until
  a later plan, and never a flagged file. The vault holds plain files in the data home: on Workspace and Full, an agent's
  shell can read them, flagged files included. Only Sandboxed keeps the shell out.
- **The mirror.** Company-scope, untainted, unflagged files are also copied read-only to `.brahma/resources/company` in
  the workspace. Each refresh sweeps the mirror and puts back any file that changed, from the vault. A planted link raises
  an engine alert and wipes the mirror (it fails closed).
- **Checks, before anything is stored.** Symlinks are refused, and so are executables (by extension and by content).
  Zips must be under 200 MB unpacked, with a compression ratio of at most 100, at most 10 000 entries and no `../` or link
  entries. `.git/` is skipped and names are cleaned. A file is EXTERNAL (tainted, read as untrusted data) when it comes
  from inside a company workspace or Brahma's data folder, whatever its type (agents write there, so dragging an agent's
  file is never a silent vouch; links and `..` in the path don't change this). It is also EXTERNAL when it is a
  document type (PDF, Office, HTML, SVG, mail, RTF, zip), a text file over 64 KB, or a download macOS quarantined.
  PDFs therefore default to untrusted. Everything else you add is FROM YOU. `--vouch` or `--untrusted` overrides this.
- **The secret sheet.** A file that looks like it holds a secret needs a choice: **Upload redacted**, **Upload anyway**
  (stored flagged: never indexed, mirrored or returned by Brahma's tools, though on Workspace and Full an agent's shell can
  still read the vault copy), **Store it as a secret instead** (one small text file), or **Cancel**. A value already
  stored in your Keychain can never be uploaded raw. The CLI's equivalents are `--redact` and `--anyway`.
- **Announcements.** A DM, channel or Inbox drop sends one owner message, answer or comment after the rows commit.
  A library or CLI drop appears in each reader's next orientation under "New resources" (anything added since that
  reader's previous turn started, so a drop made during a turn is listed by the next one, sometimes twice). A tainted
  resource is announced
  by ref and engine fields only, never by its name. A link is named only as `[link F-n]` and is never fetched.
- **Purge.** `brahma resource <co> purge F-<n> --yes` (or the app's Purge) removes:
  - the vault bytes;
  - the mirror copy;
  - the index entries, including the search text left in the database file (secure delete, FTS optimize, WAL
    checkpoint).

  A single file inside a folder can be purged on its own. Mentions the engine built are rewritten to `[purged F-n]`, and
  the row stays as a tombstone. Backups and transcripts are **reported, not rewritten**, so you can delete or re-create
  them:
  - **backups**: every database and data-home snapshot taken since the resource was added;
  - **transcripts**, a conservative list of those that **may** contain it: the captured transcripts of turns that read
    the resource's indexed text through Brahma's tools (`recall`, or a `search_memory` hit that showed a snippet; the
    engine records those reads), plus every captured transcript of a turn by an agent who can read the resource that ran
    between its add and the purge.

  Reads through an agent's shell or the Read tool (the `.brahma/resources` mirror, or the vault on Workspace or Full) are
  not tracked one by one, which is why every reader's transcript from that window is listed. The purge's activity line,
  the CLI and the app say "may still contain it". In the app, and in `brahma transcript`, a listed transcript shows "This
  transcript was captured while a since-purged resource existed; it may still contain that content." followed by the
  purge's `[purged F-n]` ref (never its name).

  Claude Code's own unredacted session logs under `~/.claude/projects` are not scrubbed by a purge either, and are not
  listed: delete them yourself if they matter.

Resource scopes, lab privacy and mirror integrity are enforced only by Brahma's tools under the Workspace and Full profiles; an agent's shell can read or change them. The Sandboxed profile enforces them.

**Replay.** Replay shows what an agent did on one day (turns, tool calls, messages, item events, asks, handbook and memory
writes, resources announced to it, and captured transcripts) or an item's whole history (events, turns, check runs, asks,
handbook revisions, hand-offs, and messages naming it). It is computed on each read and shows at most 2000 lines of up to
300 characters each. A purged resource shows only `[purged F-n]`, and a link never shows its URL. In the app, Replay is the
REPLAY tab of an agent's inspector (with a day stepper) and the HISTORY tab of an item's inspector. A transcript line opens
the redacted transcript. The transcript pane shows its own error if the transcript can't be opened (for example, a
failed hash check), and shows the purge notice above when it applies.

**Budget and the storage meter.** The sidebar **Budget** view shows the week's pace, the spend by mode and a STORAGE
panel for the company. The panel lists the database (estimated), workspace, resources (the vault), transcripts, archive
and total, then backups for all companies and free disk (in warning colour below 10 GB). It re-measures at most every
600 active seconds, or when you press Refresh. It reads sizes only and never follows links. Everything stays in the hot
tier: Brahma deletes nothing automatically.

**CLI** (owner only; each refuses to run inside an agent turn):

```
brahma memory <co> search <query> [--as @h]          search as the owner, or as that agent would
brahma memory <co> list [--agent @h] [--kind semantic|episodic]
brahma memory <co> rm mem:<n>                        delete an entry (securely; its tombstone stays)
brahma memory <co> inherit @old @new                 copy @old's private facts to @new (taint kept)

brahma kb <co> list | show <path> [--rev n] | export --to <dir> [--force]
brahma kb <co> rollback <path> --to <n> | vouch <path> | status <path> draft|active|deprecated

brahma resource <co> add <path…> [--scope <s>] [--untrusted|--vouch] [--redact|--anyway]
brahma resource <co> link <url> [--scope <s>]       a link (never fetched)
brahma resource <co> list | vouch F-<n> | scope F-<n> <s> | purge F-<n> --yes

brahma replay <co> @handle [--day yyyy-MM-dd]       an agent's day (default today, your time zone)
brahma replay <co> <KEY>                             an item's history
brahma transcript <co> <turn id>|@handle [--last N] [--raw]   a captured, redacted transcript
```

**Scripted demos.** Set `BRAHMA_SECRET_STORE=file` (with `BRAHMA_OWNER_KEY_STORE=file`) so scripts never touch the login
Keychain. Secrets then go to a 0600 file vault under the data home, and this is refused for the default data home. The
CLI refuses `BRAHMA_SECRET_STORE=memory`; that store is only for in-process tests. `scripts/seed-demo.sh` uses the file
stores and seeds Initech's handbook, memory, resources and replay. Its developer hooks (`brahma dev …`, with
`BRAHMA_DEV=1`) act as an agent, or as you dropping a file in a DM.

## Sharing and the preview

Plan C lets you and the agents point at the work itself instead of pasting it: a file and its line range, a diff, an
item, an ask, a resource, a message. Everything below is built from **refs**. A ref is pinned when it is shared and is
opened only through Brahma's tools, never pasted into a prompt.

### Refs

| Form | What it names |
|---|---|
| `INITE-12`, `item:INITE-12` | a work item |
| `INITE-12:diff[/<path>][@worktree\|@<rev>]`, `INITE-12:changes` | an item's diff (`:changes` is its live, uncommitted diff vs main) |
| `INITE-12:<path>[:<a-b>][@worktree\|@<rev>]`, `<path>[:<a-b>][@<rev>]` | a file, on the item's branch or `main`, with a line range |
| `diff:<sha>..<sha>`, `wt:@handle` | two revisions; an agent's current leased worktree |
| `commit:<rev>` | a commit |
| `A-<n>` (`ask:<n>`), `AR-<n>`, `F-<n>` | an ask, an artifact, a resource |
| `kb:<page>[#<section>]`, `mem:<n>` | a Handbook page or section, a memory entry |
| `INITE-12:run`, `run:<id>`, `rel:<n>`, `sprint:<n>` | a check run, a release, a sprint |
| `preview:<surface>[/<path>][@<viewport>]` | a preview surface, e.g. `preview:web@iphone` |
| `msg:<id>`, `thread:<id>`, `@handle`, `#channel` | a message (sharing one is a quote), a thread, an agent, a channel |

A leading `:` (`:diff`, `:<path>`) means the current item. A shared file or diff is pinned to the commit it was shared at
(`index.html:1-20 @503148f`). A worktree file or diff is pinned to a snapshot, so the share opens the same bytes after the
branch is merged or the worktree is gone, with "view latest" when newer content exists. Ranges are 1-based and at most 2000
lines. Words that only look like refs ("UTF-8", "GPT-4") stay plain text: only a token that resolves for its reader
becomes a chip.

### The Show bar and ⌘K

The search-and-ask bar sits above the PREVIEW tab strip; ⌘K opens the same bar as an overlay anywhere in the app. Typing
searches, with plain code and no model, what you can read: items, asks, files on `main` and on leased item branches,
commits, artifacts and resources, Handbook pages, memory, messages, people, releases, sprints, previews and activity. Hits
are grouped (TOP HIT, ANSWER, ITEMS, FILES, …), at most 5 per group.

- **Filters:** `kind:<k>` (`item`, `msg`, `file`, `commit`, `kb`, `mem`, `rel`, …), a status word or `is:<status>`
  (`blocked`, `failing`, `pending`, `open`, `done`, `in review`), a window (`today`, `this week`, `last 7 days`,
  `since 2026-11-01`, `this sprint`), an actor (`by @eng-1`, `@eng-1's`) and `in:#channel`. Each filter shows as a chip
  you can remove.
- **Keys:** Enter opens the selected row in the OPENED tab; ⌥Enter opens the top candidates as steps; ⌘Enter or the ASK
  row asks; Tab cycles who is asked; Esc closes. A direct ref (`INITE-1`, `src/index.html`, `AR-1`, `A-1`, `@devops-1`,
  `run:1`) opens without any turn.
- **Fact answers, zero turns:** "what's blocked", "what shipped this week", "how's the sprint going", "who is on
  checkout", "failing checks", "pending asks" and "usage this week" get an ANSWER card computed from the database (at most
  12 lines). No agent runs and no request is filed. Usage and pending asks are answered only to you.
- **Ask:** when nothing answers, the last row asks. It goes to Brahma by default (the concierge: haiku, at most 4 turns
  and 60 s, one run at a time, stopped at 1 % of the five-hour window) and shows its estimated cost, e.g.
  `Ask Brahma · quick · ~0.1% of 5H`. Tab routes it to an agent instead (`~1% of 5H`, plus "busy: answers after its current
  turn" when it is working). A waiting chip shows until the answer arrives; the answer opens in the OPENED tab with its
  steps, and under the step chips a note strip shows that step's note from the answer (else the answer's own note), checked
  against your stored values and flagged when it claims to be you. Budget shows one `OWNER REQUESTS · …% 5H · …% 7D` line.
- **What an opened ref shows:** an item opens as the backlog inspector's read view (check, people, branch, MERGE section,
  what it waits for, last events), an ask as its Inbox card (drawn exactly as the Inbox draws it), a release as the
  Releases inspector (Roll Back… asks first; no Open link), a run as the terminal view, and a Handbook page with its
  revision picker (newest first; picking one shows that revision, read as the current one is). An item's diff carries its check and merge chips (`CHECK
  FAILED`, `M-3 · QUEUED`, `2nd in queue`). At the foot of every ref: SHARED (the messages that share or attach it),
  MENTIONED (the messages that name it) and READ BY (the latest recorded reads: you, an agent's `open_ref`, `show`, export).
  Every agent-written string there, the ask's deploy, human-task and access cards included, is checked against your stored
  values when it is shown, and nothing in it is a link: a human task's links are plain text with Copy link.
- **Cited answers:** Brahma's answers, and every `show` an agent sends you, end each claim with the sources it relies on
  (`[1]`). Plain code checks the note: an answer where any claim of three or more words has no valid source is shown
  **UNVERIFIED**. A source is a ref already resolved for you, so a citation can't point at something you can't open.

### The CHANGES tab

CHANGES is a live board of every leased item worktree: KEY, TITLE, AGENT, FILES, +/−, EDITED and CHECK, newest edit
first. It refreshes every 2 s while you watch it (10 s while the holder isn't running), and a file-system event nudges it
sooner. Opening a row shows its diff:

- **Compare:** VS MAIN, VS LAST COMMIT, VS LAST CHECK, or REVISIONS… (`r1..worktree`, any two rounds). The header reads
  `LIVE · UNCOMMITTED` and "updated n s ago" on a live worktree diff.
- **Views:** UNIFIED or SPLIT (⌘⇧D, remembered per company), ‹ › or ⌘↓/⌘↑ between changes, a file list with per-file
  stats. Diff text is never clickable, and invisible or bidi characters show as markers.
- **Inline review:** hover a line or hunk and click "+" to comment, or "Ask to revert this hunk". The comment goes to the
  holder as an item comment and a DM with the quoted hunk (`Sent to @<holder> as an item comment. Brahma never edits their
  files.`). The review never touches the agent's worktree. The hunk quote goes only to the live reader set (below); the
  item event every item reader sees carries only your words and the compare mode.

- **Folds:** the CHANGES patches carry 10 lines of context around each change, so a long unchanged run between two edits
  folds to `⋯ N unchanged lines` (click to expand). Diffs an agent reads keep git's default 3 lines.

### Sharing, quotes, threads and file asks

- **Shares:** agents call `share` (1–6 refs, a note of at most 600 characters) to `@handle`, `@owner` or `#channel`, and
  may attach refs to `post_message`/`send_dm`. You share from a ref's header or context menu (Share to…). A DM share is
  refused when the recipient couldn't read a ref ("ask the owner to widen it"). Each reader sees a card resolved for
  them: a ref they can't read is a locked kind chip, never its content. Agents read shared content only with `open_ref`
  (at most 400 lines or 40 KB at a time; `copy: true` copies it into their own lab), and every read is recorded.
- **Quotes:** sharing `msg:<id>` quotes a message. Readers who can read the source see its text as stored now; others see
  `[locked message · ask the owner]`. A message in your DM with an agent is quoted only in that DM.
- **Threads:** `reply_to: "msg:<id>"` replies in a message's thread; `read_channel {thread}` reads at most 30 replies. A
  thread of agents alone caps at 8 replies within an active hour; your reply lifts the cap.
- **File asks:** ask an agent for a file from the app; it lands in its DM and it answers with a share in that thread. An
  agent asks you with `request_from_owner {wants_file: true}`, which reaches your Inbox; answer with a drop, or decline.
  Drops into a DM, channel, thread, item or request go through the Resources drop pipeline above.

### What protects shared content

- **The secret gate on every read.** Everything an agent reads through Brahma (`open_ref`, a share, search snippets,
  fact answers, the concierge's reads), every ref the preview and chat cards render for you, and everything exported or
  copied passes the secret gate with the company's stored secret values. Agent-written titles (an ask's, an artifact's,
  a resource's) and quoted message lines are checked against the stored values when they are shown, on owner and agent
  surfaces alike, not only redacted when written. A stored value of 8 or more characters refuses the read or share, naming the line,
  never the value (a shorter value is matched only if you protect it, as a whole word: `brahma secret set … --protect-short`); a
  secret pattern is redacted in what is shown and copied; an archive, Office file or PDF is scanned by a sandboxed helper
  the engine runs, never inside a turn, and one that can't be scanned is refused. If the stored values can't be read,
  nothing is shown (fail closed).
- **Reader sets.** Shares, quotes and cards resolve for each reader with the access rules of the thing they point at
  (scopes, restricted Handbook sections, private labs, DMs). A live diff or live worktree file is readable only by you,
  the concierge, the item's lease holder (else its assignee) and its reviewer; every other agent is refused. Pinned
  snapshots keep the company's access class. On the Sandboxed profile the same live reader rules hold at the filesystem
  layer: a turn's Bash reads another item's worktree, progress file and git admin dir only when its agent is in that item's
  live reader set (see "What Sandboxed blocks"). A live diff the engine computes (CHANGES, `:changes`, `@worktree`) hashes
  the changed files into a private object store under the data home, removed after the diff, never into the company's
  `.git/objects` that every turn reads.
- **The vault.** Scoped, tainted, private and redacted bytes live only in the vault under the data home
  (`<data home>/vault/<company id>/`) and in copies in the reader's own lab. Sandboxed turns can't read the data home.
- **Taint chips.** A share carries the taint of the session that made it. A reader that opens tainted content is marked
  tainted before any byte is shown; it reads the content as an untrusted block, and its high-risk tools (decisions among
  them) are refused until a fresh session. Tainted refs show a TAINTED chip with the reason, and a tainted artifact,
  resource or page shows as `(untrusted)` instead of its agent-written title. Only you clear taint: **Vouch** (I vouch) on
  a ref, resource or Handbook page.
- **PDFs.** A PDF whose structure can't be verified is refused, with a `brahma vouch file <co> --id <file id> --sha256
  <full hash>` command and an Inbox action. Vouch only for a file you trust. A vouched PDF is shared, shown and exported
  only as a flattened copy, never the original.
- **Owner-only actions.** Rendering a ref for you, your shares and thread replies, review comments and revert requests,
  View original, vouching an item and purging a shared ref take the owner principal. Only the app and the owner CLI can
  mint one; `brahma mcp` and every agent turn run as agent processes and can't. No agent tool reaches Save As or purge.
  The owner decisions (asks, resource and file vouches, resource purge and scope, access approvals, secrets, file requests,
  Handbook vouches, restore vouches, exports, file asks, show requests) take the owner principal too. The remaining owner
  settings (autonomy, auto-merge, merge settings, rollback, hosting, …) refuse in an agent process through an interim
  guard; passing the principal through them is later work (Plan S).
- **Save As.** Exports go only to a folder you choose outside the data home, the vault, the workspaces and every `.brahma`
  folder. The bytes pass the gate again (a vouched PDF as its flattened copy), the file is marked downloaded
  (`com.apple.quarantine`, so Gatekeeper asks before opening anything), and the export is recorded.
- **Purge.** Purge… on a ref (`brahma resource <co> purge F-<n> --yes` for a resource) removes the content from the vault,
  its share refs and pinned git objects (never while a turn of the company runs), and turns every card that carried it
  into a PURGED tombstone. You get a notice for each backup, transcript or exported copy that may still hold it, and for
  content that is still in the company's git history. A purge that couldn't remove everything says so and can be run
  again.

**Profile caveat (Workspace and Full profiles):** "Resource scopes and lab privacy are enforced only by Brahma's tools;
an agent's shell can read them." Reader sets, private labs and live diffs are Brahma's rules for its own tools; on these
profiles an agent's Bash can still read the workspace, other items' worktrees and the vault. On the Sandboxed profile
the data home, and so the vault, is denied to agents, and so are other items' worktrees, progress files and git admin
dirs unless the agent is in that item's live reader set. One residual: content a holder stages or commits itself is in
the company's one git object store, which every turn reads to use git. Any turn can list that store (`ls .git/objects`,
`git cat-file --batch-all-objects`), so any turn can read every blob a holder stages or commits, without knowing its id.
(Live diffs Brahma computes hash uncommitted bytes into a private object directory under the data home, not this store;
builds from before that change may have left such blobs in `.git/objects` until git prunes them.)

**The seed.** `scripts/seed-demo.sh` gives Initech one of each: @devops-1's share of `index.html:1-20` in #general,
@mgr-1's share of `INITE-5:diff` with a three-message thread under it, your file ask to @devops-1, a company resource
(`launch-checklist.md`), and an uncommitted edit in INITE-5's leased worktree, which is a live row in CHANGES.

**Live end-to-end tests** (your Claude plan, haiku, Balanced mode, tier `max5x`, aborted at $5):
`BRAHMA_LIVE=1 scripts/deadline.sh 2700 -- swift test --filter "LiveShowBarTests|LiveCollabTests|VaultTests/vaultNotReadableFromSandbox"`.

## Backups

Backups live under `<data home>/backups/` and are made by the engine (the service, or `brahma run`) while it runs:

| What | When | Kept |
| --- | --- | --- |
| Database snapshot (`VACUUM INTO`, integrity-checked) | every hour | 48 |
| Repository bundle per company (`git bundle --all`, verified; skipped when no ref moved) | daily at 03:30 | 14 per company |
| Data-home snapshot (hard-linked against the previous one) | daily at 04:00 | 30 |
| Copy to every off-machine target | daily at 04:30 | |
| Database snapshot before a migration | when a migration runs | 10 |
| Manual database snapshot (`brahma backup now`) | when you ask | 20 |
| Database snapshot before a restore | when you restore | 5 |

A snapshot that fails its check is deleted and nothing is pruned. A failed backup posts a "Backup failed" notice.

**What is included.** The data-home snapshot holds everything under the data home (archives, transcripts, role cards,
company files) except `run/`, `backups/`, `tmp/`, `cache/`, `owner/` and `secrets/`, SQLite `-wal`, `-shm` and `-journal`
files, `*.lock` files and the live `brahma.sqlite` (which has its own snapshots). SQLite files in it are integrity-checked
copies. Links are never followed. Secrets and the owner key are never backed up. Workspaces are backed up only as their
git history (the bundles): uncommitted files in a workspace are not, and neither are agent labs (separate repositories
under `.brahma/labs`) or other `.brahma` state outside the workspace's git history.

**Restore.** Quit the app and stop `brahma run` first. The engine service can stay: the restore pauses it, and it goes
on with the restored database.

```
brahma restore --list                  the database snapshots, newest first (also: brahma backup list)
brahma restore --latest                the newest snapshot that passes its integrity check
brahma restore --at <ISO-8601 time>    the newest snapshot at or before that time
brahma restore <snapshot file>
  --with-files                         also put the data home's files back, from the newest data-home snapshot at or
                                       before the database snapshot (it may be up to a day older)
  --dry-run                            check the snapshot and show what would happen; change nothing
```

The current database is kept next to it as `brahma.sqlite.pre-restore-<time>`, and with `--with-files` whatever the files
replaced is kept in `<data home>/.pre-restore-<time>`.

A restore comes back stopped: nothing runs until `brahma resume`. Before the swap it reads the current database and
writes into the restored one what must not roll back:

- grant revocations and used-up uses, and a revocation of every grant that had already ended in the current database
  (revoked, used up, expired on company-active time, or its sprint ended);
- every taint mark: agent sessions, items, lab and company marks, the machine-wide mark, and lab commits recorded tainted.

It also always sets the machine-wide lab mark, so no lab commit made after the snapshot is recorded clean; clear it with
`brahma lab clear-taint --machine-wide` once you have checked the labs.

For each security-relevant company setting, the restore keeps the stricter of the current and the snapshot's value:
autonomy, the company and role profiles, toolchain read paths, network and web domains (only entries both allow are
kept), local listening, auto-merge, and the pause. Owner-wide, auto-merge stays off if it is off now, and the
auto-merge folder list is the narrower of the two. Where auto-merge is kept off, auto-approvals in the snapshot that
have not landed go back to a normal review, as when you switch it off. Other rows are not carried, only reported:
companies and agents removed after the snapshot come back, and so do disabled or removed extensions, access presets
and removed secret entries (their values are not restored). The restore lists each setting it kept stricter and each
row it brought back. The list is printed by the CLI, put in the stop note and raised as an engine alert in every
company. Review it before you resume. If the current database cannot be read, every grant is
revoked, every agent session and open item is marked, and the list says that what was rolled back is unknown. Ultra
approvals used after the snapshot become usable again, and messages, hand-offs and events made after it are gone.

The restore itself never touches a git repository. After you resume, Brahma goes by each company's `main` as the snapshot
recorded it: where commits were made after the snapshot, it puts `main` back and keeps them under `refs/brahma/foreign/`. The
notice "main restored" names the ref, and `brahma merge adopt-main <company> <ref>` brings them back. `brahma main accept`
takes `main` only as it stands.

**Export.** `brahma export <company> --to <new directory> [--no-workspace]` writes a self-contained copy of one company:
its database rows, its repository as a bundle (left out with `--no-workspace`), its files, transcripts, archive and roles.
Machine-specific records (turn tokens, restore records, the stop, the canary) are left out.

**Off-machine targets.** `rclone` and `litestream` are not bundled; without them those features read "unavailable".

```
brahma backup target add folder <path>   mirror the backups to <path>/<hostname>/ (an external drive, a NAS mount)
brahma backup target add rclone <remote> upload through an rclone remote, which must be of type crypt
brahma backup targets                    list them
brahma backup target rm <n>
brahma backup now [--targets]            a database snapshot now, then (with --targets) a copy to every target
```

A folder must exist, be writable and lie outside the data home and every workspace; it is checked again on every copy.
A drive that is not connected is skipped, with one notice a day. Sandboxed turns and
sandboxed checks can neither read nor delete a folder target or the WAL replica folder. On the Workspace profile
Claude's file tools are denied them too, but the agent's Bash is not sandboxed and can reach them; Full-profile turns
and checks can reach them.

**WAL shipping (optional).** `brahma backup wal enable <replica>` ships the database's write-ahead log with Litestream to a
folder (with a folder target's checks) or a URL Litestream understands (`s3://bucket/path`); `brahma backup wal disable`
stops it. Both take effect when the engine next starts. Credentials go in the engine's environment (`AWS_*`,
`LITESTREAM_*`, `SSH_AUTH_SOCK`), never in the URL. With it on, `brahma restore --at` first has Litestream rebuild that
moment (checked before it is used) and falls back to the newest snapshot if that fails. `brahma doctor` reports
`wal-shipping` and `backup-targets`.

**In the app.** Settings › Backups shows the last hourly snapshot, the last data-home snapshot and the last target copy,
lists the targets (add and remove), has the WAL switch (disabled with "Install litestream to enable" when Litestream is
missing) and Back up now.

Include ~/Library/Application Support/Brahma and ~/Brahma in Time Machine; Brahma's own backups live inside the first.
