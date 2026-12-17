# X7-0 — Lid-close facts for keeping a company running (PRE-11)

**Date:** 2026-12-17. **Feeds:** REACH-0 (X7 outline Tasks 1–3; spec §8.7.1). **Owner leg:** none to write this; the
four probes in "Owner probes" below need the owner at the Mac (they change power state or need `sudo`).

**How this was gathered.** Only read-only commands were run: `pmset -g` (plain, `custom`, `cap`, `assertions`, `batt`,
`sched`, `systemstate`, `stats`, `log`), `ioreg -n IOPMrootDomain -r -d 1`, `man pmset`, `man caffeinate`,
`caffeinate -h`. Nothing was set, no sleep was requested, no `sudo`. The machine: an Apple-silicon MacBook Pro
(`Mac16,8`), **macOS 27.2.1** (build 26B131), on battery. **No macOS 26 machine was available**, so every "macOS 26"
statement below rests on the SDK headers (the 26.5 SDK is installed beside 27.2), the XNU source and the man page, which
are unchanged between the two, plus community reports. Re-run the read-only block on a macOS 26 Mac before REACH-1 ships.

## Summary

1. **A MacBook sleeps on lid close unless (a) it is in closed-display mode — on AC power with an external display
   attached — or (b) the system-wide `SleepDisabled` flag is set** (`pmset disablesleep 1`, root only). This is the
   kernel's rule, verified in XNU source: `shouldSleepOnClamshellClosed()` returns
   `!clamshellDisabled && !(desktopMode && acAdaptorConnected) && !clamshellSleepDisableMask`.
