# Check by hand: quitting and logging out

This logs you out once, so save your work in other apps first. Only you can do it: no test clicks a real menu or logs you
out.

**Before you start**

1. Open Brahma and look at Settings › Engine. It should say that the engine is running. If it offers **Install**, press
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
