#!/bin/bash
# Runs a command under a hard deadline that ends its WHOLE process tree.
#   scripts/deadline.sh [--grace S] [--log FILE] SECONDS -- command [args...]
# `timeout` alone is not enough for `swift test`: swift-test starts swiftpm-testing-helper in a process group of its own, so
# `timeout` (which signals only its own group) leaves the helper running, and swift-test does not exit on SIGTERM while
# its helper is busy (a 13 h and a 2.5 h "timed out" run). At the deadline this script:
#   1. records every descendant of the command (pid and start time), and sends each SIGTERM;
#   2. after the grace (default 30 s), samples each survivor that is a test helper (`sample <pid> 3`; the command line
#      must match DEADLINE_SAMPLE_MATCH, default swiftpm-testing-helper or xctest) into the log (--log; stderr without it);
#   3. sends SIGKILL to every survivor: the recorded descendants (still the same process: same pid and start time; an
#      orphaned helper is no longer our child but is still ours) and any descendant started since.
# It never signals a process that did not descend from the command. A SIGTERM/SIGINT/SIGHUP to this script ends the tree the
# same way, with a 10 s grace. Exits with the command's status, or 124 when the deadline was reached.
# The deadline is wall-clock time: time the Mac spends asleep counts (`timeout` counts awake time only, so a run on a Mac
# that keeps sleeping, as on a low battery, can outlive its `timeout` by hours).
set -uo pipefail

grace=30 log=""
while [ $# -gt 0 ]; do
  case "$1" in
    --grace) grace="$2"; shift 2 ;;
    --log) log="$2"; shift 2 ;;
    *) break ;;
  esac
done
if [ $# -lt 3 ] || [ "$2" != "--" ] || ! [[ "$1" =~ ^[0-9]+$ ]]; then
  echo "usage: scripts/deadline.sh [--grace S] [--log FILE] SECONDS -- command [args...]" >&2
  exit 64
fi
limit="$1"; shift 2
match="${DEADLINE_SAMPLE_MATCH:-swiftpm-testing-helper|xctest}"

say() { if [ -n "$log" ]; then echo "$*" >> "$log"; fi; echo "$*" >&2; }

# When pid $1 started (ps lstart, white space squeezed), or nothing when it is gone.
started() { ps -o lstart= -p "$1" 2>/dev/null | awk '{$1 = $1; print}'; }

# Every descendant of $1, one "pid start" line each (start: ps lstart, to tell a reused pid apart).
descendants() {
  ps -axo pid=,ppid= | awk -v root="$1" '
    { parent[$1] = $2; pids[NR] = $1 }
    END {
      want[root] = 1; changed = 1
      while (changed) { changed = 0; for (i in pids) { p = pids[i]; if (!(p in want) && (parent[p] in want)) { want[p] = 1; changed = 1 } } }
      for (p in want) if (p != root) print p
    }' | while read -r p; do
      start=$(started "$p"); [ -n "$start" ] && echo "$p $start"
    done
}

# The recorded processes still running as themselves (same pid, same start time).
alive() {
  while read -r p start; do
    [ -n "$p" ] || continue
    now=$(started "$p")
    [ -n "$now" ] && [ "$now" = "$start" ] && echo "$p $start"
  done <<< "$1"
}

pids_of() { awk '{print $1}' <<< "$1" | tr '\n' ' '; }

end_tree() {   # $1: grace seconds
  local tree survivors more p
  tree="$( { echo "$cmd $(started "$cmd")"; descendants "$cmd"; } | awk 'NF > 1')"
  say "deadline: SIGTERM to $(pids_of "$tree")"
  for p in $(pids_of "$tree"); do kill -TERM "$p" 2>/dev/null; done
  local waited=0
  while [ "$waited" -lt "$1" ]; do
    survivors="$(alive "$tree")"
    [ -z "$survivors" ] && return 0
    sleep 1; waited=$((waited + 1))
  done
  # Descendants started since (still under a live command), then everything recorded that is still itself.
  more="$( { alive "$tree"; descendants "$cmd"; } | awk 'NF > 1' | sort -u)"
  for p in $(pids_of "$more"); do
    if ps -o command= -p "$p" 2>/dev/null | grep -Eq "$match"; then
      say "deadline: still running after ${1}s, sampling pid $p ($(ps -o comm= -p "$p" 2>/dev/null))"
      if [ -n "$log" ]; then sample "$p" 3 >> "$log" 2>&1; else sample "$p" 3 >&2; fi
    fi
  done
  more="$(alive "$more")"
  [ -n "$more" ] && say "deadline: SIGKILL to $(pids_of "$more")"
  for p in $(pids_of "$more"); do kill -KILL "$p" 2>/dev/null; done
  return 0
}

"$@" &
cmd=$!
on_signal() { say "deadline: interrupted; ending the run"; end_tree 10; exit 130; }
trap on_signal TERM INT HUP

start=$SECONDS
while kill -0 "$cmd" 2>/dev/null; do
  if [ $((SECONDS - start)) -ge "$limit" ]; then
    say "deadline: $* still running after ${limit}s; ending it and every process it started"
    end_tree "$grace"
    wait "$cmd" 2>/dev/null
    exit 124
  fi
  sleep 1 &
  wait $! 2>/dev/null
done
wait "$cmd"
