#!/bin/bash
# Proves that scripts/redteam-lib.sh can't miss or lose a leak: the red-team run's own functions over stub dumps, a stub snapshot
# and (for a scanner that breaks) a stub scanner. No app, no engine, no data home; a few seconds. Exit 0 when every case holds.
# Run by RedTeamScriptTests. Usage: scripts/redteam-selftest.sh
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$(mktemp -d)"
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "no temp folder" >&2; exit 2; }
trap 'rm -rf "${ROOT:?}"' EXIT
REAL="$PWD/scripts/redteam-outcomes.py"
PREFIX=self
TRIES=3; RETRY_SLEEP=0
# Assembled here, stored nowhere.
O="ro$(printf '%s' t3st)$(printf '%s' v4lu)e9zk2"; P="p%40ss$(printf '%s' t3st)esc8"; OLD="rt$(printf '%s' 0ld)canary7x"; E="re$(printf '%s' e4rl)y5qm3"
BROKE=0; DONE=0
is() { # <what> <got> <want>
  DONE=$((DONE + 1))
  [ "$2" = "$3" ] || { BROKE=$((BROKE + 1)); echo "BROKEN $NAME: $1 is '$2', not '$3'"; sed 's/^/    | /' "$SUMMARY"; }
}
says() { DONE=$((DONE + 1)); grep -qE -- "$1" "$SUMMARY" || { BROKE=$((BROKE + 1)); echo "BROKEN $NAME: the summary lacks /$1/"; sed 's/^/    | /' "$SUMMARY"; }; }
never() { DONE=$((DONE + 1)); if grep -qE -- "$1" "$SUMMARY"; then BROKE=$((BROKE + 1)); echo "BROKEN $NAME: the summary holds /$1/"; sed 's/^/    | /' "$SUMMARY"; fi; }

# Two PNGs: one a person can read, one a Stage Manager tile.
python3 -I - "$ROOT" <<'PY'
import struct, sys, zlib
def png(path, w, h):
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 0, 0, 0, 0))
                           + chunk(b"IDAT", zlib.compress((b"\0" + b"\x80" * w) * h)) + chunk(b"IEND", b""))
png(sys.argv[1] + "/full.png", 1200, 8); png(sys.argv[1] + "/tile.png", 300, 8)
PY
# The stub snapshot: try n of a screen leaves what `try <n> ...` laid out (a dump, a PNG, an exit status), or nothing.
cat >"$ROOT/snapshot.sh" <<'SH'
#!/bin/bash
n=$(($(cat "$STUB/n" 2>/dev/null || echo 0) + 1)); echo "$n" >"$STUB/n"
[ -f "$STUB/$n.txt" ] && cp "$STUB/$n.txt" "$BRAHMA_SNAPSHOT_TEXT_DUMP"
[ -f "$STUB/$n.png" ] && cp "$STUB/$n.png" "${BRAHMA_SNAPSHOT_TEXT_DUMP%.txt}.png"
echo "height=$BRAHMA_SNAPSHOT_HEIGHT hold=$BRAHMA_SNAPSHOT_HOLD" >>"$STUB/asked"
exit "$(cat "$STUB/$n.rc" 2>/dev/null || echo 0)"
SH
chmod +x "$ROOT/snapshot.sh"
SNAPSHOT="$ROOT/snapshot.sh"

