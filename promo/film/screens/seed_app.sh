#!/bin/bash
# Seeds a scratch home with the film's three companies, so the real app can be photographed running them.
#   BRAHMA_HOME=/private/tmp/brahma-promo-shots/home BRAHMA_WORKSPACES=/private/tmp/brahma-promo-shots/workspaces \
#     PROPS=<the film's props folder> promo/film/screens/seed_app.sh
# Needs .build/Brahma.app. The project's own guard (scripts/seed-guard.sh) refuses the real data home, ~/Brahma and any checkout.
set -euo pipefail
cd "$(dirname "$0")/../../.."
. scripts/seed-guard.sh
seed_guard seed_app.sh
export BRAHMA_OWNER_KEY_STORE=file BRAHMA_SECRET_STORE=file
B=.build/Brahma.app/Contents/Helpers/brahma
PROPS="${PROPS:?the folder with films.png and shirts_tex.png}"
PY="${PY:-python3}"
run() { timeout -k 10 60 "$B" "$@" >/dev/null 2>"$BRAHMA_HOME/.err" || { echo "failed: $*"; grep -v dev/demo "$BRAHMA_HOME/.err" | head -3; }; }
dev() { BRAHMA_DEV=1 run dev "$@"; }
js() { python3 -I -c 'import json,sys; print(json.dumps(dict(zip(sys.argv[1::2], sys.argv[2::2]))))' "$@"; }
post() { dev tool "$1" post_message --by "$2" --args "$(js channel "$3" text "$4")"; }
ws() { find "$BRAHMA_WORKSPACES" -maxdepth 1 -iname "$1*" -type d | head -1; }

[ -f "$BRAHMA_HOME/owner.key" ] || /usr/bin/script -q /dev/null "$B" owner init </dev/null >/dev/null

run company create Nightreel --goal "Make AI films people can't stop watching" --agents 0
run company create "Okra Club" --goal "Design tees and sell them online" --agents 0
run company create Queuebird --goal "Sell support software that answers itself" --agents 0

hire() { local c="$1"; shift; for a in "$@"; do run hire "$c" "${a%%:*}" --role "$(cut -d: -f2 <<<"$a")" --model "$(cut -d: -f3 <<<"$a")"; done; }
hire Nightreel ceo:ceo:opus director:director:opus writer:writer:sonnet animator:animator:sonnet editor:editor:sonnet sound:sound:sonnet critic:critic:opus publisher:marketing:haiku
hire "Okra Club" ceo:ceo:opus designer:designer:opus printer:production:sonnet store:engineer:sonnet photo:photographer:sonnet shipping:operations:haiku ads:marketing:sonnet care:support:haiku
hire Queuebird ceo:ceo:opus cto:cto:opus eng-1:engineer:sonnet eng-2:engineer:sonnet qa:qa:sonnet growth:marketing:sonnet sales:sales:haiku care:support:haiku
for c in Nightreel "Okra Club" Queuebird; do run company mode "$c" max; run company autonomy "$c" auto; run company profile "$c" workspace; done

# --- Nightreel: AI films, each a published artifact (four seconds, cut from the sheet of moving films)
N="$(ws nightreel)"; O="$(ws okra)"; Q="$(ws queuebird)"
mkdir -p "$N/films" "$O/shop" "$Q/site"
clip() { # <column> <row> <file>
  ffmpeg -nostdin -v error -y -i "$PROPS/films.mp4" -vf "crop=416:312:$((416 * $1)):$((312 * $2)),crop=404:300,scale=1212:900:flags=lanczos" -c:v libx264 -crf 18 -pix_fmt yuv420p "$N/films/$3.mp4"; }
FILMS=("0 0 tiger|Tiger, aisle 5" "1 0 astronaut|Astronaut at low tide" "3 1 whale|Whale over the dunes" "2 1 fox|The fox reads the news" "0 2 octopus|Octopus plays Chopin" "3 2 jellyfish|Last train, jellyfish" "1 3 penguins|Penguin board meeting" "0 3 rocket|Grandma takes the rocket" "2 0 goldfish|Goldfish over the city" "1 2 cat|Big cat, small city")
for f in "${FILMS[@]}"; do a="${f%%|*}"; clip $a & done; wait
for f in "${FILMS[@]}"; do a="${f%%|*}"; run artifacts publish Nightreel "$N/films/${a##* }.mp4" --title "${f#*|}"; done

# --- Okra Club: the shop, as the agents' web preview; Queuebird: its product page
"$PY" promo/film/screens/shop.py "$PROPS" "$O" "$Q"
commit() { git -C "$1" add -A; git -C "$1" -c user.name=Brahma -c user.email=engine@brahma.local -c commit.gpgsign=false commit -q -m "$2"; run main accept "$3"; }
commit "$N" "Ten films" Nightreel; commit "$O" "The shop" "Okra Club"; commit "$Q" "The inbox" Queuebird
run preview set "Okra Club" shop --run "python3 -m http.server {port} --bind 127.0.0.1 --directory shop" --url "http://127.0.0.1:{port}/"
run preview set Queuebird app --run "python3 -m http.server {port} --bind 127.0.0.1 --directory site" --url "http://127.0.0.1:{port}/"

# --- talk and work
turn() { dev turn "$1" --by "$2" --summary "$3" --prompt "$3" --say "$4" --tool "$5"; }
turn Nightreel writer "Wrote ten scripts for tonight" "Scripts are in." Write
turn Nightreel animator "Rendered Whale over the dunes" "Second take holds." Bash
turn Nightreel sound "Scored six films" "Low brass on the whale." Bash
turn Nightreel critic "Cut two weak endings" "The fox stays." Read
post Nightreel editor general "Whale over the dunes is cut. 4 seconds, loops clean."
post Nightreel critic general "Approved. Post it."
post Nightreel publisher general "Whale is live. 214,000 views in the first hour."
turn "Okra Club" designer "Drew three new tees" "Koi, moon and a panther." Write
turn "Okra Club" store "Put the panther tee in the shop" "Live on the front page." Bash
post "Okra Club" photo general "Panther tee is shot and up."
post "Okra Club" shipping general "312 orders packed today."
post "Okra Club" ads general "The moon tee ad pays back 6x. Raising it."
turn Queuebird eng-1 "Shipped one-tap refunds" "All 412 tests pass." Bash
turn Queuebird qa "Checked 96 flows" "Nothing broken." Bash
post Queuebird sales general "38 teams signed up since midnight."
post Queuebird care general "Queue is at zero."
item() { run items add "$1" --type task --title "$2" --owner "$3" --priority "$4"; }
item Nightreel "Film 11: elephant on ice" animator 1; item Nightreel "Film 12: umbrella on fire" writer 1; item Nightreel "Trailer for the weekend" editor 2
item "Okra Club" "Cactus tee, three colours" designer 1; item "Okra Club" "Restock the moon tee" printer 1
item Queuebird "Refunds in one tap" eng-1 1; item Queuebird "Reply in the customer's language" eng-2 1

# --- everybody is at work while the picture is taken: the test engine keeps each turn open
printf 'FAKE_CLAUDE_SLEEP=600\nFAKE_CLAUDE_TERM_DELAY=0\n' >"$BRAHMA_HOME/fake-claude.env"
run say Nightreel '#general' "@director @writer @animator @editor @sound @critic @publisher twenty films tonight"
run say "Okra Club" '#general' "@designer @printer @store @photo @shipping @ads @care new drop today"
run say Queuebird '#general' "@cto @eng-1 @eng-2 @qa @growth @sales @care ship refunds this morning"
timeout -k 10 60 "$B" status 2>/dev/null | head -60
