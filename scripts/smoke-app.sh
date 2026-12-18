#!/bin/bash
# Builds a debug app and verifies it launches against a seeded temp home as a client of the engine service (Plan R Task 19):
# the app starts the service (unmanaged, BRAHMA_ENGINE_UNMANAGED=1: never the LaunchAgent, never launchd), quitting it leaves
# the service running, and the service waits for a terminal `brahma run` and takes over when it stops.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/make-app.sh debug
TMP="$(mktemp -d)"
CLI_PID=""
APP_PID=""
# Item 20: the app runs as a throwaway harness copy, so nothing here writes the owner's dev.brahma.app defaults.
. scripts/harness-app.sh
cleanup() {
  [ -n "$CLI_PID" ] && kill -INT "$CLI_PID" 2>/dev/null || true
  [ -n "$APP_PID" ] && kill -KILL "$APP_PID" 2>/dev/null || true
  # The service outlives the app by design: this run's own (its home is $TMP/home) is stopped here, then killed if it hangs.
  [ -n "${CLI:-}" ] && { "$CLI" engine stop >/dev/null 2>&1 || "$CLI" engine kill >/dev/null 2>&1 || true; }
  harness_app_cleanup
  rm -rf "$TMP"
}
trap cleanup EXIT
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
CLI=.build/Brahma.app/Contents/Helpers/brahma
# The lifecycle cases need @ceo's fake turn to run. A Sandboxed turn starts only after the sandbox canary passed for the claude
# that runs it (its fingerprint is in the canary key), and the canary's turn layer needs a real model to run the owner's
# probes: scripts/fake-claude.sh runs none, so it can never pass and a Sandboxed Acme would never take a turn here. Acme runs
# Workspace: this smoke checks the app; `brahma canary run` with a real claude checks the sandbox.
"$CLI" company profile Acme workspace >/dev/null
BIN="$TMP/bin"
mkdir -p "$BIN"
ln -s "$BRAHMA_CLAUDE" "$BIN/claude"

fail() { echo "SMOKE FAILED: $1" >&2; exit 1; }

# The engine service's state (`brahma engine status`'s `engine:` line, its first word: running, not, …).
engine_state() { "$CLI" engine status 2>/dev/null | sed -n 's/^engine: \([a-z]*\).*/\1/p' | head -1; }
# Whether no service answers.
engine_gone() { "$CLI" engine status 2>/dev/null | grep -q '^running: no'; }
# Stops this home's service between cases (each case starts from no service) and waits until it is gone.
stop_engine() {
  "$CLI" engine stop >/dev/null 2>&1 || true
  for _ in $(seq 1 150); do engine_gone && return 0; sleep 0.2; done
  fail "the engine service did not stop"
}

# SMOKE_CASES=E,F runs only those cases (default: all). Every case stands alone on the seeded home.
want() { case ",${SMOKE_CASES:-A,B,C,D,E,F}," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }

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
  if "$CLI" log Acme @ceo 2>/dev/null | grep -q 'Acknowledged (fake turn).'; then SEEN=1; break; fi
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
echo "$OUT" | grep -q '^SMOKE OK companies=3 agents=10 engine=service.* released=yes' || fail "case A: expected engine=service, released"
"$CLI" log Acme @ceo | grep -q 'Acknowledged (fake turn).' || fail "case A: no fake-turn DM from @ceo"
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
echo "$OUT" | grep -q '^SMOKE OK companies=3 agents=10 engine=waitingForLock' || fail "case B: expected engine=waitingForLock"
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
echo "$OUT" | grep -q '^SMOKE OK companies=3 agents=10 engine=service.* lifecycle=ok$' || fail "case D: expected lifecycle=ok"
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
    [ -s "$TMP/turn-$tag.pid" ] && "$CLI" status | grep -Eq '^  @[a-z0-9_-]+  running' && break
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
  if "$CLI" status | grep -Eq '^  @[a-z0-9_-]+  running'; then fail "case $tag: agents still running after the engine stopped"; fi
  "$CLI" status | grep -Eq "^  $RUNNING  .*last turn: interrupted" || fail "case $tag: $RUNNING's turn not recorded interrupted"
}

if want E; then
# (E) SIGTERM quits the app at once and the service keeps its turn running (RQ1: the app is only a client); a second SIGTERM
# changes nothing. Then the owner's `brahma engine stop` ends the turn, recorded interrupted.
start_lingering_turn E
kill -TERM "$APP_PID"
sleep 0.1
kill -TERM "$APP_PID" 2>/dev/null || true
wait_app_exit E 10
"$CLI" status | grep -Eq "^  $RUNNING  running" || fail "case E: $RUNNING's turn did not survive the app's quit"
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

echo "SMOKE PASSED"
