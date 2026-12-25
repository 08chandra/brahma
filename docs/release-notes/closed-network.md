# Release notes: a closed network

## What changes for you

- **You can close a company's network.** That is for a project that needs nothing from outside while it is built. The company's
  agents on the Sandboxed profile, its checks and its previews then reach no host, unless you grant one.
- **Running the tests no longer holds an agent up there.** Brahma cannot tell from a command such as `npm test`, `node -e` or
  several git commands in one line what it brings in. In an open company it therefore counts the session as one that read outside
  content: until its next fresh session the agent can propose nothing to you, and a reviewer who ran the tests cannot give the
  verdict. In a closed company these commands have no host to bring anything in from, so they no longer count. An engineer and a
  reviewer run the tests and go on.
- **Nothing changes until you close one.** Every company you have stays open with this update, and so is each new one.

## How to close and open

- **Close:** `brahma network <company> close`, or the switch at the top of **Network** in **Settings › Company**. Do it before the
  company's first turns.
- **Look:** `brahma network <company>` says `Network: closed` or `Network: open` right under the company's name. For a closed
  company it also names the grants that still open a host, and says when turns on Workspace or Full are not closed, and when this Mac
  has managed settings for Claude Code (see below).
- **Open again:** `brahma network <company> open`, or the same switch. The company gets back the hosts and the local setting it had.

A turn that is running keeps the network it started with. A running preview is started again when you close. The first turn after
closing waits until the sandbox check has passed for a closed network. Brahma runs that check by itself, and you can start it with
`brahma canary run`.

## What an agent can no longer do in it

- **Reach a host from its shell.** `npm install <package>`, or `git fetch` from a server, fails.
- **Listen on this Mac, or connect to what listens on it.** A test that starts a server fails.
- **Use WebFetch and WebSearch.** Its turns do not have them, unless you grant a web domain.

A check, the build of a preview and the build of a release get no host from the company's lists either. One that has to download
packages first, as `npm ci` mostly does, fails. The agent can still ask you for access, and all its work on files, in git and with
its team goes on as before.

## What marks a session, and what no longer does

A marked session is one that counts as having read outside content. In a closed company a command in the sandbox's shell no longer
marks it, whatever the command is. This still does:

- a call of WebFetch or WebSearch, also one that is refused;
- another MCP server, or a third-party extension;
- a message, a page or an item that comes from a marked session, and a resource that came from outside (`EXTERNAL`);
- a host that you granted the agent, or that an extension you installed declares: that turn is marked from its start.

Commands count as in an open company:

- when the agent's session or its lab is marked already, or its item is marked or holds commits of a marked session. Another
  unfinished item that the agent works on, is assigned or reviews counts like its own;
- on the Workspace and Full profiles, in turns on a provider key, and on a Mac with managed settings for Claude Code;
- when a command asks to run outside the sandbox.

## The way back for a marked agent

An item's mark ends when the item is done. A session and a lab keep theirs, and clearing the lab alone does not help: the marked
session marks it again. Once the agent's marked items are done, this order works:

1. **Ask it for a question:** `brahma say <company> @<handle> "Ask me one question with request_from_owner, and do nothing else."`
   Brahma refuses that to a marked session. That is what makes the agent's next session a fresh one.
2. **Pause it while that turn runs:** `brahma pause <company> <handle>`. It answers `will pause after its current turn`.
3. **Clear its lab when the turn is over,** after a look at what is in it: `brahma lab clear-taint <company> <handle>`.
4. **Wake it:** `brahma wake <company> <handle>`.

If the agent runs commands before its lab is cleared, the new session is marked too: begin again. If the question reaches you, the
session was not marked, and only the lab needs clearing.

## What is repaired

- **A failed sandbox check and changed settings.** When a company's check had failed and you then changed its network settings, its
  agents went on waiting for the check of the old settings, and the alert stayed open. `brahma engine restart` was the way out. Now
  the agents ask for the check of the present settings within about a minute, and the old one is not run again. The same goes for a
  grant or an extension that opens a host in a closed company, and for a change of who pays for the turns.
- **The alert about the check ends when it should.** It stays while an agent that waited for a failed check is on its way to ask
  again, also while it waits for a free slot. It also ends when all the checks that are needed had passed before, for example
  after a setting of your organization came and went.
