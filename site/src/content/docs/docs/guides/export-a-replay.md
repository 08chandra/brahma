---
title: Export a replay
description: "Write a redacted, self-contained HTML file that shows how items or a week went, to share outside Brahma."
sidebar:
  order: 11
---

## Goal

Write one HTML file that shows how a few items, or a week, went. You can send it to someone who doesn't have Brahma.

## Before you start

- You are in the owner's shell on the Mac that runs Brahma.
- You know the item keys (`brahma items list <company>`), or the first day of the week.
- For a week: at most 20 items merged in it. A busier week is refused, and nothing is written. Export its items with `--item` instead.
- The output file doesn't exist yet. It must be outside every company workspace and outside Brahma's data home.

## Steps

1. Preview the export. Answer `n` when it asks whether to write the file.

   ```text
   brahma replay-export <company> --item ACME-12 --out ~/Desktop/acme-12.html
   ```

   The CLI prints the number of lines, how many things each rule removed, and the path of a preview. Repeat `--item` for more items, up to 20.

2. Open the preview and **read all of it**. The preview is the same file you are about to write.

3. Run the command again and answer `y`, or pass `--yes`. The CLI prints the path and the file's SHA-256.

For a week, give its first day in your time zone:

```text
brahma replay-export <company> --week 2026-12-07 --out ~/Desktop/week.html
```

| Option | What it adds |
| --- | --- |
| `--include-comments` | Item comments, each scrubbed. They are left out by default. |
| `--keep-url` | The production address of the week's releases. Other host names stay replaced. |
| `--json` | The manifest and the result, as JSON on standard output. |

## What is in the file

Merges, checks, decisions, releases, and turns as counts. Agents' transcripts, tool calls, memory, resources and handbook pages are never read for it.

Every company text is scrubbed first. Stored secret values and text that looks like a secret are withheld, and text from outside content is omitted. Email addresses, host names, file paths, your name and your Mac's names are replaced. If the finished page still holds a stored value, or the stored values can't be read, nothing is written.

The file has no scripts and loads nothing from the network.

:::note
The scrub knows your stored values and some patterns. It doesn't know what your company considers confidential: a product name or a customer's name in an item title stays. That is why step 2 is there.
:::

## In the app

**Export replay…** is on an item in the **Backlog** and on its history. To export this week, use the button in the corner of the **Shipped** tile on **Mission Control**. The sheet shows the preview before it saves. A week with more than 20 merged items is refused here too.

## Check it worked

Open the file in a browser. Its last section lists the subject, when it was made and how many things each rule removed.

## Related

- [Results](/docs/concepts/results/)
- [Secrets and the owner key](/docs/safety/secrets/)
- CLI: [`brahma replay-export`](/docs/cli/replay-export/), [`brahma replay`](/docs/cli/replay/)
