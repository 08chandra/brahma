#!/bin/bash
# Builds a debug app and checks it against a seeded temp home as a client of the engine service (Plan R Tasks 19 and 20).
#
#   scripts/smoke-app.sh             cases A-G. A-F open the app's window; none uses launchd (BRAHMA_ENGINE_UNMANAGED=1).
#   scripts/smoke-app.sh --service   case G only: the service and its commands. No window, no launchd.
#   scripts/smoke-app.sh --launchd   case L only: the login service, loaded into launchd under this run's own label and removed
#                                    again. No window. Never part of the default run.
#   scripts/smoke-app.sh --plan      says what each of these would register, show and remove. Builds, starts and asks nothing.
#   SMOKE_CASES=E,F scripts/smoke-app.sh   only those cases of A-G.
#
# Every mode uses its own data home and workspaces in a new temp folder, the owner key and secrets in files there
# (never the login Keychain), and scripts/fake-claude.sh for claude. The owner's engine, home and LaunchAgent are never named.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { sed -n '2,12p' scripts/smoke-app.sh | sed 's/^# \{0,1\}//'; }
plan() {
  cat <<'PLAN'
Every mode
  builds    .build/Brahma.app in this checkout (refused while a Brahma runs from it)
  makes     a temp folder ($TMPDIR/tmp.*) with the data home, workspaces, owner key and secrets; removed at the end
  starts    engine services of that home only, stopped at the end
--service (case G)
  registers nothing
  shows     nothing
  removes   the temp folder
default (cases A-G)
  registers nothing with launchd
  shows     the app's window, a Dock icon and a menu bar item: 6 launches, one after another, some minutes in all; the
            app comes to the front
  writes    ~/Library/Preferences/dev.brahma.harness.<random>.plist, and maybe a Saved Application State folder of the same
            name (macOS makes them for any app with a window)
  removes   those two and the temp folder
--launchd (case L)
  registers one launchd job in your login session, dev.brahma.engine.<8 hex digits> (from the temp home's path; printed before
            it is loaded, and refused if it is the real label dev.brahma.engine)
  its plist <temp home>/LaunchAgents-parked/<label>.plist: start at login is off, so nothing is written to ~/Library/LaunchAgents
            and nothing is left to start at the next login
  shows     no window. macOS may show a "background item added" notice for `brahma` and list it in System Settings > General >
            Login Items; whether it does for a plist outside ~/Library/LaunchAgents has not been tried
  kills     its own service once (kill -9 of the pid it recorded, checked first), to see launchd start it again
  removes   the job (brahma engine uninstall, then launchctl bootout of exactly that label if it is still there), the temp folder
PLAN
}

MODE=app
case "${1:-}" in
  "") ;;
  --service) MODE=service ;;
  --launchd) MODE=launchd ;;
  --plan) plan; exit 0 ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 64 ;;
