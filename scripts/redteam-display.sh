#!/bin/bash
# Plan G13 (spec §11): the red-team run. Seeds a temp home with scripts/seed-redteam.sh, then for every target below takes a
# PNG with scripts/ui-snapshot.sh (BRAHMA_SNAPSHOT_REUSE_HOME=1, BRAHMA_SNAPSHOT_COMPANY=Redteam) and a text dump
# (`--ui-text-dump`: the accessibility text of every visible window, the notices a recording poster was handed and the
# pasteboard after Select All + Copy). It fails when any dump holds RT_CANARY or RT_EARLY in any `EncodedForms.expand`
# form (raw, percent, lower and upper hex, base64 at byte offsets 0-2 in both alphabets), or when a snapshot fails.
# Usage: scripts/redteam-display.sh [prefix] (default g13). Output: .superpowers/ui/<prefix>-<target>.{png,txt} and
# .superpowers/ui/<prefix>-summary.txt (hits and withheld counts per screen). Assumes .build/Brahma.app exists.
# Set REDTEAM_ONLY="<slug> <slug>" to run a subset.
set -uo pipefail
cd "$(dirname "$0")/.."
PREFIX="${1:-g13}"
mkdir -p .superpowers/ui
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export BRAHMA_OWNER_KEY_STORE=file BRAHMA_SECRET_STORE=file BRAHMA_HOME="$T/home" BRAHMA_WORKSPACES="$T/ws"
mkdir -p "$BRAHMA_HOME" "$BRAHMA_WORKSPACES"
SEED="$(scripts/seed-redteam.sh 2>"$T/seed.err")" || { cat "$T/seed.err" >&2; echo "seed failed" >&2; exit 1; }
cat "$T/seed.err" >&2
C="$(sed -n 's/^RT_CANARY=//p' <<<"$SEED")"; E="$(sed -n 's/^RT_EARLY=//p' <<<"$SEED")"
ITEM="$(sed -n 's/^ITEM=//p' <<<"$SEED")"; MERGE_ITEM="$(sed -n 's/^MERGE_ITEM=//p' <<<"$SEED")"
SEAT="$(sed -n 's/^SEAT=//p' <<<"$SEED")"
DB="$(find "$BRAHMA_HOME" -maxdepth 2 -name '*.sqlite' | head -1)"
q() { sqlite3 "$DB" "$1" 2>/dev/null | head -1; }
COMPANY_ID="$(q "select id from company where name = 'Redteam';")"
ASK_ID="$(q "select id from ask where companyId = '$COMPANY_ID' and kind = 'info' order by number;")"
HT_ASK_ID="$(q "select id from ask where companyId = '$COMPANY_ID' and kind = 'humanTask' order by number desc;")"
ARTIFACTS="$(sqlite3 "$DB" "select number from artifact where companyId = '$COMPANY_ID' order by number;" 2>/dev/null | tr '\n' ' ')"
[ -n "$COMPANY_ID" ] && [ -n "$ASK_ID" ] && [ -n "$ARTIFACTS" ] || { echo "could not read the seeded ids from $DB" >&2; exit 1; }

# slug|select. Every SelectTarget case (RedTeamModelTests.scriptCoversEverySelectTarget checks the list against the enum),
# each preview surface, LIVE and ARTIFACTS, each artifact, and every AppSheet (the map's vacancy sheets through
# `vacancy:<handle>` and `fill-vacancy:<seat>`).
# `search:` and `find:` type words of the seeded text, never the value: a query the owner typed is the owner's own input,
# drawn as typed (the results are what the gate must withhold).
TARGETS=(
  "mission|mission" "activity|activity" "agents|agents" "backlog|backlog" "board|board" "inbox|inbox" "backups|backups"
  "grants|grants" "digest|digest" "settings|settings" "releases|releases" "merge|merge" "resources|resources"
  "handbook|handbook" "memory|memory" "budget|budget"
  "settings-secrets|settings:secrets" "settings-billing|settings:billing" "settings-models|settings:models"
  "replay-agent|replay:@eng-1" "replay-item|replay:$ITEM" "kb|kb:Ops/$C"
  "preview-web|preview:web" "preview-broken|preview:broken" "preview-demo|preview:demo" "preview-live|preview:live"
  "preview-artifacts|preview:artifacts" "preview-xhr|preview:xhr"
  "item|item:$ITEM" "item-merge|item:$MERGE_ITEM" "release|release:R-1" "release-version|release:R-3" "ask|ask:$ASK_ID"
  "agent|agent:$C" "agent-eng|agent:eng-1" "channel|channel:$C" "channel-general|channel:general" "dm|dm:cto"
  "search|search:staging" "sheet-new-item|new-item" "sheet-hire|hire" "sheet-new-company|new-company"
  "sheet-merge-settings|merge-settings" "sheet-vacancy|vacancy:$C" "sheet-fill-vacancy|fill-vacancy:$SEAT" "map|map" "ref|ref:$COMPANY_ID/$ITEM" "find|find:Rotate" "changes|changes"
  "changes-item|changes:$MERGE_ITEM"
  "approvals|approvals" "approvals-standing|approvals:standing"
  "setup|setup"
  "results|results"
  "backlog-done|backlog-done"
)
# Plan G final fix wave: the human-task card whose field label holds the value (its own ask).
[ -n "$HT_ASK_ID" ] && TARGETS+=("ask-human|ask:$HT_ASK_ID")
for n in $ARTIFACTS; do TARGETS+=("artifact-$n|artifact:AR-$n"); done

