# Check by hand: quitting and logging out

This logs you out once, so save your work in other apps first. Only you can do it: no test clicks a real menu or logs you
out.

**Before you start**

0. Copy `Brahma.app` to `/Applications` and open that copy. Brahma refuses to run its engine from inside its data folder or the
   workspaces folder (`~/Brahma`, which on a Mac is also `~/brahma`, so a build in `~/brahma/.build` is refused too).
1. Look at Settings › Engine. It should say that the engine is running. If it offers **Install**, press
   it, so that the engine also starts when you log in.
2. Give an agent something that takes a few minutes, and wait until it works.
3. Keep a Terminal window open. After each step, run these two:

   ```
   brahma engine status
   brahma status
   ```

   The first shows whether the engine runs (`running: pid …`), the second what each agent does. If Terminal does not know
   `brahma`, use `/Applications/Brahma.app/Contents/Helpers/brahma`.

An agent has to be working at the start of every step. Give it something new when it has finished. If agents do not start
working, `brahma why <company>` says what holds them.

| | Do this | You should see |
| --- | --- | --- |
| 1 | Press **⌘Q** | Brahma closes at once and asks nothing. The engine has the same pid, and the agent is still working. |
| 2 | Open Brahma. Right-click its Dock icon and choose **Quit** | The same as in step 1. |
| 3 | Open Brahma. Open the **Brahma** menu at the top left, hold **⌥** and click **Quit Brahma** | The question "Stop the engine and quit?", with what is running. |
| 4 | Click **Cancel** | Brahma stays open and the agent goes on working. |
| 5 | Click Brahma's icon in the menu bar and choose **Stop Engine and Quit**. The same question comes; click **Stop and Quit** | Brahma closes within about 15 seconds. `brahma engine status` says `running: no`. The agent's last turn says `interrupted`. |
| 6 | Wait a minute and run `brahma engine status` again | Still `running: no`. |
| 7 | Open Brahma | The engine starts again, and the agent takes up its work. |
| 8 | With the agent working, choose **Apple menu › Log Out** | Brahma asks nothing and does not hold up the logout. |
| 9 | Log in again. Do not open Brahma yet. Wait a minute | `brahma engine status` shows the engine running with a new pid. The turn that was running says `interrupted`, or the agent is already on a new one. |

**If you have two more minutes**

- Do step 3, and leave the question open. Log out. The question should go away by itself, and the logout should go through.
- With no agent working, choose **Stop Engine and Quit**. Brahma should close without asking.

**If something is different,** write down the step, what you saw and the time, and keep the output of
`brahma engine logs --lines 200`. If Brahma holds up the logout, press ⌥⌘Esc and force it to quit; the engine is a program
of its own and is not hurt by that.

## The Keychain's questions

No test touches your Keychain, so only you can see this part. It takes about ten minutes and one rebuild. The expected
answers come from Apple's published source, not from a real run, so a difference here is worth knowing.

**Before you start**

1. Have a version of Brahma from before this change installed, with at least one secret stored, and quit it with **Stop
   Engine and Quit**.
2. Copy the new `Brahma.app` over it in `/Applications`, and open only that copy.
3. If you use phone alerts, have them set up with a token or with Pushover.

Always choose **Allow**, never Always Allow: that is what this checks. macOS may want your login password with it. Note the
name in each question: `brahma` is the engine, `Brahma` is the app.

After this check, Always Allow is fine when the app, `Brahma`, asks for a secret: it saves you the question at every start of
the app until the next update, and gives the app no more than it had when it stored your secrets itself.

| | Do this | You should see |
| --- | --- | --- |
| 1 | Open Brahma | One question about `dev.brahma.owner` (the owner key), for Brahma. Until you answer, Settings › Engine says "the engine can't check the owner key". |
| 2 | Choose **Allow** and wait a few seconds | The engine starts by itself. Because of your secrets the app shows **Load secrets**. |
| 3 | Press **Load secrets** and choose **Allow** each time | One question per secret for `brahma`, and one for each phone-alert credential. Then one per secret for `Brahma`. The message goes away and agents work. |
| 4 | Let an agent take a turn that uses Brahma's tools | No question, and `brahma why <company>` names no secret. |
| 5 | Run `brahma engine restart`, then give an agent something | No question. The secrets are there at once. |
| 6 | Quit the app and open it again | No question by itself. The app may withhold some text and show **Load secrets**; pressing it asks for `Brahma` only, and agents work on meanwhile. Choose **Deny** once: the text stays withheld, and no secret is shown. |
| 7 | In the app, save a new secret, replace an old one, and save your phone-alert credentials again. Give an agent something, and press **Send test** beside the alerts | No question at all, and nothing held. The test alert arrives. |
| 8 | **The rebuild.** Build and install the app again (`scripts/make-app.sh`), and open it | No question about the owner key, and the engine starts. Agents are held and **Load secrets** is there. |
| 9 | Press **Load secrets** and choose **Allow** each time | As in step 3, once. |
| 10 | Run `brahma engine restart` | No question, nothing held. |

**If something is different,** write down the step, the name in the question, and what Brahma said. The two that matter most
are a question about `dev.brahma.owner` in step 8, and a question for `brahma` in step 5 or 10.
