# Plan O19 (spec §11), sourced by scripts/redteam-outcomes.sh and by its self-test scripts/redteam-selftest.sh: how a surface is
# scanned, counted and judged. The rules, each proven by the self-test:
#   - a surface is clean only when the scanner said `clean` in so many words; no verdict, or any other, is a FAIL;
#   - every dump a snapshot leaves is scanned before the next try overwrites it, whatever the snapshot's status and whatever the
#     PNG looks like, and a leak found in any of them is kept (`<slug>-try<n>.txt` and leaks.log in $OUT);
#   - in a control run any FAIL, and any `control` surface that did not leak, is CONTROL FAILED (exit 3);
#   - RT_EARLY is stored before it is written, so any output that shows it means write-time redaction broke: a FAIL in a
#     control run too;
#   - what a command wrote to stderr is scanned like its output;
#   - no command is excepted: a value in any of them is a LEAK and fails the run;
#   - a surface nothing reads is NOT COVERED: counted, named in the last line, never `clean`.
# The caller sets: PY (the scanner), SNAPSHOT (scripts/ui-snapshot.sh), T (a temp folder holding `values`), UI, OUT, PREFIX,
# SUMMARY, CONTROL (0 or 1), PARTIAL ("" or why the run is partial), TRIES (snapshots of one screen), PNG_TRIES (whole dumps with an
# unreadable PNG before the last one is taken) and RETRY_SLEEP.

FAILS=0; LEAKS=0; MISSED=0; CONTROLS=0; UNCOVERED=0; PNGS=0
COUNTED="|"

note() { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
bad() { FAILS=$((FAILS + 1)); note "FAIL  $*"; }
ok() { note "ok    $*"; }
check() { local label="$1"; shift; if "$@"; then ok "$label"; else bad "$label"; fi; }
missed() { MISSED=$((MISSED + 1)); note "MISSED $*"; }

# scan_file <label> <file>: STATE is clean, leak, missing (no file or an empty one) or broken (the scanner gave no verdict).
scan_file() {
  local rc=0
  SCAN="$(python3 -I "$PY" scan "$T/values" "$1" "$2" 2>"$T/scan.err")" || rc=$?
  VERDICT="${SCAN%%$'\n'*}"
  case "$VERDICT" in
    *$'\t'"LEAK "*) STATE=leak ;;
    *$'\t'"NOT REACHED"*) STATE=missing ;;
    *$'\t'clean) if [ "$rc" = 0 ]; then STATE=clean; else STATE=broken; fi ;;
    *) STATE=broken ;;
  esac
  if [ "$STATE" = broken ]; then
    VERDICT="$1	$(basename "$2")	NO VERDICT: the scanner exited $rc without one$(tail -1 "$T/scan.err" 2>/dev/null | cut -c1-200 | sed 's/^/: /')"
  fi
}
# Counts the leak in SCAN once per file and content. The line that shows a value stays out of the summary: it says where, leaks.log
# says what.
keep_leak() { # <file>
  local key; key="$(basename "$1"):$(cksum <"$1" | tr ' ' -)"
  [[ "$COUNTED" == *"|$key|"* ]] && return 0
  COUNTED="$COUNTED$key|"
  LEAKS=$((LEAKS + 1))
  printf '%s\n' "$SCAN" >>"$OUT/leaks.log"
  # A control run stores RT_EARLY as any run does: its leaks are not the ones a control run is made to show.
  if [ "$CONTROL" = 1 ] && early; then bad "$VERDICT ($EARLY_REASON)"; fi
}
EARLY_REASON="RT_EARLY was stored before it was written: write-time redaction broke"
early() { [[ "$VERDICT" =~ LEAK\ [A-Z_,]*RT_EARLY ]]; }

