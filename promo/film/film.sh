#!/bin/zsh
# From the painted footage to the finished film. film.sh [STEP ...]: screens plates money picture sound file (default: all of them, in this order, about seven minutes)
# $PROMO_WORK holds the footage (README.md says which files) and takes everything that is made; $PROMO_NODE is a folder with puppeteer-core, $PYTHON the Python with the packages.
set -e; setopt pipefail; here=${0:A:h}; : ${PROMO_WORK:?set PROMO_WORK}; W=$PROMO_WORK/film; N=$W/night; P=${PYTHON:-python3}; cd $here
together(){ local bad=0 p; for p in $pids; do wait $p || bad=1; done; pids=(); return $bad; }; pids=()
screens(){ [[ -e $W/props/films/0097.png ]] || { mkdir -p $W/props/films; ffmpeg -v error -y -i $W/props/films.mp4 $W/props/films/%04d.png; }
  node screens/capture.mjs & pids+=$!; node windows/capture.mjs & pids+=$!; together }                                  # what runs on the laptop, in the windows, on the phone and on the old monitor
plates(){ $P plates.py; $P clean.py knight helm money; $P track.py & pids+=$!; $P doves.py & pids+=$!; together }        # clips as arrays, without what the model should not have painted; where the screens are; the birds
money(){ $P note.py; for i in {0..5}; do blender -b -P blender/stream.py -- --scene ring --part $i/6 > $N/ring_$i.log 2>&1 & pids+=$!; done; together
  for i in {0..4}; do blender -b -P blender/stream.py -- --scene till --part $i/5 > $N/till_$i.log 2>&1 & pids+=$!; done; together }
picture(){ $P comp.py --jobs 8; $P comp.py --cover $N/file/brahma-cover.png }
sound(){ $P sound.py; $P sound_check.py }
file(){ ./encode.sh }
mkdir -p $N/file; (( $# )) || set -- screens plates money picture sound file; for step; do t=$SECONDS; $step; print "$step: $((SECONDS - t)) s"; done