2. **Power assertions do not stop lid-close sleep.** The SDK header says so for `PreventUserIdleSystemSleep` ("The system
   may still sleep for lid close, Apple menu, low battery, or other sleep reasons"), and `PreventSystemSleep` is marked
   "Deprecated in 10.9. This assertion is not supported". `caffeinate` (any flag) keeps an *open* Mac awake; it does
   nothing for a closed lid.
3. **`pmset sleepnow` needs no administrator rights for the console user** — the header for the API behind it,
   `IOPMSleepSystem`, says "caller must be root or the console user". The man page's "must be run as root" covers
   *settings*, and `sleepnow` is not a setting. *Not run today (it would sleep the Mac): owner probe P2.*
4. **Spec gap (important): with `SleepDisabled` set, `pmset sleepnow` cannot sleep the Mac.** In XNU,
   `privateSleepSystem()` returns `kIOReturnNotPermitted` when `checkSystemSleepEnabled()` fails, and that check fails
   first on `userDisabledAllSleep` ("user-space sleep kill switch"), before any exemption for low battery or thermal
   state. So spec §8.7.1's plan — owner sets `disablesleep`, engine drains on battery and then runs `pmset sleepnow` — does
   not work as written. `SleepDisabled` is one global flag, not per power source, so it also keeps a Mac in a bag
   awake on battery. See "Design consequences".
5. **Brahma can detect all three states without privileges** from `IOPMrootDomain` properties: `SleepDisabled`,
   `AppleClamshellState` (lid closed now) and `AppleClamshellCausesSleep` (will closing the lid sleep). Observed values on
   this Mac: all three `No`.

## Facts

| # | Fact | Evidence | Status |
|---|---|---|---|
| F1 | Lid close sleeps unless the clamshell is disabled, or desktop mode (external display) **and** AC are both true, or a kernel client set a clamshell-sleep-disable bit | XNU `IOPMrootDomain.cpp` `shouldSleepOnClamshellClosed()`; `evaluatePolicy` dark-wake rule `clamshellClosed && !(desktopMode && acAdaptorConnected)` | verified (source, `main` branch) |
| F2 | Closed-display mode needs AC power, an external display, and (per Apple's former article HT201834) an external keyboard/mouse to wake it | Apple's HT201834 now redirects to "Connect displays to your Mac" (published 2026-04-06), which no longer describes closed-display mode; requirements come from F1 and third-party guides | partly verified (power + display from source; keyboard/mouse unverified) |
| F3 | Unplugging AC while closed in closed-display mode: `acAdaptorConnected` becomes false, so the clamshell rule now says sleep | F1 rule; `acwake` setting exists separately | verified (source); behaviour on 26 untested |
| F4 | `pmset disablesleep 1` sets `SleepDisabled` on the root domain (`setProperties` → `kPowerEventUserDisabledSleep` → `userDisabledAllSleep`) | XNU source; key is not in the man page (undocumented option) | verified (source); the `pmset` spelling is community-documented |
| F5 | `SleepDisabled` blocks **every** sleep path: idle, lid, Apple menu, `pmset sleepnow`, `IOPMSleepSystem` | XNU `checkSystemSleepAllowed()`: `if (userDisabledAllSleep) { err = kPMUserDisabledAllSleep; // 1. user-space sleep kill switch` precedes the low-battery and thermal exemptions | verified (source); owner probe P3 confirms on 26 |
| F6 | Changing any pmset setting needs root: "pmset must be run as root in order to modify any settings" | `man pmset` (page dated 2012-11-09, shipped with 27.2) | verified |
| F7 | `pmset sleepnow` without `sudo` works for the console user | `IOPMSleepSystem`: "For security purposes, caller must be root or the console user" (IOPMLib.h, 26.5 and 27.2 SDKs) | header verified; **command not run** (P2) |
| F8 | `caffeinate -i` / `PreventUserIdleSystemSleep` stops idle sleep only; lid close, Apple menu and low battery still sleep | IOPMLib.h discussion of `kIOPMAssertPreventUserIdleSystemSleep` | verified |
| F9 | `caffeinate -s` (system sleep) "is valid only when system is running on AC power"; it still does not stop lid-close sleep | `man caffeinate`; F1 | verified (man); lid part from source |
| F10 | `kIOPMAssertionTypePreventSystemSleep` is deprecated since 10.9, "not supported in any OS X releases"; `pmset -g assertions` still lists a `PreventSystemSleep` counter | IOPMLib.h; observed output | verified |
| F11 | `NetworkClientActive` keeps the system awake "as long as the system is on AC power"; a suggestion the OS may ignore | IOPMLib.h | verified |
| F12 | Assertions have no effect in Dark Wake | IOPMLib.h (both idle assertions) | verified |
| F13 | Detection without privileges: `ioreg -n IOPMrootDomain -r -d 1` shows `SleepDisabled`, `AppleClamshellState`, `AppleClamshellCausesSleep`; IOKit can read the same (`IORegistryEntryCreateCFProperty`) and `kIOPMMessageClamshellStateChange` notifies on change (bits `kClamshellStateBit`, `kClamshellSleepBit`) | observed output; IOPM.h | verified |
| F14 | `pmset -g` prints a `SleepDisabled 1` line when the flag is set | community guides | unverified (flag not set here, line absent) |
| F15 | `pmset -g log` records lid sleeps as `Entering Sleep state due to 'Clamshell Sleep'` | observed (8 such lines this week, all on battery) | verified |
| F16 | On Apple silicon, a lid-closed Mac with `SleepDisabled` keeps the internal panel lit at full brightness under the lid, burning battery | one third-party guide | unverified |
| F17 | macOS 26.x regressions are reported around clamshell wake and repeated clamshell sleep (26.2 MacBook Air M3; 26.6.2 MacBook Pro M3 Pro) | Apple Community and Developer Forums threads | unverified, hardware-specific |

## Ways to keep running with the lid closed

| Option | Needs | Survives lid close on AC | On battery | Brahma can undo | Verdict |
|---|---|---|---|---|---|
| Closed-display mode | AC + external display (+ input to wake) | yes | sleeps on lid close by itself (F3) — the safe default | nothing to undo | **Recommend first**: no root, no global flag, fails safe |
| `sudo pmset -a disablesleep 1` | owner runs one root command | yes | **stays awake** in a bag; `sleepnow` refused (F5) | no (needs root to set 0) | Only with the caveats below |
| `caffeinate` / IOPMAssertion | nothing | **no** (F8, F9) | no | yes | Use only for idle sleep with the lid open |
| Owner `sudoers` rule for `pmset disablesleep 0/1` | owner edits sudoers | yes | engine could clear the flag on battery | yes, via `sudo -n` | **Breaks the rule "Brahma never runs sudo"**; listed for the owner only |
| Privileged helper (SMAppService daemon) that toggles the flag | signed helper, owner approval in Login Items | yes | can clear the flag, then sleep | yes | Out of scope for REACH v1; a new privileged surface |
| Third-party apps (e.g. Amphetamine + its helper) | owner installs | yes | per app | — | Not Brahma's; doctor can only detect the result |

## Design consequences for REACH (recommendations, owner/controller to confirm)

1. **Detection (Task 1, doctor line).** Read `SleepDisabled`, `AppleClamshellCausesSleep`, the power source
   (`IOPSCopyPowerSourcesInfo`) and whether an external display is online. Doctor values:
   `lid-closed: will keep running (closed-display, on AC)`, `… (sleep disabled system-wide)`, `will sleep`. Never shell out
   to `pmset` for state; IOKit reads are enough.
2. **The human task (Task 1) should offer closed-display mode first** (no command). The `disablesleep` route shows the
   exact pair `sudo pmset -a disablesleep 1` / `sudo pmset -a disablesleep 0`, and says plainly that while it is on the
   Mac will not sleep anywhere, including in a bag, and Brahma cannot put it to sleep.
3. **Battery (Task 2) needs a different rule than the spec's.** When `SleepDisabled` is set and the Mac moves to
   battery: drain new work, then post a high-urgency notification asking the owner to plug in or run the undo command;
   do not promise sleep. `pmset sleepnow` (or `IOPMSleepSystem` from the engine, which runs as the console user) is used
   only when `SleepDisabled` is false — i.e. closed-display mode lost AC with the lid shut, where the kernel already
   sleeps (F3), so it is a belt-and-braces call.
4. **No assertion to fight lid sleep.** The engine may hold `PreventUserIdleSystemSleep` while turns run with the lid
   open on AC (as `caffeinate -i` does), released when idle; it must not claim this covers the lid.
5. **Thermals.** A closed lid with sleep disabled and heavy VM work is the hottest case; X6a's soak leg should log
   `pmset -g therm` and thermal warnings (read-only).

## Owner probes (macOS 26 Mac; each changes power state, so owner-run only)

| # | Probe | Expect |
|---|---|---|
| P1 | AC + external display, lid closed 10 min, engine running a soak; then unplug AC | stays awake on AC; `Clamshell Sleep` in `pmset -g log` within seconds of unplug |
| P2 | As a normal user (no sudo), lid open: `pmset sleepnow` | sleeps; `pmset -g log` shows a software sleep |
| P3 | `sudo pmset -a disablesleep 1`; `pmset -g` and `ioreg` show the flag; then `pmset sleepnow` | flag `1`/`Yes`; `sleepnow` does **not** sleep (F5); undo with `sudo pmset -a disablesleep 0` |
| P4 | With the flag set: `sudo pmset -b disablesleep 0` while on AC | tells whether the flag is per power source (expected: global, one root-domain key) |

## Open questions

1. Is closed-display mode an acceptable answer for "lid closed on power", given it needs an external display? If not,
   REACH accepts that a `disablesleep` Mac cannot be put to sleep on battery by Brahma (owner notified instead).
2. Does the owner want an optional privileged helper later (toggle the flag on power-source change)? It is the only way
   to honour both "lid closed on power" without a display and "a Mac in a bag never stays awake" without `sudo` from
   Brahma.
3. Floor: verified facts are from the 27.2 host and the 26.5 SDK; one run of the read-only block plus P1–P4 on a macOS 26
   Mac is still needed (C22's macOS 15 floor would need the same on 15).

## Sources (read 2026-12-17)

- `man pmset` (PMSET(1), dated 2012-11-09) and `man caffeinate` (CAFFEINATE(8), dated 2012-11-09), macOS 27.2.1.
- `IOKit.framework/Headers/pwr_mgt/IOPMLib.h` and `IOPM.h`, MacOSX26.5.sdk and MacOSX27.2.sdk (Command Line Tools):
  `kIOPMAssertPreventUserIdleSystemSleep`, `kIOPMAssertNetworkClientActive`, `kIOPMAssertionTypePreventSystemSleep`,
  `IOPMSleepSystem`, `kAppleClamshellStateKey`, `kAppleClamshellCausesSleepKey`, `kIOPMMessageClamshellStateChange`.
- XNU `iokit/Kernel/IOPMrootDomain.cpp`, `apple-oss-distributions/xnu` on GitHub, `main` branch:
  `shouldSleepOnClamshellClosed`, `handlePowerNotification`, `setProperties` (`SleepDisabled`), `dispatchPowerEvent`,
  `checkSystemSleepAllowed`, `privateSleepSystem`. The branch maps to a recent XNU release, not necessarily 26.x exactly.
- Apple Support, "Connect displays to your Mac" (published 2026-04-06; HT201834 redirects there) — no longer describes
  closed-display mode.
- Unverified community reports: Kanaries, "How to Make Mac Not Sleep: Keep Codex and Claude Code Running With the Lid
  Closed" (docs.kanaries.net); Apple Community "pmset no longer works with Tahoe 26.1" (thread 256191787, redirected,
  not read); Apple Community "MacBook Air M3 clamshell wake issue after macOS 26.2" (thread 256219530); Apple Developer
  Forums thread 847218 (Mac15,6 clamshell sleep resets on 26.6.2).
