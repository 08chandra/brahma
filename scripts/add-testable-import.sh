#!/bin/bash
# Plan R Task 2 (test wiring): add `@testable import <Target>` to every test file that has `@testable import BrahmaCore`.
#   scripts/add-testable-import.sh <Target> [<Target> ...]
# `@testable import` of the umbrella does not expose the internals of the modules it re-exports, so a test file that reached
# an internal name of code that moved into <Target> needs its own `@testable import <Target>`. Added to every such file rather
# than guessed (an unused `@testable import` costs nothing). Idempotent: a file that already has the line is left alone. The
# line goes right after `@testable import BrahmaCore`. Edits only Tests/**/*.swift.
set -euo pipefail
[ $# -ge 1 ] || { echo "usage: scripts/add-testable-import.sh <Target> [<Target> ...]" >&2; exit 64; }
cd "$(dirname "$0")/.."
for target in "$@"; do
    [[ "$target" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "add-testable-import: bad target name '$target'" >&2; exit 64; }
    changed=0
    while IFS= read -r -d '' file; do
        grep -q '^@testable import BrahmaCore$' "$file" || continue
        grep -q "^@testable import ${target}\$" "$file" && continue
        tmp="$(mktemp "${file}.XXXXXX")"
        awk -v line="@testable import ${target}" '{ print } $0 == "@testable import BrahmaCore" && !done { print line; done = 1 }' "$file" > "$tmp"
        cat "$tmp" > "$file"   # in place: keeps the file's mode (mktemp makes 0600)
        rm -f "$tmp"
        changed=$((changed + 1))
    done < <(find Tests -name '*.swift' -type f -print0)
    echo "add-testable-import: ${target}: ${changed} file(s) changed"
done