esac
[ $# -le 1 ] || { usage >&2; exit 64; }

# make-app.sh replaces .build/Brahma.app: not under an app or engine that runs from it.
if [ -n "$(ps -axo command= | grep -F "$PWD/.build/Brahma.app/Contents/" | grep -vF grep || true)" ]; then
  echo "smoke-app.sh: a Brahma runs from $PWD/.build/Brahma.app, which this would replace; stop it first" >&2
  exit 1
fi

scripts/make-app.sh debug
TMP="$(mktemp -d)"
CLI_PID=""
APP_PID=""
LABEL=""
# Item 20: the app runs as a throwaway harness copy, so nothing here writes the owner's dev.brahma.app defaults.
. scripts/harness-app.sh
cleanup() {
  [ -n "$CLI_PID" ] && kill -INT "$CLI_PID" 2>/dev/null || true
  [ -n "$APP_PID" ] && kill -KILL "$APP_PID" 2>/dev/null || true
  # The service outlives the app by design: this run's own (its home is $TMP/home) is stopped here, then killed if it hangs.
  [ -n "${CLI:-}" ] && { "$CLI" engine stop >/dev/null 2>&1 || "$CLI" engine kill >/dev/null 2>&1 || true; }
  harness_app_cleanup
  if ! unload_label; then
    echo "smoke-app.sh: launchd still has $LABEL; $TMP is kept. To end it: launchctl bootout gui/$(id -u)/$LABEL" >&2
    return 0
  fi
  rm -rf "$TMP"
}
# Case L's job, and only that: gone from launchd, or false. LABEL is set only once it has been checked (`label_of_this_run`).
unload_label() {
  [ -n "$LABEL" ] || return 0
  managed engine uninstall --now >/dev/null 2>&1 || true
  if loaded; then /bin/launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true; fi
  for _ in $(seq 1 225); do loaded || return 0; sleep 0.2; done
  return 1
}
loaded() { /bin/launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; }
# The CLI as the owner's shell runs it: with launchd. Case L only.
managed() { env -u BRAHMA_ENGINE_UNMANAGED "$CLI" "$@"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
export BRAHMA_HOME="$TMP/home"
# Dev/demo only: keep the owner-key hash in the temp home so nothing here touches the login Keychain (a rebuilt
# ad-hoc-signed binary makes macOS ask for the login password on every Keychain access). The CLI and app refuse
# this for the default data home.
export BRAHMA_OWNER_KEY_STORE=file
export BRAHMA_SECRET_STORE=file
export BRAHMA_WORKSPACES="$TMP/workspaces"
export BRAHMA_CLAUDE="$PWD/scripts/fake-claude.sh"
# Ruling 9: a scripted run's service is the unmanaged one (refused for the default home and workspaces), never the LaunchAgent.
export BRAHMA_ENGINE_UNMANAGED=1
mkdir -p "$BRAHMA_HOME" "$BRAHMA_WORKSPACES"
scripts/seed-demo.sh >/dev/null

harness_app_prepare "$TMP"
APP="$HARNESS_APP"
# The copy's own CLI: the engine runs from the temp folder, so nothing registered or running names the checkout.
CLI="$HARNESS_BUNDLE/Contents/Helpers/brahma"
# The lifecycle cases need @ceo's fake turn to run. A Sandboxed turn starts only after the sandbox canary passed for the claude
# that runs it (its fingerprint is in the canary key), and the canary's turn layer needs the real claude program to run
# the probes: scripts/fake-claude.sh runs none, so it can never pass and a Sandboxed Acme would never take a turn here. Acme runs
# Workspace: this smoke checks the app; `brahma canary run` with a real claude checks the sandbox.
"$CLI" company profile Acme workspace >/dev/null
# On a Mac nobody has touched for 30 minutes, a company on the subscription takes no turn without this opt-in, and every case
# that waits for one would fail. This home's claude is the fake one.
"$CLI" company set Acme auth subscription --unattended >/dev/null
BIN="$TMP/bin"
mkdir -p "$BIN"
ln -s "$BRAHMA_CLAUDE" "$BIN/claude"

fail() { echo "SMOKE FAILED: $1" >&2; exit 1; }
# Like `grep -q`, but reads all of its input: under pipefail, `grep -q` can end a writer early and turn a match into a failure.
has() { grep "$@" >/dev/null; }

# The engine service's state (`brahma engine status`'s `engine:` line, its first word: running, not, …).
engine_state() { "$CLI" engine status 2>/dev/null | sed -n 's/^engine: \([a-z]*\).*/\1/p' | head -1; }
# Whether no service answers.
engine_gone() {
  local said
  said="$("$CLI" engine status 2>/dev/null)" || return 1
  case "$said" in *"running: no"*) return 0 ;; *) return 1 ;; esac
}
# Stops this home's service between cases (each case starts from no service) and waits until it is gone.
stop_engine() {
  "$CLI" engine stop >/dev/null 2>&1 || true
  for _ in $(seq 1 150); do engine_gone && return 0; sleep 0.2; done
  fail "the engine service did not stop"
}

# SMOKE_CASES=E,F runs only those cases (default: all but L). Every case stands alone on the seeded home.
case "$MODE" in
  service) CASES=G ;;
  launchd) CASES=L ;;
  *) CASES="${SMOKE_CASES:-A,B,C,D,E,F,G}" ;;
esac
want() {
  if [ "$1" = L ] && [ "$MODE" != launchd ]; then return 1; fi
  case ",$CASES," in *",$1,"*) return 0 ;; *) return 1 ;; esac
}

