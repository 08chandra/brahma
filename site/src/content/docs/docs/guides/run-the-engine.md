---
title: Run the engine
description: Start, stop and update the engine service, install it as a login service, and know what quitting the app does.
sidebar:
  order: 8
---

## Goal

Keep the engine running when you want it, and stop it when you do not.

## Before you start

- The engine is a program of its own. The app and the CLI talk to it; closing or quitting the app does not stop it.
- All `brahma engine` commands except `status` and `logs` are owner commands.

## Steps

1. See whether it runs, and what holds it.

   ```text
   brahma engine status
   ```

2. Start it. Opening the app does this too.

   ```text
   brahma engine start
   ```

3. Install it as a login service, so that it starts when you log in and after a crash. In the app: **Settings › Engine › Install**.

   ```text
   brahma engine install
   ```

   macOS lists it in **System Settings › General › Login Items**. If you turn it off there, the app starts the engine itself. `brahma engine autostart off` keeps the service but does not start it at login.

4. Stop it. Running turns are interrupted and recorded, and the agents return to ready. It stays stopped until you start it, open the app again or log in.

   ```text
   brahma engine stop
   ```

5. Read its log.

   ```text
   brahma engine logs -f
   ```

:::caution
`brahma engine stop` ends the engine, and nothing more: agents work again when it starts. To hold every agent, use the [emergency stop](/docs/safety/emergency-stop/), `brahma stop`.
:::

## What quitting does

| You do this | The engine |
| --- | --- |
| Close the window | keeps running; Brahma stays in the menu bar |
| Quit Brahma: ⌘Q, the app menu, the menu bar or the Dock | keeps running, and agents keep working |
| Hold ⌥ and click Quit, or **Stop Engine and Quit** in the menu bar | stops; when work is running, the app asks first |
| Log out, restart or shut down | ends with your session; nothing is asked. Work that was running is recorded as interrupted when the engine next starts |

With the app open or not, turns on your own Claude subscription wait while nobody has touched the Mac for `30` minutes, unless the company has your opt-in: `brahma company set <company> auth subscription --unattended`. `brahma why <company>` says when that is the reason.

## Switching and updating

- **Install, restart and uninstall wait for running work.** The engine starts nothing new and finishes its turns, checks, merges and releases, for at most `10` minutes. After that nothing is changed and you choose again. `--now`, or **Interrupt** in the app, does not wait.
- **An engine that is too busy to answer** is tried again for `5` s, and then reported as busy. Try again in a moment.
- **A newer app updates the engine.** It asks an older engine to finish its running work and restart on the new version. An older app never replaces a newer engine; it says that it needs an update.
- **Going back to an older version.** An older Brahma does not open data that a newer one has updated. Before it updates your data, the newer Brahma saves a copy in `<data home>/backups/db`, with `pre-migration` in its name. To go back to it: remove the login service (**Settings › Engine › Remove**, or `brahma engine uninstall`), quit Brahma and stop its engine, put the older app back in Applications, and run `/Applications/Brahma.app/Contents/Helpers/brahma restore --latest`, then the same with `resume`. `--latest` takes the newest copy that the older Brahma can open. Restored data comes back stopped: no agent runs until that `resume`. The restore also sets the machine-wide lab mark, so no new lab commit counts as clean until you have checked the labs and run the same with `lab clear-taint --machine-wide`. What was done since the update is not in it. Nothing is deleted: the newer data is kept beside it as `brahma.sqlite.pre-restore-<time>`. After the `resume`, each company's `main` goes back too, to where it was at the update. What landed since is kept under a ref that the notice "main restored" names, `refs/brahma/foreign/<time>-<n>`, and the same with `merge adopt-main <company> <ref>` brings it back. Leave the ref out, and `main` stays where it is. The login service has to go first: a version from before the engine service cannot run as one, and launchd would start it again every `10` s, without end. Install it again after you return to a current version.
- **Sandboxed agents wait for the canary after an update** when its probes changed. See [The sandbox canary](/docs/safety/canary/).

## Check it worked

```text
brahma engine status
```

`running` gives the process id and `socket` says `reachable`.

## Related

- [Run from the terminal](/docs/guides/run-from-the-terminal/): `brahma run`, the same engine in a terminal
- [Troubleshooting](/docs/troubleshooting/): the lock, an engine that does not answer
- [Backups and restore](/docs/safety/backups/): a restore pauses the engine by itself
- CLI: [`brahma engine`](/docs/cli/engine/), [`brahma run`](/docs/cli/run/), [`brahma stop`](/docs/cli/stop/)