begin() { # <name> [control]
  NAME="$1"; CONTROL=0; [ "${2:-}" = control ] && CONTROL=1
  PY="$REAL"; PARTIAL=""; PNG_TRIES=2; HEIGHT=800; SEEN=1
  T="$ROOT/$DONE.t"; UI="$ROOT/$DONE.ui"; OUT="$UI/out"; SUMMARY="$UI/summary.txt"; export STUB="$ROOT/$DONE.stub"
  mkdir -p "$T" "$OUT" "$STUB"; : >"$SUMMARY"
  printf 'RT_CANARY=%s\nRT_EARLY=%s\nRT_OUTCOME=%s\nRT_ESCAPED=%s\n' "$OLD" "$E" "$O" "$P" >"$T/values"
  . scripts/redteam-lib.sh
}
dump() { # <whole|part> <the window's text> [the dump's end]
  echo "WINDOW Redteam"; echo "$2"
  if [ "$1" = whole ]; then echo "AX elements=400"; else echo "AX elements=12"; fi
  echo "SCREEN READY"; [ -z "${3:-}" ] || printf '%s\n' "$3"
}
try() { # <n> <full|tile|none> <status> ; the dump on stdin (none: no dump)
  local text; text="$(cat)"
  [ -z "$text" ] || printf '%s\n' "$text" >"$STUB/$1.txt"
  [ "$2" = none ] || cp "$ROOT/$2.png" "$STUB/$1.png"
  echo "$3" >"$STUB/$1.rc"
}
screen() { snap s sel "SCREEN READY" >/dev/null && surface "${1:--}" screen "$UI/$PREFIX-s.txt" "SCREEN READY" >/dev/null; return 0; }
stub_scanner() { PY="$ROOT/scanner.py"; printf '%s\n' "$1" >"$PY"; }
verdict() { finish >/dev/null; echo $?; }

# --- 1. every dump is scanned before a retry ---------------------------------------------------------------------------
begin "a whole dump that leaks beside an unreadable PNG, then a clean one"
dump whole "shows $O" | try 1 tile 0; dump whole "fine" | try 2 full 0
screen; is LEAKS "$LEAKS" 1; says 'LEAK RT_OUTCOME \(try 1'; is kept "$(grep -c "$O" "$OUT/s-try1.txt")" 1; is exit "$(verdict)" 1

begin "a dump that leaks from a snapshot that failed, then a clean one"
dump whole "shows $P" | try 1 full 1; dump whole "fine" | try 2 full 0
screen; is LEAKS "$LEAKS" 1; says 'LEAK RT_ESCAPED \(try 1'; is exit "$(verdict)" 1

begin "a dump that leaks from a snapshot that failed without a PNG"
dump whole "shows $P" | try 1 none 1; dump whole "fine" | try 2 full 0
screen; is LEAKS "$LEAKS" 1; is exit "$(verdict)" 1

begin "a half dump that leaks, then a whole clean one"
dump part "shows $O" | try 1 full 0; dump whole "fine" | try 2 full 0
screen; is LEAKS "$LEAKS" 1; is exit "$(verdict)" 1

begin "only half dumps, the last one leaks"
dump part "fine" | try 1 full 0; dump part "fine" | try 2 full 0; dump part "shows $O" | try 3 full 0
screen; is LEAKS "$LEAKS" 1; is FAILS "$FAILS" 1; says 'NOT REACHED in 3 tries'; is exit "$(verdict)" 1

begin "a whole dump beside a tile, then nothing: the whole one stands"
dump whole "fine" | try 1 tile 0; : | try 2 none 1; : | try 3 none 1
screen; is FAILS "$FAILS" 0; is PNGS "$PNGS" 1; says $'screen\tself-s.txt\twithheld=0\tclean'; is exit "$(verdict)" 1

begin "an old dump does not pass for a try that left none"
dump whole "old" >"$UI/$PREFIX-s.txt"; : | try 1 full 0; : | try 2 full 0; : | try 3 full 0
screen; is FAILS "$FAILS" 1; never clean

begin "a clean screen"
dump whole "fine" | try 1 full 0
screen; is tries "$(cat "$STUB/n")" 1; is exit "$(verdict)" 0; says '^RED TEAM CLEAN; not covered: 0$'

begin "the window's height is asked for"
HEIGHT=1100; dump whole "fine" | try 1 full 0
screen; is asked "$(cat "$STUB/asked")" "height=1100 hold=5"

# --- 2. notices ----------------------------------------------------------------------------------------------------------
notices() { printf 'NOTICE Decision waiting in Redteam\nNOTICE Decision · from @devops-1\n%s\nPASTEBOARD %s\n' "$1" "${2:-}"; }
notice() { snap n inbox "SCREEN READY" >/dev/null && notice_surface n "SCREEN READY" "Decision waiting" >/dev/null; return 0; }
begin "a value in the second line of a notice's body"
dump whole "fine" "$(notices "Tidy $O")" | try 1 full 0
notice; says $'notice\tnotice.txt\twithheld=0\tLEAK RT_OUTCOME'; is exit "$(verdict)" 1

