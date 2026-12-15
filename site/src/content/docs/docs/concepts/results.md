---
title: Results
description: "What the company shipped this week, what is live, what it spent and what waits for you, with the recent turning points. In the app, the CLI and your MCP client."
sidebar:
  order: 14
---

## What it is

Results is the short answer to "what did I get?". It is computed from the company's own records each time you look: merged items, releases, main checks, usage and asks. No agent writes it, and no model is called for it.

## How it works

Results has four parts and a timeline:

- **Shipped this week**: the items that reached `main` and the releases that went live since Monday, in your time zone.
- **Live**: for each hosting project, the newest release that was deployed, with its version, when it was deployed and its address. If that release was rolled back since, it is still the one listed, marked as rolled back. Health is the newest finished main check for that release's commit: passed, failed or unknown.
- **Spend**: how much of the week's allowance is used, against how much the pace allows by now, and the list-equivalent cost (`$LE`).
- **Approvals**: how many asks wait for you, and how long the oldest has waited.
- **Turning points**: the busiest merge days (up to five), deploys, rollbacks, setting changes, and each time you stopped everything or resumed. The app shows the last 28 days. The CLI and your MCP client show the last 7.

Titles, versions and addresses are company text. A line that holds a stored secret value reads `(withheld)`. If the stored values can't be read, it reads `(held)`.

## In the app

The Results strip is on **Mission Control**. The tiles open the matching screen: Shipped opens **Backlog** with done items shown, Live opens **Releases**, Spend opens **Budget** and Approvals opens the **Inbox**. The timeline chart sits under the tiles. It starts collapsed in a window less than 900 points tall. The button in the corner of the Shipped tile [exports this week's replay](/docs/guides/export-a-replay/).

The **What next?** button is in the strip's header. See [What next](/docs/concepts/what-next/).

## From the CLI

```text
brahma results <company>
```

`--json` prints the same data as JSON. The command needs the owner's shell.

- [`brahma results`](/docs/cli/results/)
- [`brahma release list`](/docs/cli/release/list/)

## What it does not do

- It does not check the live site. "Live" is what the engine deployed last to each project, rolled back or not, and health is the last main check for that commit, not a request to the address.
- `$LE` is a list-price equivalent, not a bill.

## Related

- [What next](/docs/concepts/what-next/)
- [Export a replay](/docs/guides/export-a-replay/): share a week as one file
- [Modes and pacing](/docs/concepts/modes-and-pacing/)
