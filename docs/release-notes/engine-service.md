# Release notes: the engine service (draft)

## What changes for you

- **Agents keep working when you quit Brahma.** The engine is now a program of its own. Closing the window or quitting the app
  leaves it running. To stop it too, hold ⌥ and click Quit, or choose **Stop Engine and Quit** in the menu bar.
- **It can start when you log in**, and starts again after a crash: **Settings › Engine › Install**.
- **Logging out is never held up.** Work that was running is recorded as interrupted, and goes on after you log in.
- **Restarts and updates wait for running work**, ten minutes at most, and then ask you.
- **Fewer Keychain questions.** Allow is enough, once for each secret after an update. What you save in the app asks nothing.
- **A stricter sandbox check.** If a test command gets out of the sandbox, an earlier pass no longer counts.

## What you do once

1. Save a copy of your data first. An older Brahma cannot open it after this version has.
2. Put Brahma in **Applications** and open it there. The engine does not run from inside the data or the workspaces folder.
3. Choose **Allow** for the owner key (`dev.brahma.owner`), then press **Load secrets** and choose **Allow** for each secret.
4. Run `brahma canary run`. Sandboxed companies wait until the new check has passed.

[Your checks for this release](../owner-checks/engine-service-release.md) goes through all of it in order.

## What was wrong before

- **Git without input could report success.** This happened when the engine was at its limit of open files. Nothing was ever
  committed or landed unverified. But in one place Brahma could take the main checkout for clean and reset it without first
  saving uncommitted work, and a shared file could be pinned as an empty one. The engine had to be within one open file of its
  limit at that very moment. We know of no case where it happened.

## Known limits

- **Going back** to an older Brahma needs two things: remove the login service first (**Settings › Engine › Remove**), and use
  the copy of your data from before the update. What was done since is not in that copy.
- **After each update** macOS asks about your secrets again, until Brahma is signed with an Apple Developer ID.
- **A locked or sleeping Mac:** agents stop while it sleeps. On your own Claude subscription they also wait after 30 minutes
  without you, unless you allowed it for the company.
- **Not yet seen on a real Mac by us:** the steps in your checklist, above all the Keychain's questions and the logout.

## Tests

The engine service's tests were run ten times in a row on the final version: **[to be filled in] of 10 passed**.