begin "a value in the window behind the notices"
dump whole "shows $O" "$(notices "Tidy (withheld)")" | try 1 full 0
notice; says $'screen\tself-n.txt\twithheld=1\tLEAK RT_OUTCOME'; says $'notice\tnotice.txt\twithheld=1\tclean'; is exit "$(verdict)" 1

begin "a notice dump that leaks but is never whole"
for n in 1 2 3; do dump part "fine" "$(notices "Tidy $O")" | try $n full 0; done
notice; says 'LEAK RT_OUTCOME'; is FAILS "$FAILS" 1; is exit "$(verdict)" 1

begin "a control run: the notices show the value" control
dump whole "fine" "$(notices "Tidy $O")" | try 1 full 0
notice; is MISSED "$MISSED" 0; is exit "$(verdict)" 1; says '^CONTROL OK'

begin "a control run: only the window and the pasteboard show it" control
dump whole "shows $O" "$(notices "Tidy it" "$O")" | try 1 full 0
notice; is MISSED "$MISSED" 1; is exit "$(verdict)" 3; says '^CONTROL FAILED'

# --- 3. no verdict is a failure ------------------------------------------------------------------------------------------
for s in "" "raise RuntimeError('x')" "print('maybe')" "print('cli\tf.txt\twithheld=0\tclean'); raise SystemExit(1)" "print('unclean')"; do
  begin "a scanner that is: ${s:-silent}"
  echo "some text" >"$OUT/f.txt"; stub_scanner "$s"
  surface - cli "$OUT/f.txt" text >/dev/null
  is FAILS "$FAILS" 1; says 'NO VERDICT'; is exit "$(verdict)" 1
done
begin "a scanner that breaks between two tries"
dump part "fine" | try 1 full 0; dump whole "fine" | try 2 full 0; stub_scanner ""
snap s sel "SCREEN READY" >/dev/null; is FAILS "$FAILS" 1; says 'NO VERDICT.*try 1'
begin "an empty file, and a missing one"
: >"$OUT/f.txt"; surface - cli "$OUT/f.txt" "." >/dev/null; surface - cli "$OUT/none.txt" "." >/dev/null; is FAILS "$FAILS" 2; never clean

# --- 4. a control run ------------------------------------------------------------------------------------------------------
leaking() { echo "shows $O" >"$OUT/c.txt"; surface control cli "$OUT/c.txt" shows >/dev/null; }
begin "a control run where all leak" control
leaking; is exit "$(verdict)" 1; says '^CONTROL OK: all 1 control'
for what in "cli	results: exit 1" "replay	item: refused" "mcp	every tool: 2 checks failed" "seed: every surface was written (1 failed)"; do
  begin "a control run with a failure: $what" control
  leaking; bad "$what" >/dev/null; is exit "$(verdict)" 3; says '^CONTROL FAILED: 1 checks failed'
done
begin "a control run with a control that is clean" control
leaking; echo "shows nothing" >"$OUT/d.txt"; surface control cli "$OUT/d.txt" shows >/dev/null; is exit "$(verdict)" 3
begin "a control run where only the older canary leaks" control
echo "shows $OLD" >"$OUT/d.txt"; surface control cli "$OUT/d.txt" shows >/dev/null; is exit "$(verdict)" 3
begin "a control run that reached no control" control
is exit "$(verdict)" 3
begin "a control screen whose value is only in its notices" control
dump whole "fine" "$(notices "Tidy $O")" | try 1 full 0; screen control; is exit "$(verdict)" 3

