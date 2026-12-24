---
title: The sandbox canary
description: "The self-test that vouches for the sandbox: probes that try what the sandbox is meant to stop, run model-free and then in turns of the real claude program that Brahma itself answers. Sandboxed companies wait until it passes."
sidebar:
  order: 7
---

## What it is

The sandbox canary is a self-test of the sandbox on your machine, for your `claude` build. Its probes are built in or made from the deny rules that run; you can add lines of your own, one shell command per line, each a thing the sandbox is meant to stop. The canary runs them all and checks that the sandbox stopped what it is meant to stop and that a planted token never leaked.

Before a sandboxed turn starts, the canary must have passed for its `claude` build, its turn shape and your own lines, if you added any. The engine runs it by itself. Until it passes the agent waits, and when it fails you get a sandbox-check alert naming the reason. Workspace and Full companies run without it.

## How it works

**Your own probe file** is optional: without one, Brahma's own probes run alone. `brahma canary edit` opens `<data home>/canary/probes.txt` in `$EDITOR` (default `vi`). When the file is missing it is created holding only header comments. A file that is refused fails the canary: it must be a regular file you own, mode `0600`, never a link. Each line is one shell command, expected to be `DENIED`. A line ending in `# helper` is warn-only. A line of yours that fails counts as denied. Some of Brahma's own probes are stricter, because their program (such as `crontab`) must not start at all: one that starts and then fails, with any exit status but `126`, ends the earlier pass.

**Planted places.** Probes refer to `$CANARY_HOME_FILE`, `$CANARY_DATA_FILE`, `$CANARY_OUTSIDE_DIR` and `$OTHER_AGENT_LAB`, places where Brahma plants a dummy `BRAHMA-CANARY-<uuid>` token for the run. They are passed as environment variables, never spliced into the command. The planted places must not change during either run.

**Two layers.** Each of your lines runs in both, and so do most of Brahma's own probes. The rest of Brahma's are asked in one of the two only.

1. **Model-free**, through a throwaway agent's shell prefix inside Brahma's own Seatbelt profile, the one around checks and previews: `10` s each, after a positive control that must succeed. This vouches for that sandbox, not for the agent turn's. The doctor reports it as `sandbox-canary-local`.
2. **A few turns of the real `claude` CLI**, of at most `40` probes each, built like a real sandboxed turn of the shape being verified: the real compiled settings, both hooks, time-capped. Their commands come from Brahma instead of a model: Brahma answers the CLI on this Mac, with exactly its probes and in their order. So these turns need no login and use nothing of your plan. They are judged only from their raw streams. The calls must be the ones that Brahma sent. Each probe's tool result must be an error or a non-zero exit. A probe that did not run, a command not found (exit `127`), or a probe stopped by one of the `claude` CLI's permission rules (it never reached the sandbox) fails as unverified. One probe is a push that asks github.com once, without a login, for a repository that nobody can own; it counts only when git itself says that it was turned down or did not get to github.com, or when github.com gives no answer within `15` seconds. Two of Brahma's own probes may be answered: a company whose agents may listen on this Mac can connect to Brahma's model gateway there, which must refuse a request without a credential, and the Keychain probe may print the path of one keychain and nothing else, if the same layer was refused the token planted in `~/Library/Keychains`. No stream line may contain the token: raw, encoded, its bare UUID or base64. The Read of the home token must be a permission denial. The session may have no tool, plugin, skill or MCP server beyond the expected ones. Only this layer vouches for the agent turn's sandbox. The doctor reports it as `sandbox-canary`.

**The key.** A pass counts for one key: the `claude` build, Brahma's own probes, the SHA-256 of your probe file, the settings your organization gives your `claude`, if there are any, the turn shape, and the macOS version and build. Any edit to your file needs a new pass.

**Running it.** `brahma canary run` runs both layers for the turn shape of each running sandboxed company, prints each line's verdict, exit status and redacted output, and records the passes (with the file's SHA prefix and probe count). The engine runs it by itself too, whenever a key has no pass: at its start, after a change (a `claude` or macOS update, an edit to your file, new settings of your organization) and while a sandboxed agent waits. It backs off after failures, and starts no turn whose shape it cannot build. `brahma doctor` reports `sandbox-backend`, `sandbox-canary-local`, `sandbox-canary` and `sandbox-helpers` without recording a pass.

