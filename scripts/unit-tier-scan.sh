#!/bin/bash
# Plan P Task 1: counts the unit tier's wall-clock and real-process constructs per test file.
#   scripts/unit-tier-scan.sh            prints the TSV (file<TAB>construct<TAB>count, sorted)
#   scripts/unit-tier-scan.sh --write    writes Tests/BrahmaCoreTests/Fixtures/unit-tier-baseline.tsv
# A file is unit tier unless every @Suite in it carries .processTier, .liveTier or the BRAHMA_LIVE gate.
# UnitTierHygieneTests applies the same patterns (keep the two in step) and fails when a count grows.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tests="$root/Tests"
out="$root/Tests/BrahmaCoreTests/Fixtures/unit-tier-baseline.tsv"

# name<TAB>ERE pattern; each match on a line counts once (non-overlapping, left to right).
constructs='task_sleep	Task\.sleep
thread_sleep	Thread\.sleep
usleep	usleep\(
process	Process\(\)
shell_sleep	(^|[^A-Za-z_.])sleep [0-9]
port_bind	(^|[^A-Za-z_.])bind\(
date_deadline	Date\(\)\.addingTimeInterval\(|Date\(\) *[<>]'

# Files whose every @Suite carries a non-unit tier (one awk pass over all files).
tiered_files() {
  awk '
    FNR == 1 { if (prev != "" && suites > 0 && tiered == suites) print prev; prev = FILENAME; suites = 0; tiered = 0 }
    /^[[:space:]]*(@[A-Za-z]+[[:space:]]+)*@Suite\(/ { suites++; if ($0 ~ /\.processTier|\.liveTier|"BRAHMA_LIVE"\] == "1"/) tiered++ }
    END { if (prev != "" && suites > 0 && tiered == suites) print prev }
  ' "$@"
}

scan() {
  cd "$tests"
  local files=() unit=() f
  while IFS= read -r f; do files+=("$f"); done < <(find . -name '*.swift' -type f | sed 's|^\./||' | LC_ALL=C sort)
  local skip
  skip=$(tiered_files "${files[@]}")
  for f in "${files[@]}"; do
    [ "$(basename "$f")" = "UnitTierHygieneTests.swift" ] && continue
    printf '%s\n' "$skip" | grep -qxF "$f" && continue
    unit+=("$f")
  done
  CONSTRUCTS="$constructs" awk '
    BEGIN { n = split(ENVIRON["CONSTRUCTS"], rows, "\n"); for (i = 1; i <= n; i++) { split(rows[i], kv, "\t"); name[i] = kv[1]; pat[i] = kv[2] } }
    {
      for (i = 1; i <= n; i++) {
        line = $0
        while (match(line, pat[i])) { count[FILENAME "\t" name[i]]++; line = substr(line, RSTART + (RLENGTH > 0 ? RLENGTH : 1)) }
      }
    }
    END { for (k in count) print k "\t" count[k] }
  ' "${unit[@]}" | LC_ALL=C sort
}

if [ "${1:-}" = "--write" ]; then
  scan > "$out"
  echo "wrote $out ($(wc -l < "$out" | tr -d ' ') rows)"
else
  scan
fi
