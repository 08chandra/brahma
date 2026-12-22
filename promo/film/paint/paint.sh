#!/bin/zsh
# paint.sh SHOT AT [MODEL] [OUT] [MORE.png...]: photographs one key frame over its layout ($PROMO_WORK/film/night/layout/SHOT_AT.png) -> $PROMO_WORK/film/night/key/SHOT_AT.png (or OUT)
here=${0:A:h}; P=$here/prompts; W=$PROMO_WORK/film/night; s=$1; t=$2; m=${3:-gpt_image_2_6}; out=${4:-$W/key/${s}_$t.png}; look=${LOOK:-$PROMO_WORK/film/refs/hero_front.png}; more=(); for x in ${@:5}; do more+=(--image-references $x); done
[[ $s == (vigil|bird|end) ]] && head=crown || head=nohelm; [[ $s == bird ]] && scr=lid || scr=screens
q=(--aspect_ratio 9:16); case $m in gpt*) q+=(--resolution 2k --quality high);; soul*) q+=(--quality 2k);; z_*) ;; *) q+=(--resolution 2k);; esac; [[ -n $5 ]] && also="
Image 3 is another photograph from this very shot, taken a moment earlier or later: everything that is in both pictures is the same thing, down to its materials, folds, scratches and marks, in the same light." || also=""
$here/hf.sh $out $m --prompt "$(cat $P/rules_p.txt)$also

$(cat $P/${s}_$t.txt)

$(cat $P/$scr.txt)

$(cat $P/$head.txt)

$(cat $P/photo.txt)" --image-references $W/layout/${s}_$t.png --image-references $look $more $q
