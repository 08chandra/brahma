#!/bin/bash
# Plan P Task 1: runs a test tier.
#   scripts/test.sh [all|unit|process] [--changed] [--report] [--width N] [-- extra swift test args]
#   all      (default; what a plain `swift test` runs too) unit + process. The live tier stays owner-run: BRAHMA_LIVE=1.
#   unit     the fast, opt-in run: every test without .processTier/.liveTier (BRAHMA_TEST_TIER=unit)
#   process  only the .processTier suites (real processes, ports, Seatbelt, timing)
#   --changed  only the test targets the change since main touches (committed, uncommitted, untracked), plus the lint suites of
#              both lint targets (BrahmaCoreTests and BrahmaAppModelTests: they read every target's sources); when that cannot be
#              told (no git, no main, or a change outside Sources/ and Tests/, such as Package.swift) the whole tier runs
#   --report   the 15 slowest suites, and the test count per tier
#   --dry-run  prints the swift test command it would run (and checks the sleep detector), runs nothing
#   --deadline S  ends the run after S seconds (default: unit 900, process 1800, all 2700; or BRAHMA_TEST_DEADLINE)
#   --width N  (or BRAHMA_TEST_WIDTH; default 12, 0 for no limit) in the unit and all tiers at most N tests run at once. Without
#              it swift test starts every test of a target together (3,600 of BrahmaCoreTests before the 60th ended), each
#              then waits minutes for its turn, and time limits meant for a hang are met by waiting. The option of swift test
#              behind it is experimental: a toolchain that does not know it runs without a limit, and the script says so.
#   --timeout SECONDS  (or BRAHMA_TEST_TIMEOUT) past it, the run is stopped (exit 124), as it is on a TERM or INT to this
#              script. With BRAHMA_TASKPORT_TESTS=1 the test process is first sampled into the log (`sample <pid> 3`): a hung
#              run then leaves its stacks behind (looking into another process can open a macOS password dialog, hence the
#              opt-in). Without --deadline the deadline is 120 s later, so that the sample comes first.
# Exits with swift test's status, or 124 when the deadline or the timeout ended it. Keeps the Mac awake (caffeinate -i) and
# warns when it slept anyway. The deadline is hard (scripts/deadline.sh): SIGTERM to swift test and every process it started,
# then after 30 s (with BRAHMA_TASKPORT_TESTS=1) a `sample` of each test helper still running into the log, then SIGKILL of
# them all. `timeout` alone cannot do it: swift test starts swiftpm-testing-helper in a process group of its own, which `timeout` never signals.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

tier=all changed=0 report=0 dry=0 extra=() deadline="${BRAHMA_TEST_DEADLINE:-}" timeout_s="${BRAHMA_TEST_TIMEOUT:-}" width="${BRAHMA_TEST_WIDTH:-12}"
while [ $# -gt 0 ]; do
  case "$1" in
    unit|process|all) tier="$1" ;;
    --changed) changed=1 ;;
    --report) report=1 ;;
    --dry-run) dry=1 ;;
    --deadline) deadline="${2:-none}"; shift ;;
    --timeout) timeout_s="${2:-none}"; shift ;;
    --width) width="${2:-none}"; shift ;;
    --) shift; extra=("$@"); break ;;
    *) echo "scripts/test.sh: unknown argument '$1'. Use: scripts/test.sh [unit|process|all] [--changed] [--report] [--deadline S] [--timeout S] [--width N] [-- args]" >&2; exit 64 ;;
  esac
  shift
done
case "$timeout_s" in ''|*[!0-9]*) [ -n "$timeout_s" ] && { echo "scripts/test.sh: --timeout takes whole seconds, not '$timeout_s'" >&2; exit 64; } ;; esac
export BRAHMA_TEST_TIER="$tier"
if [ -z "$deadline" ] && [ -n "$timeout_s" ]; then
  deadline=$((10#$timeout_s + 120))
elif [ -z "$deadline" ]; then
  case "$tier" in unit) deadline=900 ;; process) deadline=1800 ;; *) deadline=2700 ;; esac
fi
if ! [[ "$deadline" =~ ^[1-9][0-9]*$ ]]; then echo "scripts/test.sh: --deadline needs a number of seconds" >&2; exit 64; fi

if ! [[ "$width" =~ ^[0-9]+$ ]]; then echo "scripts/test.sh: --width takes a whole number (0: no limit), not '$width'" >&2; exit 64; fi

