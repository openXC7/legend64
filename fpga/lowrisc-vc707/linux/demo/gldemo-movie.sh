#!/bin/sh
# gldemo-movie.sh [file.mp4] [scene ...]: one round of gldemo (all seven scenes, or those named) made into a movie on the
# board, not shown: gldemo writes its frames (SHOW_RECORD, show.c) to ffmpeg, which doubles the pixels to 640 x 480, as
# the display does, and encodes them. Time in the movie is frames at 25 a second, so it plays at the demo's own speed
# however long the GPU and the encoder take. Run as root, beside gldemo and gpu-env.sh.
cd "$(dirname "$0")" || exit 1
out=${1:-gldemo.mp4}; [ $# -gt 0 ] && shift; [ $# -gt 0 ] || set -- 1 2 3 4 5 6 7
case $out in /*) ;; *) out=$OLDPWD/$out ;; esac
. ./gpu-env.sh
GLDEMO=${GLDEMO:-./gldemo}
SHOW_RECORD=- SHOW_FPS=25 $GLDEMO "$@" | \
	ffmpeg -loglevel error -y -f rawvideo -pix_fmt rgb24 -s 320x240 -r 25 -i - -vf scale=640:480:flags=neighbor \
		-c:v libx264 -preset veryfast -crf 18 -pix_fmt yuv420p -movflags +faststart "$out" && ls -l "$out"
