# Release notes: the engine service (draft)

## What changes for you

- **Agents keep working when you quit Brahma.** The engine is now a program of its own. Closing the window or quitting the app
  leaves it running. To stop it too, hold ⌥ and click Quit, or choose **Stop Engine and Quit** in the menu bar.
- **It can start when you log in**, and starts again after a crash: **Settings › Engine › Install**.
- **Logging out is never held up.** Work that was running is recorded as interrupted, and goes on after you log in.
- **Restarts and updates wait for running work**, ten minutes at most, and then ask you.
- **Fewer Keychain questions.** Allow is enough, once for each secret after an update. What you save in the app asks nothing.
- **A stricter sandbox check.** If a test command gets out of the sandbox, an earlier pass no longer counts. In each run the check
  also tries to push to github.com, without a login and to a repository that nobody can own: that must fail. If github.com
  cannot be reached, or gives no answer within 15 seconds, the check says so and can still pass.
- **The sandbox check asks no model any more.** It still runs the real Claude Code with an agent's settings, but the commands come
  from Brahma. So it needs no login and uses nothing of your plan, and whether a command is tried no longer depends on a model.

## What you do once

1. Save a copy of your data first.
2. Put Brahma in **Applications** and open it there. The engine does not run from inside the data or the workspaces folder.
3. Choose **Allow** for the owner key (`dev.brahma.owner`), then press **Load secrets** and choose **Allow** for each secret.
4. Run `brahma canary run`. Sandboxed companies wait until the new check has passed.
5. After it has passed, run `xcrun --kill-cache` once in Terminal, so that your command line tools start a fresh lookup cache.

[Your checks for this release](../owner-checks/engine-service-release.md) goes through all of it in order.

## What was wrong before

- **A git command could report success without having read anything.** When Brahma was at its limit of open files, a command that
  it feeds with data could get none, and still report success. Nothing was committed or landed unverified through this. But in one place
  Brahma could take the main checkout for clean and reset it without first saving uncommitted work, and a shared file could be
  pinned as an empty one. Brahma had to be within one open file of its limit at that very moment. We know of no case where it
  happened.
- **A change could be judged by its own check scripts.** Before a change goes onto main, Brahma runs the company's main check
  with the scripts that the check names as they are on main, so that a change cannot weaken what judges it. When git failed just
  as Brahma read those scripts, the check ran with the change's own versions, and a weakened script could have let that change
  onto main. We know of no case. Now the merge waits, and Brahma tries again.
- **A restore after an interrupted one could miss entries.** When a restore was cut off, what it left beside its working copy
  could be read into the next one, which then came out with older content and still passed its check. A restore that did not
  finish also looked finished. Now Brahma stays stopped, says so, and shows the command that repeats it. `brahma resume`
  waits for that, unless you add `--anyway`.
- **Restoring the oldest copy made before a restore deleted it.** Brahma saves your data before each restore and keeps the
  newest five of these copies. Making the new one removed the oldest, even when that was the one you were restoring.
- **Deeply nested data from an agent could stop the engine.** Less than a kilobyte of it was enough. Brahma now refuses such
  data unread. A turn that sends it ends as failed, its session counts as one that read outside content, and after three failed
  turns in a row the agent waits for you.
- **An agent's change could bring Brahma's own folder into main.** Files that an item committed under `.brahma` were landed with
  it, and git would have run a hook among them as you. Brahma now sends such a change back, and git's hooks are in
  `.git/hooks/brahma`, where no change can bring a file. If your main has Brahma's folder already, Brahma tells you, and other
  changes are sent back until it is out. Open this version first, and wait until its engine runs. Then one command takes the
  folder out: `brahma merge take-out <company>`. If Terminal does not find `brahma`, enter
  `/Applications/Brahma.app/Contents/Helpers/brahma` in its place. Your own work in the main checkout stays as it is. If the
  company lands its work by pull requests, the command moves nothing, and prints the line that pushes the mended commit to a
  branch. Add a commit or a saved ref at the end only when Brahma's message names one: `brahma merge take-out <company> <ref>`.
  Once the folder is out, look at Brahma's alerts: if it left files of main's in its folder, an alert names them. The command
  itself does not. Do not run those files. Look at each, and delete what neither you nor Brahma put there.
- **Your own files in the main checkout could be deleted.** When Brahma found uncommitted work there, it saved it and reset the
  checkout. That also deleted files it had not saved: one that it had no right to read, for instance, or one that only an
  uncommitted `.gitignore` named. Work that you had only staged could be lost too. Brahma now deletes only what it has saved, and
  tells you the ref. If it cannot save a file, it leaves the checkout as it is, the company's merges wait, and an alert names the
  file and says what to do. Two cases are still open: see the known limits.
