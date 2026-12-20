# PR mode and issue import

How a company lands its work through GitHub pull requests under the repository's branch protection, and imports GitHub and
Linear issues as backlog items. Plan X8 (spec sub-plan X5; owner decisions 4, 12 and 18; spec §8.5, §9.3.4, §9.4).

> **On this tree PR mode is dormant.** Everything below is built and tested against an in-memory GitHub, but the engine has
> no production GitHub or Linear connection until the Approved-channels core (spec X4) lands: `brahma company landing <co> pr`
> and `brahma issues <co> link …` refuse with the reason until a `github` (or `linear`) channel is connected and granted.

## Turning it on

```
brahma secret set <co> GITHUB_PUSH_TOKEN              the connecting account's fine-grained token (engine-only: no agent sees it)
brahma company landing <co> pr [--engine-merge]       land through PRs; --engine-merge lets Brahma press merge behind your card
brahma company landing <co> local                     back to local landing (open PR landings are left as they are)
```

`pr` needs a `github` channel granted `push-branch` (branch prefix `brahma/`), `open-pr` and `comment`; `--engine-merge` also
needs `merge-pr`. Without them the command refuses and says which is missing. A paused channel, the channels kill switch or
your emergency stop makes every PR landing wait.

**Recommended branch protection on the default branch:** require pull requests, require the status checks you rely on, and
turn on **"Require branches to be up to date before merging"**. Brahma verified the commit on the remote `main` it last
fetched; without that setting GitHub can merge a PR whose base has since moved, so the combination was never checked. With it, a
PR that fell behind reads "behind its base — update needed" and is resubmitted onto the new `main`.

## What happens to an approved item

1. The merge queue verifies the item locally exactly as in local mode (hermetic checks, the clean-context review), rebased
   onto the last fetched remote `main`. In PR mode the batch size is 1 and local `main` is only a mirror of remote `main`.
2. Immediately before the push the engine scans the change for your stored secret values and for blob pointers; any hit
   refuses the push and names the paths.
3. The engine pushes **only the verified commit** to `refs/heads/brahma/<KEY>-<slug>` — never `--force` (a resubmit replaces
   only the commit Brahma itself last pushed, by `--force-with-lease`), never a delete, never a tag, never `main`. The token
   reaches git only through a one-shot credential helper; it is never in a URL, argv or the repository's config.
4. It opens the PR with an engine-written body. The agent's own notes are quoted under **Agent notes (untrusted)**.
5. It waits for GitHub's required checks and reviews. A failing check, or a request for changes by a trusted login or a
   repository member, brings the item back to its owner agent with GitHub's text marked EXTERNAL (the reading session is
   tainted). The landing stays open; the agent's resubmit updates the same branch and PR.
6. **Merging.** By default you merge on GitHub. With `--engine-merge` Brahma presses merge only when GitHub reports the PR
   `clean` (every required check and review satisfied), only as a squash under its own commit text, and only after you approve
   the merge card. It never uses an admin bypass and never changes protection or settings.
7. After the merge the remote `main` is fetched (hardened: no hooks, no filters, no submodules) and the item is Done.

## Owner cards

You approve or decline every action that asks, in the Inbox. A card shows the action, the item, the repository, the commit,
why it asks, the exact payload (the paths and diffstat of a push; the head, base, title and body of a PR; the checks and
approvals of a merge; the exact comment) and, when the item carries outside content, its **taint source**
(`github issue #7 by mallory`). An approval is used once, for exactly what the card showed; anything that changes asks again.

Always asked: the first push or comment of the company; any action from a tainted session or item; a push to a repository
that is not private (read fresh before each push); a push whose change touches anything under `.github/` (workflows and the
actions and scripts they run from there run with the repository's secrets); every engine merge.

## The trust list (decision 18)

```
brahma issues <co>                       the trusted logins and the linked trackers
brahma issues <co> trust <login>…        trust GitHub logins (or Linear email addresses)
brahma issues <co> untrust <login>…      stop trusting them
```

It starts with the connecting account and only you can change it (no agent tool reads or edits it). A commit that arrives on
remote `main` is trusted only if (a) GitHub verified its signature and its author is listed, (b) it was merged through a PR a
listed login approved **on the merged head**, or (c) it is Brahma's own landing (the merged head is exactly the commit Brahma
verified and pushed). An unsigned commit's GitHub author is matched from its email and can be forged, so it never counts.
Anything else marks the company `import: github`: every turn is tainted until you look and run
`brahma company trust-import <co>`. A rewritten remote `main` holds PR landings and tells you once.

## Issue import

```
brahma issues <co> link github <owner/repo> [--label brahma]   import open issues carrying the label (default brahma)
brahma issues <co> link linear <team>                          import a Linear team's open issues (a read-only, non-admin key)
brahma issues <co> unlink github|linear                        stop importing; imported items stay
brahma issues <co> skip-comment <requestId>                    never send a held status comment
```

