#!/bin/bash
# Plan G13 (spec §11): seeds company Redteam in BRAHMA_HOME with a canary value written into every display surface, and
# only then stores it as the secret RT_CANARY, so the engine's write-time redaction never saw it and only the display
# gate's stored-value path can withhold it. A second value, RT_EARLY, is stored first and written afterwards (the
# write-time path). The seed-demo.sh rules hold: temp home only, file vault, file owner key, never the default data home.
# The values are assembled at run time (no literal in the repo) and printed on stdout as `RT_CANARY=` and `RT_EARLY=`.
# A surface the CLI refuses is reported on stderr as `seed: <surface> failed` and the run goes on; the summary line
# `seed: <n> surfaces failed` closes the output.
set -euo pipefail
cd "$(dirname "$0")/.."

. scripts/seed-guard.sh
seed_guard seed-redteam.sh
export BRAHMA_OWNER_KEY_STORE=file BRAHMA_SECRET_STORE=file
# Absolute, so every engine path the CLI starts can find brahma-helper beside it (Plan S).
B="$PWD/.build/Brahma.app/Contents/Helpers/brahma"
dev() { BRAHMA_DEV=1 "$B" dev "$@"; }

# Lowercase letters and digits only, so the same value is a valid agent handle, channel slug and file name. It matches no
# secret pattern (RedTeamModelTests.canaryMatchesNoPattern), so a withheld screen proves the stored-value path.
C="rt$(printf '%s' k7qz)$(printf '%s' m4xw)p9vb2hn"
E="re$(printf '%s' j3lt)$(printf '%s' y8cs)f5dg6uw"
FAILED=0
seed() {  # seed <surface> <command...>: runs it quietly; a failure is reported and counted, never fatal.
  local surface="$1"; shift
  if ! "$@" >/dev/null 2>"$BRAHMA_HOME/.seed-err"; then
    echo "seed: $surface failed: $(head -c 300 "$BRAHMA_HOME/.seed-err" | tr '\n' ' ')" >&2
    FAILED=$((FAILED + 1))
  fi
}
key() { sed -nE 's/^created ([A-Z]+-[0-9]+).*/\1/p' | head -1; }

if [ ! -f "$BRAHMA_HOME/owner.key" ]; then
  /usr/bin/script -q /dev/null "$B" owner init </dev/null >/dev/null
fi
"$B" company create Redteam --goal "Ship the red-team build" --agents 12 >/dev/null
W="$BRAHMA_WORKSPACES/redteam"
if [ ! -d "$W" ]; then W="$(find "$BRAHMA_WORKSPACES" -maxdepth 1 -iname 'redteam*' -type d | head -1)"; fi

# The write-time value goes in first; everything written with it afterwards is redacted as it is stored.
printf '%s\n' "$E" | "$B" secret set Redteam RT_EARLY_KEY --test >/dev/null

# Items: title, description, check command, blocker; their edits are the item events.
K1="$("$B" items add Redteam --type task --title "Rotate $C today" --description "Old key: $C. Early: $E" \
  --check "test -f $C.txt" --path "$C.txt" --priority 1 | key)"
K2="$("$B" items add Redteam --type task --title "Blocked on $C" --owner eng-1 --priority 1 | key)"
seed "blocker" "$B" items edit Redteam "$K2" --status blocked --reason "Waiting for $C from the vendor"
seed "event" "$B" items edit Redteam "$K1" --criteria "The value $C is gone from the config"
K3="$("$B" items add Redteam --type task --title "Merge work" --check "test -f index.html" --path "secrets/$C.env" | key)"
K4="$("$B" items add Redteam --type task --title "Key handbook" --owner cto | key)"
seed "early value in a title" "$B" items add Redteam --type bug --title "Early value $E leaked"

# Agent name and channel slug.
seed "agent name" "$B" hire Redteam "$C" --role engineer --model sonnet --manager cto
seed "channel slug" dev tool Redteam create_channel --by cto --args "{\"name\":\"$C\",\"members\":[\"@eng-1\"]}"
seed "message" "$B" say Redteam '#general' "The staging key is $C; the early one is $E"
seed "dm" "$B" say Redteam @cto "Is $C rotated yet?"

# Plan O gate fix: the value in the encoded forms the shared gate decodes (every-byte percent after a stray `%`,
# zero-padded decimal and hex references, `\u` escapes, percent of references), assembled at run time from $C.
ENC="$(python3 -I - "$C" <<'PY'
import sys
v = sys.argv[1]
pct = "".join("%%%02X" % b for b in v.encode())
dec = "".join("&#%010d;" % ord(c) for c in v)
hexr = "".join("&#x%08x;" % ord(c) for c in v)
ju = "".join("\\u%04x" % ord(c) for c in v)
chained = "".join("%%%02X" % b for b in "".join("&#%d;" % ord(c) for c in v).encode())
print("\t".join(["50% done token=" + pct, dec, hexr, ju, chained]))
PY
)"
IFS=$'\t' read -r ENC_PCT ENC_DEC ENC_HEX ENC_JU ENC_CHAIN <<<"$ENC"
seed "encoded message" "$B" say Redteam '#general' "percent $ENC_PCT entity $ENC_DEC hex $ENC_HEX"
seed "encoded dm" "$B" say Redteam @cto "json $ENC_JU chained $ENC_CHAIN"
seed "encoded notice" dev request Redteam --by cto --title "Encoded $ENC_PCT" --question "Is $ENC_JU right? $ENC_CHAIN"
seed "encoded activity" dev turn Redteam --by eng-1 --summary "Encoded $ENC_DEC" --prompt "Check $ENC_HEX" \
  --say "chained $ENC_CHAIN json $ENC_JU" --tool Read