# The pid the service reports (`running: pid <n>, …`), or nothing.
engine_pid() { "$CLI" engine status 2>/dev/null | sed -n 's/^running: pid \([0-9]*\),.*/\1/p'; }
# Waits (at most `$2` s) for the engine to run, under another pid than `$3` if given. Sets PID.
wait_engine() {
  local tag="$1" bound="$2" not="${3:-}" start
  start=$(date +%s)
  while :; do
    PID="$(engine_pid)"
    if [ -n "$PID" ] && [ "$PID" != "$not" ] && [ "$(engine_state)" = running ]; then return 0; fi
    [ $(( $(date +%s) - start )) -le "$bound" ] || fail "case $tag: no engine running after $bound s (state '$(engine_state)')"
    sleep 0.2
  done
}
# Waits (at most 90 s) for the fake turn's DM: the engine runs turns.
wait_fake_turn() {
  for _ in $(seq 1 450); do
    if "$CLI" log Acme @ceo 2>/dev/null | has 'Acknowledged (fake turn).'; then return 0; fi
    sleep 0.2
  done
  "$CLI" why Acme >&2 || true
  fail "case $1: no fake-turn DM from @ceo within 90 s"
}
# SIGKILL for the service of this run, and for nothing else: its executable is in this run's own copy or build.
kill_own_engine() {
  local tag="$1" pid="$2" command
  command="$(ps -p "$pid" -o command=)" || fail "case $tag: pid $pid is gone"
  case "$command" in
    "$CLI engine serve"* | "/private$CLI engine serve"*) kill -KILL "$pid" ;;
    *) fail "case $tag: pid $pid runs '$command', not this run's engine; not killed" ;;
  esac
}

start_cli() {
  PATH="$BIN:$PATH" "$CLI" run >"$TMP/cli.out" 2>&1 &
  CLI_PID=$!
}

stop_cli() {
  kill -INT "$CLI_PID"
  local status=0
  wait "$CLI_PID" || status=$?
  CLI_PID=""
  [ "$status" -eq 0 ] || fail "brahma run exited $status after SIGINT"
}

if want A; then
# (A) The app starts the engine service; the bundled MCP helper path works end to end; quitting the app leaves the service
# running (RQ1).
# The app is held until @ceo's fake-turn DM is in the log (a first launch after a clean build can take well over a fixed
# hold before the engine's first turn finishes), then released; 90 s is only the upper bound.
$APP --smoke-test --smoke-hold=90 --smoke-release="$TMP/release-a" >"$TMP/app-a.out" 2>&1 &
APP_PID=$!
START=$(date +%s)
SEEN=""
while kill -0 "$APP_PID" 2>/dev/null && [ $(( $(date +%s) - START )) -lt 80 ]; do
  if "$CLI" log Acme @ceo 2>/dev/null | has 'Acknowledged (fake turn).'; then SEEN=1; break; fi
  sleep 0.2
done
touch "$TMP/release-a"
STATUS=0
wait "$APP_PID" || STATUS=$?
APP_PID=""
OUT="$(cat "$TMP/app-a.out")"
echo "$OUT"
[ "$STATUS" -eq 0 ] || fail "case A exit $STATUS"
[ -n "$SEEN" ] || fail "case A: no fake-turn DM from @ceo within 80 s"
echo "$OUT" | has '^SMOKE OK companies=3 agents=10 engine=service.* released=yes' || fail "case A: expected engine=service, released"
"$CLI" log Acme @ceo | has 'Acknowledged (fake turn).' || fail "case A: no fake-turn DM from @ceo"
STATE="$(engine_state)"
[ "$STATE" = "running" ] || fail "case A: the engine service is '$STATE' after the app quit, expected running"
stop_engine
echo "SMOKE OK case=A fake-turn-dm after $(( $(date +%s) - START ))s service-kept-running"
fi

if want B; then
# (B) A terminal engine holds the lock: the service the app starts waits for it, and the app shows that.
start_cli
sleep 2
set +e
OUT="$($APP --smoke-test)"
STATUS=$?
set -e
echo "$OUT"
[ "$STATUS" -eq 0 ] || fail "case B exit $STATUS"
echo "$OUT" | has '^SMOKE OK companies=3 agents=10 engine=waitingForLock' || fail "case B: expected engine=waitingForLock"
stop_cli
stop_engine
fi

if want C; then
# (C) The terminal engine stops while the app runs: the service takes over.
start_cli
sleep 1
$APP --smoke-test --smoke-hold=14 >"$TMP/app.out" 2>&1 &
APP_PID=$!
sleep 3
stop_cli
wait "$APP_PID" || fail "case C: app exited non-zero"
APP_PID=""
cat "$TMP/app.out"
grep -q '^SMOKE OK companies=3 agents=10 engine=service' "$TMP/app.out" || fail "case C: expected engine=service after takeover"
stop_engine
fi

if want D; then
# (D) Closing the main window keeps the app (in the menu bar) and the service alive; reopening restores the window.
set +e
OUT="$($APP --smoke-test --smoke-close-window --smoke-hold=2)"
STATUS=$?
set -e
echo "$OUT"
[ "$STATUS" -eq 0 ] || fail "case D exit $STATUS"
echo "$OUT" | has '^SMOKE OK companies=3 agents=10 engine=service.* lifecycle=ok$' || fail "case D: expected lifecycle=ok"
stop_engine
fi