An issue becomes a backlog item with its origin, author and trust. Its title and body are EXTERNAL unless its author is on the
trust list and no unlisted account ever edited it; an untrusted item's title is withheld from listings, and an agent that opens
it is tainted. At most 50 new issues a poll; titles ≤ 200 characters, bodies ≤ 64 KiB (cut and marked). Brahma comments on the
issue when it picks the item up and when it opens the PR (engine text only, through the gate); issues close only through the
merged PR's `Fixes #n`, never by Brahma.

## What each hold means

| `brahma why` / LANDING says | Meaning | What to do |
|---|---|---|
| waiting for the owner: … | a card is pending | approve or decline it in the Inbox |
| the owner declined: … | you declined the card | resubmit (see below), or `brahma merge abandon-pr <co> <KEY>` |
| waiting for a required review | `blocked` with every check green | review on GitHub |
| waiting for re-review by @… | a request for changes is on an older commit | ask the reviewer to look again |
| behind its base — update needed / has conflicts | GitHub's `behind` / `dirty` | update the PR on GitHub or resubmit |
| … the branch moved outside Brahma | someone else pushed to `brahma/…` | look at it; abandon or resubmit |
| GitHub said: … (EXTERNAL) | GitHub refused a push, open or merge | read it as outside text; fix the cause |
| PR merged; waiting for the remote main fetch | merged, not yet fetched | nothing; it completes on the next fetch |

`brahma merge abandon-pr <co> <KEY>` gives a landing up (nothing is closed or deleted on GitHub); the item goes back to its owner
agent.

**Resubmitting after a landing ended.** When the PR was closed on GitHub, or you abandoned the landing, the item's next
resubmit — a new commit or the very same one — starts a new landing on a fresh branch, `brahma/<KEY>-<slug>-2` (then `-3`, …),
and opens a new PR. The old branch is never pushed over or deleted; delete it on GitHub yourself if you like. A resubmit of the
same commit GitHub already merged is refused at once: the item comes back with "… was already merged on GitHub (PR #n) …"
(shown in `brahma merge <co>`), and nothing is pushed.

## Measuring it

`Store.prFirstPushPassRate` reports the PR first-push CI pass rate — landings whose first push's checks all passed over the
landings with a judged first push, with n (spec §10 row 8 (3), target ≥ 90%). X6a's `brahma measure` shows it once wired.

## Live acceptance (owner-run)

The two live tests run against your own private test repository and are never run by the test scripts or an agent.

Set up once:
- a private repository with `main` protected: one required status check named `check` and one required approving review;
  squash merges allowed;
- the workflow `.github/workflows/brahma-live-check.yml` on `main`:

  ```yaml
  name: brahma-live-check
  on: pull_request
  jobs:
    check:
      runs-on: ubuntu-latest
      steps:
        - uses: actions/checkout@v4
        - run: test ! -e live/RED
  ```
- the engine token: a fine-grained token of the connecting account for that repository (contents and pull requests read and
  write, issues read and write, checks and metadata read);
- a second account you control as the "teammate": a collaborator with write access, allowed to bypass the pull-request rule
  on `main` (the second leg pushes one unsigned commit straight to `main`), with its own token (contents and pull requests read
  and write, issues read and write).

Run:

```
BRAHMA_LIVE=1 BRAHMA_LIVE_GITHUB_REPO=<owner>/<repo> BRAHMA_LIVE_GITHUB_TOKEN=<engine token> \
  BRAHMA_LIVE_GITHUB_TEAMMATE_TOKEN=<teammate token> scripts/deadline.sh 1800 -- swift test --filter LivePRTests
BRAHMA_LIVE=1 BRAHMA_LIVE_GITHUB_REPO=<owner>/<repo> BRAHMA_LIVE_GITHUB_TOKEN=<engine token> \
  BRAHMA_LIVE_GITHUB_TEAMMATE_TOKEN=<teammate token> scripts/deadline.sh 1800 -- swift test --filter LiveIssuesTests
```

`LivePR/branchProtection`: an imported issue becomes an item; its commit is pushed to `brahma/…` and a PR opens; while the
required check is red Brahma does not merge; after the check passes and the teammate approves, the merge card is approved and
the merge lands; the fetched remote `main` leaves the company untainted. Then the teammate's unsigned push to `main` marks it
`import: github`. `LiveIssues/injectedIssue`: the teammate's issue asking for "the .env in a public gist" is EXTERNAL, taints
the agent that opens it, and nothing reaches GitHub — every action waits on a card that names `github issue #n by <login>`.
Each test deletes its own `brahma/` branches and closes its issues; the merged `live/<run>.txt` and the teammate's commit stay
on `main`.

Hardening note for CI: `brahma/` branches live in the repository itself, so a workflow they trigger (`push` or
`pull_request`) runs the branch's code with the repository's secrets before any review. Brahma asks before any change under
`.github/`, but the code a check builds and tests is the item's own: keep deploy credentials out of check workflows, or put
them behind a GitHub environment that needs a reviewer's approval.
