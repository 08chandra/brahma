---
title: What next
description: "Ask the concierge for two or three next tasks, with reasons that cite the company's records, and pick one. Nothing is created until you choose."
sidebar:
  order: 17
---

## What it is

**What next?** asks the concierge, a short read-only Haiku turn, what the company should do next. It answers with two or three options in your Inbox. You pick one and it becomes a Backlog item, or you reject them all.

## How it works

1. You ask. The request waits for the running engine.
2. The concierge reads the goal, the open backlog, recent merges, open asks and the engine's own fact answers. It can search and read. Its only way to answer is to propose options.
3. The engine files the options as one ask of the kind **Next task**. Each option has a title, a reason and the records the reason relies on. Every sentence of a reason must end with a reference to one of them, and the engine checks that each reference exists.
4. You choose. The engine creates one item in the backlog, marked as written by the concierge and chosen by you. It is not started.

Two limits apply to each company: one request or set of options open at a time, and 3 requests a day. If the concierge ends without valid options, the request expires and nothing is filed.

A Next task ask is a reserved matter: no autonomy setting decides it for you, and no notification offers Approve for it.

## In the app

The **What next?** button is in the header of the Results strip on **Mission Control**. If it can't be used, the line beside it says why, for example because an earlier set still waits. The options arrive as a card in the **Inbox**.

## From the CLI

```text
brahma next <company>
```

The CLI answers with the request's reference. Once the options are in your Inbox, read them and choose by number:

```text
brahma inbox show <company> A-<n>
brahma inbox choose <company> A-<n> 2
```

`brahma inbox choose <company> A-<n> --none` rejects every option and creates nothing.

- [`brahma next`](/docs/cli/next/), [`brahma inbox choose`](/docs/cli/inbox/choose/), [`brahma inbox show`](/docs/cli/inbox/show/)

## What it does not do

- It does not judge the reasons. The engine checks that a reference exists, not that it supports the sentence.
- If what the concierge read came from outside content, the options carry that mark, and so does the item you choose.

## Related

- [Results](/docs/concepts/results/)
- [Work items](/docs/concepts/work-items/)
- [Asks](/docs/concepts/asks/)