# At most `width` tests at once (see --width). Asked of the toolchain's own help, so an option it dropped or renamed costs the
# limit and not the run.
widthopt=()
if [ "$tier" != process ] && [ "$((10#$width))" -gt 0 ]; then
  if scripts/deadline.sh 60 -- swift test --help-hidden 2>/dev/null | grep -- '--experimental-maximum-parallelization-width' >/dev/null; then
    widthopt=(--experimental-maximum-parallelization-width "$((10#$width))")
  else
    echo "scripts/test.sh: this toolchain has no limit on the tests run at once; running without one" >&2
  fi
fi

filters=()
if [ "$tier" = process ]; then
  # The suites that carry .processTier (the @Suite line, then the type it names within 4 lines).
  while IFS= read -r name; do filters+=(--filter "\\.$name/"); done < <(
    find Tests -name '*.swift' -type f -print0 | xargs -0 awk '
      /^[[:space:]]*(@[A-Za-z]+[[:space:]]+)*@Suite\(.*\.processTier/ { want = 5 }
      want > 0 { if (match($0, /(struct|class|enum|actor) [A-Za-z_][A-Za-z0-9_]*/)) { split(substr($0, RSTART, RLENGTH), p, " "); print p[2]; want = 0 } else want-- }
    ' | LC_ALL=C sort -u)
  if [ ${#filters[@]} -eq 0 ]; then echo "scripts/test.sh: no .processTier suites found: the tier scan is broken" >&2; exit 70; fi
fi
if [ "$changed" = 1 ]; then
  # Which targets the change touches; any doubt runs the whole tier (never "nothing to run").
  targets="" whole=""
  # Committed and uncommitted changes since the branch left main (and new untracked files).
  if ! base=$(git merge-base main HEAD 2>/dev/null) || ! diff_names=$( { git diff --name-only "$base" && git ls-files --others --exclude-standard; } 2>/dev/null); then
    whole="git diff against main failed"
  elif [ -z "$diff_names" ]; then
    whole="no change against main"
  else
    while IFS= read -r path; do
      case "$path" in
        Sources/brahma-helper/*|Sources/brahma-pdf/*|Sources/BrahmaKeychain/*) targets+=" BrahmaCoreTests" ;;
        # Plan R Task 17: the CLI's `engine` group and frozen output are tested in BrahmaCLITests.
        Sources/brahma/*) targets+=" BrahmaCoreTests BrahmaCLITests" ;;
        Sources/BrahmaApp/*) targets+=" BrahmaAppModelTests" ;;
        Sources/BrahmaSafety/*|Sources/CSandboxCheck/*) targets+=" BrahmaSafetyTests BrahmaCoreTests BrahmaServiceTests" ;;
        Sources/BrahmaCore/*) targets+=" BrahmaCoreTests BrahmaAppModelTests BrahmaServiceTests" ;;
        # Plan R: the layers split out of BrahmaCore reach the same tests through it (BrahmaCore re-exports them), and the
        # engine client, which sits on them (Task 14).
        Sources/BrahmaFoundation/*|Sources/BrahmaModel/*) targets+=" BrahmaCoreTests BrahmaAppModelTests BrahmaServiceTests" ;;
        # The engine client: its own tests, and BrahmaCoreTests' source guards that scan it.
        Sources/BrahmaEngineClient/*) targets+=" BrahmaServiceTests BrahmaCoreTests" ;;
        # The engine service (Task 15): its own tests, the source guards that scan it, and the app model that hosts it.
        Sources/BrahmaService/*) targets+=" BrahmaServiceTests BrahmaCoreTests BrahmaAppModelTests BrahmaCLITests" ;;
        Sources/BrahmaAppModel/*) targets+=" BrahmaAppModelTests BrahmaMapKitTests" ;;
        Sources/BrahmaMapKit/*) targets+=" BrahmaMapKitTests" ;;
        Tests/Fixtures/*) whole="shared test fixtures changed" ;;
        # Plan R: `MovedPaths` is no test target of its own; every guard that reads it (MovedPathsTests, GuardAllowlistTests,
        # SafetyLintRootsTests, ModuleGraphTests, PublicSurfaceTests and the routed source scans) is in its dependants.
        Tests/BrahmaTestSupport/*) targets+=" BrahmaCoreTests BrahmaAppModelTests" ;;
        Tests/*/*) t="${path#Tests/}"; targets+=" ${t%%/*}" ;;
        docs/*|*.md) ;;                                                     # prose: no test reads it
        *) whole="$path changed" ;;
      esac
    done <<< "$diff_names"
  fi
  if [ -z "$whole" ] && [ -z "$targets" ]; then whole="only prose changed"; fi
  if [ -n "$whole" ]; then
    echo "scripts/test.sh: --changed: $whole; running the whole $tier tier"
  else
    target_filters=()
    for t in $(printf '%s\n' $targets | LC_ALL=C sort -u); do
      if [ -d "Tests/$t" ]; then target_filters+=(--filter "^$t\\."); else whole="unknown test target $t"; fi
    done
    if [ -n "$whole" ]; then
      echo "scripts/test.sh: --changed: $whole; running the whole $tier tier"
    elif [ "$tier" = process ]; then
      # Never wider than the process tier: keep the process suites of the changed targets only (Swift Testing ORs filters,
      # so the target is folded into each suite filter rather than added beside it).
      narrowed=()
      for ((i = 1; i < ${#filters[@]}; i += 2)); do
        suite="${filters[$i]}"
        for ((j = 1; j < ${#target_filters[@]}; j += 2)); do
          narrowed+=(--filter "${target_filters[$j]%\\.}(\\..*)?${suite}")
        done
      done
      filters=("${narrowed[@]}")
    else
      # The source lints read every target's sources, whichever test target holds them (SafetyLint and the other core lints in
      # BrahmaCoreTests; DisplayLint and Plan O's display lint in BrahmaAppModelTests), so a change anywhere runs both lint
      # targets' lint suites.
      filters+=("${target_filters[@]}" --filter '^BrahmaCoreTests\.[A-Za-z0-9_]*LintTests' --filter '^BrahmaAppModelTests\.[A-Za-z0-9_]*LintTests')
    fi
  fi
fi

# The sleep detector: awake time is CLOCK_UPTIME_RAW (mach_absolute_time, which stops while the Mac sleeps); the wall
# clock does not stop. A gap between the two over the run, or a new kern.waketime (the last wake), means it slept.
awake() { perl -MTime::HiRes -e 'printf "%d", Time::HiRes::clock_gettime(Time::HiRes::CLOCK_UPTIME_RAW())' 2>/dev/null; }
waketime() { sysctl -n kern.waketime 2>/dev/null | sed -E 's/^\{ sec = ([0-9]+),.*/\1/'; }
wall0=$(date +%s) awake0=$(awake) woke0=$(waketime)
# Review C: a test run makes no defaults domain. The names of the test-made plists in ~/Library/Preferences (`brahma.tests.*`,
# `brahma.mapbench.*`) are listed before and after (read only: nothing there is removed, the owner decides about old ones).
prefs_list() { ls -1 "$HOME/Library/Preferences" 2>/dev/null | grep -E '^(brahma\.(tests|mapbench)\.|brahma-test-drops-)' | LC_ALL=C sort; }
prefs0="$(mktemp -t brahma-prefs)"
prefs_list > "$prefs0"
mkdir -p .build/test-logs
log=".build/test-logs/$tier-$(date +%Y%m%d-%H%M%S).log"
echo "scripts/test.sh: tier $tier, log $log"
if [ "$dry" = 1 ]; then
  echo "BRAHMA_TEST_TIER=$tier scripts/deadline.sh --log $log $deadline -- caffeinate -i swift test ${widthopt[*]+"${widthopt[*]}"} ${filters[*]+"${filters[*]}"} ${extra[*]+"${extra[*]}"}"
  echo "sleep detector: awake ${awake0:-?}s, wall ${wall0}s, last wake ${woke0:-?}"
  rm -f "$prefs0"
  exit 0
fi
# The run in the background (a trap runs only while the script waits), watched by --timeout; on a timeout or a TERM/INT the
# test process is sampled into the log (with BRAHMA_TASKPORT_TESTS=1) before it is stopped. deadline.sh then ends every process of the run (it knows them
# all, an orphan included) and its exit is waited for.
descendants() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do echo "$c"; descendants "$c"; done; }
stopped=""
stop_run() {
  [ -n "$stopped" ] && return
  stopped="$1"
  local pid cmd out pids=""
  if [ "${BRAHMA_TASKPORT_TESTS:-}" = 1 ]; then
    echo "scripts/test.sh: $1: sampling the test process into $log, then stopping the run" >&2
    pids=$(descendants "$runpid")
  else
    echo "scripts/test.sh: $1: stopping the run (BRAHMA_TASKPORT_TESTS=1 samples the test process first)" >&2
  fi
  for pid in $pids; do
    cmd=$(ps -o command= -p "$pid" 2>/dev/null)
    case "$cmd" in
      *PackageTests*|*xctest*|*swiftpm-testing-helper*)
        out="$(mktemp -t brahma-sample)"
        if sample "$pid" 3 -file "$out" >/dev/null 2>&1; then
          { echo "== scripts/test.sh: sample of pid $pid ($cmd)"; cat "$out"; } >> "$log"
        else
          echo "== scripts/test.sh: pid $pid could not be sampled" >> "$log"
        fi
        rm -f "$out" ;;
    esac
  done
  kill -TERM "$runpid" 2>/dev/null
}
trap 'stop_run "timed out after ${timeout_s} s"' USR1
trap 'stop_run "stopped by a signal"' TERM INT
# tee appends (-a) so the samples and the deadline's own lines, appended to the same log, are not overwritten.
: > "$log"
scripts/deadline.sh --log "$log" "$deadline" -- caffeinate -i swift test ${widthopt[@]+"${widthopt[@]}"} ${filters[@]+"${filters[@]}"} ${extra[@]+"${extra[@]}"} > >(tee -a "$log") 2>&1 &
runpid=$!
watchdog=""
if [ -n "$timeout_s" ]; then
  ( sleep "$timeout_s"; kill -USR1 $$ 2>/dev/null ) &
  watchdog=$!
  disown "$watchdog" 2>/dev/null   # its end is not reported as a job
fi
while :; do
  wait "$runpid"; status=$?
  kill -0 "$runpid" 2>/dev/null || break
done
if [ -n "$watchdog" ]; then pkill -P "$watchdog" 2>/dev/null; kill "$watchdog" 2>/dev/null; fi
case "$stopped" in
  timed*) status=124 ;;
  stopped*) status=143 ;;
