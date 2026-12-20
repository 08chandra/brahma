#!/bin/bash
# Runs a command under a hard deadline that ends its WHOLE process tree.
#   scripts/deadline.sh [--grace S] [--log FILE] SECONDS -- command [args...]
# `timeout` alone is not enough for `swift test`: swift-test starts swiftpm-testing-helper in a process group of its own, so
# `timeout` (which signals only its own group) leaves the helper running, and swift-test does not exit on SIGTERM while
# its helper is busy (a 13 h and a 2.5 h "timed out" run). At the deadline this script:
#   1. sends SIGTERM to every process of the run: the command and all its descendants. They are recorded (pid and start time)
#      once a second while the command runs, so a process whose parent has exited (an orphan, now launchd's child) is still
#      known as ours;
#   2. after the grace (default 30 s), samples each survivor that is a test helper (`sample <pid> 3`, itself given 20 s; the
#      command line must match DEADLINE_SAMPLE_MATCH, default swiftpm-testing-helper or xctest) into the log (--log; stderr
#      without it). Only with BRAHMA_TASKPORT_TESTS=1: looking into another process can open a macOS password dialog;
#   3. sends SIGKILL to every survivor and to any descendant started since.
# When the command exits by itself and leaves processes behind, they are ended the same way (an orphaned helper would run on,
# and would hold the pipe of `deadline.sh … | tee` open past the deadline).
# It never signals a process that did not descend from the command: a pid counts only with the start time it was recorded
# with. Not seen: a process orphaned within the second between two looks.
# A SIGTERM/SIGINT/SIGHUP to this script ends the run the same way, with a 10 s grace, also when nobody reads its output any
# more (Ctrl-C ends the `tee` of a pipeline too). Exits with the command's status, 124 when the deadline was reached, or
# 128 + the signal. The command gets this script's stdin, and SIGINT and SIGQUIT at their defaults (bash ignores both in a
# background command).
# The deadline is wall-clock time: time the Mac spends asleep counts (`timeout` counts awake time only, so a run on a Mac
# that keeps sleeping, as on a low battery, can outlive its `timeout` by hours).
set -uo pipefail

grace=30 log=""
while [ $# -gt 0 ]; do
  case "$1" in
    --grace) grace="${2:-}"; shift; shift ;;
    --log) log="${2:-}"; shift; shift ;;
    *) break ;;
  esac
done
if [ $# -lt 3 ] || [ "$2" != "--" ] || ! [[ "$1" =~ ^[0-9]+$ ]] || ! [[ "$grace" =~ ^[0-9]+$ ]]; then
  echo "usage: scripts/deadline.sh [--grace S] [--log FILE] SECONDS -- command [args...]" >&2
  exit 64
fi
limit="$1"; shift 2
match="${DEADLINE_SAMPLE_MATCH:-swiftpm-testing-helper|xctest}"

# Each line is written by a subshell: when the reader of stderr is gone, bash keeps the unwritten text in its buffer, and the
# next $(...) of the same shell would start with it (old pids in a list of pids to signal).
say() { if [ -n "$log" ]; then ( echo "$*" ) >> "$log"; fi; ( echo "$*" ) >&2 2>/dev/null; }

# The processes of the run still running, one "pid start" line each (start: ps lstart, to tell a reused pid apart).
tree=""

# Looks at the process table once: drops from $tree what has ended, adds every descendant of what is left. A failed look
# (no process table) changes nothing.
track() {
  local now
  now="$(ps -axo pid=,ppid=,stat=,lstart= 2>/dev/null | awk -v seen="$(tr '\n' ',' <<< "$tree")" '
    BEGIN { n = split(seen, ids, ","); for (i = 1; i <= n; i++) if (ids[i] != "") ours[ids[i]] = 1 }
    { id = $1; for (i = 4; i <= NF; i++) id = id " " $i
      if ($3 ~ /^Z/) next
      parent[$1] = $2; ident[$1] = id; if (id in ours) want[$1] = 1 }
    END {
      if (NR == 0) exit
      print "ok"; changed = 1
      while (changed) { changed = 0; for (p in parent) if (!(p in want) && (parent[p] in want)) { want[p] = 1; changed = 1 } }
      for (p in want) print ident[p]
    }')"
  case "$now" in
    ok) tree="" ;;
    ok*) tree="${now#ok?}" ;;
  esac
}