- **An agent may not count for it** in some cases: when it has not asked for its check yet, when its settings changed more than
  once, when it or its company is paused, or when it waits for an answer. The alert can then end although that agent's check has
  not passed. The agent still does not start without a pass: when it goes on, the check runs, and the alert comes back if it fails
  again.
- **Taking an item in the middle of a turn.** A Sandboxed agent cannot reach a new item's worktree in the turn in which it takes
  the item. It was not told, and could stop and ask you for access. Now it is told how to end that turn, so that its next one
  starts by itself and can work there.
- **Agents that went on waiting.** An agent could wait for ever for an item that was done or had come back to it, or for a decision
  that was made. Now it goes on. A direct message from you also wakes one that waits for a teammate or an item, unless Brahma
  itself had taken its work back.
- **A new item after a turn that was stuck.** An agent that had ended its last turn with BLOCKED or NEEDS_CONTEXT did not start on
  an item it was given afterwards, and `brahma wake` did not help. Now both lead to a turn.
- **A verdict is an answer.** An agent that waited for the reviewer of its item went on waiting after the item was merged or sent
  back. Now it goes on.
- **An item that became free while its agent waited.** Nobody took it, and others could wait for it in a circle. Now the agent goes
  on with it, and it is refused to wait for an item that waits on one of its own.
- **A company that stands still.** When nobody works, nothing is on its way and items are unfinished, Brahma waits two minutes, then
  wakes, once, whoever has an unfinished item and sleeps, and then whoever waits for a teammate that sleeps. If that does not help, you
  get one alert that says who waits for what. An agent that Brahma itself has stopped is named there and not woken.

## Known limits

- **Closing later takes no mark away.** What was marked while the company was open stays marked: an item until it is done, a session
  and a lab until you go the way above. For their agents commands count as before until then. So close the network before the first
  turns.
- **Only Sandboxed is closed.** Turns on Workspace or Full reach what your account reaches, and so do the checks and previews of a
  company on Full.
- **A grant opens the network again for that agent's turns.** A review and an audit get no granted host. But a reviewer who runs the
  tests of an item from a marked session cannot give the verdict; one who only reads it can. If nothing is to be marked, grant no
  host. A web domain you grant gives the turn WebFetch and WebSearch back. A lasting grant of a host also counts for a web or
  backend preview that the agent set up.
- **An iOS preview** you approved runs its app in the Simulator, outside the sandbox. That app keeps its network.
- **Shared temp folders.** Closing covers hosts and what listens on this Mac. The temp folders that a sandboxed turn shares with
  other programs stay readable.
- **What is not closed at all.** Claude Code itself still talks to Claude: without that there is no turn. And Brahma still does
  what you set up or approve, such as pushing a branch for a pull request, or a deploy.
- **npm** asks its registry about updates by itself. The refusal can show as an extra note after `npm init` or `npm test`, and does
  no harm.
- **Going back to an older version.** This update changes Brahma's data, and an older Brahma does not open it. The way back is
  [the one of the last release](engine-service.md#known-limits). An older Brahma knows no closed network: every company is open
  there.
- **Not yet seen by us:** the switch in the app's window.

## Tests

On the final version of this update the whole test suite was run once, more than 7,300 tests, and all of them passed. Tests that
need a real model or a login are not part of it.

An engineer and a reviewer of a closed company were also run with the real Claude Code 2.1.357 and scripted answers, on this update
as it was before the repair above. The engineer wrote a small module, ran its tests, committed and handed in. The reviewer ran the
tests and approved. Neither session was marked. The commands in between that tried a host, or a program that listens on this Mac,
were refused.

The sandbox check itself passed on one Mac with the real Claude Code 2.1.358, once for a company whose network is closed and once
for an open one. An agent with a real model (Haiku) then wrote a document in a small open company. Then a company of five agents,
with a closed network, built a small command line program on real models in 82 minutes: 32 items, reviewed and merged. A second
one built another in an hour of work and as much waiting: 30 items. In both, agents that had stopped had to be sent on by hand
several times. The last six repairs above come from these runs. That an approval wakes the agent that waits for it, and that a
turn ends well after an item was taken in it, was then seen with real agents. The last four have been tested, but not seen in such
a run yet. The repair of what happens after a failed check was tested with a stand-in for the check.