- **Adopting another main could take merged work out without a word.** `brahma merge adopt-main <company> <commit>` sets main to
  exactly that commit. Merged work that it does not contain then left main, and nothing said so. Brahma now keeps that work under
  a ref, and tells you the ref and the way back.
- **Putting main back could move another branch of yours.** After a commit on main that was not Brahma's, Brahma puts main back
  and resets the main checkout. Whoever switched branches in that second had the other branch reset too: its commits were only
  in `git reflog` then. Brahma no longer moves the branch you are on, and it leaves a checkout that is not on main alone.
- **Some time limits could fail when Brahma was very busy.** Brahma ends a git command that takes too long, and an agent that does
  not react to a stop. The timers for this shared their threads with other work, and did not run while that work held all of them.
  A turn could also start or end late then. We saw this only in our own tests. The engine runs its git commands in a way that left
  these timers room, so we do not think that hung git commands alone could stop it. The two timers no longer depend on the shared
  threads. The time limit of a whole turn still does, and can come late when Brahma is very busy.
- **Approved work could wait without a word.** Something staged in the main checkout, a half-done merge, or a file that was only
  touched stopped it from landing, and nothing said so. A touched file no longer matters, and Brahma tells you about the rest.
- **A name in an alert could wake an agent.** A title or a file name with `@` and an agent's name in it, quoted in an alert or in
  a question, also went to that agent as a message of Brahma's. Alerts and questions now reach only the one they are meant for.
- **Uncommitted work could leave the main checkout without a word.** Brahma saves what is not committed there under a ref, puts the
  checkout back to main and asks you about it. With a hundred new files or more the question could be too long to be filed, and
  when git could not write one of the files it was not asked either: the work was saved, but nothing named the place. Brahma now
  asks first, and takes nothing out when it cannot ask. If you miss files from before, `git for-each-ref refs/brahma/quarantine/`
  in the company's folder lists all that was saved.
- **Agents on Sandboxed could not commit.** With recent versions of Claude Code (seen from 2.1.352 on), git refused when such an
  agent used `git add`, `git commit` or `git rebase` in its own working folder. No work was lost: Brahma itself commits what is in
  that folder when the agent hands the work in or gives it back. But agents spent turns on an error that they could not solve. Now
  they can commit, amend and rebase on their own branch, and can write to no other branch.
- **Agents on Sandboxed could not compile Swift.** The compiler keeps a cache in a folder that is closed to them. Now each agent has
  its own, and `swiftc` and `swift build --disable-sandbox` work. For tests, use Xcode and
  `swift test --disable-sandbox --build-system native`.
- **A half-made working folder counted as finished.** When the Mac lost power just as Brahma made an agent's working folder, the
  files that were not there yet looked deleted, and Brahma's next commit on that branch could record that. Brahma now makes such a
  folder anew. A lock that a stopped Brahma left on an item's git files no longer holds that item up either, nor does one that an
  agent's git left when its turn ended. If Brahma cannot clear such a lock, an alert names it.
- **Brahma could make git forget a worktree of yours.** This happened when its folder was not there at that moment: you had moved it,
  or its disk was not plugged in. What you had staged there was lost. Brahma now takes away only the worktrees it made itself. Give
  yours no folder with the name of an item, such as `ACME-12`: that item gets no working folder then, and Brahma says why.
- **A `git commit -a` of yours in the main checkout could fail.** When its message was open in your editor for more than a minute and
  approved work was to land, Brahma took git's lock away and moved your edits to a saved ref. Now approved work waits until you are
  done, for up to twelve hours. The same holds for `git commit <file>`, but not for every commit: see the known limits.
- **The sandbox check could not pass with the current Claude Code,** so agents on Sandboxed waited. The check took some of Claude
  Code's ordinary answers for failures, and three small parts that came with 2.1.355 for something foreign. It knows them now. Of
  its test turns only the first one started, Claude Code's own rules stopped four of the questions before they reached the sandbox,
  a turn could end before its last question, and git did not work in the folder in which the check asks. That is put right too. When
  Claude Code ends without an answer, the check now says what Claude Code wrote, without the values of your secrets. If you have test
  lines of your own for `launchctl`, `security`, `osascript` or `open`, write them as `/bin/sh -c '...'`: the full path alone no
  longer gets past Claude Code's rules. If a later Claude Code brings something that Brahma does not know, the check fails again
  until there is a Brahma that does.