esac
wall1=$(date +%s) awake1=$(awake) woke1=$(waketime)
wall=$((wall1 - wall0))
if [ -n "$awake0" ] && [ -n "$awake1" ]; then
  awoke=$((awake1 - awake0))
  if [ $((wall - awoke)) -gt 30 ] || { [ -n "$woke0" ] && [ "$woke0" != "$woke1" ]; }; then
    echo "scripts/test.sh: machine slept during run: rerun (wall ${wall}s, awake ${awoke}s)" >&2
  fi
elif [ -n "$woke0" ] && [ "$woke0" != "$woke1" ]; then
  echo "scripts/test.sh: machine slept during run: rerun (it woke at $woke1)" >&2
fi

new_prefs=$(prefs_list | LC_ALL=C comm -13 "$prefs0" -)
rm -f "$prefs0"
if [ -n "$new_prefs" ]; then
  echo "scripts/test.sh: the run made $(printf '%s\n' "$new_prefs" | wc -l | tr -d ' ') new defaults plist(s) in ~/Library/Preferences (tests must use MemoryDefaults):" >&2
  printf '%s\n' "$new_prefs" | head -5 >&2
  [ "$status" -eq 0 ] && status=1
fi

if [ "$report" = 1 ]; then
  echo "== slowest suites (tier $tier, wall ${wall}s)"
  grep -E 'Suite .* (passed|failed) after [0-9.]+ seconds' "$log" \
    | sed -E 's/.*Suite ("?[^"]*"?|[^ ]+) (passed|failed) after ([0-9.]+) seconds.*/\3 \1/' \
    | LC_ALL=C sort -rn | head -15
  echo "== tests per tier"
  ran=$(grep -cE 'Test [^ ].* (passed|failed) after' "$log" || true)
  proc=$(grep -cE 'skipped: "process tier' "$log" || true)
  live=$(grep -cE 'skipped: "live tier|skipped$' "$log" || true)
  echo "ran $ran; skipped as process tier $proc; skipped otherwise (live and other gates) $live"
  grep -E 'Test run with [0-9]+ tests' "$log" | tail -1
fi
exit "$status"