pids() { awk '{ printf "%s ", $1 }' <<< "$tree"; }
signal_tree() { local p; for p in $(pids); do kill "-$1" "$p" 2>/dev/null; done; }

# `sample $1 3` into the log, given 20 s: a sample that hangs must not hold up the SIGKILL.
sample_one() {
  local s n=0
  if [ -n "$log" ]; then sample "$1" 3 >> "$log" 2>&1 & else sample "$1" 3 >&2 & fi
  s=$!
  while [ "$n" -lt 20 ] && kill -0 "$s" 2>/dev/null; do sleep 1; n=$((n + 1)); done
  kill -KILL "$s" 2>/dev/null
}

end_tree() {   # $1: grace seconds
  local p waited=0
  track
  [ -z "$tree" ] && return 0
  say "deadline: SIGTERM to $(pids)"
  signal_tree TERM
  while [ "$waited" -lt "$1" ]; do
    track
    [ -z "$tree" ] && return 0
    sleep 1; waited=$((waited + 1))
  done
  track
  for p in $(pids); do
    if ps -o command= -p "$p" 2>/dev/null | grep -Eq "$match"; then
      if [ "${BRAHMA_TASKPORT_TESTS:-}" = 1 ]; then
        say "deadline: still running after ${1}s, sampling pid $p ($(ps -o comm= -p "$p" 2>/dev/null))"
        sample_one "$p"
      else
        say "deadline: still running after ${1}s, not sampled: pid $p ($(ps -o comm= -p "$p" 2>/dev/null)); BRAHMA_TASKPORT_TESTS=1 samples it"
      fi
    fi
  done
  # Again while anything is left: a process started between the look and the SIGKILL is found by the next look.
  for waited in 1 2 3 4 5; do
    track
    [ -z "$tree" ] && return 0
    say "deadline: SIGKILL to $(pids)"
    signal_tree KILL
    sleep 1
  done
}

on_signal() {   # $1: the signal's number
  trap '' TERM INT HUP
  say "deadline: interrupted; ending the run"
  end_tree 10
  exit $((128 + $1))
}

# perl only puts SIGINT and SIGQUIT back to their defaults, then becomes the command (same pid).
become='$SIG{INT} = $SIG{QUIT} = "DEFAULT"; exec { $ARGV[0] } @ARGV; my $no = $!{ENOENT} ? 127 : 126;
  print STDERR "scripts/deadline.sh: $ARGV[0]: $!\n"; exit $no'
/usr/bin/perl -e "$become" -- "$@" <&0 &
cmd=$!
trap 'on_signal 15' TERM
trap 'on_signal 2' INT
trap 'on_signal 1' HUP
# Writing to a pipe whose reader is gone must not end this script before it has ended the run. (Set after the command
# started, which keeps the default.)
trap '' PIPE
tree="$cmd $(ps -o lstart= -p "$cmd" 2>/dev/null | awk '{ $1 = $1; print }')"

start=$SECONDS
# `jobs`, not `kill -0`: once the command has ended its pid may be someone else's.
while jobs_running="$(jobs -rp)"; [[ $'\n'"$jobs_running"$'\n' == *$'\n'"$cmd"$'\n'* ]]; do
  track
  if [ $((SECONDS - start)) -ge "$limit" ]; then
    say "deadline: $* still running after ${limit}s; ending it and every process it started"
    end_tree "$grace"
    exit 124
  fi
  sleep 1 &
  wait $! 2>/dev/null
done
wait "$cmd"
status=$?
# What the command left behind, after a moment to end by itself.
track
if [ -n "$tree" ]; then sleep 2; track; fi
if [ -n "$tree" ]; then
  say "deadline: $1 exited ($status) and left processes running; ending them"
  end_tree "$grace"
fi
exit "$status"
