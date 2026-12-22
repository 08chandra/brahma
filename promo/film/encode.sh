#!/bin/zsh
# Frames and sound -> the two files. encode.sh [master CRF]
#   brahma-promo.mp4        1080x1920, 24 fps, H.264 for Instagram, about 25 Mbit/s
#   brahma-promo-small.mp4  the same under 30 MB, for messages
set -e; W=$PROMO_WORK/film/night; crf=${1:-18}; mkdir -p $W/file
look="scale=out_color_matrix=bt709:out_range=tv:flags=lanczos+accurate_rnd+full_chroma_int+full_chroma_inp,format=yuv420p,setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709"
tags=(-color_primaries bt709 -color_trc bt709 -colorspace bt709 -color_range tv -movflags +faststart -map_metadata -1)
in=(-v error -y -framerate 24 -i $W/out/%04d.png -i $W/audio/film.wav -map 0:v -map 1:a -vf $look -c:a aac -b:a 320k)
ffmpeg $in -c:v libx264 -preset slow -crf $crf -maxrate 30M -bufsize 45M -profile:v high -level 4.2 -g 48 -bf 2 $tags $W/file/brahma-promo.mp4 &
ffmpeg $in -c:v libx264 -preset slow -crf 21 -maxrate 7800k -bufsize 14M -profile:v high -level 4.2 -g 48 $tags $W/file/brahma-promo-small.mp4 &
wait; ls -l $W/file
