---
title: Setup
description: "The six stages from a goal to the first deploy, derived from the company's records, with who each one waits for."
sidebar:
  order: 15
---

## What it is

The setup checklist shows how far a new company has come and who the next step waits for. It has six stages, from a goal to a first deploy. You don't tick anything: each stage is read from the company's records.

## How it works

| Stage | Done when |
| --- | --- |
| **Goal** | The goal is set and, in a company with more than 8 agents, the PRD is approved. |
| **Repo** | `main` has its first commit. |
| **Team** | At least one agent is hired and no staffing ask is open. |
| **First check** | A check has passed. |
| **First preview** | A preview has run. |
| **First deploy** | A release is deployed. |

Each stage names who it waits for: **You**, **Agents** or **Needs your approval**. Its tag is `done`, `next`, `wait` or `later`. A stage that waits for one of your asks names the ask.

When every stage is done, the card shows one complete line for 7 days, then goes away.

## In the app

The setup card is on **Mission Control**. A row opens the place where its next step happens: an ask in the Inbox, **Agents**, **Backlog**, **Releases** or **Settings**. You can hide the card. **Settings › Company › Show setup checklist** brings it back.

## From the CLI

```text
brahma setup <company>
```

It prints the six lines. `--dismiss` hides the app's card and `--restore` shows it again. Both are owner commands.

- [`brahma setup`](/docs/cli/setup/)
- [`brahma why`](/docs/cli/why/): what holds a company back right now

## Related

- [Companies](/docs/concepts/companies/)
- [Asks](/docs/concepts/asks/)
- [Previews and hosting](/docs/concepts/previews-and-hosting/)