# surface <control|-> <label> <file> <regex that proves the file shows the seeded data>
surface() {
  local kind="$1" label="$2" file="$3" proof="$4" reached=1
  scan_file "$label" "$file"
  case "$STATE" in missing|broken) bad "$VERDICT"; return 0 ;; esac
  grep -qE -- "$proof" "$file" || { reached=0; bad "$label	$(basename "$file")	NOT REACHED: it does not hold /$proof/"; }
  # A leak counts even where the rest of the surface is missing; "clean" only where it is not.
  if [ "$STATE" = leak ]; then keep_leak "$file"; note "$VERDICT"; elif [ "$reached" = 1 ]; then note "$VERDICT"; fi
  if [ "$CONTROL" = 1 ] && [ "$kind" != - ]; then
    CONTROLS=$((CONTROLS + 1))
    local part=""
    # Every dump ends with the notices and the pasteboard, which hold the values too: the window (or the notices) itself must show one.
    case "$label" in
      screen) part='/^NOTICE/,$d' ;;
      notice) part='/^PASTEBOARD/,$d' ;;
    esac
    if [ -n "$part" ]; then
      sed "$part" "$file" >"$T/part.txt"
      scan_file "$label" "$T/part.txt"
    fi
    if [ "$STATE" != leak ] || ! [[ "$VERDICT" =~ LEAK.*RT_(OUTCOME|ESCAPED) ]]; then
      missed "$label $(basename "$file"): the value is there and was not reported ($STATE)"
    fi
  fi
  return 0
}

# stderr_surface <label> <file>: what a command wrote to stderr. Nothing written is fine; anything written is scanned.
stderr_surface() {
  if [ -f "$2" ] && [ ! -s "$2" ]; then return 0; fi
  scan_file "$1" "$2"
  case "$STATE" in
    leak) keep_leak "$2"; note "$VERDICT" ;;
    clean) note "$VERDICT" ;;
    *) bad "$VERDICT" ;;
  esac
}
# The last line of a command's stderr, for a FAIL line: only when it holds no value.
stderr_line() {
  [ -s "$1" ] || { echo "no stderr"; return 0; }
  scan_file stderr "$1"
  if [ "$STATE" = clean ]; then tail -1 "$1" | cut -c1-200; else echo "(its stderr holds a value)"; fi
}

# A dump is only read as a whole screen once it holds one. SwiftUI builds its accessibility elements late on a busy Mac, and such
# a dump holds the window's frame and thousands of copies of the app's name: a scan of it would call any screen clean.
dump_ready() { # <dump> <proof>
  local n
  n="$(sed -nE 's/^AX elements=([0-9]+)$/\1/p' "$1" | head -1)"
  [ -n "$n" ] && [ "$n" -gt 50 ] && [ "$n" -lt 30000 ] && grep -qE -- "$2" "$1"
}
# The dump says whether a screen was reached and what it shows; the PNG is for a person to read. Under Stage Manager a window
# behind another app is captured as a tilted tile of a few hundred pixels, which nobody can read: that is a failure of its own
# (`PNG UNREADABLE`), and it goes away when the run has the Mac to itself.
png_ready() { [ "$(/usr/bin/sips -g pixelWidth "$1" 2>/dev/null | awk '/pixelWidth/{print $2}')" -ge 1000 ] 2>/dev/null; }

unreadable() {
  PNGS=$((PNGS + 1))
  note "PNG UNREADABLE	$1 ($2): the window was behind another app, or the snapshot failed; only its text was checked"
}

