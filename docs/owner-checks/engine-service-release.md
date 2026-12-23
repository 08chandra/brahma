# Your checks for the engine service release

Only you can do these: no test clicks a real menu, answers your Keychain or logs you out. Go through them once, from top to
bottom. Plan about two hours, some of it waiting. You log out once, at the end.

Nothing here deletes your data. If a step goes differently, stop there and send the step's number, what you saw (a picture is
best), the time, and the text of `brahma engine logs --lines 200`. Look through that text first and take out what is private.

**Questions you will get:** one for the owner key, one or two for each stored secret, your login password once in step 23, and
Touch ID or your password if macOS wants it with a question. Any other question is worth reporting.

## A. Save a copy first

| | Do this | You should see |
| --- | --- | --- |
| 1 | In the Brahma you have now, open **Settings › Backups** and press **Back up now**. Let running work finish, then quit Brahma, and stop `brahma run` if you use it. | The time of the last snapshot is now. |
| 2 | In Finder choose **Go › Go to Folder** and enter `~/Library/Application Support`. Copy the folder **Brahma** to an external disk, or to a new folder in your home folder. Do the same with your workspaces folder, `~/Brahma`. | Both copies open, and are about as large as the originals. |
| 3 | If there is a Brahma in **Applications**, move it into the same new folder. | The old app is kept, not deleted. |

Keep these copies until you are content with the new version. They hold your owner key, so keep them off shared disks and
cloud folders. Your secrets are in the Keychain and not in the copy.

**Going back to an older version** (only if you have to; it is no step of this list). An older Brahma does not open data that a newer one has updated. Before it updates your data, the newer Brahma saves a copy in
`<data home>/backups/db`, with `pre-migration` in its name. To go back to it: remove the login service (**Settings › Engine ›
Remove**, or `brahma engine uninstall`), quit Brahma and stop its engine, put the older app back in Applications, and run
`/Applications/Brahma.app/Contents/Helpers/brahma restore --latest`, then the same with `resume`.
`--latest` takes the newest copy that the older Brahma can open. Restored data comes back stopped: no agent runs until that
`resume`. The restore also sets the machine-wide lab mark, so no new lab commit counts as clean until you have checked the
labs and run the same with `lab clear-taint --machine-wide`. What was done since the update is not in it. Nothing is deleted:
the newer data is kept beside it as `brahma.sqlite.pre-restore-<time>`. After the `resume`, each company's `main`
goes back too, to where it was at the update. What landed since is kept under a ref that the notice "main restored" names,
`refs/brahma/foreign/<time>-<n>`, and the same with `merge adopt-main <company> <ref>` brings it back. Leave the ref out, and
`main` stays where it is. The older Brahma follows its older rules again: read "Going back to an older version" in the
[release notes](../release-notes/engine-service.md) before you start it.

## B. Two test runs you will notice

They use made-up data in a temporary folder and a stand-in for Claude. They do not touch your data, your stored secrets or your
Claude plan. Brahma's sandbox check may run by itself meanwhile, with its dummy files (step 11). Open Terminal, go to the Brahma
source folder of this release, and leave the Mac alone while the first one runs.

| | Do this | You should see |
| --- | --- | --- |
| 4 | `SMOKE_CASES=A,B,C,D,E,F scripts/smoke-app.sh` | It builds for some minutes. Then a Brahma window opens and closes six times and comes to the front, with a Dock and a menu bar icon. The last line is `SMOKE PASSED`. |
| 5 | `scripts/smoke-app.sh --launchd` | No window. macOS may say that a background item for `brahma` was added; that one is the test's, and the test removes it. The last line is `SMOKE PASSED`. |

If one ends with `SMOKE FAILED`, send everything from the last `SMOKE OK` on.

## C. Install, and the Keychain's questions

In this part choose **Allow** each time, never Always Allow: that is what is being checked. In a question, `brahma` is the
engine and `Brahma` is the app.

| | Do this | You should see |
| --- | --- | --- |
| 6 | Run `scripts/make-app.sh`, copy `.build/Brahma.app` to **Applications**, and open that copy. | One question about `dev.brahma.owner`. |
| 7 | Choose **Allow** and wait a few seconds. | The engine starts by itself. With secrets stored, the app shows **Load secrets**. |
| 8 | Press **Load secrets**, and **Allow** each time. | One question for each secret and each phone-alert credential for `brahma`, then one for each secret for `Brahma`. The message goes away. |
| 9 | In **Settings › Engine** press **Install**, if it is offered. | It says that the engine is running. macOS may say that a background item was added. |
| 10 | In a new Terminal window enter the line below this table. Keep this window open until the end. Then enter `brahma engine status`. | `installed: loaded (dev.brahma.engine)` and `running: pid` with a number. |
| 11 | Enter `brahma canary run`. It uses a little of your Claude plan. For the check it puts small dummy files into your home folder and into folders such as `~/.ssh`, and takes them away again. | The last line begins with `sandbox canary passed`, and no window asks you anything. Companies with the Sandboxed profile (the default) wait until this has passed once. |
| 12 | Enter `xcrun --kill-cache` once: your command line tools then start a fresh lookup cache. Enter `brahma engine restart`, then give an agent something to do. If you have no company yet, make one first. | No question, and the agent works. |
| 13 | In the app save a new secret, for instance `CHECK_KEY` with any text. If you use phone alerts, press **Send test** there. | No question, nothing on hold. The test alert arrives. |