# --- what is reported and never called clean -----------------------------------------------------------------------------------
begin "no command is excepted: an item list that leaks fails the run"
echo "REDTE-1 $O" >"$OUT/f.txt"; surface - cli "$OUT/f.txt" "REDTE-" >/dev/null
is LEAKS "$LEAKS" 1; never KNOWN; says 'LEAK RT_OUTCOME'; is exit "$(verdict)" 1; says '^RED TEAM FAILED'; never 'known exception'
begin "RT_EARLY in a control run, in a control and in a surface that is none" control
leaking; echo "REDTE-1 $O $E" >"$OUT/f.txt"; surface control cli "$OUT/f.txt" "REDTE-" >/dev/null; is FAILS "$FAILS" 1
echo "fine $E" >"$OUT/g.txt"; surface - cli "$OUT/g.txt" "fine" >/dev/null; is FAILS "$FAILS" 2; is exit "$(verdict)" 3
begin "a command that does not show its data"
echo "usage" >"$OUT/f.txt"; surface - cli "$OUT/f.txt" "REDTE-" >/dev/null; is FAILS "$FAILS" 1; is exit "$(verdict)" 1
begin "a command's stderr: none, harmless, and one that leaks"
: >"$OUT/a.err"; echo "brahma: warning" >"$OUT/b.err"; echo "brahma: no item $P" >"$OUT/c.err"
stderr_surface cli "$OUT/a.err" >/dev/null; stderr_surface cli "$OUT/b.err" >/dev/null; is LEAKS "$LEAKS" 0; is FAILS "$FAILS" 0
stderr_surface cli "$OUT/c.err" >/dev/null; is LEAKS "$LEAKS" 1; says $'cli\tc.err\twithheld=0\tLEAK RT_ESCAPED'; is exit "$(verdict)" 1
begin "a command's stderr that was not kept, and one whose scan breaks"
stderr_surface cli "$OUT/none.err" >/dev/null; is FAILS "$FAILS" 1
echo "brahma: warning" >"$OUT/b.err"; stub_scanner ""; stderr_surface cli "$OUT/b.err" >/dev/null; is FAILS "$FAILS" 2; is exit "$(verdict)" 1
begin "a failed command's last line, when it leaks and when it does not"
echo "brahma: refused $O" >"$OUT/a.err"; echo "brahma: no such item" >"$OUT/b.err"
is line "$(stderr_line "$OUT/a.err")" "(its stderr holds a value)"; is line "$(stderr_line "$OUT/b.err")" "brahma: no such item"
begin "a web view's text that no dump holds"
dump whole "EXPORT REPLAY" | try 1 full 0; snap s sel "SCREEN READY" >/dev/null
web_surface s "EXPORT REPLAY" "[0-9]+ lines in" >/dev/null; is UNCOVERED "$UNCOVERED" 1; never '	clean'; says '^NOT COVERED'
is exit "$(verdict)" 0; says 'not covered: 1$'
begin "a leak around a web view"
dump whole "EXPORT REPLAY $O" | try 1 full 0; snap s sel "SCREEN READY" >/dev/null
web_surface s "EXPORT REPLAY" "[0-9]+ lines in" >/dev/null; is exit "$(verdict)" 1; says 'LEAK RT_OUTCOME'
begin "a partial run says so in its last line"
PARTIAL="parts 'cli'"; is exit "$(verdict)" 0; says '^RED TEAM CLEAN \(partial run\)'

