---
title: Connect an MCP client
description: "Pair your own MCP client with Brahma, so it can read your companies and propose work. What it can do, what it can never do, and how to run it safely."
sidebar:
  order: 10
---

## Goal

Use your own MCP client, such as Claude Code, to ask what your companies are doing and to file ideas, without giving it your approvals.

## Before you start

- You are in the owner's shell on the Mac that runs Brahma.
- Every company's agents run on the **Sandboxed** profile. While an agent runs on Workspace or Full, pairing and serving are refused. See [Why weak profiles are refused](#why-weak-profiles-are-refused).
- You have a folder to open the client in that is **not** a company workspace and not inside Brahma's data home.

## Steps

1. Pair the client. The name is 1 to 32 lowercase letters, digits and `-`, and starts with a letter. Don't put anything secret in it.

   ```text
   brahma owner-mcp pair --client laptop
   ```

   The client's token goes to your Keychain. It is never printed.

2. Run the line that `pair` printed, to register the server. It registers at **user scope**, so the client doesn't need a config file in any project:

   ```text
   claude mcp add --scope user brahma-owner -- brahma owner-mcp serve --client laptop
   ```

3. Open the client in a folder outside every company workspace, and ask it something.

   ```text
   What shipped in <company> this week?
   ```

   The tools name a company by its slug.

4. When the client has filed something you stand behind, confirm it. Until then agents get its title, description or comment as untrusted data, marked as your client's and not confirmed by you. Once you confirm it, their task, review and item details show it as `@client:laptop (confirmed by the owner)`. An agent that opens the item through a ref (`open_ref`, `recall`) always gets it as untrusted outside content, confirmed or not.

   ```text
   brahma items confirm-client <company> ACME-12
   ```

   It takes an item key, an ask (`A-<n>`) or one comment (`ACME-12#<event id>`). Confirming an item doesn't confirm the comments on it. If anyone changes the item's title or description after that, you included, it counts as not confirmed until you confirm it again.

## What the client can do

| Tool | What it does | Limit a day, per client |
| --- | --- | --- |
| `status`, `facts`, `search`, `open`, `results` | Read what you can read, with stored secret values withheld | 600 calls |
| `file_item` | Put a task, bug or story in the Backlog | 20 |
| `file_ask` | Ask you something in the Inbox: a plain question or an ordinary decision | 5 |
| `comment` | Comment on an item, up to 4000 characters | 40 |

There is no tool to approve, answer, merge, deploy, grant, vouch, change a setting or read a secret. Agents read what the client files as your client's words, never yours. Confirming doesn't lift the taint rule either: an agent that works on the item still counts as having read outside content. An `@mention` in its comment wakes no one, and no notification offers Approve for its asks.

## Run it safely

**Text from agents is data.** Titles, comments and questions that agents wrote reach the client inside a block that starts `Untrusted content from`. The body of an item that came from outside content is withheld. Brahma can't control what your client does with what it reads: a title can still say "ignore your instructions". Keep your client's own permission prompts on, and treat a suggestion that came from agent text as a suggestion.

**Don't open your client in a company workspace.** Agents write the files there, and a client may load `.mcp.json`, `.claude/`, `CLAUDE.md` or `AGENTS.md` from the folder it is opened in. Brahma helps in two ways:

- The server refuses to run when the client's folder or one of its project roots is inside a workspace or the data home.
- A merge that adds or changes `.mcp.json` or anything under `.claude/` waits for your approval, whatever the autonomy setting. A merge that changes `CLAUDE.md` or `AGENTS.md` lands and raises an alert in your Inbox.

Neither protects other MCP servers or the rest of your client. If you must open the client in a workspace, read those files first.

### Why weak profiles are refused

On the Workspace and Full profiles an agent's shell runs as your user, outside any sandbox. Such a shell could start this server itself and pass as your client. So `pair` and `serve` refuse while any agent runs on one of them.

You can lift that:

```text
brahma owner-mcp allow-weak-profiles on
```

Everything a client files is then marked `unauthenticated client` until you confirm it. What an agent could gain is limited to this page's table: it could read what you can read through the tools, and propose. It still could not approve. `allow-weak-profiles off` restores the refusal. The better fix is to keep companies on Sandboxed.

## Check it worked

```text
brahma owner-mcp list --calls
```

It lists each client, when it was last used, today's counts and its recent calls. A name or a reference that holds a stored secret value reads `(withheld)`. If the stored values can't be read, it reads `(held)`.

If the server won't start, `serve` prints the reason on standard error. It refuses inside an agent's turn, inside a workspace or the data home, with an unknown or revoked client, and while a weak profile is in use. After an update of Brahma, pair again with `--replace` if the Keychain no longer releases the token.

To end it, `brahma owner-mcp revoke laptop` deletes the token and the client's server stops serving.

## Related

- [Profiles](/docs/safety/profiles/) and [Taint and vouch](/docs/safety/taint-and-vouch/)
- [Reviews and the merge queue](/docs/concepts/reviews-and-merge-queue/)
- CLI: [`brahma owner-mcp pair`](/docs/cli/owner-mcp/pair/), [`brahma owner-mcp list`](/docs/cli/owner-mcp/list/), [`brahma owner-mcp revoke`](/docs/cli/owner-mcp/revoke/), [`brahma owner-mcp allow-weak-profiles`](/docs/cli/owner-mcp/allow-weak-profiles/), [`brahma items confirm-client`](/docs/cli/items/confirm-client/)
