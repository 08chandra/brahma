#!/bin/zsh
# move.sh NAME START.png END.png|- SECONDS [film|film_move]: films a shot from its first to its last picture with Kling 4.5 at 1080 x 1920 -> $PROMO_WORK/film/night/clip/NAME.mp4. The prompt is prompts/move/SHOT.txt, SHOT being NAME up to the first _.
here=${0:A:h}; M=$here/prompts/move; C=$PROMO_WORK/film/night/clip; n=$1; mkdir -p $C
fit(){ ffmpeg -v error -y -i $1 -vf scale=1080:1920:force_original_aspect_ratio=increase:flags=lanczos,crop=1080:1920 $2; }
fit $2 $C/${n}_a.png; q=(--start-image $C/${n}_a.png); [[ $3 != - ]] && { fit $3 $C/${n}_b.png; q+=(--end-image $C/${n}_b.png); }
timeout 900 $here/hf.sh $C/$n.mp4 kling_4_5_preview --prompt "$(cat $M/${n%%_*}.txt)

$(cat $M/${5:-film}.txt)" $q --duration $4 --resolution 1080p --aspect_ratio 9:16