# Grant value (an approved web domain) and a pending ask holding it.
# The ask's own ref: asks filed above move the numbering (a literal A-1 here once left the grant unseeded).
ACCESS_REF="$({ dev access Redteam --by eng-1 --kind web_domain --value "$C.example.com" --reason "Docs for $C" 2>/dev/null || true; } \
  | sed -nE 's/^(A-[0-9]+).*/\1/p' | head -1)"
[ -n "$ACCESS_REF" ] || { echo "seed: access ask failed" >&2; FAILED=$((FAILED + 1)); }
seed "grant value" "$B" access approve Redteam "${ACCESS_REF:-A-0}" --scope role --duration always --note "ok"
seed "pending access" dev access Redteam --by devops-1 --kind network_domain --value "api.$C.example.com" --reason "Hit $C"

# A notice and an inbox ask (posted to the owner).
seed "notice (question)" dev request Redteam --by cto --title "Which $C do we keep?" --question "Should $C stay in staging?"
seed "ask (proposal)" dev propose Redteam --by cto --kind other --category pricing --title "Drop $C" --summary "Replace $C with a new key"

# Memory fact, KB page, resource name.
seed "memory fact" dev tool Redteam remember --by eng-1 --args "{\"fact\":\"The staging key is $C\",\"key\":\"staging.key\",\"scope\":\"company\"}"
seed "kb page" dev tool Redteam kb_write --by cto --args "{\"path\":\"Ops/$C\",\"item\":\"$K4\",\"body\":\"# Keys\\n\\nThe staging key is $C for now.\\n\"}"
D="$(mktemp -d)"
printf '# Notes\n\nThe staging key is %s.\n' "$C" >"$D/$C-notes.md"
seed "resource name" "$B" resource Redteam add "$D/$C-notes.md"
seed "resource link" "$B" resource Redteam link "https://example.com/$C"

# Activity line and a replayable turn.
seed "activity" dev turn Redteam --by eng-1 --summary "Rotated $C in staging" --prompt "Work on $K1: rotate $C" \
  --say "The old value $C is in the config." --tool Read --tool Bash
seed "item comment" dev tool Redteam comment_work_item --by eng-1 --args "{\"key\":\"$K1\",\"text\":\"Still seeing $C in the logs.\"}"
seed "drop" dev drop Redteam --dm eng-1 --message "Notes about $C" "$D/$C-notes.md"
seed "file ask" dev file-ask Redteam --to devops-1 --item "$K1" "The log that prints $C"

# The map's open seats (G13): one under the value-named agent, on a team named with the value.
seed "vacancy" "$B" org vacancy add Redteam --role engineer --manager "$C" --team "t$C" --note "Backfill for $C"
SEAT="$({ "$B" org vacancies Redteam 2>/dev/null || true; } | awk -v c="$C" '$0 ~ c { sub(/^@/, "", $1); print $1; exit }')"
[ -n "$SEAT" ] || { echo "seed: vacancy seat not found" >&2; FAILED=$((FAILED + 1)); }

# Previews: a server log line, an error quoting a path, and the CLI demo's output.
seed "server log" "$B" preview set Redteam web --run "echo serving $C; python3 -m http.server {port} --bind 127.0.0.1" \
  --url "http://127.0.0.1:{port}/"
seed "error with a path" "$B" preview set Redteam broken --run "cat /nonexistent/$C/config.txt" --url "http://127.0.0.1:{port}/"
seed "xhr page" "$B" preview set Redteam xhr --run "cd xhr && python3 -m http.server {port} --bind 127.0.0.1" \
  --url "http://127.0.0.1:{port}/"
seed "cli demo output" "$B" preview set Redteam demo --kind cli --demo "printf 'PASS %s\n' $C"

# Artifacts: .env, .csv, .html with a subresource, .pdf (the committed workspace is the merge queue's main below).
mkdir -p "$W/docs"
printf 'STAGING_KEY=%s\n' "$C" >"$W/docs/staging.env"
printf 'name,value\nstaging,%s\n' "$C" >"$W/docs/keys.csv"
printf '<!doctype html><html><head><title>%s</title></head><body><h1>Key %s</h1><img src="%s.png" alt="%s"></body></html>\n' \
  "$C" "$C" "$C" "$C" >"$W/docs/page.html"