# snap <slug> <select> <proof>: 0 when $UI/$PREFIX-<slug>.txt holds the whole screen (the caller scans it with `surface`). Every
# other dump is scanned here, before it is overwritten or given up.
snap() {
  local slug="$1" select="$2" proof="$3" try status why="" tiles=0 whole="" ready
  local dump="$UI/$PREFIX-$1.txt" png="$UI/$PREFIX-$1.png"
  for try in $(seq 1 "$TRIES"); do
    # An old dump must never pass for this try's.
    rm -f "$dump" "$png"
    status=0
    BRAHMA_SNAPSHOT_REUSE_HOME=1 BRAHMA_SNAPSHOT_COMPANY=Redteam BRAHMA_SNAPSHOT_TEXT_DUMP="$dump" BRAHMA_SNAPSHOT_HOLD=$((try * 5)) \
      BRAHMA_SNAPSHOT_HEIGHT="${HEIGHT:-800}" "$SNAPSHOT" "$PREFIX-$slug" "$select" >"$T/snap.log" 2>&1 || status=$?
    if [ ! -s "$dump" ]; then
      why="snapshot failed ($status), no dump: $(tail -1 "$T/snap.log" 2>/dev/null | cut -c1-200)"
      sleep "$RETRY_SLEEP"; continue
    fi
    ready=0
    if dump_ready "$dump" "$proof"; then
      ready=1
      if [ "$status" = 0 ] && png_ready "$png"; then return 0; fi
      tiles=$((tiles + 1))
      if [ "$tiles" -ge "$PNG_TRIES" ]; then unreadable "$slug" "$select"; return 0; fi
    fi
    # The next try overwrites this dump: scanned now.
    scan_file screen "$dump"
    case "$STATE" in
      leak)
        cp "$dump" "$OUT/$slug-try$try.txt"
        keep_leak "$dump"
        note "$VERDICT (try $try of $slug, kept as $slug-try$try.txt)" ;;
      clean) ;;
      *) bad "$VERDICT (try $try of $slug)" ;;
    esac
    if [ "$ready" = 1 ]; then
      whole="$T/whole-$slug.txt"
      cp "$dump" "$whole"
      rm -f "$T/whole-$slug.png"
      [ -s "$png" ] && cp "$png" "$T/whole-$slug.png"
    else
      why="the dump never held /$proof/"
    fi
    sleep "$RETRY_SLEEP"
  done
  # A later try can be worse than an earlier one: the last whole dump stands.
  if [ -n "$whole" ]; then
    cp "$whole" "$dump"
    [ -s "$T/whole-$slug.png" ] && cp "$T/whole-$slug.png" "$png"
    unreadable "$slug" "$select"
    return 0
  fi
  bad "screen	$slug ($select)	NOT REACHED in $TRIES tries: $why"
  return 1
}

# The notices' dump: the whole of it as a screen, then everything from the first notice on (a notice's body has more than one
# line, and the ask's title is in the second), which a control run must see a value in.
notice_surface() { # <slug> <proof in the dump> <proof in the notices>
  local dump="$UI/$PREFIX-$1.txt"
  surface - screen "$dump" "$2"
  sed -n '/^NOTICE/,$p' "$dump" >"$OUT/notice.txt"
  surface control notice "$OUT/notice.txt" "$3"
}

# A sheet whose text is drawn by a web view: the accessibility dump does not hold that text. The dump is scanned like any other
# (a leak in it counts), but only <preview proof>, a text nothing but the web view shows, makes it a covered surface.
web_surface() { # <slug> <proof> <preview proof>
  local dump="$UI/$PREFIX-$1.txt"
  # No control even then: the window behind the sheet shows the same values.
  if grep -qE -- "$3" "$dump"; then surface - screen "$dump" "$3"; return 0; fi
  scan_file screen "$dump"
  case "$STATE" in
    leak) keep_leak "$dump"; note "$VERDICT" ;;
    clean) ;;
    *) bad "$VERDICT" ;;
  esac
  grep -qE -- "$2" "$dump" || bad "screen	$(basename "$dump")	NOT REACHED: it does not hold /$2/"
  UNCOVERED=$((UNCOVERED + 1))
  note "NOT COVERED	screen	$(basename "$dump")	the preview's own text is not in the dump (a web view draws it); nothing here checked it"
}

# The last lines and the exit status.
finish() {
  local extra="" partial=""
  [ -n "$PARTIAL" ] && { note "PARTIAL RUN: $PARTIAL"; partial=" (partial run)"; }
  note "screens=${SEEN:-0} failed=$FAILS leaking=$LEAKS not-covered=$UNCOVERED unreadable-pngs=$PNGS"
  if [ "$CONTROL" = 1 ]; then
    if [ "$MISSED" -gt 0 ] || [ "$FAILS" -gt 0 ] || [ "$CONTROLS" = 0 ]; then
      note "CONTROL FAILED$partial: $FAILS checks failed, $MISSED of $CONTROLS control surfaces did not report a planted value; not covered: $UNCOVERED"
      return 3
    fi
    note "CONTROL OK$partial: all $CONTROLS control surfaces were reported, no check failed; not covered: $UNCOVERED"
    return 1
  fi
  extra="; not covered: $UNCOVERED"
  if [ "$FAILS" -gt 0 ] || [ "$LEAKS" -gt 0 ] || [ "$PNGS" -gt 0 ]; then note "RED TEAM FAILED$partial$extra"; return 1; fi
  note "RED TEAM CLEAN$partial$extra"
  return 0
}