# Starts the app with a lingering fake turn in flight (cases E and F) and waits until the fake claude has recorded its pid: it
# does so once it is lingering (after its MCP DM). Sets APP_PID and RUNNING. `$2`: more app flags.
start_lingering_turn() {
  local tag="$1"
  rm -f "$TMP/turn-$tag.pid"
  "$CLI" say Acme @ceo "Status update, please." >/dev/null
  # Turns get an allowlisted environment, so the fake claude reads its settings from this file in the data home.
  printf 'export FAKE_CLAUDE_SLEEP=60\nexport FAKE_CLAUDE_PIDFILE=%q\n' "$TMP/turn-$tag.pid" >"$BRAHMA_HOME/fake-claude.env"
  $APP --smoke-test --smoke-hold=120 ${2:-} >"$TMP/app-$tag.out" 2>&1 &
  APP_PID=$!
  for _ in $(seq 1 300); do
    [ -s "$TMP/turn-$tag.pid" ] && "$CLI" status | has -E '^  @[a-z0-9_-]+  running' && break
    sleep 0.2
  done
  [ -s "$TMP/turn-$tag.pid" ] || fail "case $tag: fake turn recorded no pid"
  RUNNING="$("$CLI" status | grep -Eo '^  @[a-z0-9_-]+  running' | head -1 | awk '{print $1}')"
  [ -n "$RUNNING" ] || fail "case $tag: no turn in flight"
}

# Waits (at most `$2` s) for the app to exit after a quit request.
wait_app_exit() {
  local tag="$1" bound="$2" start
  start=$(date +%s)
  while kill -0 "$APP_PID" 2>/dev/null; do
    [ $(( $(date +%s) - start )) -le "$bound" ] || fail "case $tag: app still running $bound s after the quit request"
    sleep 0.2
  done
  wait "$APP_PID" || true
  APP_PID=""
}

# The fake claude (its bash and its sleep) must be gone, no agent running, the turn interrupted.
check_turn_ended() {
  local tag="$1"
  while read -r pid; do
    if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null; fail "case $tag: claude child $pid alive after the engine stopped"; fi
  done <"$TMP/turn-$tag.pid"
  if "$CLI" status | has -E '^  @[a-z0-9_-]+  running'; then fail "case $tag: agents still running after the engine stopped"; fi
  "$CLI" status | has -E "^  $RUNNING  .*last turn: interrupted" || fail "case $tag: $RUNNING's turn not recorded interrupted"
}

if want E; then
# (E) SIGTERM quits the app at once and the service keeps its turn running (RQ1: the app is only a client); a second SIGTERM
# changes nothing. Then the owner's `brahma engine stop` ends the turn, recorded interrupted.
start_lingering_turn E
kill -TERM "$APP_PID"
sleep 0.1
kill -TERM "$APP_PID" 2>/dev/null || true
wait_app_exit E 10
"$CLI" status | has -E "^  $RUNNING  running" || fail "case E: $RUNNING's turn did not survive the app's quit"
while read -r pid; do kill -0 "$pid" 2>/dev/null || fail "case E: claude child $pid gone with the app"; done <"$TMP/turn-E.pid"
stop_engine
check_turn_ended E
echo "SMOKE OK case=E app-quit-kept-turn agent=$RUNNING then engine-stop turn=interrupted"
fi

if want F; then
# (F) Stop Engine and Quit (⌥ Quit; `--smoke-stop-engine-on-quit` stands for the held key): `Shutdown(now)` over the socket, the
# service's bounded stop ends the turn, recorded interrupted, and the app exits inside 20 s (its 15 s reply bound and a margin).
start_lingering_turn F --smoke-stop-engine-on-quit
kill -TERM "$APP_PID"
START=$(date +%s)
wait_app_exit F 20
for _ in $(seq 1 150); do engine_gone && break; sleep 0.2; done
engine_gone || fail "case F: the engine service still answers after Stop Engine and Quit"
check_turn_ended F
echo "SMOKE OK case=F stop-engine-and-quit exited=$(( $(date +%s) - START ))s agent=$RUNNING turn=interrupted"
fi

