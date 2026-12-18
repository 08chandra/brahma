---
title: Contributing
description: "How to build and test Brahma, where plans and specs live, how to build this site, and the licence contributions are accepted under."
sidebar:
  order: 4
---

## Build and test

Brahma is a Swift package. The README states the requirements and the commands:

> Requires macOS 14+, Swift 6 and the `claude` CLI on your `PATH`, logged in.

```
swift build
scripts/test.sh unit                         # the unit tier, under its own hard deadline
timeout -k 30 900 swift test --filter X      # one suite
timeout -k 30 2700 swift test                # every tier but live, no network
BRAHMA_LIVE=1 timeout -k 30 900 swift test --filter LiveSmokeTests   # real claude turns (haiku), uses subscription quota
```

Bound every test run, and give `timeout` its `-k`: a busy `swift test` ignores SIGTERM, so a plain `timeout` never ends it.
`swift test` also runs its test helper in a process group of its own, out of `timeout`'s reach; `scripts/test.sh` ends the whole
process tree at its deadline (`--deadline`, through `scripts/deadline.sh`), sampling a helper that is still running into the log
first. `ScriptDeadlineLintTests` fails on a script or one of these docs calling `timeout` without `-k`.

The binary is `.build/debug/brahma` (or `swift run brahma ...`). The Mac app is built with `scripts/make-app.sh`, which produces `.build/Brahma.app`.

:::note
The live smoke tests run real `claude` turns and use subscription quota. Everything else runs offline.
:::

## Conventions

- **Plans and specs** live under `docs/superpowers/`: design specs in `docs/superpowers/specs/`, implementation plans in `docs/superpowers/plans/`. The [Decisions](/internals/decisions/) pages distil the specs; the specs themselves are the source of truth.
- **Local scratch directories** listed in `.gitignore` are private to the machine and never committed.
- **`BrahmaCore` stays portable.** Mac-only behaviour (Keychain, Seatbelt, AppKit, SpriteKit) lives in the other targets or behind protocols; see the [architecture](/internals/architecture/) page for which target owns what.
- **Public API** is what the [API reference](/api/) shows. Types that the app or the CLI do not need stay internal.

## Building this site

The website is a static Astro site in `site/`. From the repository root:

```
scripts/site-build.sh                     # generators (if present) → npm ci → Chromium → OG images → build → checks
scripts/site-build.sh --skip-generators   # fast content iteration; skips screenshots, CLI and API reference
```

Inside `site/`, `npm run dev` serves the site with live reload and `npm run check:links` verifies that every root-relative link in the build resolves. The CLI reference under `/docs/cli/` and the API reference under `/api/` are generated at build time and are not committed; `site/README.md` describes the generators and the deployment switches.

## Licence

Brahma is licensed under the Apache License, Version 2.0 ([full text](/license/)). Contributions are accepted under the same licence: by submitting a change you license it under Apache-2.0, with no additional terms (inbound = outbound). Keep the `LICENSE` and `NOTICE` files as they are.
