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
the newer data is kept beside it as `brahma.sqlite.pre-restore-<time>`.

## B. Two test runs you will notice

They use made-up data in a temporary folder and a stand-in for Claude. They do not touch your data, your Keychain or your
Claude plan. Open Terminal, go to the Brahma source folder of this release, and leave the Mac alone while the first one runs.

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
| 11 | Enter `brahma engine restart`, then give an agent something to do. | No question, and the agent works. |
| 12 | In the app save a new secret, for instance `CHECK_KEY` with any text. If you use phone alerts, press **Send test** there. | No question, nothing on hold. The test alert arrives. |
| 13 | Enter `brahma canary run`. It uses a little of your Claude plan. | Every line passes, and no window asks you anything. Companies with the Sandboxed profile wait until this has passed once. |

```
brahma() { /Applications/Brahma.app/Contents/Helpers/brahma "$@"; }
```

If step 13 says that there is no probe file, or no probes, write some with `brahma canary edit` and run it again.

## D. Quitting, crashing and sleeping

Give an agent something that takes a few minutes before each step, and wait until it works. `brahma status` shows what each
agent does, `brahma engine status` whether the engine runs. If an agent does not start, `brahma why <company>` says why.

| | Do this | You should see |
| --- | --- | --- |
| 14 | Press **⌘Q**. Open Brahma again, then right-click its Dock icon and choose **Quit**. | Both times it closes at once and asks nothing. The engine keeps its number (`pid`), and the agent goes on. |
| 15 | Open Brahma. Open the **Brahma** menu at the top left, hold **⌥** and click **Quit Brahma**. Then click **Cancel**. | The question "Stop the engine and quit?", with what is running. After Cancel the agent goes on. |
| 16 | Click Brahma's icon in the menu bar, choose **Stop Engine and Quit**, and click **Stop and Quit**. After a minute enter `brahma engine status`. | Brahma closes within about 15 seconds. The status says `running: no`, and the agent's last turn says `interrupted`. |
| 17 | Open Brahma. | The engine starts and the agent takes up its work. The app may offer **Load secrets**; you can leave it. |
| 18 | Enter `brahma engine stop`. Leave the app open for a minute. Then press **Start** in **Settings › Engine**. | The engine stays stopped until you press Start. |
| 19 | Enter `brahma engine status` and then `kill -9` with the number it shows after `pid`. Use that number only. | Within about 15 seconds the engine runs again with another number, and the app says so. |
| 20 | With the agent busy, press **Restart** in **Settings › Engine** and choose **Wait**. Close the lid for ten minutes. | After you open it, Brahma still waits for the agent, or the agent has finished and the engine has restarted. The wait must not have run out while the Mac slept. |
| 21 | Quit Brahma. Copy `Brahma.app` from Applications into your workspaces folder `~/Brahma` and open that copy. Then quit it, put **that copy** in the Trash, and open the one in Applications. | The copy says that Brahma must be opened from Applications. The engine keeps its number the whole time. |

## E. Two unusual situations

| | Do this | You should see |
| --- | --- | --- |
| 22 | Only if you have a file `~/.zshrc`, and with no agent busy. Enter the first line below. Then enter the second line **in the same window**: it puts your file back. | The status says `tools PATH: saved from an earlier start`, and the engine runs. The last line of the second command is `file is back`. |
| 23 | Enter `security lock-keychain login.keychain-db`, then `brahma engine status`. Then enter `security unlock-keychain login.keychain-db` and your login password. | The status answers, and says so if there is something it cannot read. Brahma opens no window. Other apps may ask for your password while it is locked. |

First line of step 22 (it keeps a copy of your file, puts a line that fails at the top, and restarts the engine):

```
cp -p ~/.zshrc ~/.zshrc.brahma-check && { echo 'exit 1'; cat ~/.zshrc.brahma-check; } > ~/.zshrc && brahma engine restart; brahma engine status
```

Second line. Do not open a new Terminal window before you have run it, because it would close at once:

```
cat ~/.zshrc.brahma-check > ~/.zshrc && cmp ~/.zshrc ~/.zshrc.brahma-check && echo 'file is back'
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