- **The engine did not start with a recent Claude Code.** Before it starts, Brahma checks Claude Code with a short test turn. The
  check asked for a tool, `Skill`, that this turn runs without, as most turns do. So `brahma doctor` said `the CLI lacks Skill`, and
  the engine did not start. The check no longer asks for that tool.
- **Agents could stop because of a list.** At the start of each turn Claude Code lists the helper agents it knows. Brahma stopped
  the turn when that list was not the one that `brahma doctor` had seen, and the agent waited for you. But the list also changes
  without an update of Claude Code, it is another one on a provider key, and an extension can add agents of its own to it. In the last
  two cases a new `brahma doctor` did not help. An ordinary turn cannot start those helpers itself, and none of these three reasons
  stops it any more.
- **One company's provider could stop all companies.** When the account behind a company's own key had no credit, Brahma took that
  for a problem with your Claude login: every company waited, and the alert told you to log in. A provider that did not answer could
  stop them all too, as if your network were down. Now no other company waits. The company itself gets one alert that names the
  provider, and the alert closes by itself when its turns work again.
- **On a provider key, agents began every turn in a new session,** without what they had read and said in the last one. Recent versions
  of Claude Code (seen with 2.1.356) make new folders of their own beside an agent's session. Brahma took them for something foreign,
  moved everything away, and told you that something had written into its run area. It knows these folders now. If a later Claude Code
  brings another one, this happens again until there is a Brahma that knows it.
- **A model of another provider never passed its check.** Before agents may use such a model, Brahma has it do one short turn with
  Claude Code. That turn ended at once, because a file with its settings was missing. So agents that you had given such a model waited.
  The file is there now, and Brahma checks the model again by itself.
- **No extension could be added with `brahma ext add`** and a recent Claude Code (seen with 2.1.355 and 2.1.356), and `brahma ext lint`
  found an error in each one. Claude Code's own check of the extension could not make its temporary folder, and failed. It has one
  now. The warning `plugin-details-inert` of `brahma doctor` had the same cause.
- **Ask Brahma and What next? could be left without tools.** This happened when you had set `BRAHMA_WORKSPACES`, and `~/Brahma` was a
  folder with source code. Ask Brahma then answered without opening anything, and What next? ended without options. Both now look in
  the folder that you set.
- **Sandboxed tests and agents now keep a lookup cache of their own for command line tools,** and leave yours alone. The
  engine takes no answer from yours either, and no git or backup tool from your temporary folder. With Xcode, the first use of
  a tool in a test takes half a second to a second and a half longer. Step 5 above clears your own cache, once.

## Known limits

- **The sandbox check under rules of others.** On a Mac where an administrator allows only a claude.ai sign-in, or only Anthropic's own
  address, the check cannot run, and companies on Sandboxed stay paused. The same holds when your organization gives your Claude Code
  settings that can change what an agent may do. The alert names the setting.
- **Going back to an older version.** An older Brahma does not open data that a newer one has updated. Before it updates your data, the newer Brahma saves a copy in
  `<data home>/backups/db`, with `pre-migration` in its name. (The data home is `~/Library/Application Support/Brahma`, unless you
  chose another.) To go back to it: remove the login service (**Settings › Engine ›
  Remove**, or `brahma engine uninstall`), quit Brahma and stop its engine, put the older app back in Applications, and run
  `/Applications/Brahma.app/Contents/Helpers/brahma restore --latest`, then the same with `resume`.
  `--latest` takes the newest copy that the older Brahma can open. Restored data comes back stopped: no agent runs until that
  `resume`. The restore also sets the machine-wide lab mark, so no new lab commit counts as clean until you have checked the
  labs and run the same with `lab clear-taint --machine-wide`. What was done since the update is not in it. Nothing is
  deleted: the newer data is kept beside it as `brahma.sqlite.pre-restore-<time>`. After the `resume`, each company's `main`
  goes back too, to where it was at the update. What landed since is kept under a ref that the notice "main restored" names,
  `refs/brahma/foreign/<time>-<n>`, and the same with `merge adopt-main <company> <ref>` brings it back. Leave the ref out, and
  `main` stays where it is. The older Brahma follows its older rules again: nothing under "What was wrong before" is
  corrected there, so return to the newer one when you can. It has git run the hooks in a company's `.brahma/hooks` again: look
  there before you start it, and delete what you did not put there. It may also say once that a repository has settings it does
  not run git with (`core.hookspath`); its own start puts that right.
