---
title: The sandbox
description: "What a Sandboxed turn cannot do: the files, hosts and helper programs it is denied. How engine-run checks are confined, the network allowlist, and the git settings the engine forces off."
sidebar:
  order: 4
---

## What it is

On the `sandboxed` profile, each agent turn runs inside a macOS Seatbelt policy that Brahma compiles for that turn. The policy names the places the turn may write, the places it may read, and the hosts it may reach. Everything else is denied by the operating system, not by a rule the agent could talk its way around.

Engine-run checks, previews and the part of the canary that runs without `claude` run under a second policy, Brahma's own, with its own limits and its own egress proxy.

## How it works

**What a Sandboxed turn cannot do.** It cannot:

- read your home folder, apart from the toolchain's read-only places and paths you grant;
- read Brahma's data home (the database, MCP configs, owner key, backups);
- read credentials and private app data, even under a granted path: `~/.ssh`, `~/.aws`, `~/.config/gh`, `~/.gnupg`, `~/.netrc`, `~/.docker`, `~/.kube`, `~/.claude`, `~/.gitconfig`, shell histories, the Keychains, cookies, Mail, Messages, Safari, browser and other app profiles;
- read or write other companies' workspaces;
- read `/Volumes` or `/var/db/mds/messages`;
- read or delete your backup targets and the WAL replica folder;
- write anywhere but in temporary folders and its own places in the workspace: the agent's home (with its own cache inside), its lab and its notes file, and in an item turn the item's worktree and progress file. An item turn also writes what git needs to commit there: the item's own branch (`item/<KEY>`) and its log, git's folder for that worktree, and the company's git object store. A plan turn writes the item's plan folder. `.brahma/cache` and the other engine-owned parts of `.brahma`, git's config, hooks and `info/`, and every other branch are write-denied;
- reach hosts outside its allowlist. Bash's network is limited by the `claude` CLI's own sandbox network allowlist (`sandbox.network.allowedDomains`), set from the company's Bash list plus the agent's granted domains. WebFetch has its own list. The model provider's own domains are never on the Bash list. Unless you turn it off (`local off`), agents may also listen on this Mac, for test servers, and connect to programs that listen on it;
- use helper programs that act outside the sandbox: the pasteboard, screen capture, `open` (LaunchServices), `osascript` (Apple events), accessibility, privacy (TCC) services, preference writes (cfprefsd) and disk mounting (DiskArbitration and `mount_*`).

**The network allowlist.** The default Bash list is the package registries: npm, Yarn, PyPI, crates.io, Go, RubyGems, Maven and GitHub. WebFetch also gets a few documentation sites (Apple, Swift, MDN, Node, Python, docs.rs, pkg.go.dev). You change the lists per company:

```text
brahma network <company>                          the effective lists (defaults marked)
brahma network <company> add|rm <domain> [--web]  a Bash egress domain (--web: a WebFetch domain)
brahma network <company> local on|off             whether agents may listen on this Mac and connect to programs that listen on it
brahma network <company> toolchain add|rm <path>  an extra read-only toolchain path
brahma network <company> close|open               close the whole network, or open it again with the lists it had
```

An agent that needs more asks with `request_access`; you decide, and a grant takes effect from the agent's next turn. See [Taint and vouch](/docs/safety/taint-and-vouch/).

**A closed network.** A project that needs nothing from outside while it is built can have its network closed with `brahma network <company> close`, or with the switch at the top of **Network** in the company's settings in the app. A sandboxed turn, a check and a preview of the company then reach no host, unless you grant one. A turn has no WebFetch and no WebSearch, and its commands neither listen on this Mac nor connect to what listens on it. What needs a host fails, such as `npm install <package>`, and so does a test that starts a server on this Mac. In return, commands in the shell no longer taint a session, because they have no host to bring anything in from: see [Taint and vouch](/docs/safety/taint-and-vouch/#a-company-with-a-closed-network). A host you grant an agent, or one an extension you installed declares, still opens for its turn, and a web domain you grant gives that turn WebFetch and WebSearch back. A review, an audit and a check get no granted host; a preview gets those that a lasting grant gives the agent who set it up. `brahma network <company>` names the grants. It also says when turns on the Workspace or Full profile are not closed. An iOS preview you approved runs its app in the Simulator, outside the sandbox: that app keeps its network. Closing covers hosts and what listens on this Mac: the temp folders a sandboxed turn shares with other programs stay readable. A turn that is running keeps the network it started with. For the sandbox check a closed network is a case of its own: the first turn after closing waits until the check has passed for it, and Brahma runs the check by itself. `brahma network <company> open` gives back the lists the company had.

