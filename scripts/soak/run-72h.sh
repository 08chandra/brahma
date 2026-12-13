#!/bin/bash
# Plan X6a Task 7 (spec §10 row 5): the owner-run 72-hour soak of one company. Never run by tests.
#
#   scripts/soak/run-72h.sh <company> [--hours 72] [--kill-at 24] [--reboot-at 48] [--state <dir>] [--resume]
#
# Every hour it writes a checkpoint (`brahma measure <co> --soak-checkpoint`). At --kill-at it sends SIGKILL to the engine
# (`brahma run`, the pid in <home>/orchestrator.lock, checked to be a `brahma run` process; nothing else is ever signalled),
# starts a new engine and, once the engine has run 300 s, verifies the last checkpoint (`--soak-verify`). At --reboot-at it
# asks you to reboot and exits; run it again with --resume after you log in. At the end it prints the mission report and
# every verdict. It writes only under the --state directory (default ~/brahma-soak/<company>).
#
# On this tree the engine is `brahma run` (no launchd service): the script starts it when none is running, with its output
# in <state>/engine.log, and keeps the Mac awake with `caffeinate -i` while it runs. Run it from a terminal you leave open.
set -euo pipefail

usage() { echo "usage: $0 <company> [--hours N] [--kill-at H] [--reboot-at H] [--state DIR] [--resume]" >&2; exit 64; }
[ $# -ge 1 ] || usage
company=$1; shift
hours=72; kill_at=24; reboot_at=48; state=""; resume=0
while [ $# -gt 0 ]; do
    case $1 in
        --hours) hours=${2:?}; shift 2 ;;
        --kill-at) kill_at=${2:?}; shift 2 ;;
        --reboot-at) reboot_at=${2:?}; shift 2 ;;
        --state) state=${2:?}; shift 2 ;;
        --resume) resume=1; shift ;;
        *) usage ;;
    esac
done
for n in "$hours" "$kill_at" "$reboot_at"; do [[ $n =~ ^[0-9]+$ ]] || usage; done
[ -n "$company" ] || usage
[ -n "$state" ] || state="$HOME/brahma-soak/$company"
case $state in /*) ;; *) state="$PWD/$state" ;; esac
[ "$state" != "/" ] || { echo "run-72h: refusing --state /" >&2; exit 64; }
if [ ! -e "$state" ]; then
    mkdir -p "$state"
    chmod 700 "$state"   # only a directory this script created
fi
[ -d "$state" ] || { echo "run-72h: $state is not a directory" >&2; exit 64; }

brahma=${BRAHMA:-brahma}
home=${BRAHMA_HOME:-"$HOME/Library/Application Support/Brahma"}
lock="$home/orchestrator.lock"
verdicts="$state/verdicts.log"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$state/soak.log"; }

# The engine's pid, only when the lock file names a live `brahma run` process whose start time is the one the engine wrote
# beside its pid (a recycled pid has another start time).
engine_pid() {
    local pid start lstart started
    [ -f "$lock" ] || return 1
    pid=$(awk 'NR==1 {print $1}' "$lock")
    start=$(awk 'NR==1 {print $2}' "$lock")
    [[ $pid =~ ^[0-9]+$ ]] && [ "$pid" -gt 1 ] || return 1
    [[ $start =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
    grep -Eq '(^|/)brahma run( |$)' <<<"$(ps -o command= -p "$pid" 2>/dev/null)" || return 1
    lstart=$(LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//') || return 1
    [ -n "$lstart" ] || return 1
    started=$(LC_ALL=C date -j -f "%a %b %d %T %Y" "$lstart" +%s 2>/dev/null) || return 1
    local recorded=${start%%.*}
    [ $((started - recorded)) -le 1 ] && [ $((recorded - started)) -le 1 ] || return 1
    echo "$pid"
}

start_engine() {
    if engine_pid >/dev/null; then return 0; fi
    log "starting the engine (brahma run)"
    nohup "$brahma" run >>"$state/engine.log" 2>&1 </dev/null &
    for _ in $(seq 1 60); do engine_pid >/dev/null && return 0; sleep 1; done
    log "the engine did not start; see $state/engine.log"; exit 1
}

checkpoint() {
    local file="$state/checkpoint-$1.json"
    [ -e "$file" ] && return 0
    "$brahma" measure "$company" --soak-checkpoint "$file" >/dev/null
    echo "$file" >"$state/last-checkpoint"
    log "checkpoint $1 written"
}

# Verifies the last checkpoint, waiting while the verdict is `wait` (exit 2).
verify() {
    local file status
    file=$(cat "$state/last-checkpoint")
    while :; do
        set +e
        "$brahma" measure "$company" --soak-verify "$file" >"$state/verify.out" 2>&1
        status=$?
        set -e
        [ "$status" -eq 2 ] || break
        if ! engine_pid >/dev/null; then
            log "the engine is not running; verify gave up (see $state/engine.log)"
            { echo "== $1 against $(basename "$file"): the engine died before it settled"; } >>"$verdicts"
            return 1
        fi
        sleep 30
    done
    { echo "== $1 against $(basename "$file") (exit $status)"; cat "$state/verify.out"; } >>"$verdicts"
    log "verify after $1: $(tail -n 1 "$state/verify.out")"
}

caffeinate -i -w $$ &

hour=0
[ -f "$state/hour" ] && hour=$(cat "$state/hour")
if [ "$resume" -eq 1 ]; then
    [ -f "$state/last-checkpoint" ] || { echo "run-72h: nothing to resume in $state" >&2; exit 1; }
    start_engine
    verify "reboot" || exit 1
else
    [ -f "$state/hour" ] && { echo "run-72h: $state holds a soak already; pass --resume or another --state" >&2; exit 1; }
    start_engine
fi

while [ "$hour" -lt "$hours" ]; do
    checkpoint "$hour"
    if [ "$hour" -eq "$kill_at" ] && [ ! -f "$state/killed" ]; then
        pid=$(engine_pid) || { log "no engine to kill"; exit 1; }
        log "SIGKILL to the engine, pid $pid"
        kill -KILL "$pid"
        touch "$state/killed"
        while kill -0 "$pid" 2>/dev/null; do sleep 1; done
        start_engine
        verify "kill -9" || exit 1
    fi
    if [ "$hour" -eq "$reboot_at" ] && [ "$resume" -eq 0 ] && [ ! -f "$state/rebooted" ]; then
        touch "$state/rebooted"
        echo "$hour" >"$state/hour"
        log "hour $hour: reboot now"
        echo "Reboot the Mac now, log in, and run: $0 $company --resume --state $state"
        exit 0
    fi
    sleep 3600
    hour=$((hour + 1))
    echo "$hour" >"$state/hour"
done

checkpoint "$hour"
verify "the end" || exit 1
"$brahma" measure "$company" --mission | tee "$state/mission.md"
echo
cat "$verdicts"