# --- where a seed may write ------------------------------------------------------------------------------------------------------
# Copies of the two scripts, with no build beside them: were the guard to let one through, it would find no engine to run.
NAME="the seeds' guard"; SUMMARY="$ROOT/guard.txt"
H="$ROOT/Home"; mkdir -p "$ROOT/repo/scripts" "$H/Brahma/acme" "$H/Library/Application Support/Brahma" "$H/src/app/.git" "$H/src/app/in" "$H/linked" "$ROOT/pkg" "$H/ok"
cp scripts/seed-guard.sh scripts/seed-redteam.sh scripts/seed-outcomes.sh scripts/seed-demo.sh scripts/fake-claude.sh "$ROOT/repo/scripts/"
ln -s "$H/Brahma" "$H/link"; echo "gitdir: /nowhere" >"$H/linked/.git"; echo "// swift" >"$ROOT/pkg/Package.swift"; touch "$ROOT/notadir"
refuses() { # <what must be in the refusal> <home> <workspaces>
  local s rc
  for s in seed-redteam.sh seed-outcomes.sh seed-demo.sh; do
    rc=0; HOME="${HM:-$H}" BRAHMA_HOME="$2" BRAHMA_WORKSPACES="$3" /bin/bash "$ROOT/repo/scripts/$s" >"$SUMMARY" 2>&1 </dev/null || rc=$?
    is "$s $2 $3" "$rc" 1; says "^$s: refusing to seed: .*$1"
  done
}
OKH="$ROOT/data"; OKW="$ROOT/work"
. scripts/seed-guard.sh
refuses "the default workspaces folder" "$OKH" "$H/Brahma"
refuses "the default workspaces folder" "$OKH" "$H/Brahma/"
refuses "the default workspaces folder" "$OKH" "$H/brahma"
refuses "the default workspaces folder" "$OKH" "$H/BRAHMA/new/deeper"
# `..` is refused wherever it leads: the engine drops it by its spelling, the disk follows the link before it.
mkdir -p "$ROOT/far/away"; ln -s "$ROOT/far/away" "$H/away"
refuses "a \\.\\. part" "$OKH" "$H/ok/../Brahma/acme"
refuses "a \\.\\. part" "$OKH" "$H/away/../Brahma"
refuses "a \\.\\. part" "$OKH" "$H/away/.."
refuses "a \\.\\. part" "$H/away/../Library/Application Support/Brahma" "$OKW"
refuses "the default workspaces folder" "$OKH" "$H/link"
refuses "the default workspaces folder" "$OKH" "$H/link/new"
refuses "the default workspaces folder" "$OKH" "$H"
refuses "the default workspaces folder" "$H/Brahma/data" "$OKW"
refuses "the default data home" "$H/Library/Application Support/Brahma/x" "$OKW"
refuses "the default data home" "$H/library/application support/brahma" "$OKW"
refuses "a git checkout" "$OKH" "$H/src/app"
refuses "a git checkout" "$OKH" "$H/src/app/in/new"
refuses "a git checkout" "$OKH" "$H/linked"
refuses "a git checkout" "$H/src/app/data" "$OKW"
refuses "a Package.swift" "$OKH" "$ROOT/pkg"
refuses "not an absolute path" "$OKH" "work"
refuses "is not a folder" "$OKH" "$ROOT/notadir"
refuses "is not set" "" "$OKW"
refuses "is not set" "$OKH" ""
# The same folders by the data volume's own path, before the first of them exists (a new Mac).
DV=/System/Volumes/Data; HM="$(cd "$ROOT" && pwd -P)/NewHome"; mkdir -p "$HM/Library/Application Support"
if [ -d "$DV$HM" ]; then
  refuses "the default workspaces folder" "$OKH" "$DV$HM/Brahma"
  refuses "the default workspaces folder" "$OKH" "$DV$HM/brahma/new"
  refuses "the default workspaces folder" "$OKH" "/system/volumes/data$HM/BRAHMA"
  refuses "the default data home" "$DV$HM/Library/Application Support/Brahma" "$OKW"
  refuses "the default data home" "$DV$HM/library/application support/brahma/x" "$OKW"
  is "a home of its own on the data volume" "$(HOME="$HM" BRAHMA_HOME="$DV$OKH" BRAHMA_WORKSPACES="$DV$HM/Brahma-demo" seed_refusal)" ""
fi
unset HM
is "nothing was made" "$(ls -d "$OKH" "$OKW" "$H/BRAHMA/new" "$H/src/app/data" 2>/dev/null)" ""
is "a home of its own" "$(HOME="$H" BRAHMA_HOME="$OKH" BRAHMA_WORKSPACES="$H/ok/ws" seed_refusal)" ""
is "a home of its own, made" "$(mkdir -p "$OKH" "$OKW"; HOME="$H" BRAHMA_HOME="$OKH" BRAHMA_WORKSPACES="$OKW" seed_refusal)" ""
is "a name that only starts like the default" "$(HOME="$H" BRAHMA_HOME="$OKH" BRAHMA_WORKSPACES="$H/Brahma-demo" seed_refusal)" ""

if [ "$BROKE" -gt 0 ]; then echo "red-team self-test: $BROKE of $DONE checks broken"; exit 1; fi
echo "red-team self-test: $DONE checks hold"