```
brahma() { /Applications/Brahma.app/Contents/Helpers/brahma "$@"; }
```

If step 11 says `did not pass`, enter it once more. If it says so again, send all of its lines. That there is no owner probe file
is fine: the file is optional.

## D. Quitting, crashing and sleeping

Give an agent something that takes a few minutes before each step, and wait until it works. `brahma status` shows what each
agent does, `brahma engine status` whether the engine runs. If an agent does not start, `brahma why <company>` says why.

| | Do this | You should see |
| --- | --- | --- |
| 14 | Press **⌘Q**. Open Brahma again, then right-click its Dock icon and choose **Quit**. | Both times it closes at once and asks nothing. The engine keeps its number (`pid`), and the agent goes on. |
| 15 | Open Brahma. Open the **Brahma** menu at the top left, hold **⌥** and click **Quit Brahma**. Then click **Cancel**. | The question "Stop the engine and quit?", with what is running. After Cancel the agent goes on. |
| 16 | Click Brahma's icon in the menu bar, choose **Stop Engine and Quit**, and click **Stop and Quit**. After a minute enter `brahma engine status` and `brahma status`. | Brahma closes within about 15 seconds. The first says `running: no`, the second `last turn: interrupted` for the agent. |
| 17 | Open Brahma. | The engine starts and the agent takes up its work. The app may offer **Load secrets**; you can leave it. |
| 18 | Enter `brahma engine stop`. Leave the app open for a minute. Then press **Start** in **Settings › Engine**. | The engine stays stopped until you press Start. |
| 19 | Enter `brahma engine status` and then `kill -9` with the number it shows after `pid`. Use that number only. | Within about 15 seconds the engine runs again with another number, and the app says so. |
| 20 | With the agent busy, press **Restart** in **Settings › Engine** and choose **Wait**. Close the lid for ten minutes. | After you open it, Brahma still waits for the agent, or the agent has finished and the engine has restarted. The wait must not have run out while the Mac slept. |
| 21 | With no agent busy, quit Brahma. Copy `Brahma.app` from Applications into your workspaces folder `~/Brahma` and open that copy. There, in **Settings › Engine**, press **Use this app's engine**. Then quit it, put **that copy** in the Trash, and open the one in Applications. | After the press a red line says that the program is inside the workspaces folder, and to copy Brahma.app to /Applications and open it from there. The engine keeps its number the whole time. |

## E. Two unusual situations

| | Do this | You should see |
| --- | --- | --- |
| 22 | Only if you have a file `~/.zshrc`, and with no agent busy. Enter the first line below and wait about 20 seconds. Then, whatever it printed, enter the second line **in the same window**: it puts your file back. | The status says `engine: running`, and a line begins with `tools PATH: saved from an earlier start`. The second line prints `file is back`. |
| 23 | Enter `security lock-keychain login.keychain-db`, then `brahma engine status`. Then enter `security unlock-keychain login.keychain-db` and your login password. | The status answers, and says so if there is something it cannot read. Brahma opens no window. Other apps may ask for your password while it is locked. |

First line of step 22 (it keeps a copy of your file, puts a line that fails at the top, restarts the engine, and asks for the
status once the engine is up). If it prints nothing at all, there is a copy from an earlier try: enter the second line, then this
one again.

```
test ! -e ~/.zshrc.brahma-check && cp -p ~/.zshrc ~/.zshrc.brahma-check && { echo 'exit 1'; cat ~/.zshrc.brahma-check; } > ~/.zshrc && brahma engine restart && sleep 15 && brahma engine status
```

Second line. Do not open a new Terminal window before you have run it, because it would close at once. If it says
`No such file or directory`, your file was put back before, and that is fine:

```
cp -p ~/.zshrc.brahma-check ~/.zshrc && rm ~/.zshrc.brahma-check && echo 'file is back'
```

## F. The one logout

Save your work in other apps first.

| | Do this | You should see |
| --- | --- | --- |
| 24 | With an agent busy, hold **⌥** and click **Quit Brahma** as in step 15, and leave the question open. Choose **Apple menu › Log Out**. | The question goes away by itself, and the logout goes through. If it does not, press ⌥⌘Esc and force Brahma to quit; the engine is not hurt by that. |
| 25 | Log in. Do not open Brahma. Open Terminal, enter the `brahma() …` line of part C again, wait a minute, and enter `brahma engine status` and `brahma status`. | The engine runs with a new number. The interrupted turn says `interrupted`, or the agent is already on a new one. No work was done twice. |

That is all for now.

## G. When you install the next build

Not today: do this the next time you get a newer Brahma, so that it costs you no extra questions.

| | Do this | You should see |
| --- | --- | --- |
| 26 | With an agent busy, copy the new app over the one in **Applications** and open it. | The app waits for the running work (ten minutes at most, then it asks you). The engine restarts once, and the agent's result is kept. No question about `dev.brahma.owner`. |
| 27 | Press **Load secrets** and choose **Allow**, as in step 8. Then enter `brahma engine restart`. | The same questions once more, then none after the restart. |

The two that matter most here are a question about `dev.brahma.owner` in step 26, and one for `brahma` after the restart in
step 27.

After this, **Always Allow** is fine when `Brahma`, the app, asks for a secret: it saves you the question at every start until
the next update. For `brahma`, Allow is enough.