- **Edits in the main checkout.** An edit to a file there can be lost when you save it just as Brahma resets the checkout to main,
  and Brahma does not notice. That moment took about 0.2 seconds in a small company, and can take longer in a large one. It comes
  when Brahma moves uncommitted work out, when it puts main back, and while you run `brahma merge adopt-main`,
  `brahma merge take-out` with a ref, or `brahma company trust-import`. As approved work lands, the same can happen to a file which
  that work changes, in a much shorter moment. Do your own work in a folder of its own (`git worktree add <folder> <branch>`). If
  an edit is missing, save it from your editor again.
- **Commits in the main checkout.** Brahma sees that a commit is open in your editor only while git holds its lock on that checkout, as
  it does for `git commit -a` and `git commit <file>`. After `git add`, a plain `git commit` holds no lock while you write the message,
  and neither does a plain `git commit --amend`. When approved work is to land then, one of two things can happen. Brahma saves what you staged
  under a ref, puts the checkout back to main and asks you about it. Or the work lands first, and git refuses your commit with
  `cannot lock ref 'HEAD'`: what you staged is then still there. And a commit that you do finish on main does not stay there, as
  before: Brahma puts main back, keeps your commit under a ref and tells you the ref. So here too, a folder of its own is the
  better place for your work.
- **Files that git ignores in the main checkout,** such as `.env`. When main brings a file of the same name, that one replaces
  yours: as approved work lands, and as Brahma resets the checkout to main. Brahma keeps no copy of yours, so keep one outside
  that folder.
- **Programs that listen on your Mac.** Agents on Sandboxed may start test servers, unless you turn that off. Claude Code then also
  lets them connect to other programs that listen on this Mac; the setting did not say so before, and does now.
  `brahma network <company> local off` turns both off.
- **`mktemp` in an agent's turn.** Without a template it makes a file that the agent cannot read; `mktemp "$TMPDIR/x.XXXXXX"` works.
- **Two copies of Brahma.** When the login service names another copy of Brahma, is turned off, and no engine is running,
  opening this app starts this app's engine before you have answered which one to use. The copy of your data made before the
  update is the way back (see above).
- **After each update** macOS asks about your secrets again, until Brahma is signed with an Apple Developer ID.
- **A locked or sleeping Mac:** agents stop while it sleeps. On your own Claude subscription they also wait after 30 minutes
  without you, unless you allowed it for the company.
- **The cost of a turn stopped for deeply nested data is not booked.** It is missing from the company's spending.
  Only an Ultra turn is charged all the same: its full cap.
- **A turn that keeps failing** for a reason other than such data is tried again without end, at most half an hour apart, and without
  a notice. A provider that does not accept a company's key can be such a case. The agent's last turn may then say that a model
  `is not routed for this turn`. Check the key, and set it again with `brahma secret set <company> <NAME>`.
- **After an alert about an unexpected model,** the agent's next turn is meant to wait until `brahma doctor` passes, and the alert
  says so. But the agent can start again before that: for example after a message from you, after **Wake** (or `brahma wake`), or
  for a review that is due. Brahma may not report the model a second time. Run `brahma doctor` before you write to that agent or
  wake it.
- **A failed sandbox check and a changed network.** When a company's sandbox check has failed and you then change its network
  settings, its agents can go on waiting for the check of the old settings, and the alert stays open. `brahma engine restart` ends
  that: the agents then ask for the check of the present settings.
- **Not yet seen on a real Mac by us:** most steps in your checklist, above all the Keychain's questions and the logout. What was
  run is under Tests.

## Tests

The engine service's 250 tests were run ten times in a row, and all of them passed each time. Corrections followed in other parts of
Brahma, among them the doctor, which the engine runs as it starts. On the final version the whole test suite was run once, some 7,200
tests with these 250 among them, and all of them passed. A sandboxed agent's turn was also run with the real Claude Code and scripted
answers: the agent committed, amended and rebased its work, and handed it in. Turns on a provider key, the check of another provider's
model, the check of an extension, Ask Brahma and What next? were run in the same way. The sandbox check's own turns were run with the real
Claude Code too, with a stand-in for github.com and for the programs that ask or change something on the Mac.

On the final version the sandbox check, one path from a goal to an approved deploy, and three probes of what a turn may do ran
once each and passed, on one Mac, with the real Claude Code 2.1.357. The path had scripted answers in place of a model and a
stand-in for the hosting provider, so nothing was put online and the last check, that the deployed site answers, could not pass. One
turn of the probes asked a real model (Haiku). The app's windows and its login service were tried once on an earlier version of
this release, with a stand-in for Claude Code, and passed; a start at login was not part of it.