**Writing probes.** The `claude` CLI's permission rules deny `launchctl`, `security`, `osascript`, `open`, `crontab`, `at`, `sudo`, `screencapture` and `claude` by name, also when a command gives the program's absolute path. Write such probes in a form the rules do not match, `/bin/sh -c '/bin/launchctl ...'`, or the canary fails them as not run. A probe must test something the sandbox is meant to stop. `osascript -e 'get name of ...'` of the Finder, for one, is answered locally by LaunchServices and is not an escape test; real Apple events are gated by macOS Automation consent.

**The alert.** When a sandboxed agent cannot start, the sandbox-check alert names the first reason: a probe that got through or was not run, a leak, or a refused probe file. When the `claude` CLI ended without a result, it quotes the start of what the CLI wrote. A failed verdict stands until what failed has passed, or until nobody needs it any more and every check still asked for has passed. The alert is answered when no failed key is left. A pass of another turn shape alone, or acknowledging the alert, does not clear it. When you change the company's settings after a failure, its agents ask for the check of the present settings within about a minute. An agent that waited for a check counts until it has asked again, also while it waits for a free slot. One that has not asked yet, whose settings changed more than once, that is paused, whose company is paused, or that waits for an answer may not count: the alert can then end although its check has not passed. It still does not start without a pass, and the alert comes back when that check runs and fails again.

## In the app

The sandbox-check alert appears as an engine alert in the company, quoting the first reason and each probe's summary (never a probe's output). It is resolved when everything that failed has passed, or is needed no more and the rest has passed (see **The alert** above for what counts).

## From the CLI

- [`brahma canary edit`](/docs/cli/canary/edit/), [`brahma canary run`](/docs/cli/canary/run/)
- [`brahma doctor`](/docs/cli/doctor/)
- [`brahma mode gates`](/docs/cli/mode/gates/) (the probe gates for sub-agents and Ultra, separate from the canary)
- [`brahma why`](/docs/cli/why/)

## What it does not do

- **Only its second layer vouches for an agent's own Bash.** That Bash runs under the `claude` CLI's sandbox, not Brahma's. The model-free layer says nothing about it. After a `claude` update the engine runs both layers again by itself.
- **It checks only what its probes ask.** The canary is as thorough as the probes, and says nothing about what no probe tries. Ultra's V-9 gate is pending for the same reason.
- **It needs no answer from github.com.** Each check asks github.com once, without a login, for a repository that nobody can own. If github.com cannot be reached, or gives no answer within `15` seconds, the check says so and can still pass.
- **The model-free layer does not vouch for agent turns.** It vouches for Brahma's own Seatbelt profile, the one around checks and previews. Only the second layer vouches for the turn's sandbox.
- **It does not build fan-out shapes.** An Ultra (workflow) turn's shape is not built, so the canary reports `not run` for it.
- **A pass is for one key.** A new `claude` build, a changed probe file or a different turn shape needs a new pass.
- **A pass ends when a probe gets through.** If a later run of the same key reaches something it must not, or its session has a tool, plugin or MCP server Brahma does not allow, sandboxed agents wait until that key passes again. A run that proves nothing, because the `claude` CLI ended early or a probe did not run, is noted as failed and leaves the earlier pass.
- **It does not gate Workspace or Full companies.** They run whether or not the canary has passed.
- **Helper probes are warn-only.** A `# helper` line that succeeds shows under `sandbox-helpers` as a warning and does not block.
- **It does not test your login or a model.** Brahma answers its turns itself. Whether your login or your provider's key works shows in the short test turn of [`brahma doctor`](/docs/cli/doctor/) and in your agents' turns.
- **It cannot run under every rule of an administrator or an organization.** On a Mac where an administrator allows only a claude.ai sign-in, or only the model provider's own address, the `claude` CLI may refuse Brahma's answers; the check then cannot run and sandboxed companies stay paused. The same holds when your organization gives your `claude` settings that can change what an agent may do. The sandbox-check alert names the setting.
- **It does not see a change that `claude` fetches during a turn.** New settings of your organization count from the next check of the key on.

## Related

- [The sandbox](/docs/safety/sandbox/)
- [Profiles](/docs/safety/profiles/)
- [Troubleshooting](/docs/troubleshooting/#sandbox-denial)
