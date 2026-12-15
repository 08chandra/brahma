---
title: Approvals
description: "One page that says what always comes to you, what the autonomy setting changes, what is already allowed, and which spending limits the engine enforces."
sidebar:
  order: 16
---

## What it is

Approvals answers one question: what will the company ask me, and what won't it? The page is built from the rules the engine applies, so it says what the engine does.

## How it works

It has five sections:

- **Your setting**: the company's autonomy (`everything`, `important` or `auto`) and what it means in one line.
- **Always yours, whatever the setting**: the kinds of ask and the categories that come to you under every setting. Grants, deploys, human tasks, spending, staffing, role changes, questions and engine alerts are on the list, and so are changes to agents' instructions.
- **The matrix**: for each kind of decision and each risk, what happens under each of the three settings: *You decide* or *You're told*.
- **Standing permissions**: the access presets, on or off, and every live grant with who it covers and how long it lasts.
- **Spending limits the engine enforces**: the turn, token and cost budget of each item size, the Ultra share and the company's weekly share. Grants open access; they never allow spending.

## In the app

**Settings › What needs your approval**. Each live grant has a **Revoke** button, which asks before it revokes. Nothing else on the page changes anything: **Change it** points to the Autonomy control in the top bar, and the access presets are turned on and off on the **Grants** screen.

## From the CLI

```text
brahma approvals <company>
```

`--json` prints the same page as JSON. A grant that holds a stored secret value reads `(withheld)`. If the stored values can't be read, it reads `(held)`. To change the setting:

```text
brahma company autonomy <company> everything|important|auto
```

- [`brahma approvals`](/docs/cli/approvals/)
- [`brahma company autonomy`](/docs/cli/company/autonomy/)
- [`brahma grants list`](/docs/cli/grants/list/), [`brahma grants revoke`](/docs/cli/grants/revoke/), [`brahma presets`](/docs/cli/presets/)

## Related

- [Asks](/docs/concepts/asks/): what each kind is and how you decide
- [Decide from notifications](/docs/guides/decide-from-notifications/)
- [Taint and vouch](/docs/safety/taint-and-vouch/): grants and presets
