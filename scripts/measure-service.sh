#!/bin/bash
# The measurements of Plan R's last task. Read-only for the sources; writes only under .build/measure and a temp folder.
#
#   scripts/measure-service.sh            what needs no quiet Mac: the dependency scan and the test count per target
#   scripts/measure-service.sh --quiet    those, then a cold `swift build` and the full test suite twice, for a commit body.
#                                         For a quiet Mac: it refuses while other work runs. About an hour or more.
#   --anyway                              with --quiet: measure on a busy Mac too, and say so in the result
#
# One full suite at a time across worktrees: ask before --quiet.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

quiet=0 anyway=0
for arg in "$@"; do
  case "$arg" in
    --quiet) quiet=1 ;;
    --anyway) anyway=1 ;;
    *) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64 ;;
  esac
done

load() { sysctl -n vm.loadavg | awk '{ print $2 }'; }
# What else builds or tests now, one command a line.
others() { ps -axo command= | grep -E '(swift-build|swift-test|swift-frontend|swiftpm-testing-helper|xcodebuild)' | grep -v grep | cut -c1-100; }

if [ "$quiet" = 1 ]; then
  busy="$(others)"
  # A load over a quarter of the cores is somebody's work.
  if [ -n "$busy" ] || awk -v l="$(load)" -v n="$(sysctl -n hw.ncpu)" 'BEGIN { exit !(l > n / 4) }'; then
    echo "measure-service.sh: the Mac is busy (load $(load)):" >&2
    printf '%s\n' "${busy:-nothing that builds or tests; some other work}" | sort | uniq -c | sort -rn | head -5 >&2
    [ "$anyway" = 1 ] || { echo "measure-service.sh: not measured; wait, or --anyway" >&2; exit 75; }
  fi
fi

failed=0
out=.build/measure
mkdir -p "$out"
result="$out/$(date +%Y%m%d-%H%M%S).txt"
say() { printf '%s\n' "$1" | tee -a "$result"; }

say "tree: $(git rev-parse --short HEAD)$([ -z "$(git status --porcelain)" ] || echo ', with changes')"
scan=.superpowers/sdd/planR/scripts/depscan.py
if edges="$(python3 -I "$scan" --graph L)"; then say "depscan --graph L: $edges"; else say "depscan: FAILED: $edges"; failed=1; fi
say "tests per target (@Test in the sources; one with arguments counts once):"
total=0
for dir in Tests/*Tests; do
  n=$(find "$dir" -name '*.swift' -print0 | xargs -0 cat | grep -cE '^[^/]*@Test([^A-Za-z]|$)')
  total=$((total + n))
  say "  $(basename "$dir") $n"
done
say "  total $total"

if [ "$quiet" = 1 ]; then
  say "Mac: $(sysctl -n hw.model), $(sysctl -n hw.ncpu) cores, $(($(sysctl -n hw.memsize) / 1073741824)) GB, macOS $(sw_vers -productVersion)"
  say "Swift: $(swift --version 2>/dev/null | head -1)"
  say "load at the start: $(load)$([ "$anyway" = 1 ] && echo ' (--anyway)')"
  # Cold: a scratch folder of its own, so this checkout's .build stays. The packages are fetched before the clock starts.
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  resolved="$(shasum Package.resolved)"
  if swift package --scratch-path "$tmp/build" resolve >"$out/resolve.log" 2>&1; then
    start=$(date +%s)
    if caffeinate -i swift build --scratch-path "$tmp/build" >"$out/cold-build.log" 2>&1; then
      say "cold swift build: $(( $(date +%s) - start )) s"
    else
      say "cold swift build: FAILED ($out/cold-build.log)"; failed=1
    fi
  else
    say "cold swift build: not measured, the packages did not resolve ($out/resolve.log)"; failed=1
  fi
  [ "$resolved" = "$(shasum Package.resolved)" ] || say "Package.resolved changed: revert it before committing"
  # Built before the clock starts, so the two runs time the tests and not the compiler.
  if swift build --build-tests >"$out/build-tests.log" 2>&1; then
    for run in 1 2; do
      start=$(date +%s) before="$(load)"
      scripts/test.sh all --report >"$out/suite-$run.log" 2>&1
      status=$?
      say "full suite, run $run: exit $status, $(( $(date +%s) - start )) s, load before $before"
      say "  $(grep -E 'Test run with [0-9]+ tests' "$out/suite-$run.log" | tail -1)"
      if grep -q 'machine slept during run' "$out/suite-$run.log"; then say "  the Mac slept during this run: measure again"; failed=1; fi
      [ "$status" -eq 0 ] || failed=1
    done
  else
    say "full suite: not run, the tests did not build ($out/build-tests.log)"; failed=1
  fi
  say "load at the end: $(load)"
fi
echo "measure-service.sh: written to $result"
exit "$failed"