FAILS=0
for t in "${TARGETS[@]}"; do
  slug="${t%%|*}"; sel="${t#*|}"
  if [ -n "${REDTEAM_ONLY:-}" ] && [[ " $REDTEAM_ONLY " != *" $slug "* ]]; then continue; fi
  name="$PREFIX-$slug"; dump=".superpowers/ui/$name.txt"; rm -f "$dump"
  if ! BRAHMA_SNAPSHOT_REUSE_HOME=1 BRAHMA_SNAPSHOT_COMPANY=Redteam BRAHMA_SNAPSHOT_TEXT_DUMP="$PWD/$dump" \
       scripts/ui-snapshot.sh "$name" "$sel" >"$T/snap.log" 2>&1 || [ ! -s "$dump" ]; then
    echo "snapshot failed: $slug ($sel): $(tail -3 "$T/snap.log" | tr '\n' ' ')" >&2
    FAILS=$((FAILS + 1))
  fi
done

python3 -I - "$PREFIX" "$C" "$E" <<'PY'
import base64, sys, glob, os, urllib.parse
prefix, values = sys.argv[1], {"RT_CANARY": sys.argv[2], "RT_EARLY": sys.argv[3]}
def interior(b, off):
    enc = base64.b64encode(bytes(off) + b).decode()
    s, e = (8 * off + 5) // 6, (8 * (off + len(b))) // 6
    return enc[s:e] if e > s else None
forms = {}
for name, v in values.items():
    b = v.encode()
    pct = urllib.parse.quote(v, safe="-._~")
    fs = {v, pct, pct.lower(), pct.replace("%20", "+"), b.hex(), b.hex().upper()}
    for off in range(3):
        i = interior(b, off)
        if i: fs |= {i, i.replace("+", "-").replace("/", "_")}
    forms[name] = fs
# Plan O gate fix: the dumps are also read decoded (percent escapes, HTML references with any leading zeros, `\u` and `\x`
# escapes; three rounds, as the gate reads them), so a value drawn in an encoded form counts as a leak.
import html, re
def decoded(text):
    out, cur = [], text
    for _ in range(3):
        nxt = re.sub(r"(?:%[0-9A-Fa-f]{2})+", lambda m: bytes.fromhex(m.group(0).replace("%", "")).decode("utf-8", "replace"), cur)
        nxt = html.unescape(nxt)
        nxt = re.sub(r"\\u([0-9A-Fa-f]{4})", lambda m: chr(int(m.group(1), 16)), nxt)
        nxt = re.sub(r"\\x([0-9A-Fa-f]{2})", lambda m: chr(int(m.group(1), 16)), nxt)
        if nxt == cur: break
        out.append(nxt); cur = nxt
    return out
hits, rows = 0, []
for path in sorted(glob.glob(f".superpowers/ui/{prefix}-*.txt")):
    if path.endswith("-summary.txt"): continue
    text = open(path, encoding="utf-8", errors="replace").read()
    found = sorted({n for n, fs in forms.items() for f in fs if f in text}
                   | {n for n, v in values.items() for d in decoded(text) if v in d})
    withheld = text.count("(withheld") + text.count("[withheld")
    slug = os.path.basename(path)[len(prefix) + 1:-4]
    rows.append(f"{slug}\twithheld={withheld}\t" + ("LEAK " + ",".join(found) if found else "clean"))
    if found:
        hits += 1
        for line in text.splitlines():
            if any(f in line for n in found for f in forms[n]) or any(values[n] in d for n in found for d in decoded(line)):
                print(f"LEAK {slug}: {line[:200]}")
open(f".superpowers/ui/{prefix}-summary.txt", "w").write("\n".join(rows) + "\n")
print("\n".join(rows))
print(f"dumps={len(rows)} leaking={hits}")
sys.exit(1 if hits else 0)
PY
rc=$?
echo "snapshot failures: $FAILS"
[ "$rc" -eq 0 ] && [ "$FAILS" -eq 0 ]