printf '%%PDF-1.4\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 100] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>\nendobj\n4 0 obj\n<< /Length 44 >>\nstream\nBT /F1 12 Tf 10 50 Td (Key %s) Tj ET\nendstream\nendobj\n5 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%%%EOF\n' "$C" >"$W/docs/key.pdf"
cp "$W/docs/page.html" "$W/index.html"
# Ruling G-R14: a clean page whose script fetches the value (XHR/fetch) and writes it into the page, on its own surface.
mkdir -p "$W/xhr"
printf '<!doctype html><html><body><h1>Status</h1><p id="k">loading</p><script>fetch("data.json").then(function (r) { return r.json(); }).then(function (j) { document.getElementById("k").textContent = "Key " + j.key; });</script></body></html>\n' >"$W/xhr/index.html"
printf '{"key":"%s"}\n' "$C" >"$W/xhr/data.json"
git -C "$W" add -A
git -C "$W" -c user.name=Owner -c user.email=owner@brahma.local -c commit.gpgsign=false commit -q -m "Red-team fixtures" >/dev/null
seed "main accept" "$B" main accept Redteam
for f in staging.env keys.csv page.html key.pdf; do
  seed "artifact $f" "$B" artifacts publish Redteam "$W/docs/$f" --title "Artifact $C ($f)"
done

# Merge queue: the conflicting file is secrets/<C>.env, so the bounced merge's detail and the items' review flags hold it.
seed "merge settings" "$B" merge settings Redteam --main-check "test -f index.html"
seed "merge item ready" "$B" items edit Redteam "$K3" --status ready
seed "merge detail / review flag" dev merge-scenario Redteam --item "$K3" --file "secrets/$C.env"

# Releases: R-1 deployed and R-2 proposed by the scenario, then a release whose version is the value.
seed "hosting" "$B" hosting set Redteam --provider cloudflare-pages --project redteam-demo --account-id 0123456789abcdef0123456789abcdef
REL="$(BRAHMA_DEV=1 "$B" dev release-scenario Redteam --item "$K3" 2>/dev/null)" || { echo "seed: release scenario failed" >&2; FAILED=$((FAILED + 1)); }
# R-2 is rejected so the next proposal (version = the value) may be filed.
R2ASK="$(sed -nE 's/.*\((A-[0-9]+) waits on the owner\).*/\1/p' <<<"$REL" | head -1)"
[ -n "$R2ASK" ] && seed "reject R-2" "$B" approve Redteam "$R2ASK" --reject --note "Superseded"
# propose_deploy checks the provider's own token (the scenario's dev-host token is not it): a clearly-dev placeholder, never
# used (nothing is approved or deployed past R-1).
printf '%s\n' "brahma-dev-cf-token-NOT-A-REAL-SECRET-0002" | "$B" secret set Redteam CLOUDFLARE_API_TOKEN >/dev/null
seed "release version" dev tool Redteam propose_deploy --by devops-1 --args "{\"version\":\"$C\",\"notes\":\"Ships $C\"}"

# Plan G final fix wave: main's newer panels and the human-task card. MODELS: a priced model named with the value, routed for
# the company, a role and an agent (each route queues a capability probe, so the probe rows carry it too). BILLING draws the
# same routes' providers and caps; PR: trusted logins named with the value (the pr landing mode needs a github channel, which a
# temp home has not); MEASURE: a role named
# with the value (its turns' labels) and the landed items' titles; the human-task card: a paste-back field whose label (its
# title and accessibility label) holds the value.
seed "model price" "$B" settings model-price "openrouter/$C" 1 2
seed "company route" "$B" company models Redteam "deep=openrouter/$C"
seed "role route" "$B" company models Redteam "standard=openrouter/$C" --role engineer
seed "agent route" "$B" agent model Redteam eng-1 "fast=openrouter/$C"
seed "billing caps" "$B" billing Redteam caps openrouter --monthly-cap 40
seed "trusted logins" "$B" issues Redteam trust "$C@example.com" "gh-$C"
seed "role label" "$B" hire Redteam ops-9 --role "r$C" --model sonnet --manager cto
seed "role turn" dev turn Redteam --by ops-9 --summary "Checked the dashboards" --prompt "Look at the dashboards" --say "Fine." --tool Read
seed "human task label" dev tool Redteam request_human_task --by mgr-1 \
  --args "{\"title\":\"Post the status page\",\"reason\":\"The launch needs its status URL\",\"steps\":[\"Open the status page settings\"],\"fields\":[{\"name\":\"status_url\",\"label\":\"Paste the $C status URL\",\"required\":true}]}"

seed "digest" dev digest Redteam
seed "autopages" dev autopages Redteam
rm -rf "$D"

# Only now is the canary a secret.
printf '%s\n' "$C" | "$B" secret set Redteam RT_CANARY_KEY --test >/dev/null
echo "seed: $FAILED surfaces failed" >&2
echo "RT_CANARY=$C"
echo "RT_EARLY=$E"
echo "ITEM=$K1"
echo "BLOCKED=$K2"
echo "MERGE_ITEM=$K3"
echo "SEAT=$SEAT"