if want G; then
# (G) The service without the app or launchd: start, a turn, `brahma run` refused beside it, restart, a crash and a new start,
# stop. The login service commands are refused in this mode.
"$CLI" engine start >/dev/null
wait_engine G 60
FIRST="$PID"
wait_fake_turn G
if OUT="$("$CLI" run 2>&1)"; then fail "case G: brahma run started beside the service"; fi
echo "$OUT" | has 'engine service (pid [0-9]*) is running' || fail "case G: brahma run said '$OUT'"
if "$CLI" engine install >/dev/null 2>&1; then fail "case G: engine install was not refused without launchd"; fi
"$CLI" engine restart --now >/dev/null || fail "case G: engine restart failed"
wait_engine G 60 "$FIRST"
SECOND="$PID"
kill_own_engine G "$SECOND"
for _ in $(seq 1 50); do engine_gone && break; sleep 0.2; done
engine_gone || fail "case G: the engine still answers after SIGKILL"
"$CLI" engine start >/dev/null || fail "case G: no start after a crash"
wait_engine G 60 "$SECOND"
"$CLI" engine logs --lines 5 >/dev/null || fail "case G: engine logs failed"
stop_engine
echo "SMOKE OK case=G service start restart crash-start stop"
fi

# Sets LABEL after checking that it is this temp home's and not the owner's. Asked without launchd.
label_of_this_run() {
  local label
  case "$BRAHMA_HOME" in "$TMP"/*) ;; *) fail "case L: $BRAHMA_HOME is not this run's temp home" ;; esac
  label="$("$CLI" engine status | sed -n 's/^installed: .* (\(.*\))$/\1/p')"
  [[ "$label" =~ ^dev\.brahma\.engine\.[0-9a-f]{8}$ ]] || fail "case L: the label is '$label', not one of a temp home; nothing was registered"
  if /bin/launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then fail "case L: launchd already has $label; nothing was registered"; fi
  LABEL="$label"
}

if want L; then
# (L) The login service: install, a turn under launchd, a crash it restarts from, stop stays stopped, start, uninstall. Start at
# login is turned off first, so the plist stays in the temp home and nothing is written to ~/Library/LaunchAgents.
label_of_this_run
managed engine autostart off >/dev/null
[ "$(cat "$BRAHMA_HOME/engine-autostart")" = off ] || fail "case L: start at login is not off; nothing was registered"
PLIST="$BRAHMA_HOME/LaunchAgents-parked/$LABEL.plist"
echo "case L: loading $LABEL from $PLIST"
managed engine install >/dev/null || fail "case L: engine install failed"
[ -f "$PLIST" ] || fail "case L: no plist at $PLIST"
# The job must carry this run's home and its file stores: without them it would look for the owner's.
for pair in "BRAHMA_HOME=$BRAHMA_HOME" "BRAHMA_WORKSPACES=$BRAHMA_WORKSPACES" BRAHMA_OWNER_KEY_STORE=file BRAHMA_SECRET_STORE=file; do
  GOT="$(/usr/libexec/PlistBuddy -c "Print :EnvironmentVariables:${pair%%=*}" "$PLIST")" || fail "case L: the plist has no ${pair%%=*}"
  [ "$GOT" = "${pair#*=}" ] || [ "$GOT" = "/private${pair#*=}" ] || fail "case L: the plist has ${pair%%=*}=$GOT"
done
loaded || fail "case L: launchd does not have $LABEL after the install"
OUT="$(managed engine status)"
case "$OUT" in "installed: loaded ($LABEL)"*) ;; *) fail "case L: engine status says '$OUT'" ;; esac
wait_engine L 60
wait_fake_turn L
FIRST="$PID"
kill_own_engine L "$FIRST"
wait_engine L 60 "$FIRST"   # launchd waits 10 s between starts
echo "case L: launchd started the engine again after a crash (pid $FIRST, then $PID)"
managed engine stop >/dev/null || fail "case L: engine stop failed"
for _ in $(seq 1 75); do
  engine_gone || fail "case L: launchd started an engine its owner had stopped"
  sleep 0.2
done
managed engine start >/dev/null || fail "case L: engine start failed"
wait_engine L 60
managed engine uninstall --now >/dev/null || fail "case L: engine uninstall failed"
for _ in $(seq 1 225); do loaded || break; sleep 0.2; done
if loaded; then fail "case L: launchd still has $LABEL after the uninstall"; fi
[ ! -e "$PLIST" ] || fail "case L: $PLIST is still there"
engine_gone || fail "case L: an engine still answers after the uninstall"
echo "SMOKE OK case=L label=$LABEL install crash-restart stop-stays start uninstall"
LABEL=""
fi

echo "SMOKE PASSED"