**Engine-run checks.** A check runs under Brahma's own Seatbelt policy, not a turn's. It writes only its own checkout under the data home. It reads the company's workspace except the private parts of `.brahma` (agents' homes, labs and notes, extension review pages, `ext try` copies, trash and plans), and it cannot read the `claude` CLI's temp folders or `/var/db/mds/messages`. Its network goes only through Brahma's egress proxy: HTTPS (port `443`) to the company's Bash allowlist (grants are not included), and only at public addresses; loopback, private ranges and cloud metadata are refused. The egress proxy is used only by commands Brahma itself runs under Seatbelt: checks, and the owner-side runner the doctor, the sandbox canary and the `ext` commands use. Agent turns do not go through it.

**No `pgrep` or `pkill`.** Under Brahma's own policy both fail: they ask a system service that the policy blocks. A check script that has to stop what it started keeps the process id: `server & pid=$!`, and later `kill "$pid"`.

**The engine's socket.** The app and the CLI talk to the engine over a socket in the data home. Commands under Brahma's own policy cannot reach it: their network is denied, and the socket is denied by name as well. A turn's own Bash relies on the `claude` CLI's sandbox, which Brahma tells to allow no Unix sockets. Only the [canary's](/docs/safety/canary/) second layer, which runs the real CLI, proves that this holds.

**Engine git.** Every git command the engine runs forces off what a repository could make git run: hooks, fsmonitor, gpg, credential helpers, askpass, ssh, editors, submodule recursion and external diff. It reads attributes from the empty tree, ignores replace refs and grafts, and refuses, with one owner alert, a workspace whose git config holds anything beyond a short allowlist. When the engine commits an agent's work it leaves out, and reports, any symbolic link whose target has a `..` part or points outside the checkout.

**Before a sandboxed turn starts,** the sandbox canary must have passed for its `claude` build, its turn shape and your own probe lines, if you added any. The engine runs it by itself. Until it passes the agent waits, and when it fails you get a sandbox-check alert. See [The sandbox canary](/docs/safety/canary/).

## From the CLI

- [`brahma network`](/docs/cli/network/)
- [`brahma access`](/docs/cli/access/), [`brahma access approve`](/docs/cli/access/approve/), [`brahma grants`](/docs/cli/grants/)
- [`brahma doctor`](/docs/cli/doctor/) (`sandbox-backend`, `sandbox-canary-local`, `sandbox-canary`, `sandbox-helpers`)
- [`brahma canary run`](/docs/cli/canary/run/)
- [`brahma company profile`](/docs/cli/company/profile/)

## What it does not do

- **It only applies to the Sandboxed profile.** Workspace and Full turns are not sandboxed. See [Profiles](/docs/safety/profiles/).
- **It is as tested as the canary's probes.** The canary checks only what its probes ask. Until they have passed, sandboxed companies wait.
- **Agent turns can write files in your user temp folder,** because `swift build` stages its work there whatever `TMPDIR` says. The exception is `xcrun`'s lookup cache in that folder: turns and checks can read it and not write it, and keep lookups of their own. After updating from an earlier version, run `xcrun --kill-cache` once to start a fresh one.
- **The command classifier is advisory.** Deciding which shell commands reach the network, for the taint rule, is a classifier that errs towards tainting. It is not the wall. On Sandboxed the network allowlist is the wall: a command the classifier misses still reaches only the allowlisted hosts. In a company whose network is closed there is no such host unless you grant one, and a turn that started without a mark is not tainted by its commands.
- **Other Seatbelt mount routes** beyond the known DiskArbitration and `mount_*` routes (both denied and tested) have not been exhaustively reviewed.
- **Checks cannot attach or mount disk images,** and cannot read your SwiftPM cache, so a check that has to resolve packages through it fails.
- **Extensions run inside the agent's sandbox,** not a stricter one. Brahma refuses hooks, MCP servers, LSP servers, monitors, plugin settings and install scripts in any extension.
- **The `claude` CLI keeps its own unredacted transcript** of each session under `~/.claude/projects`. Brahma's captured copy is redacted; that one is not.
- **The git pre-commit hook is advisory.** The engine's submit- and merge-time scans are the real check.
- **Most live tests have not been run.** On the version before the closed network was added, each of these ran once and passed, on one Mac, with the real Claude Code 2.1.357: the sandbox check; one path from a goal to an approved deploy with sandboxed agents, with scripted answers in place of a model and a stand-in for the hosting provider, so nothing was put online and the last check, that the deployed site answers, could not pass; and three probes of what a turn may do, one of them a short sandboxed turn with a real model (Haiku). With the closed network added, the sandbox check ran once more and passed, for a company whose network is closed, with Claude Code 2.1.358. Two companies of five agents each, with a closed network, then worked on real models for one to two hours, on that Mac, and agents that had stopped had to be sent on by hand several times. Not part of those runs: longer work, a company with an open network at work on real models for more than a few minutes, a deploy to a real provider, other Macs, and other versions of Claude Code.

## Related

- [Profiles](/docs/safety/profiles/)
- [The sandbox canary](/docs/safety/canary/)
- [Taint and vouch](/docs/safety/taint-and-vouch/)
- [Work items](/docs/concepts/work-items/) (how checks are run)
