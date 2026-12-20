---
title: Decide from notifications
description: "Turn on Approve and Deny in macOS notifications for plain decisions, and know which asks never get them."
sidebar:
  order: 13
---

## Goal

Approve or deny a plain decision from its macOS notification, without opening Brahma.

## Before you start

- The Brahma app is running, and macOS allows its notifications.
- You know that this is off by default. With it off, a notification only opens Brahma.

## Steps

1. Open **Settings › Company** and find the **Notifications** panel.

2. Turn on **Decide from notifications**. It takes effect at once and applies to every company.

3. When a decision waits, its notification is titled `Decision waiting in <company>`. Its first line is Brahma's own: the kind of ask, its risk and who filed it. Then come the ask's title and its summary, exactly as filed. It has **Approve** and **Deny**; click the notification itself to open the ask in Brahma. macOS asks you to unlock the Mac before Approve or Deny runs.

## Which asks get the buttons

Only a plain decision whose notification shows everything you need to decide it, and only when all of these hold:

- It says it can be undone. A decision that can't be undone, or doesn't say, opens in Brahma.
- It carries nothing the notification can't show: no proposal, stakes, options, document, details, question, recommendation or approver's note.
- Its title and summary together fit in 120 characters, each on one line, so a collapsed notification shows all of it next to Approve and Deny. They're shown exactly as written. A longer title and summary, a line break, a stored secret value, hidden characters, text that reads as if you wrote it, or a claim that you already approved or asked for it all mean it opens in Brahma. So does every ask while any stored secret can't be read.
- It isn't high risk and doesn't change a goal.
- It isn't a [reserved matter](/docs/concepts/approvals/), such as spending, staffing, a deploy, a grant or a change to agents' instructions, and it carries no access grant or release.
- It wasn't filed by your MCP client or from outside content.
- The engine isn't stopped.

Every other ask opens in Brahma, where you see all of it. When more than three asks are due together they arrive as one summary, without buttons.

## What happens when you press a button

Brahma reads the ask again first. If it changed since the notification, if it was decided elsewhere, or if Brahma was restarted in between, nothing is decided: the app opens on the ask and says why. A decision you make this way is recorded as yours, with the note `from a notification`, and the Activity screen says so.

:::caution
Other programs can post notifications that look similar. Brahma's approvals come only from the Brahma app icon. If you aren't sure, open Brahma and decide there.
:::

## Check it worked

The ask leaves the **Inbox**. **Activity** shows `A-<n> decided from a notification`.

## Related

- [Asks](/docs/concepts/asks/) and [Approvals](/docs/concepts/approvals/)
- CLI: [`brahma inbox`](/docs/cli/inbox/), [`brahma approve`](/docs/cli/approve/), [`brahma notices`](/docs/cli/notices/)
